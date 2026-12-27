/* 009_DanglingConstructs_Clear
 *
 * Characterises a CLIPS behaviour that makes Clear() refuse after an embedded
 * assert, even though nothing is actually in use. Raised upstream as
 * noxdafox/clipspy#72, but the cause is in CLIPS, not the Python bindings.
 *
 * WHAT HAPPENS
 *
 * A rule whose `test` CE calls (funcall ?x) resolves a deffunction during
 * pattern matching rather than at parse time. The resolution is correct and the
 * deffunction's real busy count returns to zero, but it also bumps
 * ConstructData(env)->DanglingConstructs, which is never decremented anywhere in
 * CLIPS. The only thing that lowers that counter is an owner restoring a
 * snapshot around a window it can vouch for.
 *
 * AssertString() does snapshot and restore, but its restore sits BEFORE
 * Assert(), so it covers the parse and not the match. The mark raised during
 * matching survives, and Clear() refuses on it:
 *
 *     [CONSTRCT1] Some constructs are still in use. Clear cannot continue.
 *
 * WHERE THE MARK IS RAISED (from a debugger, innermost first)
 *
 *     ExpressionInstall          expressn.c:173    <-- bumps DanglingConstructs
 *     FuncallFunction            miscfun.c:1288
 *     EvaluateExpression         evaluatn.c:213
 *     NeqFunction                prdctfun.c:205
 *     EvaluateExpression         evaluatn.c:213
 *     EvaluateJoinExpression     drive.c:693
 *     EmptyDrive                 drive.c:1039
 *     NetworkAssert              drive.c:104
 *     ProcessFactAlphaMatch      factmch.c:589
 *     FactPatternMatch           factmch.c:235
 *     AssertDriver               factmngr.c:1058
 *     Assert                     factmngr.c:1091
 *     AssertString               factmngr.c:1819
 *
 * funcall builds a temporary expression tree at RUNTIME and installs it, which is
 * what reaches IncrementDeffunctionBusyCount through AtomInstall. FuncallFunction
 * then tears that tree down properly: ExpressionDeinstall drops the busy counts and
 * ReturnExpression frees it (miscfun.c ~1384). So it owns the tree and can account
 * for it, exactly like Eval() and the command loop do. The single thing it does not
 * do is snapshot and restore DanglingConstructs around that window.
 *
 * THIS REPO PATCHES IT. patches/core-7.0-r984/clips-70-funcall-dangling-constructs.patch
 * adds the snapshot and restore to FuncallFunction, and core-7.0-r984/CMakeLists.txt
 * applies it at configure time to a build-tree copy (option patch-70, default ON).
 * The vendored miscfun.c on disk is untouched.
 *
 * So this test asserts the FIXED behaviour: an embedded AssertString that activates
 * a funcall rule must leave no mark and must allow Clear(). Build with
 * -Dpatch-70=OFF to see the upstream behaviour it corrects, which is also the
 * control proving the patch does something.
 *
 * Eval("(assert ...)") and the command loop both bracket the whole operation
 * (install, evaluate, deinstall, free, then restore), so they are unaffected.
 * That is why this never reproduces in clipscli or the CLIPS IDE, and why
 * asserting through Eval is the available workaround.
 *
 * All three cases below must pass with the patch applied. The Eval case and the
 * no-funcall case passed before it too; they are kept because they localise a
 * failure. If only the first case breaks, the patch stopped being applied. If the
 * others break as well, something more general regressed.
 */

#include "clips.h"
#include "constrct.h"     /* ConstructData(env)->DanglingConstructs */
#include <stdbool.h>
#include <stdio.h>

#define RULE_FUNCALL "(defrule r (f ?x) (test (neq (funcall ?x) nil)) =>)"
#define RULE_PLAIN   "(defrule r (f ?x) =>)"
#define DEFFN        "(deffunction function-X ())"

/* Build the constructs, assert one fact, try to clear.
   Returns true when Clear() succeeded. Reports the counter through *dangling. */
static bool setup_and_clear(
	const char *theRule,
	bool useEval,
	int *dangling)
{
	Environment *theEnv = CreateEnvironment();
	bool cleared = false;

	if (theEnv == NULL) { return false; }

	if ((Build(theEnv, theRule) != BE_NO_ERROR) ||
	    (Build(theEnv, DEFFN)   != BE_NO_ERROR))
	{
		DestroyEnvironment(theEnv);
		*dangling = -1;
		return false;
	}

	Reset(theEnv);

	if (useEval)
	{
		CLIPSValue rv;
		Eval(theEnv, "(assert (f function-X))", &rv);
	}
	else
	{
		AssertString(theEnv, "(f function-X)");
	}

	*dangling = ConstructData(theEnv)->DanglingConstructs;
	cleared = Clear(theEnv);

	DestroyEnvironment(theEnv);
	return cleared;
}

int main(
	int argc,
	char *argv[])
{
	int  dangling_assert = -1, dangling_eval = -1, dangling_plain = -1;
	bool cleared_assert, cleared_eval, cleared_plain;
	int  failures = 0;

	/* The reported case: AssertString + a rule that funcalls a deffunction. */
	cleared_assert = setup_and_clear(RULE_FUNCALL, false, &dangling_assert);

	/* Control 1: same constructs, asserted through Eval, which brackets the match. */
	cleared_eval = setup_and_clear(RULE_FUNCALL, true, &dangling_eval);

	/* Control 2: AssertString, but no funcall, so nothing is resolved at match time. */
	cleared_plain = setup_and_clear(RULE_PLAIN, false, &dangling_plain);

	printf("AssertString + funcall rule : DanglingConstructs=%d Clear()=%s\n",
	       dangling_assert, cleared_assert ? "true" : "false");
	printf("Eval assert + funcall rule  : DanglingConstructs=%d Clear()=%s\n",
	       dangling_eval, cleared_eval ? "true" : "false");
	printf("AssertString + plain rule   : DanglingConstructs=%d Clear()=%s\n",
	       dangling_plain, cleared_plain ? "true" : "false");

	/* ---- what the patch fixes ---- */

	if (! cleared_assert || dangling_assert != 0)
	{
		printf("\nFAILED: an embedded AssertString that activates a funcall rule left\n"
		       "DanglingConstructs=%d and Clear()=%s. Expected 0 and true.\n"
		       "This is the upstream CLIPS behaviour, so the most likely cause is that\n"
		       "patches/core-7.0-r984/clips-70-funcall-dangling-constructs.patch is no\n"
		       "longer being applied (configured with -Dpatch-70=OFF, or the patch failed\n"
		       "to rebase onto a new vendored CLIPS). See APPLIED_CHANGES.md.\n",
		       dangling_assert, cleared_assert ? "true" : "false");
		failures++;
	}

	/* ---- these held before the patch too, and localise a failure ---- */

	if (! cleared_eval || dangling_eval != 0)
	{
		printf("\nREGRESSION: asserting through Eval should leave no mark and allow Clear().\n"
		       "Got DanglingConstructs=%d Clear()=%s. The documented workaround is broken.\n",
		       dangling_eval, cleared_eval ? "true" : "false");
		failures++;
	}

	if (! cleared_plain || dangling_plain != 0)
	{
		printf("\nREGRESSION: a rule with no funcall resolves nothing during matching, so\n"
		       "Clear() must succeed. Got DanglingConstructs=%d Clear()=%s.\n",
		       dangling_plain, cleared_plain ? "true" : "false");
		failures++;
	}

	return failures == 0 ? 0 : -1;
}
