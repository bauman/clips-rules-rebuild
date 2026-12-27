/* sf23_exists_or_test.c -- C reproduction of upstream CLIPS bug
 *   https://sourceforge.net/p/clipsrules/bugs/23/
 *   "Rule with volatile condition missfire", reported 2026-08-01 by vranoch,
 *   verified 2026-08-04 by garyriley with a reduced CLIPS example.
 *
 * ⚠ THIS ASSERTS BROKEN BEHAVIOUR AND IS NOT A CTEST. It exits 0 when the bug
 * REPRODUCES, so it must never be wired into the suite: a green run here means
 * CLIPS is still wrong. upstream-repros/CMakeLists.txt builds it as a target so a
 * debugger can attach, and registers no add_test. See upstream-repros/README.md.
 *
 * WHAT IS WRONG
 *
 * A rule whose LHS is an `exists` wrapping an `or` of `test` CEs, followed by a
 * second `test` that calls a side-effecting deffunction, ACTIVATES although the
 * `exists` cannot be satisfied.
 *
 * ROOT CAUSE (established in a debugger, not inferred)
 *
 * The deffunction is called during Build, not during Reset or Run:
 *
 *     CallDeffunction              dffnxexe.c
 *     EvaluateDeffunctionCall      dffnxfun.c
 *     EvaluateJoinExpression       drive.c
 *     EvaluateSecondaryNetworkTest drive.c
 *     PrimeJoinFromRightMemory     incrrset.c:451
 *     CheckForPrimableJoins        incrrset.c
 *     IncrementalReset             incrrset.c
 *     ParseDefrule                 rulepsr.c
 *
 * Stopped at incrrset.c:451 the join is:
 *
 *     joinPtr->patternIsExists    = 0
 *     joinPtr->patternIsNegated   = 1
 *     joinPtr->joinFromTheRight   = 1
 *     joinPtr->rightMemory->count = 0          <- nothing matched
 *     joinPtr->secondaryNetworkTest != NULL    <- the user's volatile test
 *
 * and the code there (6.4.2 line numbers) is:
 *
 *     notParent = joinPtr->leftMemory->beta[0];
 *     if (joinPtr->secondaryNetworkTest != NULL)
 *       {
 *        if (EvaluateSecondaryNetworkTest(theEnv,notParent,joinPtr) == false)
 *          { return; }
 *       }
 *     EPMDrive(theEnv,notParent,joinPtr,NETWORK_ASSERT);
 *
 * With right memory empty, the user's test is the ONLY thing deciding whether
 * EPMDrive runs. Resuming from line 451 reaches EPMDrive, the partial match
 * propagates, and the activation exists before any fact does.
 *
 * That is the asymmetry the reporter found: the FIRST value of the alternating
 * sequence is consumed here, at definition time. Starting TRUE reaches EPMDrive;
 * starting FALSE returns at the line above it.
 *
 * ⚠ The ticket title names only half the trigger. The volatility matters, but so
 * does the `or` of two branches INSIDE the `exists`: that is what gives the join a
 * secondary network test at all. A single test in the same place produces none,
 * which is why `single-test-in-exists` below behaves.
 *
 * ⚠ NOT one of the defects this repo patches. Reproduces identically with all six
 * patch-642 patches applied, and still reproduces on the 7.0 branch at r984.
 *
 * BUILD
 *   cmake -B build -DCLIPS_CORE=642 -DCMAKE_BUILD_TYPE=Debug
 *   cmake --build build --target sf23_exists_or_test
 *   ./build/upstream-repros/sf23_exists_or_test            # every variant
 *   ./build/upstream-repros/sf23_exists_or_test minimal    # one, for a debugger
 */

#include "clips.h"
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

/* setup: extra constructs this variant needs, or "" for none.
   expectTrue: activations that are CORRECT with the volatile test starting TRUE.
               Every variant here uses an unsatisfiable `exists`, so it is 0; the
               field exists so a future `not` variant cannot be mis-scored (a `not`
               with no matching fact IS satisfied and SHOULD activate). */
struct variant { const char *name; const char *setup; const char *lhs; int expectTrue; };

static const struct variant variants[] = {

	/* ---- the two that matter ---- */

	{ "ticket", "(deffacts initial (G \"000\"))",
	  "   (exists (G ?v) (or (test (eq ?v \"F48\")) (test (eq ?v \"F53\"))))"
	  "   (test (alternating-test))", 0 },

	/* The same defect with everything incidental removed: no facts at all, so
	   (reset) alone shows it; no pattern variable; no string comparisons; and the
	   two `or` branches byte-identical. This is the form worth quoting upstream. */
	{ "minimal", "",
	  "   (exists (G) (or (test (eq 1 2)) (test (eq 1 2))))"
	  "   (test (alternating-test))", 0 },

	/* ---- what is load-bearing: each drops ONE ingredient ---- */

	{ "no-deffacts", "",
	  "   (exists (G ?v) (or (test (eq ?v \"F48\")) (test (eq ?v \"F53\"))))"
	  "   (test (alternating-test))", 0 },

	{ "or-one-branch", "",
	  "   (exists (G) (or (test (eq 1 2))))"
	  "   (test (alternating-test))", 0 },

	{ "single-test-in-exists", "",
	  "   (exists (G) (test (eq 1 2)))"
	  "   (test (alternating-test))", 0 },

	{ "or-outside-exists", "",
	  "   (exists (G))"
	  "   (or (test (eq 1 2)) (test (eq 1 2)))"
	  "   (test (alternating-test))", 0 },

	{ "exists-no-pattern", "",
	  "   (exists (or (test (eq 1 2)) (test (eq 1 2))))"
	  "   (test (alternating-test))", 0 },

	{ "double-not-not-exists", "",
	  "   (not (not (G)))"
	  "   (test (alternating-test))", 0 },

	{ "test-before-exists", "",
	  "   (test (alternating-test))"
	  "   (exists (G) (or (test (eq 1 2)) (test (eq 1 2))))", 0 },

	{ "volatile-test-twice", "",
	  "   (exists (G) (or (test (eq 1 2)) (test (eq 1 2))))"
	  "   (test (alternating-test))"
	  "   (test (alternating-test))", 0 },

	/* ⚠ (eq 1 1), NOT TRUE: a bare symbol does not parse in a test CE, the rule
	   never gets built, and an absent rule looks exactly like 0 activations. Every
	   Build below is checked for precisely that reason. */
	{ "constant-second-test", "",
	  "   (exists (G) (or (test (eq 1 2)) (test (eq 1 2))))"
	  "   (test (eq 1 1))", 0 },
};
#define NVARIANTS ((int)(sizeof(variants) / sizeof(variants[0])))

/* Count what is on the agenda. */
static int agenda_count(
	Environment *theEnv)
{
	Activation *theActivation;
	int count = 0;

	for (theActivation = GetNextActivation(theEnv, NULL);
	     theActivation != NULL;
	     theActivation = GetNextActivation(theEnv, theActivation))
	{ count++; }
	return count;
}

/* Build one variant and return the activations after (reset), or -1 if any Build
   failed. startTrue picks the deffunction's first return value. */
static int run_case(
	const struct variant *theVariant,
	bool startTrue)
{
	Environment *theEnv = CreateEnvironment();
	char defglobal[64], rule[640];
	int count;

	if (theEnv == NULL) { return -1; }

	snprintf(defglobal, sizeof(defglobal),
	         "(defglobal ?*rv* = %s)", startTrue ? "TRUE" : "FALSE");
	snprintf(rule, sizeof(rule),
	         "(defrule variant-bug%s   =>   (println \"BUG HIT\"))", theVariant->lhs);

	if ((Build(theEnv, defglobal) != BE_NO_ERROR) ||
	    (Build(theEnv,
	        "(deffunction alternating-test ()"
	        "   (bind ?rv ?*rv*)"
	        "   (bind ?*rv* (not ?*rv*))"
	        "   (return ?rv))") != BE_NO_ERROR) ||
	    (theVariant->setup[0] != '\0' &&
	     Build(theEnv, theVariant->setup) != BE_NO_ERROR) ||
	    (Build(theEnv, rule) != BE_NO_ERROR))
	{
		DestroyEnvironment(theEnv);
		return -1;
	}

	Reset(theEnv);
	count = agenda_count(theEnv);
	DestroyEnvironment(theEnv);
	return count;
}

int main(
	int argc,
	char *argv[])
{
	const char *want = (argc > 1) ? argv[1] : NULL;
	int i, ran = 0, wrong = 0, mismatched = 0;

	printf("No fact matches, so every `exists` below is unsatisfiable and the correct\n");
	printf("answer is 0 activations. A non-zero TRUE column is the bug.\n\n");
	printf("  %-24s %-8s %-8s %s\n", "variant", "rv=TRUE", "rv=FALSE", "");

	for (i = 0; i < NVARIANTS; i++)
	{
		int a, b;

		if (want != NULL && strcmp(want, variants[i].name) != 0) { continue; }
		ran++;

		a = run_case(&variants[i], true);
		b = run_case(&variants[i], false);

		if (a < 0 || b < 0)
		{
			printf("  %-24s %-8s %-8s BUILD FAILED, nothing tested\n",
			       variants[i].name, "-", "-");
			mismatched++;
			continue;
		}

		printf("  %-24s %-8d %-8d %s\n", variants[i].name, a, b,
		       (a > variants[i].expectTrue) ? "<-- BUG, spurious activation"
		       : (a == variants[i].expectTrue) ? "correct" : "<-- missing activation");

		if (a != variants[i].expectTrue || b != 0) { mismatched++; }
		if (a > variants[i].expectTrue) { wrong++; }
	}

	if (ran == 0)
	{
		printf("\nno variant named \"%s\". Try one of:\n", want);
		for (i = 0; i < NVARIANTS; i++) { printf("  %s\n", variants[i].name); }
		return 2;
	}

	if (wrong > 0 && mismatched == wrong)
	{
		printf("\nREPRODUCED. `ticket` is the reporter's case and `minimal` is the same\n"
		       "defect with every incidental ingredient removed. The variants that come\n"
		       "back correct are the ones missing a required ingredient: the `or` needs\n"
		       "two branches, it must sit INSIDE the `exists`, the second test must be\n"
		       "volatile and must come AFTER the exists, and using it twice also hides it.\n"
		       "Exit 0 means CLIPS is still WRONG; this program asserts the bug.\n");
		return 0;
	}

	if (wrong == 0 && mismatched == 0)
	{
		printf("\nNOT REPRODUCED: every variant is correct. Either the core was fixed or\n"
		       "this program no longer exercises the path.\n");
		return 1;
	}

	printf("\n%d variant(s) no longer behave as recorded. The shape of the bug has\n"
	       "changed, so re-measure before trusting the table in this file's header.\n",
	       mismatched);
	return 3;
}
