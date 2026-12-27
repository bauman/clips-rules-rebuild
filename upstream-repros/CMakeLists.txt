# upstream-repros/CMakeLists.txt
#
# Builds the upstream-bug reproductions as ordinary CMake targets so they can be run
# and stepped in an IDE. See README.md for what they are.
#
# ⚠ THERE IS NO add_test() IN THIS FILE, AND THERE MUST NEVER BE ONE.
#
# These programs assert that an upstream bug is STILL PRESENT. A successful run means
# CLIPS is still wrong, so registering one as a CTest would invert the meaning of a
# green suite: `ctest` would pass precisely while the bug persists and start failing the
# day upstream fixes it. Building a target and registering a test are separate
# decisions, and this directory deliberately takes only the first.
#
# They are built, not tested. That is the whole point: a target exists so a debugger can
# attach to it.

# Built against whichever core the configure selected, via CLIPS_CORE_DIR from the
# top-level CMakeLists, exactly as runtime-loader does. These use only the public API
# (clips.h plus the agenda accessors), so they compile against every vendored core.
if (NOT CLIPS_CORE_DIR)
	message(FATAL_ERROR
		"upstream-repros needs CLIPS_CORE_DIR, which the top-level CMakeLists sets when "
		"it selects a core. Configure from the repo root, not from this directory.")
endif ()

add_executable(sf23_exists_or_test sf23_exists_or_test.c)
target_include_directories(sf23_exists_or_test PRIVATE "${CLIPS_CORE_DIR}")
target_link_libraries(sf23_exists_or_test clips-static)

# The repro programs talk about CLIPS internals in their comments but link only the
# public library, so they need no privileged include path beyond the core itself.

message(STATUS "upstream-repros: building bug reproductions (NOT registered as tests)")
