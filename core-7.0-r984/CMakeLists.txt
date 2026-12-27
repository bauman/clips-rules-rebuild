# core-7.0-r984/CMakeLists.txt
#
# ⚠ THIS FILE IS OURS, NOT UPSTREAM. Upstream CLIPS ships a `makefile` for this tree
# (it is in here) and no CMake at all, so there is no upstream version to deviate from
# and this file needs no APPLIED_CHANGES.md entry. Everything else under core-7.0-r984/
# is vendored source: never edit it, patch it (see patches/core-7.0-r984/).
#
# WHAT THIS TREE IS. An `svn export -r 984` of
#   https://svn.code.sf.net/p/clipsrules/code/branches/70x/core
# taken 2026-12-23. Upstream has no `trunk`; work lives in branches/{61x,63x,64x,70x}.
# r984 was committed 2026-11-18 by garyriley. The tree declares VERSION_STRING "7.0.0"
# and CREATION_DATE_STRING "11/4/26". The directory name carries the revision on
# purpose: "7.0" is a moving target until release, so a bare core-7.0 would be a lie.
#
# ⚠ WHY THIS FILE IS SHORT AND core-6.4.2/CMakeLists.txt IS 1700 LINES. That one gives
# every single .c its own OBJECT library plus an explicit list of the ~50 headers it
# includes. The header lists are IDE decoration, not correctness, and 173 of them would
# be 173 places to get a 7.0 rename wrong. This uses ONE OBJECT library compiled once
# and shared by the shared and static libraries, which is the same end state with a
# twentieth of the surface. Do not "make it consistent" with 6.4.2 by expanding it.
#
# NEW IN 7.0 vs 6.4.2 (all additions, nothing removed): factgoal.c plus the five-file
# deftable construct set tabledef/tablepsr/tablebsc/tablebin/tablecmp.

# These must be set before the OBJECT library below, so they apply to its compilation.
if(WIN32)
	add_definitions(-DWIN_MVC=1)
	add_definitions(-D_CRT_SECURE_NO_WARNINGS)
	# See core-6.4.2/CMakeLists.txt for the full story: MSVC_RUNTIME_LIBRARY has to be
	# the VARIABLE set here, not a property on clipscli, because clipscli has no
	# translation units of its own. Requires CMP0091 NEW (the 3.26 floor up top).
	if(static-cli)
		set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded")
	endif()
else()
	set(CMAKE_C_OUTPUT_EXTENSION .o)
	add_compile_options("-fpic")
	# Matches upstream's makefile `release` recipe. -fno-strict-aliasing is NOT
	# optional: without it gcc on arm64 miscompiles CLIPS's aliasing violations.
	# -DLINUX / -DDARWIN matter because setup.h otherwise falls back to GENERIC=1.
	add_compile_options("-std=c99" "-fno-strict-aliasing")
	if(APPLE)
		add_definitions(-DDARWIN)
	else()
		add_definitions(-DLINUX)
	endif()
endif()

# --- build-time patches to vendored CLIPS source ------------------------------------
# ⚠ MUST STAY ABOVE the add_library below: CMake variables are not lazily evaluated, so
# a target created before this block reads the UNPATCHED value.
#
# All three patches are the 6.4.2 ones rebased onto 7.0 (they applied with only line
# offsets). The bugs are all still live at r984 -- verified by compiling this tree and
# running the C repros, not by reading it. See patches/core-7.0-r984/README notes and
# APPLIED_CHANGES.md.
option(patch-70 "apply patches/core-7.0-r984/*.patch to the 7.0 build" ON)

set(ENVRNBLD_SOURCE_70 envrnbld.c)
set(COMMLINE_SOURCE_70 commline.c)
set(MISCFUN_SOURCE_70  miscfun.c)
set(SORTFUN_SOURCE_70   sortfun.c)
set(FACTRHS_SOURCE_70   factrhs.c)
set(EVALUATN_SOURCE_70  evaluatn.c)

if (patch-70)
	# ⚠ ONE ENTRY PER PATCH, and each patch must touch ONLY a file listed above. A
	# patch that edits a HEADER cannot work this way -- every file including it would
	# need the patched copy ahead of the source dir on the include path.
	set(PATCH_70_FILES
		"clips-70-garbage-fact-teardown.patch"        # envrnbld.c
		"clips-70-stdin-eof-spin.patch"               # commline.c
		"clips-70-funcall-dangling-constructs.patch"
		"clips-70-sort-dangling-constructs.patch"          # sortfun.c
		"clips-70-stringtofact-dangling-constructs.patch"  # factrhs.c
		"clips-70-fcbcall-dangling-constructs.patch")      # evaluatn.c # miscfun.c

	find_program(PATCH_EXECUTABLE
		NAMES patch patch.exe
		HINTS "$ENV{ProgramFiles}/Git/usr/bin" "$ENV{ProgramW6432}/Git/usr/bin"
		      "$ENV{ProgramFiles\(x86\)}/Git/usr/bin" "C:/Program Files/Git/usr/bin")

	if (NOT PATCH_EXECUTABLE)
		message(FATAL_ERROR
			"patch-70=ON but no `patch` program was found.\n"
			"Install one (Linux: patch; macOS: Xcode CLT; Windows: Git for Windows "
			"ships patch.exe in <Git>/usr/bin), or configure with -Dpatch-70=OFF.")
	endif ()

	set(PATCHED_SRC_DIR_70 "${CMAKE_CURRENT_BINARY_DIR}/patched-src")
	file(MAKE_DIRECTORY "${PATCHED_SRC_DIR_70}")

	# COPYONLY, so every reconfigure overwrites the (possibly already-patched) copy with
	# pristine source before patching again -- that is what makes this idempotent. It
	# also registers each source as a configure dependency.
	configure_file(envrnbld.c "${PATCHED_SRC_DIR_70}/envrnbld.c" COPYONLY)
	configure_file(commline.c "${PATCHED_SRC_DIR_70}/commline.c" COPYONLY)
	configure_file(miscfun.c  "${PATCHED_SRC_DIR_70}/miscfun.c"  COPYONLY)
	configure_file(sortfun.c  "${PATCHED_SRC_DIR_70}/sortfun.c"  COPYONLY)
	configure_file(factrhs.c  "${PATCHED_SRC_DIR_70}/factrhs.c"  COPYONLY)
	configure_file(evaluatn.c "${PATCHED_SRC_DIR_70}/evaluatn.c" COPYONLY)

	foreach (_p IN LISTS PATCH_70_FILES)
		set(_pf "${CMAKE_CURRENT_SOURCE_DIR}/../patches/core-7.0-r984/${_p}")
		if (NOT EXISTS "${_pf}")
			message(FATAL_ERROR
				"patch-70=ON but a patch is missing:\n  ${_pf}\n"
				"Restore it, or configure with -Dpatch-70=OFF to build 7.0 r984 as "
				"exported.")
		endif ()
		# Editing a patch must re-run configure, or a stale patched copy survives.
		set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${_pf}")

		execute_process(
			COMMAND "${PATCH_EXECUTABLE}" -p1 -i "${_pf}"
			WORKING_DIRECTORY "${PATCHED_SRC_DIR_70}"
			RESULT_VARIABLE _rc
			OUTPUT_VARIABLE _out
			ERROR_VARIABLE  _out)

		if (NOT _rc EQUAL 0)
			message(FATAL_ERROR
				"failed to apply ${_pf} (exit ${_rc}):\n${_out}\n"
				"If the vendored 7.0 snapshot was refreshed to a newer revision, the "
				"patch needs rebasing. Configure with -Dpatch-70=OFF to build as "
				"exported.")
		endif ()
		message(STATUS "core-7.0-r984: applied ${_p} to a build-tree copy")
	endforeach ()

	set(ENVRNBLD_SOURCE_70 "${PATCHED_SRC_DIR_70}/envrnbld.c")
	set(COMMLINE_SOURCE_70 "${PATCHED_SRC_DIR_70}/commline.c")
	set(MISCFUN_SOURCE_70  "${PATCHED_SRC_DIR_70}/miscfun.c")
	set(SORTFUN_SOURCE_70   "${PATCHED_SRC_DIR_70}/sortfun.c")
	set(FACTRHS_SOURCE_70   "${PATCHED_SRC_DIR_70}/factrhs.c")
	set(EVALUATN_SOURCE_70  "${PATCHED_SRC_DIR_70}/evaluatn.c")
endif()

# --- sources -------------------------------------------------------------------------
# Every .c in the tree except main.c (which is clipscli's) and the three patched ones,
# which come from the variables above so they track patch-70.
set(CLIPS70_SOURCES
	agenda.c analysis.c argacces.c bload.c
	bmathfun.c bsave.c classcom.c classexm.c
	classfun.c classinf.c classini.c classpsr.c
	clsltpsr.c conscomp.c constrct.c constrnt.c
	crstrtgy.c cstrcbin.c cstrccom.c cstrcpsr.c
	cstrnbin.c cstrnchk.c cstrncmp.c cstrnops.c
	cstrnpsr.c cstrnutl.c default.c defins.c
	developr.c dffctbin.c dffctbsc.c dffctcmp.c
	dffctdef.c dffctpsr.c dffnxbin.c dffnxcmp.c
	dffnxexe.c dffnxfun.c dffnxpsr.c dfinsbin.c
	dfinscmp.c drive.c emathfun.c engine.c
	envrnmnt.c expressn.c exprnbin.c
	exprnops.c exprnpsr.c extnfunc.c factbin.c
	factbld.c factcmp.c factcom.c factfile.c
	factfun.c factgen.c factgoal.c facthsh.c
	factlhs.c factmch.c factmngr.c factprt.c
	factqpsr.c factqury.c factrete.c 
	filecom.c filertr.c fileutil.c generate.c
	genrcbin.c genrccmp.c genrccom.c genrcexe.c
	genrcfun.c genrcpsr.c globlbin.c globlbsc.c
	globlcmp.c globlcom.c globldef.c globlpsr.c
	immthpsr.c incrrset.c inherpsr.c inscom.c
	insfile.c insfun.c insmngr.c insmoddp.c
	insmult.c inspsr.c insquery.c insqypsr.c
	iofun.c lgcldpnd.c memalloc.c modulbin.c
	modulbsc.c modulcmp.c moduldef.c modulpsr.c
	modulutl.c msgcom.c msgfun.c msgpass.c
	msgpsr.c multifld.c multifun.c objbin.c
	objcmp.c objrtbin.c objrtbld.c objrtcmp.c
	objrtfnx.c objrtgen.c objrtmch.c parsefun.c
	pattern.c pprint.c prccode.c prcdrfun.c
	prcdrpsr.c prdctfun.c prntutil.c proflfun.c
	reorder.c reteutil.c retract.c router.c
	rulebin.c rulebld.c rulebsc.c rulecmp.c
	rulecom.c rulecstr.c ruledef.c ruledlt.c
	rulelhs.c rulepsr.c scanner.c 
	strngfun.c strngrtr.c symblbin.c symblcmp.c
	symbol.c sysdep.c tablebin.c tablebsc.c
	tablecmp.c tabledef.c tablepsr.c textpro.c
	tmpltbin.c tmpltbsc.c tmpltcmp.c tmpltdef.c
	tmpltfun.c tmpltlhs.c tmpltpsr.c tmpltrhs.c
	tmpltutl.c userdata.c userfunctions.c utility.c
	watch.c
	${ENVRNBLD_SOURCE_70}
	${COMMLINE_SOURCE_70}
	${MISCFUN_SOURCE_70}
	${SORTFUN_SOURCE_70}
	${FACTRHS_SOURCE_70}
	${EVALUATN_SOURCE_70})

add_library(clips70-objs OBJECT ${CLIPS70_SOURCES})

# ⚠ REQUIRED whenever a source is the patched build-tree copy. CLIPS uses quoted
# includes (#include "setup.h"), which the compiler resolves relative to the DIRECTORY OF
# THE INCLUDING FILE first -- so a source compiled out of patched-src/ finds none of its
# ~180 headers and the build dies on the first one. Harmless when patch-70=OFF, so it is
# set unconditionally rather than guarded.
target_include_directories(clips70-objs PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")

# --- libraries and CLI ---------------------------------------------------------------
# Target names match the other cores on purpose, so test-core-* can link `clips-static`
# without knowing which core it got. That is also why exactly ONE core may be enabled per
# configure: two would collide on these names. The top-level CMakeLists enforces it.
if(NOT static-cli)
	add_library(clips SHARED $<TARGET_OBJECTS:clips70-objs>)
	target_include_directories(clips PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
endif()

add_library(clips-static STATIC $<TARGET_OBJECTS:clips70-objs>)
target_include_directories(clips-static PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")

# ⚠ libm, and it is NOT optional on Linux. glibc keeps the math functions in a separate
# libm, while macOS folds them into libSystem and MSVC into the CRT -- so omitting this
# builds fine on macOS and Windows and fails only at LINK time on Linux:
#     undefined reference to `log'    (emathfun.c, genacoth)
#     undefined reference to `round'  (facthsh.c, CombineCFs)
# core-6.4.2/CMakeLists.txt links m for exactly this reason; this file did not until
# 2026-12-23, when the first Linux build of 7.0 found it.
#
# Worth noting that `round` is NEW pressure: 7.0's facthsh.c calls it three times
# (CombineCFs), 6.4.2's not at all, which fits the certainty-factor/goal work that
# arrived with factgoal.c. So 7.0 needs libm somewhat harder than 6.4.2 did.
if(NOT WIN32)
	if(TARGET clips)
		target_link_libraries(clips m)
	endif()
	target_link_libraries(clips-static m)
endif()

add_executable(clipscli main.c)
target_include_directories(clipscli PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(static-cli)
	target_link_libraries(clipscli clips-static)
else()
	target_link_libraries(clipscli clips)
endif()

if(NOT WIN32)
	# ⚠ SOVERSION is the FULL version, not "7", matching the core-6.4.2 reasoning: point
	# releases in this family are not ABI-compatible, and an unversioned or
	# coarsely-versioned libclips is what let a wheel built against one core silently
	# resolve another at import time. r984 is a pre-release snapshot, so this is
	# deliberately NOT 7.0.0: it says exactly what it is.
	set_target_properties(clips-static PROPERTIES OUTPUT_NAME clips-static)
	if(TARGET clips)
		set_target_properties(clips PROPERTIES VERSION 7.0.0 SOVERSION 7.0.0-r984)
	endif()
endif()

# --- install --------------------------------------------------------------------------
file(GLOB HEADER_FILES_70 "${CMAKE_CURRENT_SOURCE_DIR}/*.h")

if(static-cli)
	# static-cli means ONE ARTIFACT: a self-contained interpreter, no libs, no headers.
	install(TARGETS clipscli RUNTIME DESTINATION bin)
	install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../LICENSE"
	              "${CMAKE_CURRENT_SOURCE_DIR}/../LICENSE-core"
	        DESTINATION .)
else()
	# include/clips-70-r984, not include/clips-70: a consumer must not be able to point
	# at these headers thinking they are a released 7.0.
	install(FILES ${HEADER_FILES_70} DESTINATION include/clips-70-r984)
	install(TARGETS clipscli clips clips-static
	        RUNTIME DESTINATION bin
	        LIBRARY DESTINATION lib
	        ARCHIVE DESTINATION lib/static)
endif()
