# Applied changes to vendored source

This file documents every deviation of the vendored trees — `core-*/` (CLIPS) and
`clipspy-*/` (the Python bindings) — from their upstream releases. Keep it updated
whenever a file in either is edited. (See `CLAUDE.md` → "Patching vendored CLIPS source".)

---

## `core-*/` — CLIPS C source

**None.** The vendored `core-*/` CLIPS source is currently unmodified from upstream.

> Build-flag differences (e.g. `-fno-strict-aliasing`, `-std=c99`, `-D<CLIPS_OS>`) live in the
> repo's own `core-*/CMakeLists.txt`, not in the CLIPS source, so they are not tracked here —
> they just carry over what the upstream `makefile` `release` recipe already uses.
> `core-*/CMakeLists.txt` is **ours**: upstream ships Makefiles and no CMake at all, so there
> is no upstream version to deviate from.
>
> History: a `facthsh.c` signed-overflow patch and a `memalloc.h` `GenCopyMemory` NULL-guard
> were briefly applied while chasing an arm64 test failure, then reverted — the actual bug was
> in the repo's own `test-core-*/bdi/009_TemplatesBDI.c` (misusing a `strncmp` result as a
> count), not in CLIPS.

---

## `clipspy-*/` — Python bindings

### 1. `clipspy-1.0.6/clips/clips_build.py` — build against `core-6.4.2` (2026-12-22)

```diff
-                      include_dirs=["../core-6.4.1/"])
+                      include_dirs=["../core-6.4.2/"])
```

**Why.** This repo had clipspy 1.0.6 compiling against `core-6.4.1/` while 6.4.2 is the
published C library, so the wheel's headers and the `libclips` it imported at runtime came
from different releases. This moves us *toward* upstream: **upstream clipspy 1.0.6 targets
CLIPS 6.4.2 itself** — its `Makefile` has `CLIPS_VERSION ?= 6.42` and downloads
`clips_core_source_642.zip`. Confirmed against the upstream GitHub `1.0.6` tag, so it is
genuinely 1.0.6's own target and not a leftover.

⚠ **The whole `include_dirs` line is this repo's addition.** Upstream 1.0.6's
`clips_build.py` passes only `libraries=["clips"]` and relies on `setup.py`'s
`include_dirs=["/usr/include/clips", "/usr/local/include/clips"]` — i.e. upstream compiles
against the *installed* headers, which cannot diverge from the installed library. Our local
line points at a source tree instead, and that decoupling is the root of the mismatch class
this change had to work around. Strictly, then, both the old `../core-6.4.1/` and the new
`../core-6.4.2/` are deviations; only the version in them changed.

**Blast radius.** None outside 1.0.6. `clipspy-1.0.0` still points at `../core-6.40/`, and
`-1.0.4`/`-1.0.5` still point at `../core-6.4.1/`.

**Verified.** Wheel builds clean; `ctest` 25/25 on 6.4.2; clipspy's own suite 46/46 against
the 6.4.2 library (macOS arm64, plus AL2023 arm64 and x86_64 spot hosts).

### 2. `clipspy-1.0.6` — fix four stale CLIPS 6.3 call signatures (2026-12-22)

Four separate call sites kept the CLIPS 6.3 calling convention after 6.4 dropped the
environment parameter. All four are present in **upstream master** as well, and a fork
with fixes + regression tests is prepared at `/Users/dan/PycharmProjects/clipspy`
(`PR-DRAFT.md` there has the commit messages and PR body). Ported here so the vendored
copy is correct now rather than at upstream's next release.

| file | was | now |
|---|---|---|
| `clips/facts.py:67` | `ReleaseFact(self._env, self._fact)` | `ReleaseFact(self._fact)` |
| `clips/agenda.py:168` | `RemoveBreak(self._env, self._ptr())` | `RemoveBreak(self._ptr())` |
| `clips/agenda.py:169` | `CLIPSError("No breakpoint set")` | `CLIPSError(self._env, 'No breakpoint set')` |
| `clips/agenda.py:388` | `DeleteActivation(self._env, ffi.NULL)` | `RemoveAllActivations(self._env)` |
| `lib/clips.cdef` | — | `+ void RemoveAllActivations(Environment *);` |
| `test/agenda_test.py`, `test/facts_test.py` | — | three regression tests |

⚠ **`delete_activations()` was NOT an arity fix.** Its `ffi.NULL` meant "clear the whole
agenda", which 6.3 honoured by routing a NULL activation to `RemoveAllActivations(theEnv)`.
6.4's `DeleteActivation` dereferences its argument with no NULL check, so **dropping only
the environment argument would have replaced a `TypeError` with a segfault** — the wrong
arity was the only thing preventing a crash.

⚠ **Two of these are hard failures, not silent ones.** `Rule.remove_breakpoint()` and
`Environment.delete_activations()` raise `TypeError` to the caller on any 6.4 core — those
methods simply do not work in clipspy 1.0.6 as shipped.

**Verified:** 49 passed (was 46), built against CLIPS 6.4.2. Each new test confirmed to
fail without its fix. `clips_build.py` is deliberately NOT taken from the fork — it carries
this repo's `include_dirs` (change 1 below).

#### 2a. `clipspy-1.0.6/clips/facts.py` — `ReleaseFact` arity, in detail

```diff
     def __del__(self):
         try:
-            lib.ReleaseFact(self._env, self._fact)
+            lib.ReleaseFact(self._fact)
         except (AttributeError, TypeError):
             pass  # mostly happening during interpreter shutdown
```

**Why — an upstream bug, not a local adaptation.** `ReleaseFact` takes **one** argument in
every vendored CLIPS release (`core-6.40/factmngr.h:233`, `core-6.4.1/factmngr.h:233`,
`core-6.4.2/factmngr.h:235`), and clipspy's own `lib/clips.cdef:323` declares it correctly as
`void ReleaseFact(Fact *);`. Passing two therefore makes cffi raise

```
TypeError: _clips.Lib.ReleaseFact() takes exactly one argument (2 given)
```

…which the very next line swallows, because `TypeError` is in the `except` clause. Net
effect: **`Fact.__del__` has never released anything.** Every fact handed to Python was
retained for the life of the environment, silently.

`classes.py:73` gets the equivalent call right (`lib.ReleaseInstance(self._ist)`), which is
what makes this read as a typo rather than a deliberate signature choice.

**Scope.** Present identically in vendored `clipspy-1.0.0`, `-1.0.4`, `-1.0.5` and `-1.0.6`
(all four call it with two arguments). **Only 1.0.6 is patched** — the others are build-only
and are left as shipped, per the version policy. So this one is a genuine fork from upstream
and should be dropped when upstream fixes it.

**Provenance — a stale 6.3-era signature, not a typo.** CLIPS 6.3 passed the environment
to everything: `EnvDecrementFactCount(void *theEnv, void *theFact)`. CLIPS 6.4 dropped it
wherever the object sufficed — `ReleaseFact(Fact *)` needs no environment because the
retain count is a field on the fact (`factPtr->patternHeader.busyCount--`, the entire
body). clipspy's own history shows the migration half-finished:

| | cdef | retain call | release call |
|---|---|---|---|
| 0.3.3 (core-6.31) | `EnvIncrement/DecrementFactCount(void *, void *)` | `(self._env, self._fact)` ✓ | `(self._env, self._fact)` ✓ |
| 1.0.0 (core-6.40) | `RetainFact(Fact *)` / `ReleaseFact(Fact *)` | `(self._fact)` ✓ updated | `(self._env, self._fact)` ✗ **missed** |

The cdef and `RetainFact` were updated for 6.4; the matching `ReleaseFact` call was not,
and has been carried unchanged through 1.0.0, 1.0.4, 1.0.5 and 1.0.6. `classes.py` calls
the equivalent `ReleaseInstance(Instance *)` correctly, which is why this reads as a missed
line rather than a misunderstanding.

**Upstream status (checked 2026-12-22).** No issue or PR in `noxdafox/clipspy` mentions
`ReleaseFact`. Not reported. An upstream-submittable patch is kept at
`patches/clipspy-1.0.6/clipspy-release-fact-arity.patch` — ⚠ **nothing applies it**; the
fix is already in the vendored tree. See `patches/README.md` for why clipspy is tracked by
edit-in-place while `core-*` uses build-time patches.

**⚠ What this fix does NOT fix.** It is unrelated to the `[ENVRNMNT8] Environment data not
fully deallocated` messages (upstream issues
[#73](https://github.com/noxdafox/clipspy/issues/73) and
[#72](https://github.com/noxdafox/clipspy/issues/72), both open). Those survive the fix, and
reproduce in **pure C with no Python involved** — see below.

---

## Upstream CLIPS bugs root-caused here

All three are fixed by build-time patches, and all three reproduce in plain C with no Python
and no plugins involved, which is how each was established as a CLIPS bug rather than a
bindings or loader bug. `core-6.4.2/` on disk stays pristine; see `patches/README.md`.

### FIXED (patch applied at build time) — 6.4.2 leaks retracted facts that were retained (2026-12-22)

`core-6.4.2/envrnbld.c` on disk stays **byte-identical to upstream**. The fix lives as
`patches/core-6.4.2/clips-642-garbage-fact-teardown.patch` and is **applied at configure
time by `core-6.4.2/CMakeLists.txt`** — option `patch-642`, default **ON** — to a copy in
the build tree (`<build>/core-6.4.2/patched-src/envrnbld.c`), never in place. Build upstream
as shipped with `-Dpatch-642=OFF`.

This is `CLAUDE.md`'s **option 1** ("a `.patch` applied only during the relevant build step,
keeping the checked-in source pristine"), so the patch file plus `patches/README.md` *are*
the record — it needs no deviation entry of its own above. Patches live under
`patches/<vendored tree>/`, each `-p1` against the root of that tree.
See `patches/README.md` for the full write-up, repro, verification and the one-line CI
hook if it is adopted.

**Root cause, exactly.** 6.4.1's `DeallocateFactData` (`factmngr.c:332`) ended with a loop
returning `FactData(theEnv)->GarbageFacts`. 6.4.2's GC rework ("Fixed GC bug by including
garbage fact and instances in the GC frame") moved garbage facts onto
`struct garbageFrame` (`utility.h`) and **deleted that loop without replacing it**, so
facts retracted since the last flush point are never returned at teardown.
`DestroyEnvironment` runs the per-module deallocators and then audits memory, never
flushing the frame in between.

**The fix is one call**, at the top of `DestroyEnvironment`:

```c
CleanCurrentGarbageFrame(theEnvironment,NULL);
```

⚠ **A flush, deliberately, rather than sweeping the garbage list.** The first version of
this patch walked `CurrentGarbageFrame->GarbageFacts` in `DeallocateFactData` and returned
every entry unconditionally. Replaced on 2026-12-23 because the flush reuses the maintained
path (keeping the `AtomDeinstall` per field that `RemoveGarbageFacts` does, and covering
instances, ephemeral atoms and multifields rather than only facts), and because the sweep
**masked a real diagnostic**: `RemoveGarbageFacts` skips any fact with a non-zero
`patternHeader.busyCount`, which is correct, since `busyCount` is a genuine reference count
(symmetric in `FactInstall`/`FactDeinstall`, `RetainFact`/`ReleaseFact` and the fact-query
code, initialised to 0 at creation). A non-zero count at teardown means the embedder never
released the fact, and `[ENVRNMNT8]` is CLIPS reporting exactly that. See
[[enforcement-vs-contracts]]: guard the footgun, do not suppress the signal.

⚠ **Consequence: this patch alone does not fix clipspy #73 for stock clipspy.** Three
conditions are needed, measured against the reporter's sequence:

| CLIPS | caller releases the fact | result |
|---|---|---|
| stock 6.4.2 | yes | leaks, nothing ever flushes |
| patched | no | leaks, flush correctly skips a busy fact |
| patched | yes | **clean** |

Stock clipspy 1.0.5 and 1.0.6 sit in the "no" row, because `Fact.__del__` calls
`ReleaseFact` with the stale 6.3 two-argument signature and the broad
`except (AttributeError, TypeError)` swallows the error. Our vendored `clipspy-1.0.6`
carries the arity fix (logged above, and upstream as PR #77), which puts us in the "yes"
row **provided the `Fact` objects are actually released before the environment is
destroyed**. That is not guaranteed: `clips.Fact.__slots__` is `'_env', '_fact'` and `_env`
is the raw `ffi.CData` pointer, so a live `Fact` does not keep the Python `Environment`
alive, and at interpreter shutdown Python clears globals in unspecified order. If
`Environment.__del__` wins, the fact is still busy and the report is correct. So there is a
third condition beyond this patch and the arity fix, and it belongs to the bindings:
`Fact` would need to hold the `Environment` object. Raised on the issue; not ours to fix.

**What a caller of our wheel can do meanwhile.** Drop `Fact` references that sit in global
scope, so the release happens at a chosen point rather than at shutdown in whatever order
Python picks:

```python
for fact in env.facts():
    ...
del fact            # a for target stays bound after the loop
```

Costs nothing, does not touch the environment (see the `busyCount` note below), and makes
teardown deterministic. Iterating inside a function has the same effect.

⚠ Note on what the counter means, since it reads like ownership and is not: `ReleaseFact`
never retracts or removes a fact. An asserted fact carries `busyCount` 1 from `FactInstall`;
a Python view takes it to 2 and dropping that view returns it to 1, with the fact still
asserted and readable. The count only governs whether an **already retracted** fact's memory
may be reclaimed. Measured: assert 1, retain 2, `Clear()` 1, release 0.

The old unconditional sweep hid this dependency.

**Instances need no separate patch.** 6.4.1's `DeallocateInstanceData` lost an equivalent
block and this file previously noted that asymmetry as unpatched.
`CleanCurrentGarbageFrame` calls `CleanupInstances`, so the flush covers both, and no
instance leak reproduces in any configuration anyway.

**It is a CLIPS bug, not a clipspy bug** — it reproduces in pure C:

```c
Environment *env = CreateEnvironment();
Fact *f = AssertString(env, "(a b)");
RetainFact(f);      /* what clipspy does for every fact it hands to Python */
Retract(f);
ReleaseFact(f);     /* ...and in Fact.__del__ */
DestroyEnvironment(env);
```

| core | result |
|---|---|
| 6.4.1 | clean |
| 6.4.2 | `[ENVRNMNT8] … MemoryAmount = 40. MemoryCalls = 1.` |
| 6.4.2 + patch | clean |

One leaked block per **multifield slot** per parked fact, and it is the slot's multifield
segment rather than the `Fact` struct: the amount tracks the field count (2 fields 40 bytes,
3 fields 48), and two multislots or two parked facts report two calls. A template whose slots
are all single-field has no segment and does not leak.

**Partially bounded.** A flush point (`Run`, `Eval`, `Clear`, the command loop) reclaims
parked facts whose `busyCount` has already reached 0, so a release followed by a flush is
safe. A fact still retained at teardown is never reclaimed by any flush: `RemoveGarbageFacts`
skips `busyCount != 0` by design. In clipspy both cases land at interpreter shutdown.

**This is upstream clipspy [#73](https://github.com/noxdafox/clipspy/issues/73)** (open).
⚠ It is NOT #72, despite an early note here saying both: #72 is the separate
`DanglingConstructs` defect with its own patch and its own entry below. #73 reads as "a clipspy
1.0.5 regression" only because 1.0.5 is the release that moved clipspy's CLIPS target from
6.40 to 6.4.2; the reporter changed clipspy, the core changed underneath. With the patch,
clipspy's own suite ran 46/46 with **zero** `ENVRNMNT8` messages. ⚠ That run was against
the earlier sweep version of the patch. It has **not** been re-run against the flush
version; the expectation is the same result, because our vendored clipspy also carries the
`ReleaseFact` arity fix, but it is unverified until someone re-runs it.

⚠ **`ENVRNMNT8` from a 6.4.2 build should now be treated as a real signal, not noise.** It
used to be expected; with `patch-642=ON` the clipspy suite is clean. If it reappears, check
whether something configured with `-Dpatch-642=OFF` before assuming a new bug.

### FIXED (patch applied at build time) — CLIPS spins at 100% CPU on stdin EOF without `(exit)` (2026-12-22)

Not patched. `core-*/main.c` is **unmodified** vendored source — it creates an
environment, calls `RerouteStdin`, then `CommandLoop(mainEnv)`, whose own comment notes
"control does not normally return." The spin is inside upstream's command loop.

**Repro — any platform, no plugins, no library involved:**

```sh
printf '(printout t "hi" crlf)\n' | clipscli     # note: NO (exit)
```

| platform | result |
|---|---|
| Windows Server 2022 x64 | did not exit; **19.7 CPU-seconds in 20s wall** |
| macOS arm64 | did not exit; **9.96 CPU-seconds in 10s wall** |

So it is cross-platform, and it is a *busy* loop, not an idle wait — it pins a core until
killed. With `(exit)` present, the same input exits cleanly on both.

**Why it matters more now.** `static-cli` ships a single standalone interpreter, and
`clips < script.clp` is an obvious way to use one. Without a trailing `(exit)` that burns a
core indefinitely rather than finishing at EOF.

**How it bit us.** It wedged a verification job on a spot host for **70 minutes** on
2026-12-22 — the job looked "still running" while a `clipscli` child spun, because the
shell form feeding it (`cmd /c "echo (…) | clipscli.exe"`) had its parentheses eaten by
cmd and the `(exit)` never arrived.

**Mitigations in place (not a fix):**

- `tests/cli_smoke.clp` ends with `(exit)`, and that line is **load-bearing** — the comment
  in `tests/cli_smoke.cmake` says so.
- `tests/cli_smoke.cmake` passes `TIMEOUT` (default 60s) to `execute_process` **and**
  explicitly fails when `RESULT_VARIABLE` comes back non-numeric. ⚠ That second part is
  necessary: a timeout is reported as the *string* "Process terminated due to timeout", so
  a numeric-only check would read it as success. Verified with `-DTIMEOUT=5` against an
  input lacking `(exit)`: fails in 5.3s with a clear message, and leaves no orphan process.
- `clipscli_stdin` also carries a ctest-level `TIMEOUT 120`, covering the script itself
  wedging. A hang is a worse CI failure than a red X — it burns a runner to the job limit.

**Fixed** by `patches/core-6.4.2/clips-642-stdin-eof-spin.patch`, applied at build time by
`core-6.4.2/CMakeLists.txt` alongside the garbage-fact patch. `commline.c` only;
`core-6.4.2/` on disk stays pristine. See `patches/README.md` for the full write-up.

The question raised when this was first recorded — "what *should* EOF mean for a REPL?" —
turned out to have a clean answer: **it depends on whether stdin is a terminal.** On a tty
EOF is a keystroke with more input to follow (verified on a pty: stock CLIPS stays alive
after Ctrl-D and accepts further commands); on a closed pipe or a fully-read file nothing
more can arrive. So the patch exits only for the latter, leaving interactive behaviour
byte-for-byte unchanged, and uses the same `ExitRouter(theEnv,EXIT_SUCCESS)` that `(exit)`
does.

⚠ Two earlier drafts were wrong in instructive ways, both caught by testing rather than
review: one added a field to `commandLineData` (so it patched a **header**, which this
build-time mechanism cannot do), and one keyed only on the command buffer (which made
**Ctrl-D exit** — a regression for every interactive user of the normal build, to fix a
redirected-stdin case that is far rarer).

The test mitigations below stay regardless: they protect against a *future* hang, and
`-Dpatch-642=OFF` still reproduces the spin.

### FIXED (patch applied at build time) — embedded assert plus a `funcall` rule poisons `Clear()` (2026-12-22)

`patches/core-6.4.2/clips-642-funcall-dangling-constructs.patch`, applied at configure time by
`core-6.4.2/CMakeLists.txt`. `miscfun.c` only; the vendored source on disk is unchanged.

An embedded `AssertString()` or `FBAssert()` that activates a rule whose `test` CE calls
`(funcall ?x)` leaves `ConstructData->DanglingConstructs` set, so the next `Clear()` refuses
with `[CONSTRCT1] Some constructs are still in use`. Nothing is actually held: the
deffunction's busy count is zero and `DeffunctionIsDeletable()` reports it free.

`funcall` builds an expression tree at runtime, because the function name is not known until
the fact binds it, and installing that tree bumps the counter via `AtomInstall`.
`FuncallFunction` deinstalls and frees the tree correctly but never snapshots and restores
`DanglingConstructs` around its own window, which `Eval()` and the command loop both do. The
patch adds that snapshot and restore, four lines plus an explicit `constrct.h` include.

⚠ Not an `AssertString` scope problem, though it looks like one. That function's restore does
run and does real work (the parse alone increments; without the restore an assert would leave
2, not 1), it just closes before the match. Widening it would suppress a mark nobody verified,
since `AssertString` has nothing of its own to deinstall during matching. `FuncallFunction`
does.

This is the root cause behind upstream
[noxdafox/clipspy#72](https://github.com/noxdafox/clipspy/issues/72). It dates to at least
6.31, and is unrelated to the garbage-fact leak above despite both surfacing through clipspy.

**Verified:** 28/28 with the patch, `009_DANGLING_CLEAR` fails with `-Dpatch-642=OFF`, applies
cleanly to a pristine tree. Covered by `test-core-6.4.2/009_DanglingConstructs_Clear.c`, which
carries the debugger call stack in its header.

⚠ **Consequence for us:** `clear()` on an embedded CLIPS now behaves, so the `eval`-instead-of-
`assert_string` workaround is not needed in our builds. It is still needed by anyone linking an
unpatched CLIPS 6.4.2.

### VENDORED (new tree) — core-7.0-r984, an svn snapshot of upstream's 7.0 branch (2026-12-23)

`core-7.0-r984/` is an **`svn export --revision 984`** of
`https://svn.code.sf.net/p/clipsrules/code/branches/70x/core`, taken 2026-12-23. `svn export`
rather than `checkout` on purpose: it writes a plain tree with no `.svn` metadata, so nothing
svn-related can leak into this repo. The checkout/export was staged outside the repo first.

Upstream has **no `trunk`**. Work lives in `branches/{61x,63x,64x,70x}`, and r984 was
committed 2026-11-18 by `garyriley`. The tree declares `VERSION_STRING "7.0.0"` and
`CREATION_DATE_STRING "11/4/26"`.

⚠ **It is a pre-release snapshot, not a release**, and the naming says so everywhere: the
directory, the `build-70` option, the SOVERSION (`7.0.0-r984`) and the install path
(`include/clips-70-r984`). A bare `core-7.0` would claim something upstream has not shipped.

**What 7.0 adds over 6.4.2** (173 `.c` vs 167; all additions, nothing removed):

| new file(s) | what it is |
|---|---|
| `tabledef.c` `tablepsr.c` `tablebsc.c` `tablebin.c` `tablecmp.c` | a `deftable` construct, the standard CLIPS five-file construct set |
| `factgoal.c` | goal-driven / backward chaining over facts |

**No upstream source was modified.** The three deviations are build-time patches under
`patches/core-7.0-r984/`, applied by `core-7.0-r984/CMakeLists.txt` (option `patch-70`,
default ON) to copies in the build tree. `core-7.0-r984/CMakeLists.txt` itself is **ours** --
upstream ships a `makefile` for this tree (it is vendored alongside) and no CMake at all --
so it needs no deviation entry, same exception as every other `core-*/CMakeLists.txt`.

⚠ **All three of our CLIPS bugs are still live at r984**, which is the main reason this tree
is here. Established by compiling the snapshot and running the existing C repros against it,
not by reading the source:

| bug | stock 7.0 r984 | patched |
|---|---|---|
| garbage-fact teardown (clipspy #73) | leaks 40 bytes / 1 call | clean |
| `funcall` `DanglingConstructs` (clipspy #72) | `DanglingConstructs=1`, `Clear()` false | `0`, `Clear()` true |
| stdin EOF spin | still present at `commline.c:1092` | fixed |

That changes what the upstream CLIPS report should say: these are not defects in a shipped
version, they are defects still present in the branch being prepared, with patches that apply
to the current tree.

**Verified** (2026-12-23, macOS arm64): configures and builds with 0 errors under
`-Dbuild-70=ON -Dbuild-642=OFF`; `ctest` **9/9**; `-Dpatch-70=OFF` fails exactly
`70_009_DANGLING_CLEAR` and `70_010_GARBAGE_TEARDOWN`; the default configure is unchanged at
6.4.2 and still **28/28**; vendored `core-7.0-r984/*.c` unchanged after a build.

⚠ **Not built on Linux or Windows.** macOS arm64 only so far.

⚠ **`test-core-7.0-r984/` is a PARTIAL port of `test-core-6.4.2/`**, eight tests plus the
shared `clipscli_stdin`. Not ported: `002_interactive` (waits on stdin, disabled in 6.4.2
too), `007_UDFRT_LW` / `007b_win` (POSIX and Windows runtime library loading), and `bdi/`
(uthash, no MSVC support). Nothing covers `deftable` or `factgoal` -- a ported 6.4.2 suite
cannot, since those constructs did not exist when it was written. That is the real coverage
gap for this core.

**`runtime-loader` builds against 7.0 too** (2026-12-23). The top-level `CMakeLists.txt` now
adds it under `build-642 OR build-70`, and it takes its include path from `CLIPS_CORE_DIR`
rather than the hardcoded `../core-6.4.2/` it used before, so it cannot compile against one
core's headers while linking another's library. Full `ctest` against 7.0 is **26/26**,
runtime-loader's whole set included.

### CHANGED (ours, not vendored) — the IsPrime example plugin exports `IsPrimeASM` (2026-12-23)

`runtime-loader/plugins/IsPrime/IsPrime.c` and `runtime-loader/tests/isprime.c`. Not a
vendored-source change; this is our own example plugin.

⚠ **CLIPS 7.0 added `bool IsPrime(size_t)` to `utility.h`.** It is absent from 6.4.2. Our
plugin exported `void IsPrime(Environment*, UDFContext*, UDFValue*)`, so once it included
`clips.h` from a 7.0 tree the compiler reported `conflicting types for 'IsPrime'` and the
build failed outright. The exported function (and the CLIPS-visible name the test calls) is
now `IsPrimeASM`. The assembly core keeps its own symbol `is_prime_asm` and was untouched.

This is the dispatcher's documented name-uniqueness constraint (F4) biting at a level it did
not anticipate: not two plugins clashing, but a plugin clashing with the **core's own public
API**, which can appear underneath you on any core upgrade. A compile error is the benign
outcome; a collision whose signature happened to match would have linked, and the dispatcher
would have resolved whichever symbol the loader found first. The CONSTRAINT block in
`runtime-loader/include/dispatcher.h` now says so.

**Verified:** 6.4.2 default still **28/28** with the rename (`test_isprime` passes), 7.0
**26/26**.

### FIXED (patches applied at build time) — every self-contained expression-tree owner now balances `DanglingConstructs` (2026-12-23)

`patches/core-6.4.2/clips-642-{sort,stringtofact,fcbcall}-dangling-constructs.patch` and the
matching `patches/core-7.0-r984/clips-70-*` three, applied by each core's `CMakeLists.txt`
(`patch-642` / `patch-70`, both default ON) to copies in the build tree. The vendored
`sortfun.c`, `factrhs.c` and `evaluatn.c` on disk are unchanged.

**OUR POSITION, stated plainly.** `install -> evaluate -> deinstall -> free` **is the correct
way to evaluate a runtime-built expression tree.** It is not a workaround and the sites doing
it are not doing anything wrong. A function that performs all four steps owns its window
completely: it created every reference in that tree, it released every one of them, and it
freed the tree. Such a function is therefore **authorised to snapshot
`ConstructData->DanglingConstructs` on entry and restore it on exit**, because it can prove
that nothing it installed outlives the window.

`DanglingConstructs` is not a reference count and is never decremented anywhere in CLIPS. It
is a scoped suspicion meaning "references that might be held by an expression tree outside
any construct were created since the last checkpoint". The only thing that lowers it is an
owner restoring a snapshot. CLIPS already does this in `Eval()` (`strngfun.c`), the command
loop (`commline.c`), `LoadFacts()` (`factfile.c`), `MakeInstance()` (`inscom.c`) and
`LoadOrRestoreInstances()` (`insfile.c`). **So the snapshot is upstream's own idiom; the
sites patched here were doing everything else right and simply missing the bookkeeping.**

Having taken that position, we applied it **everywhere the pattern is present**, found by
auditing every `ExpressionInstall` call site in the tree rather than by chasing symptoms:

| site | owns the tree? | status |
|---|---|---|
| `strngfun.c` `Eval` | yes | upstream already brackets |
| `commline.c` `RouteCommand` | yes | upstream already brackets |
| `factfile.c` `LoadFacts` | yes | upstream already brackets |
| `inscom.c` `MakeInstance` | yes | upstream already brackets |
| `insfile.c` `LoadOrRestoreInstances` | yes | upstream already brackets |
| `miscfun.c` `FuncallFunction` | yes | **patched** (clipspy #72) |
| `sortfun.c` `DefaultCompareSwapFunction` | yes | **patched**, reproduced |
| `evaluatn.c` `FCBCall` | yes | **patched**, reproduced |
| `factrhs.c` `StringToFact` | yes | **patched**, belt and braces |
| `msgpsr.c` `ParseDefmessageHandler` | **no** | deliberately NOT patched |
| the `*psr.c` parsers, `factrhs.c` helpers, `defins.c`, `expressn.c` | install only | nothing to balance; an owner brackets them |

⚠ **`ParseDefmessageHandler` is the important exclusion, and it defines the rule.** It also
installs a tree, so a mechanical "patch every `ExpressionInstall`" sweep would have hit it.
It must not be patched: on success it **keeps** the tree (it becomes `hnd->actions`), and its
`ExpressionDeinstall` is an error/replacement path. The references it installed are
legitimately still held when it returns, so restoring the counter there would suppress a mark
that is **telling the truth**. "Owns the tree" means deinstalls **and** frees, on the path
being patched. Everything that only installs has nothing of its own to balance.

**Both new defects reproduce; neither was theoretical.** Measured against stock 6.4.2:

| case | unpatched | patched |
|---|---|---|
| `(sort cmp 3 1 2)` in a rule's `test` CE, reached via `AssertString` | `DanglingConstructs=3`, `Clear()` false | `0`, `Clear()` true |
| `FunctionCallBuilder` / `FCBCall` calling a deffunction | `DanglingConstructs=1`, `Clear()` false | `0`, `Clear()` true |

`sort` shows 3 because `MergeSort` installs and deinstalls the comparator once per
comparison, so the marks accumulate. `FCBCall` is the more serious of the two for embedders:
it is declared in `evaluatn.h`, has **no callers inside CLIPS at all** (it exists for
embedding applications), and therefore has nothing bracketing it the way the parser paths are
bracketed by `Build`/`Eval`.

`StringToFact` is patched without an observable symptom: its only caller is `AssertString`
(`factmngr.c:1791`), which already snapshots around the parse. It is included because it is a
genuine owner by the definition above and the position is "everywhere the pattern is present",
not "everywhere a bug is currently reachable". Said plainly so nobody later mistakes it for a
fix with a repro behind it.

**Verified** (2026-12-23, macOS arm64): each patch applies to a pristine tree with **zero
offset**; 6.4.2 **29/29** and 7.0 r984 **27/27** with patches on; with `patch-*=OFF` exactly
`009_DANGLING_CLEAR`, `010_GARBAGE_TEARDOWN` and `011_DANGLING_OWNERS` fail on both cores.
Covered by `test-core-*/011_DanglingConstructs_Owners.c`, which carries the principle and the
`ParseDefmessageHandler` exclusion in its header.

---

## Not tracked here (build files, which are ours)

`core-6.4.2/CMakeLists.txt` gained `set_target_properties(clips PROPERTIES VERSION 6.4.2
SOVERSION 6.4.2)` on 2026-12-22, so `libclips` finally installs with a soname
(`libclips.so.6.4.2` / `libclips.6.4.2.dylib` plus the usual dev symlink) instead of a bare
unversioned file that every core release overwrote in turn. No entry is needed above because
`core-*/CMakeLists.txt` is **this project's file** — upstream ships Makefiles and no CMake.

Worth knowing: **upstream's own Makefile already does this**, installing
`libclips.so.$(CLIPS_VERSION)` with symlinks. The unversioned library was an artifact of our
CMake, not of CLIPS.

⚠ The SOVERSION is the full `6.4.2`, not `6`: 6.4.1 and 6.4.2 are **not** ABI-compatible
(6.4.2 removed `FactData::GarbageFacts` and `InstanceData::InstanceGarbageList` and grew
`struct garbageFrame`), so a shared `libclips.so.6` would preserve the very collision this
removes. ⚠ Only `core-6.4.2` has it — 6.31 / 6.40 / 6.4.1 still install unversioned and
still clobber each other and the `libclips.so` dev symlink.
