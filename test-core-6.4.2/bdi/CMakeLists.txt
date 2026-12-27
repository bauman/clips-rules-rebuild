# uuid4 moved to third-party/ on 2026-12-23, and is added from HERE rather than from
# third-party/CMakeLists.txt on purpose: it is COMPILED code, this directory is guarded
# off on Windows, and adding it at the top level would have started building it under
# MSVC for the first time.
#
# ⚠ uthash is deliberately NOT added here, and neither are its example programs.
# 009_STRING_BDI does not use uthash: no include, no HASH_* macro, nothing. The examples
# were built from this directory until 2026-12-23 only because they happened to live in
# bdi/uthash/ next to the header. They are never run either. They are now owned by
# third-party/ behind -Dthird-party-examples=ON, default OFF.
if (NOT TARGET uuid4-static)
	add_subdirectory("${CMAKE_SOURCE_DIR}/third-party/uuid4"
	                 "${CMAKE_CURRENT_BINARY_DIR}/uuid4")
endif ()

add_executable(009_STRING_BDI 009_TemplatesBDI.c)
target_link_libraries(009_STRING_BDI clips-static uuid4-static)
# uuid4.h used to be at bdi/uuid/uuid4.h, so this file included "uuid/uuid4.h".
# It now includes plain "uuid4.h" and the directory comes from here.
target_include_directories(009_STRING_BDI PRIVATE "${CMAKE_SOURCE_DIR}/third-party/uuid4")
add_test(009_STRING_BDI 009_STRING_BDI)
