# 3.26 is required by runtime-loader's assembly plugins on Windows ARM64:
# IsOdd/IsPrime call enable_language(ASM_MARMASM) (the Microsoft ARM64 assembler,
# armasm64), and CMake only learned that language in 3.26. Below it, configuring
# for Windows-on-ARM fails outright with an unknown-language error rather than
# skipping the plugin. The old 3.12 floor predated the runtime-loader work by
# years and no longer bought anything.
#
# ⚠ Raising the floor also activates every policy up to 3.26, which is NOT a no-op
# here. The one that matters: CMP0091 (CMake 3.15) is what makes the
# MSVC_RUNTIME_LIBRARY target property take effect at all. Every core-*/CMakeLists
# sets it for the static CLI --
#     set_property(TARGET clipscli PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded")
# -- and under the old 3.12 floor CMP0091 was unset, so that property was silently
# IGNORED and the MSVC runtime came from CMAKE_<LANG>_FLAGS instead. In other words
# `-Dstatic-cli=ON` on Windows did not do what its own comment claimed. From 3.26 it
# does. That changes the linkage of a PUBLISHED artifact (the Windows static 6.4.2
# release), in the direction the code always intended.
cmake_minimum_required(VERSION 3.26)
project(clips)
INCLUDE_DIRECTORIES(/usr/include/ )
LINK_DIRECTORIES(/usr/lib64/)

# ⚠ static-cli IS A SEPARATE BUILD WITH A SEPARATE AUDIENCE -- use its own build dir.
#
#   static-cli=OFF (the normal build) -- for people integrating CLIPS: the shared and
#     static libraries, the headers, the runtime-loader app/library/plugins, and the
#     whole test suite. This is what CI tests and what the clips-642-* zips contain.
#
#   static-cli=ON  -- ONE deliverable: a self-contained `clipscli` that can be dropped
#     on any machine of its platform with no dependencies at all, plus the licences.
#     Nothing else is BUILT -- no shared library, no runtime-loader, no tests -- not
#     merely "built but not installed". An uncommon build that exists only to produce
#     that single binary.
#
# The two are mutually exclusive in intent, so do not try to serve both from one
# build directory:
#     cmake -B build        -Dbuild-642=ON                   # normal
#     cmake -B build-static -Dbuild-642=ON -Dstatic-cli=ON   # the single binary
#
# Note CI already treats static as a non-test configuration: neither the Linux nor
# the Windows static step runs ctest, only the dynamic ones do. So omitting the test
# targets here costs no coverage.
option(static-cli "build ONLY a standalone, dependency-free clipscli (see above)" OFF)
# --- WHICH CORE TO BUILD -------------------------------------------------------
#
# ⚠ EXACTLY ONE CORE PER CONFIGURE, and it is now a single choice rather than seven
# booleans that could contradict each other. Every core-*/CMakeLists.txt defines the
# same target names (clips, clips-static, clipscli) on purpose, so test-core-* and
# runtime-loader can link `clips-static` without knowing which core they got. Two
# cores in one configure therefore collide, and the failure used to be a bare
# "add_library cannot create target clips because another target with the same name
# already exists" with nothing pointing at the two -Dbuild-* flags that caused it.
#
#   cmake -B build -DCLIPS_CORE=642          # the default, the published core
#   cmake -B build-70 -DCLIPS_CORE=70        # the 7.0 pre-release snapshot
#
# The per-core facts live in ONE table below, so adding a core is one block and
# nothing downstream needs editing.
set(CLIPS_CORE_IDS 631 640 641-4 641-5 641-6 642 70)
# The core built when nothing is selected at all. 6.4.2 is the published one.
set(CLIPS_CORE_FALLBACK 642)

# Per-core facts. Adding a core means adding one block here and its id to
# CLIPS_CORE_IDS above; nothing downstream needs editing.
#   _DIR       the vendored source directory
#   _TEST_DIR  the matching test-core-* directory, or "" if there is none
#   _LOADER    whether runtime-loader is built against this core
#   _CLISMOKE  whether the clipscli stdin/stdout test is registered
#   _REPROS    whether upstream-repros/ builds against this core. ⚠ OFF for 6.31:
#              that core predates the 6.4 API entirely (no Environment type, no
#              Activation, no GetNextActivation), so those programs cannot compile
#              against it. Found by CI on 2026-12-27, not locally, because the
#              frozen cores were last verified before upstream-repros existed.
#   _PY        the clipspy release this core pairs with (documentation only)

# 631: frozen build-only check; no test-core dir exists for it
set(CLIPS_CORE_DIR_631      core-6.31)
set(CLIPS_TEST_DIR_631      "")
set(CLIPS_CORE_LOADER_631   OFF)
set(CLIPS_CORE_CLISMOKE_631 OFF)
set(CLIPS_CORE_REPROS_631   OFF)
set(CLIPS_CORE_PY_631       "0.3.3")

# 640: frozen build-only check
set(CLIPS_CORE_DIR_640      core-6.40)
set(CLIPS_TEST_DIR_640      "test-core-6.40")
set(CLIPS_CORE_LOADER_640   OFF)
set(CLIPS_CORE_CLISMOKE_640 OFF)
set(CLIPS_CORE_REPROS_640   ON)
set(CLIPS_CORE_PY_640       "1.0.0")

# 641-4: dormant: CI does not build it, but clipspy-1.0.4 still points at this core
set(CLIPS_CORE_DIR_641-4      core-6.4.1)
set(CLIPS_TEST_DIR_641-4      "test-core-6.4.1")
set(CLIPS_CORE_LOADER_641-4   OFF)
set(CLIPS_CORE_CLISMOKE_641-4 OFF)
set(CLIPS_CORE_REPROS_641-4   ON)
set(CLIPS_CORE_PY_641-4       "1.0.4")

# 641-5: dormant: as 641-4, for clipspy-1.0.5
set(CLIPS_CORE_DIR_641-5      core-6.4.1)
set(CLIPS_TEST_DIR_641-5      "test-core-6.4.1")
set(CLIPS_CORE_LOADER_641-5   OFF)
set(CLIPS_CORE_CLISMOKE_641-5 OFF)
set(CLIPS_CORE_REPROS_641-5   ON)
set(CLIPS_CORE_PY_641-5       "1.0.5")

# 641-6: stale name: a 6.4.1 build-only check since clipspy 1.0.6 repointed at 6.4.2
set(CLIPS_CORE_DIR_641-6      core-6.4.1)
set(CLIPS_TEST_DIR_641-6      "test-core-6.4.1")
set(CLIPS_CORE_LOADER_641-6   OFF)
set(CLIPS_CORE_CLISMOKE_641-6 OFF)
set(CLIPS_CORE_REPROS_641-6   ON)
set(CLIPS_CORE_PY_641-6       "none, 1.0.6 moved to 6.4.2")

# 642: THE DEFAULT and the published core
set(CLIPS_CORE_DIR_642      core-6.4.2)
set(CLIPS_TEST_DIR_642      "test-core-6.4.2")
set(CLIPS_CORE_LOADER_642   ON)
set(CLIPS_CORE_CLISMOKE_642 ON)
set(CLIPS_CORE_REPROS_642   ON)
set(CLIPS_CORE_PY_642       "1.0.6, published")

# 70: pre-release svn snapshot; see APPLIED_CHANGES.md
set(CLIPS_CORE_DIR_70      core-7.0-r984)
set(CLIPS_TEST_DIR_70      "test-core-7.0-r984")
set(CLIPS_CORE_LOADER_70   ON)
set(CLIPS_CORE_CLISMOKE_70 ON)
set(CLIPS_CORE_REPROS_70   ON)
set(CLIPS_CORE_PY_70       "none, pre-release")
# core-7.0-r984 is an `svn export -r 984` of upstream's branches/70x/core, taken
# 2026-12-23. It is a PRE-RELEASE snapshot, not a release: hence the revision in the
# directory name, the id, the SOVERSION and the install path. 6.4.2 stays the default
# and stays the published artifact; 7.0 is here to build and test against what upstream
# is preparing, and because all three of our CLIPS patches are still live at r984.
# ⚠ The cache default is EMPTY, not "642", and that is load-bearing. CMake cannot tell
# "-DCLIPS_CORE=642 was passed" from "CLIPS_CORE holds its default", because -D just
# pre-seeds the cache entry that set(... CACHE ...) would have created anyway. An empty
# sentinel makes "the user named a core" detectable, which is what lets the legacy flags
# be rejected when combined with it. The real default is applied further down.
set(CLIPS_CORE "" CACHE STRING
    "which CLIPS core to build; one of: ${CLIPS_CORE_IDS}. Leave unset for ${CLIPS_CORE_FALLBACK}.")
set_property(CACHE CLIPS_CORE PROPERTY STRINGS ${CLIPS_CORE_IDS})

# --- legacy -Dbuild-<id> flags, kept so existing CI keeps working ---------------
# These were the interface before CLIPS_CORE existed and every workflow step still
# passes them. They now MAP onto CLIPS_CORE rather than driving the build directly.
# ⚠ They all default OFF, where build-642 used to default ON. A bare `cmake ..` still
# builds 6.4.2 -- that now comes from CLIPS_CORE's default instead. An explicit
# `-Dbuild-642=OFF` is a no-op: it only ever existed to cancel the old default, which
# is why every CI step pairs it with another core's =ON.
option(build-631 "legacy selector for CLIPS_CORE=631 (clips 6.31 / clipspy 0.3.3)" OFF)
option(build-640 "legacy selector for CLIPS_CORE=640 (clips 6.40 / clipspy 1.0.0)" OFF)
option(build-641-4 "legacy selector for CLIPS_CORE=641-4 (clips 6.4.1 / clipspy 1.0.4)" OFF)
option(build-641-5 "legacy selector for CLIPS_CORE=641-5 (clips 6.4.1 / clipspy 1.0.5)" OFF)
option(build-641-6 "legacy selector for CLIPS_CORE=641-6 (clips 6.4.1 build-only check)" OFF)
option(build-642 "legacy selector for CLIPS_CORE=642 (clips 6.4.2 / clipspy 1.0.6)" OFF)
option(build-70 "legacy selector for CLIPS_CORE=70 (clips 7.0 r984 pre-release)" OFF)

set(_legacy_on "")
foreach (_id IN LISTS CLIPS_CORE_IDS)
	if (build-${_id})
		list(APPEND _legacy_on ${_id})
	endif ()
endforeach ()
list(LENGTH _legacy_on _legacy_count)

if (_legacy_count GREATER 1)
	list(TRANSFORM _legacy_on PREPEND "-Dbuild-" OUTPUT_VARIABLE _legacy_pretty)
	list(TRANSFORM _legacy_pretty APPEND "=ON")
	string(REPLACE ";" " " _legacy_pretty "${_legacy_pretty}")
	message(FATAL_ERROR
		"More than one CLIPS core selected: ${_legacy_pretty}\n"
		"Only one core can be built per configure -- they all define the targets "
		"clips / clips-static / clipscli. Pick one, or use the single selector:\n"
		"    cmake -B <dir> -DCLIPS_CORE=<id>   (one of: ${CLIPS_CORE_IDS})")
elseif (_legacy_count EQUAL 1)
	# ⚠ The two interfaces are mutually exclusive, even when they AGREE. Every CI
	# configure line uses -DCLIPS_CORE= as of 2026-12-23, so the legacy flags exist only
	# for hands at a keyboard, and "which one wins" should never be something anyone has
	# to remember. It used to be the legacy flag, silently -- so
	# `-DCLIPS_CORE=642 -Dbuild-70=ON` configured 7.0 while saying 642 on the command
	# line. Refusing both together costs nothing and removes the question.
	if (NOT CLIPS_CORE STREQUAL "")
		message(FATAL_ERROR
			"Both selectors given: -DCLIPS_CORE=${CLIPS_CORE} and -Dbuild-${_legacy_on}=ON.\n"
			"They are mutually exclusive -- CLIPS_CORE must be UNSET to use the legacy "
			"-Dbuild-<id>=ON form. Use one:\n"
			"    cmake -B <dir> -DCLIPS_CORE=${_legacy_on}      (preferred)\n"
			"    cmake -B <dir> -Dbuild-${_legacy_on}=ON          (legacy)\n"
			"⚠ In an EXISTING build directory the cache remembers both, so clear the one "
			"you do not want: -UCLIPS_CORE or -Dbuild-${_legacy_on}=OFF.")
	endif ()
	set(CLIPS_CORE "${_legacy_on}")
	set(_core_selected_by "legacy -Dbuild-${_legacy_on}=ON")
endif ()

if (CLIPS_CORE STREQUAL "")
	set(CLIPS_CORE "${CLIPS_CORE_FALLBACK}")
	set(_core_selected_by "default (nothing selected)")
endif ()
if (NOT DEFINED _core_selected_by)
	set(_core_selected_by "-DCLIPS_CORE=${CLIPS_CORE}")
endif ()

if (NOT CLIPS_CORE IN_LIST CLIPS_CORE_IDS)
	message(FATAL_ERROR
		"CLIPS_CORE=\"${CLIPS_CORE}\" is not a known core.\n"
		"Valid ids: ${CLIPS_CORE_IDS}")
endif ()

# Everything downstream reads these three, never a build-* flag.
set(CLIPS_CORE_DIR  "${CMAKE_CURRENT_SOURCE_DIR}/${CLIPS_CORE_DIR_${CLIPS_CORE}}")
set(CLIPS_TEST_DIR  "${CLIPS_TEST_DIR_${CLIPS_CORE}}")
set(CLIPS_CORE_LOADER "${CLIPS_CORE_LOADER_${CLIPS_CORE}}")
set(CLIPS_CORE_CLISMOKE "${CLIPS_CORE_CLISMOKE_${CLIPS_CORE}}")
set(CLIPS_CORE_REPROS "${CLIPS_CORE_REPROS_${CLIPS_CORE}}")

message(STATUS "CLIPS core: ${CLIPS_CORE}  (dir ${CLIPS_CORE_DIR_${CLIPS_CORE}}, "
               "clipspy ${CLIPS_CORE_PY_${CLIPS_CORE}}) via ${_core_selected_by}")

# Vendored third-party code. Added BEFORE the core and the components, because
# runtime-loader links its header-only `uthash` target. Defines no compiled targets; see
# third-party/CMakeLists.txt for why that is deliberate.
add_subdirectory("third-party")

add_subdirectory("${CLIPS_CORE_DIR_${CLIPS_CORE}}")

enable_testing()

# --- the ONE test that exists in BOTH configurations ---------------------------
# Everything else in this project tests the LIBRARY (C programs linking libclips).
# Nothing executed the clipscli BINARY until 2026-12-22 -- CI only ran `file` /
# `dumpbin /dependents` on it, which inspect without running. That left the single
# artifact of a static-cli build with no coverage whatsoever, which is the one place
# coverage matters most: it is the whole deliverable.
#
# Registered outside the `if (NOT static-cli)` block below on purpose, and it adds no
# build target -- ctest just runs the executable -- so it does not violate static-cli's
# "one executable" rule.
if (CLIPS_CORE_CLISMOKE)
	add_test(NAME clipscli_stdin
		COMMAND ${CMAKE_COMMAND}
			-DEXE=$<TARGET_FILE:clipscli>
			-DINPUT=${CMAKE_CURRENT_SOURCE_DIR}/tests/cli_smoke.clp
			-DEXPECT=CUBE 27
			-P ${CMAKE_CURRENT_SOURCE_DIR}/tests/cli_smoke.cmake)
	# Belt and braces: the script already passes TIMEOUT to execute_process, but a
	# ctest-level timeout also covers the script itself wedging. A hang is a far
	# worse CI failure than a red X -- it burns a runner until the job limit.
	set_tests_properties(clipscli_stdin PROPERTIES TIMEOUT 120)
endif ()

# Everything below this point is the NORMAL build only. A static-cli configure wants
# exactly one executable, so it adds no runtime-loader (a plugin loader is the
# opposite of a dependency-free binary -- it dynamically links libclips and
# libdispatcher and then dlopen/LoadLibrary's plugins) and no test-core-* dirs.
if (NOT static-cli)

# runtime-loader is a first-class app/library. Added after enable_testing() so its
# CTest registers, and before the test-core-* dirs so its `cube` target exists when
# 007b_win depends on it.
#
# ⚠ It builds against whichever core this configure selected, via CLIPS_CORE_DIR set
# above. It used to hardcode `INCLUDE_DIRECTORIES(../core-6.4.2/)` while linking the
# `clips` target by name, which is fine while 6.4.2 is the only core that builds it,
# and silently wrong the moment another core does: you would compile against 6.4.2
# headers and link a different library. That is the same headers-vs-library mismatch
# that bites clipspy (see the clipspy section in CLAUDE.md), and it does not announce
# itself -- it builds.
if (CLIPS_CORE_LOADER)
	add_subdirectory ("runtime-loader")
endif()


# Upstream-bug reproductions. Built so a debugger can attach, and deliberately NOT
# registered as tests: they assert that an upstream bug is still present, so a passing
# run means CLIPS is still wrong. Inside the NOT static-cli block because a static-cli
# configure ships exactly one executable. See upstream-repros/README.md.
#
# ⚠ Gated on CLIPS_CORE_REPROS because these use the 6.4 API (Environment, Activation,
# GetNextActivation) and 6.31 has none of it. Adding this directory unconditionally broke
# the 6.31 leg of CI on 2026-12-27.
if (CLIPS_CORE_REPROS)
	add_subdirectory ("upstream-repros")
endif ()

# The matching test-core-* directory, from the table above. 6.31 has none, which is
# why CLIPS_TEST_DIR can legitimately be empty.
if (CLIPS_TEST_DIR)
	add_subdirectory ("${CLIPS_TEST_DIR}")
else ()
	message(STATUS "CLIPS core ${CLIPS_CORE} has no test-core-* directory")
endif ()

endif() # NOT static-cli -- closes the "normal build only" block above
