# third-party/CMakeLists.txt
#
# Vendored third-party code, kept out of the components that consume it. Same rule as
# core-*/: this is SOMEBODY ELSE'S SOURCE. Do not edit it in place. If a local change is
# ever unavoidable, track it the way patches/ tracks CLIPS -- a .patch plus a note in
# third-party/README.md -- so "did we modify this?" has a one-line answer.
#
# ⚠ ONLY HEADER-ONLY, ALWAYS-SAFE TARGETS ARE DEFINED HERE. Anything that COMPILES is
# left for the consumer that needs it to add explicitly (see uuid4/ below). The reason is
# platform reach: this directory is added unconditionally by the top-level CMakeLists, so
# anything built here is built for every core, every platform and every configure. uuid4
# previously lived under test-core-6.4.2/bdi/, which is skipped entirely on Windows, so
# hoisting it here as a normal target would have started compiling it under MSVC for the
# first time -- an untested change smuggled in behind a file move.

# --- uthash: header-only ------------------------------------------------------------
# An INTERFACE library carries the include directory to whoever links it, so consumers
# say `target_link_libraries(x uthash)` instead of repeating a relative include path.
# That is what let three copies of this header drift apart in the first place.
add_library(uthash INTERFACE)
target_include_directories(uthash INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/uthash")

# --- uuid4: compiled, so NOT added here ----------------------------------------------
# third-party/uuid4/CMakeLists.txt defines uuid4 / uuid4-static. Its only consumer is
# test-core-6.4.2/bdi, which adds it directly and is itself guarded off on Windows.
# Adding it here instead would change which platforms compile it.

# --- uthash's own example programs: OFF by default -----------------------------------
# ⚠ These used to be built unconditionally on every non-Windows configure, and nothing
# ever ran them -- none is registered as a ctest. They were built only because they
# physically sat in test-core-6.4.2/bdi/uthash/, next to the header, and bdi added that
# directory. 009_STRING_BDI, the one actual test in bdi, does not reference uthash at
# all: zero includes, zero HASH_* macros. It needs uuid4 and nothing else.
#
# They are kept because they are part of the vendored uthash distribution and show how
# the header is meant to be used, but they are not coverage. The real compile check on
# this header is runtime-loader/src/dispatcher.c, which is a genuine consumer built on
# every platform.
option(third-party-examples "build the vendored third-party example programs (uthash)" OFF)

if (third-party-examples)
	if (WIN32)
		message(STATUS "third-party: examples requested but skipped -- they do not build under MSVC")
	else ()
		# example_uuid.c links uuid4-static. Whichever directory gets here first creates
		# it; the guard makes the two entry points order-independent.
		if (NOT TARGET uuid4-static)
			add_subdirectory(uuid4)
		endif ()
		add_subdirectory(uthash/examples)
	endif ()
endif ()
