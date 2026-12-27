#ifndef LOADER_H
#define LOADER_H

/* PLATFORM GUARD: _WIN32, never WIN32 (changed 2026-12-22; applies to every file
 * in this component).
 *
 * `_WIN32` is a COMPILER predefine and the only one that is guaranteed. The
 * leading-underscore-capital form is reserved for the implementation, which is
 * exactly why a compiler may define it -- MSVC, MinGW-GCC and clang-cl all do, on
 * both 32- and 64-bit targets (_WIN64 is additional, not a replacement).
 *
 * `WIN32` without the underscore is NOT reserved, so no compiler may claim it. It
 * is a BUILD-SYSTEM convention: old Visual Studio project templates added it to the
 * project's preprocessor definitions, and CMake keeps that alive by initialising
 * CMAKE_C_FLAGS/CMAKE_CXX_FLAGS with "/DWIN32 /D_WINDOWS" in
 * Modules/Platform/Windows-MSVC.cmake.
 *
 * ⚠ So the old `#ifdef WIN32` guards selected the Windows branch because of a CMake
 * default, not because of the compiler -- verified by compiling a probe with plain
 * cl.exe and no CMake flags: WIN32 was NOT defined, _WIN32 was. <windows.h> does
 * define WIN32 on some SDKs, but only AFTER it is included, which is useless to a
 * guard that decides whether to include it. Anything building these sources outside
 * CMake therefore took the POSIX branch and failed on <dlfcn.h>/<pthread.h>.
 *
 * Note CMakeLists.txt's `if (WIN32)` is a CMake VARIABLE, unrelated to the C macro
 * -- those are correct as they are. */


#ifdef __cplusplus
#define EXTERNC extern "C"
#else
#define EXTERNC
#endif

/* A plugin entry point has the CLIPS UDF signature: it returns void and takes
   (Environment*, UDFContext*, UDFValue*). The pointer type must match that exactly
   -- calling through a pointer whose return type disagrees with the function's is
   undefined behavior. (The POSIX variant previously declared a void* return, not
   void, which is why this is stated explicitly.) */
#if defined(_WIN32)
typedef void(__cdecl* CALLABLE)(void* env, void* udfc, void* out);
#else
typedef void (*CALLABLE)(void* env, void* udfc, void* out);
#endif

EXTERNC void* load_lib(const char* dll_name);

EXTERNC void* free_lib(void* v_hinstLib);

EXTERNC CALLABLE load_fn(void* v_hinstLib, const char* func_name);

#endif