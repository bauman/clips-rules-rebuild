# uthash's own example programs. They BUILD but are not registered as ctests, which is
# how they arrived; they are kept because they are the upstream smoke-check that the
# vendored header actually works on this toolchain.
#
# ⚠ Added by test-core-6.4.2/bdi, not by third-party/CMakeLists.txt, because that
# directory is guarded off on Windows -- these do not build under MSVC.

add_executable(uthash-string-example example.c)
add_executable(uthash-deep-example   example2.c)
add_executable(uthash-uuid-example   example_uuid.c)

# uthash carries its own include directory; before the 2026-12-23 move these found
# uthash.h by sitting in the same directory as it.
target_link_libraries(uthash-string-example uthash)
target_link_libraries(uthash-deep-example   uthash)
target_link_libraries(uthash-uuid-example   uthash uuid4-static)

# example_uuid.c included "../uuid/uuid4.h" when uthash/ and uuid/ were siblings under
# bdi/. It now includes plain "uuid4.h" and gets the directory from here.
target_include_directories(uthash-uuid-example PRIVATE "${CMAKE_SOURCE_DIR}/third-party/uuid4")
