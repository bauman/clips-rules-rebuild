# upstream-repros

C reproductions of bugs in **upstream CLIPS** that this repo does **not** patch.

⚠ **Nothing here is a CTest, and nothing here must ever be wired into the suite.**
These programs assert that a bug is still present, so a successful run means CLIPS is
still wrong. Adding one to `ctest` would invert the meaning of a green suite: it would
pass precisely while the bug persists and start failing the day upstream fixes it.
`upstream-repros/CMakeLists.txt` therefore contains `add_executable` and no `add_test`,
and says so at the top.

They exist to be stepped through in a debugger, and to be attached to or quoted in an
upstream ticket. They ARE built as ordinary CMake targets so an IDE can run and debug
them; building a target and registering a test are separate decisions, and this directory
takes only the first.

## How this differs from `patches/` and `test-core-*/`

| | asserts | lives in | in ctest |
|---|---|---|---|
| a bug we patch | the FIXED behaviour | `test-core-*/0NN_*.c` | yes, fails with `patch-*=OFF` |
| a bug we do not patch | the BROKEN behaviour | `upstream-repros/` | **no** |

If one of these is ever fixed upstream, the program says so plainly (`NOT REPRODUCED`)
rather than silently passing, and that is the signal to delete it and bump the vendored
snapshot.

## Contents

### `sf23_exists_or_test.c`

[Bug #23](https://sourceforge.net/p/clipsrules/bugs/23/), "Rule with volatile condition
missfire". Reported 2026-08-01 by `vranoch`, verified 2026-08-04 by `garyriley`, still
open.

A rule whose LHS is an `exists` wrapping an `or` of `test` CEs, followed by a second
`test` calling a side-effecting deffunction, activates and fires although the `exists`
cannot be satisfied.

Five variants, each dropping one ingredient. Measured 2026-12-23 on 6.4.2 with all six
`patch-642` patches applied, macOS arm64:

| variant | activations | |
|---|---|---|
| `ticket` | **1** | wrong |
| `no-second-test` | 0 | correct |
| `single-test-in-exists` | 0 | correct |
| `constant-second-test` | 0 | correct |
| `no-exists` | 0 | correct |

So it needs all four of: the `exists`, an `or` **inside** it, a second `test` after it,
and that second test being **volatile**. It also only happens when the volatile test
returns TRUE on its first evaluation, which is the asymmetry the reporter found.

⚠ **Independent of everything this repo patches.** It reproduces identically with all six
`patch-642` patches applied, and still reproduces on the 7.0 branch at r984, which the
ticket does not yet record.

Build and run:

```sh
# as a CMake target, which is what an IDE picks up
cmake -B build -DCLIPS_CORE=642 -DCMAKE_BUILD_TYPE=Debug
cmake --build build --target sf23_exists_or_test
./build/upstream-repros/sf23_exists_or_test            # all five variants
./build/upstream-repros/sf23_exists_or_test ticket     # just the failing one

# or standalone, without configuring the repo
cc -g -O0 -o /tmp/sf23 upstream-repros/sf23_exists_or_test.c \
   -I core-6.4.2 build/core-6.4.2/libclips-static.a
```

It builds against whichever core the configure selected (`CLIPS_CORE_DIR`), so
`-DCLIPS_CORE=70` debugs the same program against the 7.0 snapshot. Verified on both.
A `static-cli` configure does not build it, since that configure ships one executable.

⚠ `(test TRUE)` does not parse; the constant variant uses `(test (eq 1 1))`. A rule that
fails to build produces an empty agenda, which is indistinguishable from correct
behaviour unless every `Build` is checked. This program checks all of them, which is how
that mistake was caught.
