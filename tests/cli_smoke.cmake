# Drive the clipscli BINARY over stdin/stdout and check what it prints.
#
# ⚠ WHY THIS EXISTS: before 2026-12-22 nothing executed the CLI. Every one of the 25
# tests was a C program linking libclips, and CI only ran `file` / `dumpbin
# /dependents` on the executable -- inspecting it, never running it. So the one
# artifact a static-cli build produces had no coverage at all.
#
# Run via ctest, not a shell: CMake's execute_process with INPUT_FILE is portable,
# whereas `echo ... | clipscli` differs between sh and cmd. Registered in BOTH
# configurations -- it adds no build target, so it does not violate static-cli's
# "one executable" rule.
#
# Expects -DEXE=<path to clipscli> -DINPUT=<path to .clp> -DEXPECT=<string>
foreach (v EXE INPUT EXPECT)
	if (NOT DEFINED ${v})
		message(FATAL_ERROR "cli_smoke.cmake: -D${v}= is required")
	endif ()
endforeach ()

# ⚠ A TIMEOUT IS MANDATORY HERE, NOT TIDINESS. clipscli SPINS AT 100% CPU FOREVER
# when stdin reaches EOF without an (exit) -- upstream CLIPS CommandLoop behaviour,
# reproduced on Windows (19.7 CPU-seconds in 20s) and macOS (9.96 in 10s) with
# unmodified main.c. So the (exit) at the end of the .clp input is load-bearing: a
# malformed or truncated input turns this test from a red X into a wedged CI job.
# That exact failure cost 70 minutes of a spot host on 2026-12-22.
# Overridable so the timeout path itself can be exercised quickly (-DTIMEOUT=5).
if (NOT DEFINED TIMEOUT)
	set(TIMEOUT 60)
endif ()

execute_process(
	COMMAND "${EXE}"
	INPUT_FILE "${INPUT}"
	OUTPUT_VARIABLE out
	ERROR_VARIABLE  err
	RESULT_VARIABLE rc
	TIMEOUT ${TIMEOUT})

# execute_process reports a timeout as a STRING in RESULT_VARIABLE, not a number --
# "Process terminated due to timeout" -- so a numeric-only check would read it as
# success. Fail explicitly on it.
if (NOT rc MATCHES "^[0-9]+$")
	message(FATAL_ERROR "clipscli did not finish within ${TIMEOUT}s: ${rc}\n"
		"stdout so far:\n${out}\n"
		"⚠ Does the input end with (exit)? CLIPS spins on stdin EOF without it.")
endif ()

message(STATUS "exit=${rc}")
message(STATUS "stdout:\n${out}")
if (err)
	message(STATUS "stderr:\n${err}")
endif ()

# ⚠ Do NOT gate on the exit code. CLIPS's (exit) returns 0, but the point of the test
# is the OUTPUT -- a CLI that exits 0 while printing nothing is exactly the failure
# this is here to catch.
if (NOT out MATCHES "${EXPECT}")
	message(FATAL_ERROR "expected output matching '${EXPECT}' -- got:\n${out}")
endif ()
message(STATUS "OK: output matched '${EXPECT}'")
