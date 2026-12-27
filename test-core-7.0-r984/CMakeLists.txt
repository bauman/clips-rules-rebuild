# test-core-7.0-r984/CMakeLists.txt
#
# CTest programs for the 7.0 r984 pre-release snapshot. Each links `clips-static`,
# which core-7.0-r984/CMakeLists.txt defines under that name precisely so these
# tests do not have to know which core they got.
#
# ⚠ PORTED FROM test-core-6.4.2, NOT A FRESH SUITE. The move is deliberate and
# partial: these are the tests that exercise the CLIPS C API itself and therefore
# carry over unchanged. What has NOT been ported, and why, is listed at the bottom
# so the gap is visible rather than implied.

add_definitions("-DBLOAD_AND_BSAVE")
add_definitions("-DDEFRULE_CONSTRUCT")
add_definitions("-DDEFFACTS_CONSTRUCT")
add_definitions("-DDEFTEMPLATE_CONSTRUCT")

INCLUDE_DIRECTORIES(../core-7.0-r984/)

# --- API tests, straight ports ------------------------------------------------

add_executable(70_001_Env_and_assert  001_Env_and_assert.c)
target_link_libraries(70_001_Env_and_assert clips-static)
add_test(70_001_Env_and_assert 70_001_Env_and_assert)

add_executable(70_003_AssertFact  003_AssertFact.c)
target_link_libraries(70_003_AssertFact clips-static)
add_test(70_003_AssertFact 70_003_AssertFact)

add_executable(70_004_TemplateFact  004_AssertFactTemplate.c)
target_link_libraries(70_004_TemplateFact clips-static)
add_test(70_004_TemplateFact 70_004_TemplateFact)

add_executable(70_005_UDF  005_UserDefinedFunction.c)
target_link_libraries(70_005_UDF clips-static)
add_test(70_005_UDF 70_005_UDF)

add_executable(70_006_UDFRT  006_UserDefinedFunction_Runtime.c)
target_link_libraries(70_006_UDFRT clips-static)
add_test(70_006_UDFRT 70_006_UDFRT)

add_executable(70_008_STRING_FN  008_UserDefinedStringFunction.c)
target_link_libraries(70_008_STRING_FN clips-static)
add_test(70_008_STRING_FN 70_008_STRING_FN)

# --- the two patch-asserting tests ---------------------------------------------
# These assert the PATCHED behaviour, so they FAIL ON PURPOSE under -Dpatch-70=OFF.
# Both bugs were confirmed still live at r984 by compiling this very tree and running
# the C repros, so these are not inherited-by-assumption: see APPLIED_CHANGES.md.

# 009: an embedded AssertString that activates a rule whose test CE calls (funcall ?x)
# leaves ConstructData->DanglingConstructs set, so the next Clear() refuses.
add_executable(70_009_DANGLING_CLEAR  009_DanglingConstructs_Clear.c)
target_link_libraries(70_009_DANGLING_CLEAR clips-static)
add_test(70_009_DANGLING_CLEAR 70_009_DANGLING_CLEAR)

# 010: a retained fact, retracted by Clear() and then released, is parked on the
# garbage frame and DestroyEnvironment never flushes. Captures its own stdout across
# teardown, because [ENVRNMNT8] is a bare printf and not routed.
add_executable(70_010_GARBAGE_TEARDOWN  010_GarbageFactTeardown.c)
target_link_libraries(70_010_GARBAGE_TEARDOWN clips-static)
add_test(70_010_GARBAGE_TEARDOWN 70_010_GARBAGE_TEARDOWN)

# 011: (sort <deffunction>) and the embedder-facing FunctionCallBuilder, the other two
# self-contained install/evaluate/deinstall owners. FAILS ON PURPOSE under -Dpatch-70=OFF.
add_executable(70_011_DANGLING_OWNERS  011_DanglingConstructs_Owners.c)
target_link_libraries(70_011_DANGLING_OWNERS clips-static)
add_test(70_011_DANGLING_OWNERS 70_011_DANGLING_OWNERS)

# --- NOT ported yet, and why ----------------------------------------------------
#
#   002_interactive.c          Commented out in test-core-6.4.2 as well; it waits on
#                              stdin, so it is not a ctest.
#   007a/007b (UDFRT_LW,       Runtime library loading. These depend on the
#   007b_win)                  runtime-loader component, which the top-level
#                              CMakeLists builds only under build-642. Porting them
#                              means deciding whether runtime-loader targets 7.0 too,
#                              which is a separate question from "does 7.0 build".
#   bdi/ (009_STRING_BDI)      uthash examples; does not compile under MSVC, and is
#                              its own subdirectory with its own CMakeLists.
#
# Nothing here covers the two constructs 7.0 actually ADDS over 6.4.2 -- the deftable
# five-file set and factgoal.c. A ported 6.4.2 suite cannot, by definition: it was
# written before they existed. That is the real coverage gap for this core, and it is
# the obvious next piece of work rather than more porting.
