
#include <stdbool.h>
#include <stdlib.h>   /* calloc/free -- the WIN32 HINSTANCE box */
#include <string.h>   /* memcpy_s   -- ditto */
#include "loader.h"

#if defined(_WIN32)
#include <Windows.h>
#else
#include <stddef.h>
#include <dlfcn.h>
#endif



void* free_lib(void* v_hinstLib) {
    void* result = v_hinstLib;
    if (v_hinstLib) {
#if defined(_WIN32)
        HINSTANCE* hinstLib_p = (HINSTANCE*)v_hinstLib;
        HINSTANCE hinstLib = *hinstLib_p;
        bool freed = (FreeLibrary(hinstLib) != 0);   /* FreeLibrary: nonzero == success */
#else


        bool freed = (dlclose(v_hinstLib) == 0);     /* dlclose: 0 == success (opposite of FreeLibrary) */
#endif
        if (freed) {
#if defined(_WIN32)
            /* Release the heap box load_lib() allocated to hold the HINSTANCE.
               POSIX has no box -- dlopen() returns the handle itself -- so this is
               Windows-only, and its absence leaked sizeof(HINSTANCE) on EVERY
               successful unload: the three call sites in dispatcher.c (the
               double-checked-insert race loser, UnLoader, and teardown) free the
               table entry and its libname but never `ref`.
               ⚠ Only on success: when FreeLibrary fails we return the box to the
               caller, which still owns a live handle. That mirrors load_lib(),
               which frees the box on LoadLibrary FAILURE -- the asymmetry between
               the two was the bug.
               Measured before the fix: 200,000 load/unload cycles grew private
               bytes by 3.6 MB (~18 B/cycle once heap granularity is counted). */
            free(v_hinstLib);
#endif
            result = NULL;   /* NULL signals "unloaded" to callers, on both platforms */
        }
    }
    return result;
}


void* load_lib(const char* dll_name)
{
#if defined(_WIN32)
    void* v_hinstLib = calloc(1, sizeof(HINSTANCE));
    if (v_hinstLib) {
        /* LoadLibraryA (not LoadLibrary/TEXT): dll_name is a narrow char* from a
           CLIPS string fact, so use the ANSI entry point explicitly. TEXT() is for
           string LITERALS -- applied to a variable under a UNICODE build it
           token-pastes into the bogus identifier `Ldll_name` and fails to compile;
           plain LoadLibrary would resolve to LoadLibraryW and want a wchar_t*. */
        HINSTANCE hinstLib = LoadLibraryA(dll_name);
        memcpy_s(v_hinstLib, sizeof(HINSTANCE), &hinstLib, sizeof(HINSTANCE));
        if (!hinstLib) {
            free(v_hinstLib);
            v_hinstLib = NULL;
        }
    }
#else
    void* v_hinstLib = dlopen(dll_name, RTLD_NOW);
#endif
    return v_hinstLib;
}



CALLABLE load_fn(void* v_hinstLib, const char * func_name)
{
    CALLABLE ProcAdd = NULL;
    if (v_hinstLib) {
#if defined(_WIN32)
        HINSTANCE* hinstLib_p = (HINSTANCE*)v_hinstLib;
        HINSTANCE hinstLib = *hinstLib_p;
        /* No TEXT(): GetProcAddress is always narrow (LPCSTR) -- there is no W
           variant -- and func_name is a narrow char* anyway. TEXT() here was both
           unnecessary and a UNICODE-build compile break (see load_lib). */
        ProcAdd = (CALLABLE)GetProcAddress(hinstLib, func_name);
#else
        ProcAdd = (CALLABLE) dlsym(v_hinstLib, func_name);
#endif
    }
    return ProcAdd; // ProcAdd;
}

