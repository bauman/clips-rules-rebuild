# Patches against vendored CLIPS source

Per `CLAUDE.md` → "Patching vendored CLIPS source", a change to upstream CLIPS source is
tracked either as a `.patch` here (applied only in the relevant CI/CD step, keeping the
checked-in `core-*/` tree pristine) or as an `APPLIED_CHANGES.md` entry. These are the
former: **`core-6.4.2/` on disk is unmodified** — the patch is applied to a *copy in the
build tree*, so a patched build and a pristine checkout coexist.

**Layout: one directory per vendored tree, named exactly as that tree.** A patch under
`patches/<tree>/` applies to `<tree>/`, so the target is unambiguous from the path alone
and `-d` is just the directory name:

```
patches/
  README.md                                      <- this index
  core-6.4.2/
    clips-642-garbage-fact-teardown.patch        -> applies to core-6.4.2/
    clips-642-stdin-eof-spin.patch               -> applies to core-6.4.2/
    clips-642-funcall-dangling-constructs.patch  -> applies to core-6.4.2/
  core-7.0-r984/
    clips-70-garbage-fact-teardown.patch         -> applies to core-7.0-r984/
    clips-70-stdin-eof-spin.patch                -> applies to core-7.0-r984/
    clips-70-funcall-dangling-constructs.patch   -> applies to core-7.0-r984/
  clipspy-1.0.6/
    clipspy-clips64-call-signatures.patch        -> NOT applied, upstream artifact
```

Every patch here is `-p1` against the root of its tree (paths inside are `a/<file>` /
`b/<file>`, not `a/core-6.4.2/<file>`), so the apply line is always:

```sh
patch -d <tree> -p1 < patches/<tree>/<name>.patch
```

| patch | applies to | status |
|---|---|---|
| `clipspy-1.0.6/clipspy-clips64-call-signatures.patch` | `clips/facts.py`, `clips/agenda.py`, `lib/clips.cdef` | **NOT applied by any build — the fixes are already IN the vendored tree.** Kept as the upstream-submission artifact; see the note below |
| `core-6.4.2/clips-642-garbage-fact-teardown.patch` | `core-6.4.2/envrnbld.c` | **APPLIED by default** — `core-6.4.2/CMakeLists.txt`, option `patch-642` (ON); opt out with `-Dpatch-642=OFF` |
| `core-6.4.2/clips-642-stdin-eof-spin.patch` | `core-6.4.2/commline.c` | **APPLIED by default**, same option |
| `core-6.4.2/clips-642-funcall-dangling-constructs.patch` | `core-6.4.2/miscfun.c` | **APPLIED by default**, same option |
| `core-7.0-r984/clips-70-garbage-fact-teardown.patch` | `core-7.0-r984/envrnbld.c` | **APPLIED by default** — `core-7.0-r984/CMakeLists.txt`, option `patch-70` (ON); opt out with `-Dpatch-70=OFF` |
| `core-7.0-r984/clips-70-stdin-eof-spin.patch` | `core-7.0-r984/commline.c` | **APPLIED by default**, same option |
| `core-7.0-r984/clips-70-funcall-dangling-constructs.patch` | `core-7.0-r984/miscfun.c` | **APPLIED by default**, same option |

---

## `core-6.4.2/clips-642-garbage-fact-teardown.patch`

**What it fixes.** CLIPS 6.4.2 never reclaims a fact that was retained and then retracted,
even after it is released: it is parked on the garbage frame and `DestroyEnvironment` never
flushes, so teardown reports

```
[ENVRNMNT8] Environment data not fully deallocated.
[ENVRNMNT8] MemoryAmount = 40.
[ENVRNMNT8] MemoryCalls = 1.
```

**Root cause.** Retracting a retained fact parks it rather than freeing it. 6.4.1 drained
that list at teardown, at the end of `DeallocateFactData` (`core-6.4.1/factmngr.c:332`).
6.4.2's GC rework ("Fixed GC bug by including garbage fact and instances in the GC frame")
moved garbage facts from `FactData->GarbageFacts` onto `struct garbageFrame` (`utility.h`)
and **deleted that loop without replacing it**. `DestroyEnvironment` calls the per-module
deallocators and then audits memory, and never flushes the frame in between.

**The fix is one call**, at the top of `DestroyEnvironment` in `envrnbld.c`:

```c
CleanCurrentGarbageFrame(theEnvironment,NULL);
```

⚠ **Why a flush and not a sweep of the garbage list.** An earlier version of this patch
walked `CurrentGarbageFrame->GarbageFacts` in `DeallocateFactData` and called `ReturnFact`
on every entry unconditionally. It worked, and it was the wrong shape:

- `CleanCurrentGarbageFrame` reaches `RemoveGarbageFacts`, which does an `AtomDeinstall` per
  field before returning the fact. The hand sweep skipped that bookkeeping.
- It reimplemented a maintained code path instead of calling it, and it only covered facts.
  The flush also runs `CleanupInstances`, `RemoveEphemeralAtoms` and `FlushMultifields`.
- It **masked a real diagnostic.** `RemoveGarbageFacts` skips any fact whose
  `patternHeader.busyCount` is non-zero, and that skip is correct: unlike
  `DanglingConstructs`, `busyCount` is a genuine reference count. Every increment has a
  matching decrement in the same pair (`FactInstall`/`FactDeinstall`,
  `RetainFact`/`ReleaseFact`, and the fact-query code brackets its own), and it is
  initialised to 0 at creation. A non-zero count at teardown means the embedder never
  released the fact, and `[ENVRNMNT8]` is CLIPS saying so. Reclaiming it anyway throws that
  signal away, which is exactly the defensive half-guarding `CLAUDE.md`'s
  enforcement-vs-contracts section argues against.

So the patch fixes the case where the caller behaved and leaves the case where it did not.

**It is preprocessor-safe for free.** `CleanCurrentGarbageFrame` is declared unguarded in
`utility.h` and defined unconditionally in `utility.c`; only its internals are guarded. The
previous `factmngr.c` version depended on `#if DEFTEMPLATE_CONSTRUCT && DEFRULE_CONSTRUCT`
and on the `garbageFrame` members being guarded in step with it.

**Minimal repro** (pure C, no Python, which is how this was established as a CLIPS bug
rather than a clipspy one):

```c
Environment *env = CreateEnvironment();
Fact *f = AssertString(env, "(a b)");
RetainFact(f);               /* what clipspy does for every fact it hands to Python */
Retract(f);
ReleaseFact(f);              /* ...and in Fact.__del__ */
DestroyEnvironment(env);     /* 6.4.1: clean.  6.4.2: ENVRNMNT8, 40 bytes. */
```

It scales linearly, one leaked block per **multifield slot** per parked fact. The block is
the slot's multifield segment, not the `Fact` struct: the amount tracks the field count (0 or
1 fields 32 bytes, 2 fields 40, 3 fields 48), two multislots report two calls, and two parked
facts report two calls. An ordered fact always has exactly one, because its implied
deftemplate is a single multislot, which is why the original report reads as "ordered facts
only". A deftemplate with a `multislot` leaks identically; one with only single-field slots
does not leak at all.

⚠ **Three conditions are needed to fix clipspy #73, and this patch is only one.** Measured
against the reporter's sequence:

| CLIPS | caller releases the fact | result |
|---|---|---|
| stock 6.4.2 | yes | leaks (nothing ever flushes) |
| patched | no | leaks (flush correctly skips a busy fact) |
| patched | yes | **clean** |

clipspy 1.0.5 and 1.0.6 are in the "no" row, because `Fact.__del__` calls `ReleaseFact` with
the stale 6.3 two-argument signature and the broad `except (AttributeError, TypeError)`
swallows the error. So this patch alone does not fix #73 for stock clipspy; it needs the
`ReleaseFact` arity fix as well (our vendored `clipspy-1.0.6` carries it, and it is upstream
PR #77).

The third condition is **ordering**, and it is the bindings' to solve. Even with the arity
fix, `ReleaseFact` has to run before `DestroyEnvironment`. Nothing enforces that:
`clips.Fact.__slots__` is `'_env', '_fact'` and `_env` is the raw `ffi.CData` pointer, so a
live `Fact` does not keep the Python `Environment` alive, and at interpreter shutdown Python
clears globals in unspecified order. A `Fact` holding the `Environment` object would fix it.
Raised on the issue as a suggestion.

⚠ **`busyCount` is not ownership of the fact.** `ReleaseFact` never retracts or removes
anything. An asserted fact carries 1 from `FactInstall`; a Python view takes it to 2 and
dropping that view returns it to 1, with the fact still asserted and readable. The count
only governs whether an **already retracted** fact's memory may be reclaimed. Measured
through the reporter's sequence: assert 1, retain 2, `Clear()` 1, release 0. So a non-zero
count at teardown means a live view onto a dying environment, not a mishandled fact.

Our previous unconditional sweep hid the whole dependency by reclaiming the fact regardless,
which is another reason it was the wrong shape.

**Instances need no separate patch.** 6.4.1's `DeallocateInstanceData` had an equivalent
"get rid of garbage instances" block and 6.4.2 dropped that too, which this file previously
flagged as an unpatched asymmetry. `CleanCurrentGarbageFrame` calls `CleanupInstances`, so
the flush covers both. No instance leak could be reproduced in any case: retain / unmake /
release is clean on 6.4.1, on stock 6.4.2 and on patched 6.4.2 alike.

**Verified** (2026-12-23, macOS arm64):

| check | result |
|---|---|
| repro above, stock 6.4.2 / 6.4.1 / patched | leaks 40 / clean / clean |
| full `test-core-6.4.2` suite with the patch | **28/28** |
| `-Dpatch-642=OFF` | `010_GARBAGE_TEARDOWN` fails on its case A, so the patch is doing the work |
| `patch -p1` onto a pristine `core-6.4.2/envrnbld.c` | applies cleanly |
| vendored `core-6.4.2/envrnbld.c` after a build | unchanged |

Covered by `test-core-6.4.2/010_GarbageFactTeardown.c`, which captures its own stdout across
`DestroyEnvironment` because `[ENVRNMNT8]` is a bare `printf` (`envrnbld.c:234`) and not
routed, so no router callback can observe it. Its case B asserts that a fact retained and
never released is **still reported**, which pins the contract above and fails if anyone
replaces the flush with a sweep.

**Verified on Windows** (2026-12-23, spot `c6a.xlarge`, Windows Server 2022, MSVC
14.44.35207, CMake 4.5.2, GNU patch 2.8.1), mirroring `windowsbuild.yml`'s 6.4.2 steps:

| | patch-642=ON | patch-642=OFF |
|---|---|---|
| all three patches applied to build-tree copies | yes | n/a |
| build errors (`error C` / `LNK` / `MSB`) | **0** | 0 |
| `clips.dll` / `clips.lib` / `clipscli.exe` | all present | all present |
| `ctest -C Release` | **26/26** | 24/26 |
| failures | none | exactly `009_DANGLING_CLEAR` + `010_GARBAGE_TEARDOWN` |
| `core-6.4.2/envrnbld.c` on disk | SHA256 unchanged | unchanged |

So `envrnbld.c` compiles from the patched build-tree copy under MSVC, and the control has
teeth on Windows as well as macOS. `010_GARBAGE_TEARDOWN` passing matters specifically
because it `freopen`s its own stdout around `DestroyEnvironment` to catch `[ENVRNMNT8]`,
which is a bare `printf` (`envrnbld.c:234`) that no CLIPS router can observe; that technique
was the portability risk and it behaves on Windows.

⚠ **`-DCMAKE_WINDOWS_EXPORT_ALL_SYMBOLS=True` is mandatory on Windows**, which is why every
Windows configure in `windowsbuild.yml` passes it. `clips` is `add_library(clips SHARED)`
over OBJECT libraries, and nothing in vendored CLIPS carries `__declspec(dllexport)` or a
`.def` file, so without the flag the DLL exports nothing, MSVC emits **no import library**,
and every target linking `clips` dies with `LNK1181: cannot open input file 'clips.lib'`.
Confusingly `clips.dll` itself still builds, so the DLL is present and only the `.lib` is
missing. Omitting the flag cost a full build cycle on 2026-12-23.

Mechanism findings from the earlier `factmngr.c` version of this patch still hold and were
re-confirmed: `find_program` resolves `C:/Program Files/Git/usr/bin/patch.exe` via the HINTS,
the patch applies with no `.rej` under the line endings a checkout produces, and
`configure_file(... COPYONLY)` + `execute_process(... patch -p1)` re-applies idempotently.

## `core-6.4.2/clips-642-stdin-eof-spin.patch`

**What it fixes.** `clipscli` spins at 100% CPU forever when stdin reaches EOF without
an `(exit)` — so `clips < script.clp` never finishes:

```c
inchar = ReadRouter(theEnv,STDIN);
if (inchar == EOF) inchar = '\n';      /* every EOF, forever */
```

`CommandLoop` calls `DefaultGetNextEvent` from an unbounded `while (true)`. Converting
EOF to a newline is what lets a final command *without* a trailing newline still execute,
so it cannot simply be deleted — but doing it on every EOF means an exhausted stdin yields
newline after newline, re-printing the prompt and pinning a core. Measured before the fix:
**19.7 CPU-seconds in 20s** (Windows Server 2022), **9.96 in 10s** (macOS arm64).

**The fix** leaves the loop only when *both* hold:

1. **stdin cannot yield more input** — i.e. it is not a terminal. ⚠ This condition is the
   important one and was missing from the first two drafts. On a tty, EOF is a *keystroke*
   (Ctrl-D) and more input legitimately follows: verified on a pty, where stock CLIPS stays
   alive after Ctrl-D **and accepts further commands**. Without this check the patch would
   have made Ctrl-D exit, changing behaviour for every interactive user of the normal
   build — a much more common case than the redirected-stdin one being fixed.
2. **the command buffer is empty** — if text is pending, this EOF is terminating that last
   command, so it is translated to a newline and the loop runs it; the next EOF, with the
   buffer drained, exits.

Exiting uses `ExitRouter(theEnv,EXIT_SUCCESS)` — literally what `ExitCommand` does for
`(exit)` with no argument, so the exit path is not a new one.

**Deliberately one file.** An earlier draft tracked consecutive EOFs in a new
`commandLineData` field, which meant patching `commline.h` — and a header patch **cannot**
work with this build-time mechanism, since every file including it would need the patched
copy ahead of the source directory on the include path. Keep patches single-source.

**Verified** (2026-12-22):

| case | before | after |
|---|---|---|
| `clips < script.clp`, no `(exit)` | spins | **exit 0**, correct output |
| trailing command, no newline | spins | **exit 0**, command still runs |
| with `(exit)` | works | works |
| empty stdin | spins | exit 0 |
| multi-command script | — | both commands run |
| interactive Ctrl-D at empty prompt (pty) | stays alive, accepts more | **unchanged** |
| full `ctest` | — | **28/28** (2026-12-22, macOS arm64) |
| `-Dpatch-642=OFF` | — | still spins (the control has teeth) |

**Why not upstream-only?** The behaviour is upstream's, and EOF semantics for a REPL is
arguably a design question — but `static-cli` now ships a lone interpreter where
`clips < script.clp` is the obvious usage, so the spin is a defect in a shipped
deliverable. Worth raising upstream; patched here meanwhile.

---

## `core-6.4.2/clips-642-funcall-dangling-constructs.patch`

**What it fixes.** An embedded `AssertString()` (or `FBAssert()`) that activates a rule whose
`test` CE calls `(funcall ?x)` leaves `ConstructData->DanglingConstructs` set, so the next
`Clear()` refuses:

```
[CONSTRCT1] Some constructs are still in use. Clear cannot continue.
```

Nothing is actually held. The deffunction's real busy count is back to zero and CLIPS's own
`DeffunctionIsDeletable()` reports it free, so `Clear()` fails safe on a stale tally.

**Root cause.** `DanglingConstructs` is not a reference count. It is a scoped suspicion
meaning "references that might be held by an expression tree outside any construct were
created since the last checkpoint", and it is never decremented anywhere in CLIPS. The only
thing that lowers it is an owner restoring a snapshot, placed after that owner has released
the references and freed the tree, which is what `Eval()` and the command loop both do.

`funcall` must build an expression tree at runtime, because the function name is not known
until the fact binds it. Installing that tree reaches `IncrementDeffunctionBusyCount` through
`AtomInstall`. Confirmed from a debugger, innermost frame first:

```
ExpressionInstall      expressn.c:173    <-- bumps DanglingConstructs
FuncallFunction        miscfun.c:1288
EvaluateExpression     evaluatn.c:213
NeqFunction            prdctfun.c:205
EvaluateExpression     evaluatn.c:213
EvaluateJoinExpression drive.c:693
EmptyDrive             drive.c:1039
NetworkAssert          drive.c:104
ProcessFactAlphaMatch  factmch.c:589
FactPatternMatch       factmch.c:235
AssertDriver           factmngr.c:1058
Assert                 factmngr.c:1091
AssertString           factmngr.c:1819
```

`FuncallFunction` then tears that tree down correctly, with `ExpressionDeinstall` dropping the
busy counts and `ReturnExpression` freeing it. It owns the tree and accounts for it fully. The
only thing it omits is snapshotting and restoring `DanglingConstructs` around its own window,
which is what this patch adds.

⚠ **The fix does not belong in `AssertString`.** Moving that function's restore to after
`Assert()` makes the symptom disappear, but `AssertString` has nothing of its own to deinstall
during matching, so it would be suppressing a mark it never verified. `FuncallFunction` can
verify it. `FBAssert()` showing the same symptom with no string parsing at all points the same
way: the common factor is `funcall`, not the assert entry point.

**Verified** (2026-12-22):

| check | result |
|---|---|
| full `test-core-6.4.2` suite with the patch | **28/28** |
| `-Dpatch-642=OFF` | `009_DANGLING_CLEAR` fails, so the patch is doing the work |
| `patch -p1` onto a pristine `core-6.4.2` | applies cleanly |

A dedicated test, `test-core-6.4.2/009_DanglingConstructs_Clear.c`, asserts the fixed
behaviour and carries the full call stack in its header. Its two control cases (asserting
through `Eval`, and a rule with no `funcall`) passed before the patch too, so a failure
localises: if only the first case breaks, the patch stopped being applied.

**Minimal reproduction** needs two constructs, not the three in the original report. The
`deftemplate` there is incidental, since an ordered fact uses an implied template:

```c
Build(env, "(defrule r (f ?x) (test (neq (funcall ?x) nil)) =>)");
Build(env, "(deffunction function-X ())");
Reset(env);
AssertString(env, "(f function-X)");   /* DanglingConstructs becomes 1 */
Clear(env);                            /* refused, without this patch */
```

**Upstream.** Reported as the cause behind
[noxdafox/clipspy#72](https://github.com/noxdafox/clipspy/issues/72), which surfaced it through
`Environment.clear()`. The behaviour dates to at least 6.31:
`IncrementDeffunctionBusyCount` is byte-identical there and the `Clear()` gate checks the
same three terms in both. It belongs upstream in CLIPS; the clipspy comment includes this patch
so the maintainer can apply it to their own CLIPS build.

**Why `clipscli` never showed it.** The command loop brackets the counter around every command,
so the interactive tools cannot exhibit this. The discriminator is the entry path, not the
constructs, which is why the original reporter could not reproduce it in the CLIPS IDE.

---

## `core-7.0-r984/*.patch` — the same three bugs, still live in 7.0

The three `core-7.0-r984` patches are the `core-6.4.2` ones **rebased**, nothing more. They
fix the same three defects, for the same reasons, and each write-up above applies unchanged.
What is worth recording is that they are still needed at all.

⚠ **All three bugs are present in upstream's 7.0 branch at r984**, and that was established
by compiling the snapshot and running the C repros, not by reading the source:

| bug | stock 7.0 r984 | patched 7.0 r984 |
|---|---|---|
| garbage-fact teardown | leaks 40 bytes / 1 call | clean |
| `funcall` `DanglingConstructs` | `DanglingConstructs=1`, `Clear()` false, `[CONSTRCT1]` | `0`, `Clear()` true |
| stdin EOF spin | `if (inchar == EOF) inchar = '\n';` at `commline.c:1092` | fixed |

Supporting detail: `DestroyEnvironment` in 7.0 still never flushes the garbage frame,
`DeallocateFactData` still has no drain loop, `FuncallFunction` still does not snapshot the
counter, and `DanglingConstructs` is still decremented in exactly **zero** places across the
whole 7.0 tree.

The 6.4.2 patches apply to 7.0 directly with only line offsets (no fuzz, no rejects), so the
rebase is cosmetic. They are kept as separate files per this repo's rule that a patch lives
in `patches/<vendored tree>/` named for the tree it targets, so the target is unambiguous
from the path alone, and because the 7.0 snapshot will be refreshed to later revisions while
6.4.2 is frozen.

**Verified** (2026-12-23, macOS arm64):

| check | result |
|---|---|
| each patch onto pristine `core-7.0-r984` | applies with **zero offset** |
| `-Dbuild-70=ON -Dbuild-642=OFF` | configures, builds with 0 errors |
| `ctest` | **9/9** |
| `-Dpatch-70=OFF` | `70_009_DANGLING_CLEAR` and `70_010_GARBAGE_TEARDOWN` fail |
| vendored `core-7.0-r984/*.c` after a build | unchanged |

**Windows verified** (2026-12-23, on-demand `c6a.xlarge`, Windows Server 2022, MSVC
14.44.35207, CMake 4.5.2):

| leg | build errors | `ctest -C Release` |
|---|---|---|
| `-DCLIPS_CORE=70` | **0** | **25/25** |
| `-DCLIPS_CORE=70 -Dpatch-70=OFF` | 0 | 23/25, exactly `70_009_DANGLING_CLEAR` + `70_010_GARBAGE_TEARDOWN` |
| `-DCLIPS_CORE=642` (regression check) | 0 | 26/26 |

So CLIPS 7.0 compiles clean under MSVC, its six new files included, the three rebased patches
apply and compile from the build-tree copies, and the control has teeth on Windows as well as
macOS. `core-7.0-r984/envrnbld.c` on disk hashed identical to the local pristine file after
the run.

**Linux verified** (2026-12-23, spot `c7g.xlarge` **arm64**, Amazon Linux 2023, gcc 11.5.0,
CMake from PyPI): `-DCLIPS_CORE=70` builds static and dynamic, installs, and passes
**25/25**. 6.4.2 on the same host passes **27/27**.

⚠ **Linux found a bug neither macOS nor Windows could.** The first run failed to link:

```
emathfun.c: undefined reference to `log'
facthsh.c:  undefined reference to `round'   (x3, in CombineCFs)
```

`core-7.0-r984/CMakeLists.txt` was not linking `libm`. glibc keeps the math functions in a
separate library; macOS folds them into libSystem and MSVC into the CRT, so the omission is
invisible on both of those and fails only at link time on Linux. `core-6.4.2/CMakeLists.txt`
has always linked `m`, and that did not get carried across when the 7.0 file was written.

Worth recording: `round` is **new pressure from 7.0**. Its `facthsh.c` calls it three times
in `CombineCFs`; 6.4.2's calls it zero times, which fits the certainty-factor and goal-driven
work that arrived with `factgoal.c`. 7.0 needs libm somewhat harder than 6.4.2 did.

⚠ Only **arm64** Linux so far; x86_64 Linux is untested for 7.0.

---

### How it is applied

`core-6.4.2/CMakeLists.txt` does it at **configure** time, gated on `option(patch-642)`
(default **ON**), iterating a `PATCH_642_FILES` list. CI needs no extra step;
`-Dpatch-642=OFF` builds upstream 6.4.2 exactly as shipped, which is the control for "is
this ours or theirs".

⚠ **The block must stay above the first `add_library()` in that file.** It sets
`FACTMNGR_SOURCE` / `COMMLINE_SOURCE`, and CMake variables are not lazily evaluated — when
the block sat lower down, `add_library(commline ...)` (one of the first targets in the
file) was created with an **empty** source list. Each patched source also needs
`target_include_directories(<target> PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})`, because CLIPS
uses quoted includes and the copy compiles from `patched-src/`.

⚠ **One source per patch.** A patch that edits a *header* cannot work this way.

### ⚠ Why `clipspy-1.0.6/` is tracked differently (edit-in-place, not applied)

The `core-*` patches hook into **one** chokepoint — the CMake configure — so a build
either applies them or fails loudly. clipspy is built by `setup.py`, which has no such
chokepoint: applying a patch at build time would need a hook in the three CI workflows,
`tools/provision.sh`'s wheel stage, and every local build. That is five places to forget,
and the failure mode is **silent** — the tree looks pristine while the wheel ships the
bug, which is precisely the defect being fixed.

So the clipspy fix is applied **directly to the vendored file** and recorded in
`APPLIED_CHANGES.md` (CLAUDE.md sanctions either mechanism). The `.patch` here is kept
only as the artifact to send upstream; **nothing applies it**, and applying it to this
tree would fail, because the change is already present.

Verified against a pristine upstream 1.0.6 tarball (GitHub tag `1.0.6`): applies cleanly
with `patch -p1` from the package root.

It covers all four stale 6.3 call signatures (see `APPLIED_CHANGES.md` §2), not just the
`ReleaseFact` one it started as. A fork with the same fixes plus regression tests is at
`/Users/dan/PycharmProjects/clipspy` — that, not this file, is what goes upstream; this
patch is the portable record.

⚠ **It patches a COPY, never the source tree.** Each patched source (`envrnbld.c`,
`commline.c`, `miscfun.c`) is copied to `<build>/core-6.4.2/patched-src/` and patched there,
then that path is what the matching OBJECT library compiles. Patching `core-6.4.2/` in place would leave a modified vendored
`.c` in `git status` (the very thing this mechanism avoids), would not survive a second
`cmake` run, and would make `patch -R` the only way back to clean.

Two consequences worth knowing:

- `target_include_directories(<target> PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})` is **required**
  for every patched target, because CLIPS uses quoted includes and the compiler resolves
  those relative to the including file's directory first. A source compiled out of
  `patched-src/` would otherwise find none of its ~50 headers. The `CMakeLists.txt` does this
  in one `foreach` after all targets exist, since `target_include_directories` needs the
  target to have been created.
- `patch` must exist. Windows has none on PATH, but Git for Windows ships `patch.exe` in
  `<Git>/usr/bin`, so `find_program` carries HINTS for it. A missing tool is a **hard
  configure error** on purpose: silently skipping would publish a 6.4.2 that behaves
  differently per OS, which is much worse than a failed build.

Manual equivalent, if you want the patched source outside CMake:

```sh
patch -d core-6.4.2 -p1 < patches/core-6.4.2/clips-642-garbage-fact-teardown.patch
```

⚠ The published 6.4.2 artifacts now differ from upstream CLIPS 6.4.2. That is tracked by
this file plus the `patch-642` option — per `CLAUDE.md`, a build-time `.patch` is one of the
two sanctioned mechanisms, so it needs no separate `APPLIED_CHANGES.md` deviation entry.
