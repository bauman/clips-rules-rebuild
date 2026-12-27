# IsOdd -- the assembly-backed example plugin.
#
# This directory is meant to be COPIED as the starting point for a real plugin, so
# everything IsOdd-specific lives here: the sources, the per-target assembly, and
# the build rules that pick between them.
#
# The compute core is one tiny routine -- int is_odd_asm(long long) -- supplied
# once per (architecture, toolchain) pair:
#
#   arch     POSIX (GAS, .S)     Windows (MSVC, .asm)
#   -------  ------------------  --------------------------------
#   aarch64  is_odd_aarch64.S    is_odd_arm64_msvc.asm  (armasm64)
#   x86-64   is_odd_x86_64.S     is_odd_x64_msvc.asm    (MASM/ml64)
#
# On aarch64 only the assembler DIALECT differs (both ABIs pass argument 1 in x0).
# On x86-64 the ABIs themselves differ -- System V passes it in RDI, Microsoft x64
# in RCX -- so those two sources are genuinely different code, not a syntax
# variant. IsOdd.c is the single CLIPS-facing adapter and is identical everywhere.
#
# On any architecture without a core here, no target is created at all; the parent
# detects that with `if (TARGET isodd)` (targets are global across directories,
# unlike variables, which do not propagate to the parent scope).
#
# TO ADD AN ARCHITECTURE: drop in one assembly file implementing is_odd_asm and add
# one branch below. Nothing else changes -- not IsOdd.c, not the test, not any rule.

# ⚠ TARGET architecture, not host. `CMAKE_SYSTEM_PROCESSOR` is the HOST under the
# Visual Studio generator: `-A ARM64` does NOT put CMake in cross-compiling mode, so
# CMAKE_SYSTEM_NAME stays "Windows" and CMAKE_SYSTEM_PROCESSOR stays "AMD64" while the
# target is ARM64. Keying on it made an ARM64 cross-build select the x86-64 core and
# call enable_language(ASM_MASM), which MSBuild then refused:
#     error MSB3721: The command "echo MASM not supported on this platform ... exit 1"
# The target lives in CMAKE_VS_PLATFORM_NAME / CMAKE_GENERATOR_PLATFORM, so prefer
# those and fall back to CMAKE_SYSTEM_PROCESSOR elsewhere (POSIX, native builds).
# [found by cross-compiling from an x64 host, 2026-12-22]
#
# ⚠ The VS platform spellings differ from the processor ones -- "x64"/"Win32"/"ARM64"
# vs "AMD64"/"x86_64"/"aarch64" -- so the matches below accept both vocabularies.
if (CMAKE_VS_PLATFORM_NAME)
	set(_isodd_target "${CMAKE_VS_PLATFORM_NAME}")
elseif (CMAKE_GENERATOR_PLATFORM)
	set(_isodd_target "${CMAKE_GENERATOR_PLATFORM}")
else ()
	set(_isodd_target "${CMAKE_SYSTEM_PROCESSOR}")
endif ()
string(TOLOWER "${_isodd_target}" _isodd_arch)
set(ISODD_ASM_SRC "")

if (_isodd_arch MATCHES "aarch64|arm64")
	if (WIN32)
		enable_language(ASM_MARMASM)   # Microsoft ARM64 assembler (armasm64)
		set(ISODD_ASM_SRC is_odd_arm64_msvc.asm)
		set_source_files_properties(${ISODD_ASM_SRC} PROPERTIES LANGUAGE ASM_MARMASM)
	else ()
		enable_language(ASM)           # GNU/Clang GAS; .S is preprocessed (Mach-O + ELF)
		set(ISODD_ASM_SRC is_odd_aarch64.S)
	endif ()
elseif (_isodd_arch MATCHES "x86_64|amd64|^x64$")
	if (WIN32)
		enable_language(ASM_MASM)      # Microsoft x64 assembler (ml64)
		set(ISODD_ASM_SRC is_odd_x64_msvc.asm)
		set_source_files_properties(${ISODD_ASM_SRC} PROPERTIES LANGUAGE ASM_MASM)
	else ()
		enable_language(ASM)
		set(ISODD_ASM_SRC is_odd_x86_64.S)
	endif ()
endif ()

if (ISODD_ASM_SRC)
	add_library(isodd SHARED IsOdd.c ${ISODD_ASM_SRC})
	target_link_libraries(isodd clips)
	if (WIN32)
		set_target_properties(isodd PROPERTIES WINDOWS_EXPORT_ALL_SYMBOLS ON)
	endif ()
	# Build into the runtime-loader binary dir, not this subdirectory: the test
	# loads the plugin by bare relative filename from its working directory (which
	# is that dir). See the add_subdirectory() comment in ../../CMakeLists.txt.
	set_target_properties(isodd PROPERTIES
		LIBRARY_OUTPUT_DIRECTORY "${RUNTIME_LOADER_PLUGIN_OUTPUT_DIR}"
		RUNTIME_OUTPUT_DIRECTORY "${RUNTIME_LOADER_PLUGIN_OUTPUT_DIR}")
else ()
	message(STATUS "runtime-loader: no IsOdd assembly core for '${CMAKE_SYSTEM_PROCESSOR}' -- skipping the isodd plugin and its test")
endif ()
