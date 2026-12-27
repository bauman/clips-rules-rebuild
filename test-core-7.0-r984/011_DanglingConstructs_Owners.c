/* 011_DanglingConstructs_Owners
 *
 * 009 covers ONE place where a runtime-built expression tree leaves a stale
 * ConstructData->DanglingConstructs mark: (funcall ?x) reached through pattern
 * matching. This covers the other two found by auditing every ExpressionInstall
 * call site in the tree, and both are independently reproducible:
 *
 *   A. (sort <deffunction> ...) -- sortfun.c, DefaultCompareSwapFunction.
 *      SortFunction resolves the comparator BY NAME at runtime, so the tree
 *      cannot exist at parse time. MergeSort then installs and deinstalls it
 *      once per comparison. Unpatched this leaves DanglingConstructs at 3 for
 *      the case below (one per comparison) and Clear() refuses.
 *
 *   B. FunctionCallBuilder -- evaluatn.c, FCBCall. Declared in evaluatn.h and
 *      called by nobody inside CLIPS: it is there for embedders. So unlike the
 *      parser paths, NOTHING brackets it. Unpatched it leaves 1 and Clear()
 *      refuses.
 *
 * THE PRINCIPLE THESE PATCHES FOLLOW
 *
 * install -> evaluate -> deinstall -> free is the CORRECT way to evaluate a
 * runtime-built tree. A function that does all four owns the window completely:
 * it created every reference, it released every reference, and it freed the
 * tree. Such a function is therefore AUTHORISED to snapshot DanglingConstructs
 * on entry to that window and restore it on exit, because it can prove nothing
 * it installed outlives the window. Eval(), the command loop, LoadFacts(),
 * MakeInstance() and LoadOrRestoreInstances() already do exactly this; the sites
 * patched here are the ones that were doing everything else right and simply
 * missing the bookkeeping.
 *
 * ⚠ The converse matters just as much. msgpsr.c's ParseDefmessageHandler also
 * installs a tree, and is deliberately NOT patched: on success it KEEPS the tree
 * (it becomes the handler's actions) and its ExpressionDeinstall is an error
 * path. It cannot vouch for the window, because the references it installed are
 * legitimately still held when it returns. Patching it would suppress a mark
 * that is telling the truth. "Owns the tree" means deinstalls AND frees.
 *
 * Build with -Dpatch-70=OFF to see the upstream behaviour both cases correct.
 */

#include "clips.h"
#include "constrct.h"
#include <stdbool.h>
#include <stdio.h>

int main(
	int argc,
	char *argv[])
{
	Environment *theEnv;
	int  dangling_sort = -1, dangling_fcb = -1;
	bool cleared_sort = false, cleared_fcb = false;
	int  failures = 0;

	/* ---- A: (sort <deffunction>) reached through pattern matching ---- */

	theEnv = CreateEnvironment();
	if (theEnv == NULL) { printf("FAILED: CreateEnvironment\n"); return -1; }

	if ((Build(theEnv, "(deffunction cmp (?a ?b) (< ?a ?b))") != BE_NO_ERROR) ||
	    (Build(theEnv, "(defrule r (f ?x) (test (> (length$ (sort cmp 3 1 2)) 0)) =>)")
	       != BE_NO_ERROR))
	{
		printf("FAILED: could not build the sort constructs\n");
		DestroyEnvironment(theEnv);
		return -1;
	}
	Reset(theEnv);
	AssertString(theEnv, "(f go)");
	dangling_sort = ConstructData(theEnv)->DanglingConstructs;
	cleared_sort = Clear(theEnv);
	DestroyEnvironment(theEnv);

	/* ---- B: FunctionCallBuilder, the embedder-facing path ---- */

	theEnv = CreateEnvironment();
	if (theEnv == NULL) { printf("FAILED: CreateEnvironment\n"); return -1; }

	if (Build(theEnv, "(deffunction twice (?x) (* 2 ?x))") != BE_NO_ERROR)
	{
		printf("FAILED: could not build the deffunction\n");
		DestroyEnvironment(theEnv);
		return -1;
	}
	Reset(theEnv);
	{
		FunctionCallBuilder *theFCB = CreateFunctionCallBuilder(theEnv, 1);
		CLIPSValue returnValue;

		if (theFCB == NULL)
		{
			printf("FAILED: CreateFunctionCallBuilder\n");
			DestroyEnvironment(theEnv);
			return -1;
		}
		FCBAppendInteger(theFCB, 21);
		FCBCall(theFCB, "twice", &returnValue);
		FCBDispose(theFCB);
	}
	dangling_fcb = ConstructData(theEnv)->DanglingConstructs;
	cleared_fcb = Clear(theEnv);
	DestroyEnvironment(theEnv);

	printf("sort + deffunction comparator : DanglingConstructs=%d Clear()=%s\n",
	       dangling_sort, cleared_sort ? "true" : "false");
	printf("FunctionCallBuilder (FCBCall) : DanglingConstructs=%d Clear()=%s\n",
	       dangling_fcb, cleared_fcb ? "true" : "false");

	if (dangling_sort != 0 || ! cleared_sort)
	{
		printf("\nFAILED: (sort <deffunction>) left DanglingConstructs=%d and Clear()=%s.\n"
		       "Expected 0 and true. sortfun.c's DefaultCompareSwapFunction installs and\n"
		       "deinstalls a runtime-built tree per comparison without restoring the\n"
		       "counter. Most likely patches/core-7.0-r984/clips-70-sort-dangling-constructs\n"
		       ".patch is no longer applied (-Dpatch-70=OFF, or it failed to rebase).\n",
		       dangling_sort, cleared_sort ? "true" : "false");
		failures++;
	}

	if (dangling_fcb != 0 || ! cleared_fcb)
	{
		printf("\nFAILED: FunctionCallBuilder left DanglingConstructs=%d and Clear()=%s.\n"
		       "Expected 0 and true. evaluatn.c's FCBCall owns its reference tree fully but\n"
		       "did not restore the counter. Most likely\n"
		       "patches/core-7.0-r984/clips-70-fcbcall-dangling-constructs.patch is no longer\n"
		       "applied. See APPLIED_CHANGES.md.\n",
		       dangling_fcb, cleared_fcb ? "true" : "false");
		failures++;
	}

	return failures == 0 ? 0 : -1;
}
