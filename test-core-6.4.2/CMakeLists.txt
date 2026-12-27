add_definitions("-DBLOAD_AND_BSAVE")
add_definitions("-DDEFRULE_CONSTRUCT")
add_definitions("-DDEFFACTS_CONSTRUCT")
add_definitions("-DDEFTEMPLATE_CONSTRUCT")


INCLUDE_DIRECTORIES(../core-6.4.2/)

# runtime-loader was promoted to a top-level component (../runtime-loader), added
# by the root CMakeLists before this dir. The `cube` target it defines is reused
# by the Windows 007b_win test below.

# bdi (uthash examples) does not compile under MSVC; skip it on Windows.
if (NOT WIN32)
	get_filename_component(_fullpath "bdi" REALPATH)
	if (EXISTS "${_fullpath}")
		add_subdirectory(bdi)
	endif ()
endif ()


add_executable(001_Env_and_assert  001_Env_and_assert.c)
target_link_libraries(001_Env_and_assert clips-static )
add_test(001_Env_and_assert 001_Env_and_assert)

# test 002 includes interactive terminal and omitted from automated tests
#add_executable(002_interactive  002_interactive.c)
#target_link_libraries(002_interactive clips-static )
#add_test(002_interactive 002_interactive)

add_executable(003_AssertFact  003_AssertFact.c)
target_link_libraries(003_AssertFact clips-static )
add_test(003_AssertFact 003_AssertFact)


add_executable(004_TemplateFact  004_AssertFactTemplate.c)
target_link_libraries(004_TemplateFact clips-static )
add_test(004_TemplateFact 004_TemplateFact)


add_executable(005_UDF  005_UserDefinedFunction.c)
target_link_libraries(005_UDF clips-static )
add_test(005_UDF 005_UDF)

add_executable(006_UDFRT  006_UserDefinedFunction_Runtime.c)
target_link_libraries(006_UDFRT clips-static )
add_test(006_UDFRT 006_UDFRT)

add_executable(008_STRING_FN  008_UserDefinedStringFunction.c)
target_link_libraries(008_STRING_FN clips-static )
add_test(008_STRING_FN 008_STRING_FN)

# 009 characterises a CLIPS behaviour rather than testing our own code: an embedded
# AssertString that activates a rule resolving a deffunction during matching leaves
# ConstructData->DanglingConstructs set, so the next Clear() refuses even though
# nothing is held. Reported as noxdafox/clipspy#72; the cause is in CLIPS. The test
# FAILS ON PURPOSE if that behaviour changes, which is the signal we want when the
# vendored CLIPS is upgraded or patched. See the header comment in the .c file.
add_executable(009_DANGLING_CLEAR  009_DanglingConstructs_Clear.c)
target_link_libraries(009_DANGLING_CLEAR clips-static )
add_test(009_DANGLING_CLEAR 009_DANGLING_CLEAR)

# 010: the clipspy #73 leak. A retained fact, retracted by Clear() and then
# released, is parked on the garbage frame and DestroyEnvironment never flushes.
# Asserts the PATCHED behaviour, so it FAILS ON PURPOSE under -Dpatch-642=OFF. It
# also pins the contract that a fact still RETAINED at teardown is reported rather
# than silently reclaimed. Captures its own stdout across teardown, because
# [ENVRNMNT8] is a bare printf and not routed.
add_executable(010_GARBAGE_TEARDOWN  010_GarbageFactTeardown.c)
target_link_libraries(010_GARBAGE_TEARDOWN clips-static )
add_test(010_GARBAGE_TEARDOWN 010_GARBAGE_TEARDOWN)

# 011: the other two self-contained install/evaluate/deinstall owners found by auditing
# every ExpressionInstall call site -- (sort <deffunction>) in sortfun.c and the
# embedder-facing FunctionCallBuilder in evaluatn.c. Both leave a stale
# DanglingConstructs mark unpatched, both independently reproducible. FAILS ON PURPOSE
# under -Dpatch-642=OFF.
add_executable(011_DANGLING_OWNERS  011_DanglingConstructs_Owners.c)
target_link_libraries(011_DANGLING_OWNERS clips-static )
add_test(011_DANGLING_OWNERS 011_DANGLING_OWNERS)



if (WIN32)
	# windows runtime-linking test: 007b_win LoadLibrary's cube.dll (built by runtime-loader)
	# and resolves the Cube UDF via GetProcAddress. core-6.4.2 builds on Windows.
	add_executable(007b_win 007b_UserDefinedFunction_Runtime_win_wrap.cpp)
	add_dependencies(007b_win cube)
	add_test(007b_win 007b_win)

	# no rpath on windows: copy cube.dll (and the clips.dll it depends on) next to
	# 007b_win.exe so its LoadLibrary("cube.dll") resolves at runtime
	add_custom_command(TARGET 007b_win POST_BUILD
		COMMAND ${CMAKE_COMMAND} -E copy_if_different $<TARGET_FILE:cube> $<TARGET_FILE_DIR:007b_win>
		COMMAND ${CMAKE_COMMAND} -E copy_if_different $<TARGET_FILE:clips> $<TARGET_FILE_DIR:007b_win>)

else ()
	#tests that only work on posix

	# test set 7 tests runtime linking for function calls
	add_library(UDFRTlib007 SHARED 007a_UserDefinedFunction_Lib.c)
	target_link_libraries(UDFRTlib007 clips)
	add_library(UDFRTlib2007 SHARED 007a_UserDefinedFunction_Lib2.c)
	target_link_libraries(UDFRTlib2007 clips)
	add_library(UDFRTlib3007 SHARED 007a_UserDefinedFunction_Lib3.c)
	target_link_libraries(UDFRTlib3007 clips)
	add_executable(007_UDFRT_LW  007b_UserDefinedFunction_LibWrapper.c)
	target_link_libraries(007_UDFRT_LW clips dl)
	add_test(007_UDFRT_LW 007_UDFRT_LW)
endif()


