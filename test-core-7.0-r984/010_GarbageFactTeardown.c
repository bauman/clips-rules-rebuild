/* 010_GarbageFactTeardown
 *
 * Characterises a CLIPS memory leak, still present at 7.0 r984,: a fact that is retained, then
 * retracted (which is what Clear() does), then released, is never reclaimed,
 * because DestroyEnvironment does not flush the garbage frame. Raised upstream
 * as noxdafox/clipspy#73, but the cause is in CLIPS, not the Python bindings.
 *
 * WHAT HAPPENS
 *
 * Retracting a RETAINED fact parks it on the current garbage frame instead of
 * freeing it. 6.4.1 drained that list at teardown, at the end of
 * DeallocateFactData (core-6.4.1/factmngr.c:332). 6.4.2's GC rework ("Fixed GC
 * bug by including garbage fact and instances in the GC frame") moved garbage
 * facts from FactData->GarbageFacts onto struct garbageFrame and deleted that
 * loop without replacing it. DestroyEnvironment never flushes, so the parked
 * fact is still there when teardown audits memory:
 *
 *     [ENVRNMNT8] Environment data not fully deallocated.
 *     [ENVRNMNT8] MemoryAmount = 40.
 *     [ENVRNMNT8] MemoryCalls = 1.
 *
 * THE RETAIN IS WHAT PARKS THE FACT. Without it, Retract frees the fact outright
 * and nothing leaks. clipspy reaches this because clips.Fact.__init__ calls
 * RetainFact, so merely iterating env.facts() retains every fact.
 *
 * WHAT LEAKS is one block per MULTIFIELD SLOT per parked fact, not the fact
 * struct: the amount tracks the field count (0 or 1 fields 32 bytes, 2 fields
 * 40, 3 fields 48) and two multislots report two calls. An ordered fact always
 * has one, because its implied deftemplate is a single multislot, which is why
 * the original report reads as "ordered facts only". A deftemplate with a
 * multislot leaks identically; one with only single-field slots does not.
 *
 * THIS REPO PATCHES IT. patches/core-7.0-r984/clips-70-garbage-fact-teardown.patch
 * calls CleanCurrentGarbageFrame() at the top of DestroyEnvironment, and
 * core-7.0-r984/CMakeLists.txt applies it at configure time to a build-tree copy
 * (option patch-70, default ON). The vendored envrnbld.c on disk is untouched.
 *
 * ⚠ THE PATCH DELIBERATELY DOES NOT RECLAIM A FACT THAT IS STILL RETAINED.
 * CleanCurrentGarbageFrame reaches RemoveGarbageFacts, which skips any fact whose
 * patternHeader.busyCount is non-zero. That skip is correct: busyCount is a real
 * reference count, symmetric in every pair that touches it (FactInstall and
 * FactDeinstall, RetainFact and ReleaseFact, and the fact-query code brackets its
 * own), and initialised to 0 at creation. A non-zero count at teardown therefore
 * means the embedder never released the fact, and [ENVRNMNT8] is CLIPS reporting
 * that. Sweeping the list unconditionally would also work, but it would discard a
 * true diagnostic and bypass the AtomDeinstall bookkeeping RemoveGarbageFacts
 * does, so case B below asserts the report still happens.
 *
 * (Contrast DanglingConstructs in 009, which is NOT a reference count: it is
 * never decremented anywhere and means only "a reference may have been created
 * since the last checkpoint". The two counters look alike and are not.)
 *
 * HOW IT DETECTS THE LEAK
 *
 * [ENVRNMNT8] is written with a bare printf from DestroyEnvironment
 * (envrnbld.c:234), not through a CLIPS router, so a router callback cannot see
 * it and there is no API to query the counters after teardown. The test
 * therefore redirects its own stdout to a file around each DestroyEnvironment
 * and inspects what was written. All diagnostics go to stderr, which is why
 * stdout is never restored.
 *
 * Case A is what the patch fixes and is the one that fails under
 * -Dpatch-70=OFF. Cases B, C and D held before the patch too; they are kept
 * because they localise a failure. If only A breaks, the patch stopped being
 * applied. If C or D break as well, something more general regressed. If B
 * breaks, someone replaced the flush with an unconditional sweep.
 */

#include "clips.h"
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#define CAPTURE_FILE "010_envrnmnt8_capture.tmp"

/* Run one scenario and report whether DestroyEnvironment complained.
   Returns true when teardown was clean. */
static bool teardown_is_clean(
	const char *theTemplate,
	const char *theFact,
	bool doRetain,
	bool doRelease,
	char *report,
	size_t reportSize)
{
	Environment *theEnv = CreateEnvironment();
	Fact *held[16];
	unsigned heldCount = 0, i;
	FILE *captured;
	char line[256];
	bool clean = true;

	report[0] = '\0';

	if (theEnv == NULL)
	{
		snprintf(report, reportSize, "CreateEnvironment returned NULL");
		return false;
	}

	if (theTemplate != NULL)
	{
		if (Build(theEnv, theTemplate) != BE_NO_ERROR)
		{
			snprintf(report, reportSize, "Build failed: %s", theTemplate);
			DestroyEnvironment(theEnv);
			return false;
		}
	}

	Reset(theEnv);

	if (AssertString(theEnv, theFact) == NULL)
	{
		snprintf(report, reportSize, "AssertString failed: %s", theFact);
		DestroyEnvironment(theEnv);
		return false;
	}

	/* clips.Fact.__init__ retains, so iterating env.facts() retains each one. */
	if (doRetain)
	{
		Fact *theParkedFact;

		for (theParkedFact = GetNextFact(theEnv, NULL);
		     theParkedFact != NULL;
		     theParkedFact = GetNextFact(theEnv, theParkedFact))
		{
			RetainFact(theParkedFact);
			if (heldCount < (sizeof(held) / sizeof(held[0])))
			{ held[heldCount++] = theParkedFact; }
		}
	}

	Clear(theEnv);   /* retracts the fact; a retained one parks on the frame */

	/* clips.Fact.__del__ releases, when its signature is right. */
	if (doRelease)
	{
		for (i = 0; i < heldCount; i++)
		{ ReleaseFact(held[i]); }
	}

	/* ---- capture stdout across teardown ---- */

	fflush(stdout);
	if (freopen(CAPTURE_FILE, "w", stdout) == NULL)
	{
		snprintf(report, reportSize, "could not redirect stdout for capture");
		DestroyEnvironment(theEnv);
		return false;
	}

	DestroyEnvironment(theEnv);
	fflush(stdout);

	captured = fopen(CAPTURE_FILE, "r");
	if (captured == NULL)
	{
		snprintf(report, reportSize, "could not read back the capture file");
		return false;
	}

	while (fgets(line, sizeof(line), captured) != NULL)
	{
		if (strstr(line, "ENVRNMNT8") != NULL)
		{
			clean = false;
			/* keep the most specific line for the message */
			if (strstr(line, "MemoryAmount") != NULL)
			{
				line[strcspn(line, "\r\n")] = '\0';
				snprintf(report, reportSize, "%s", line);
			}
			else if (report[0] == '\0')
			{
				snprintf(report, reportSize, "ENVRNMNT8 reported");
			}
		}
	}

	fclose(captured);
	remove(CAPTURE_FILE);

	return clean;
}

int main(
	int argc,
	char *argv[])
{
	char a_report[256], b_report[256], c_report[256], d_report[256];
	bool a_clean, b_clean, c_clean, d_clean;
	int failures = 0;

	/* A: the reported case, with the bindings behaving. Retained, cleared,
	   released, so busyCount is back to 0 and the flush must reclaim it. */
	a_clean = teardown_is_clean(NULL, "(an ordered fact)", true, true,
	                            a_report, sizeof(a_report));

	/* B: retained and NEVER released, which is what clipspy 1.0.5 and 1.0.6 do
	   (Fact.__del__ calls ReleaseFact with the stale 6.3 two-argument signature
	   and the broad except swallows the TypeError). The fact is genuinely still
	   held, so teardown MUST still report it. */
	b_clean = teardown_is_clean(NULL, "(an ordered fact)", true, false,
	                            b_report, sizeof(b_report));

	/* C: never retained, so Retract frees it outright. */
	c_clean = teardown_is_clean(NULL, "(an ordered fact)", false, false,
	                            c_report, sizeof(c_report));

	/* D: single-field slots only, so the fact carries no multifield segment. */
	d_clean = teardown_is_clean("(deftemplate t (slot a))", "(t (a 1))", true, true,
	                            d_report, sizeof(d_report));

	fprintf(stderr, "A retained, released    : %s %s\n", a_clean ? "clean" : "LEAK", a_report);
	fprintf(stderr, "B retained, NOT released: %s %s\n", b_clean ? "clean" : "reported", b_report);
	fprintf(stderr, "C never retained        : %s %s\n", c_clean ? "clean" : "LEAK", c_report);
	fprintf(stderr, "D single-slot template  : %s %s\n", d_clean ? "clean" : "LEAK", d_report);

	/* ---- A is what the patch fixes ---- */

	if (! a_clean)
	{
		fprintf(stderr,
		        "\nFAILED: a retained-then-released ordered fact leaked at DestroyEnvironment\n"
		        "(%s). This is the upstream CLIPS behaviour, so the most likely cause is\n"
		        "that patches/core-7.0-r984/clips-70-garbage-fact-teardown.patch is no longer\n"
		        "being applied (configured with -Dpatch-70=OFF, or the patch failed to rebase\n"
		        "onto a new vendored CLIPS). See APPLIED_CHANGES.md.\n",
		        a_report);
		failures++;
	}

	/* ---- B pins the contract: we do not mask a caller's leaked reference ---- */

	if (b_clean)
	{
		fprintf(stderr,
		        "\nFAILED: a fact retained and never released was reclaimed silently. The fix is\n"
		        "a flush (CleanCurrentGarbageFrame), which skips any fact whose busyCount is\n"
		        "non-zero because that means the embedder still holds it. Reclaiming it anyway\n"
		        "discards a true diagnostic and bypasses RemoveGarbageFacts's AtomDeinstall\n"
		        "bookkeeping, so if this now passes, check whether the patch was replaced with\n"
		        "an unconditional sweep of the garbage list.\n");
		failures++;
	}

	/* ---- C and D held before the patch too, and localise a failure ---- */

	if (! c_clean)
	{
		fprintf(stderr,
		        "\nREGRESSION: an unretained fact is freed by Retract rather than parked on the\n"
		        "garbage frame, so teardown must be clean even unpatched. Got: %s\n", c_report);
		failures++;
	}

	if (! d_clean)
	{
		fprintf(stderr,
		        "\nREGRESSION: a fact with no multifield slot has no segment to leak, so teardown\n"
		        "must be clean even unpatched. Got: %s\n", d_report);
		failures++;
	}

	return failures == 0 ? 0 : -1;
}
