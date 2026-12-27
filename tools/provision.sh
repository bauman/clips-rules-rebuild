#!/bin/sh
# Provision an EC2 host to build and test clips-rules-rebuild, then do it.
#
#   ./provision.sh --host 3.87.140.187
#   ./provision.sh --host <ip> --only sync                 # just re-push the tree
#   ./provision.sh --host <ip> --versions 642               # default: the published pair
#   ./provision.sh --host <ip> --versions all               # the whole matrix, CI order
#   ./provision.sh --host <ip> --versions 70 --only build    # the 7.0 pre-release snapshot
#   ./provision.sh --host <ip> --only wheel                 # rebuild just the wheel
#   ./provision.sh --host <ip> --shutdown-after 2h          # arm the billing backstop
#
# PORTED from idzip-c/examples/provision.sh on 2026-12-22 -- the same stage/idempotence
# shape, with that repo's disk (RAID0 of ephemeral NVMe at /data) and corpus-pull stages
# dropped. This repo compiles C and builds one cffi wheel; it needs cores and a compiler,
# not a striped instance store. The root volume is the only disk.
#
# Written for SPOT instances, which are torn down and replaced constantly. Every stage is
# idempotent and re-runnable: it checks what is already true before acting, so a re-run
# against a half-provisioned host finishes the job and a re-run against a finished one is
# a no-op that takes seconds.
#
# STAGES, in order (--only runs just one):
#   packages  dnf: gcc, cmake, make, git, zip, patch, python3 headers, libffi
#   venv      a Python venv at ~/clips-venv with pip/setuptools/wheel/cffi/pytest
#             AND cmake -- the distro cmake is too old (see the packages stage), so
#             ⚠ the build/wheel/verify stages all run $HOME/clips-venv/bin/cmake.
#             That makes `--only build` DEPEND on the venv stage having run first.
#   sync      rsync this tree from this machine to ~/clips-rules-rebuild
#   build     per selected version: cmake configure -> build -> ctest -> sudo install
#   wheel     build the clipspy wheel for the selected primary, install it, import it
#   verify    clipspy's own pytest suite + clipscli, against the installed library
#
# --shutdown-after is NOT one of these. It is armed FIRST and is never gated by --only:
# a backstop another flag can switch off is not a backstop.
#
# ⚠ WHAT THIS DOES AND DOES NOT CHECK. The host is Amazon Linux 2023 (dnf, its own gcc);
# CI legs are ubuntu-24.04 / -24.04-arm / -26.04 plus Windows and macOS. So this is a
# fast corroborating check on real hardware of a given architecture -- "does the tree
# build, ctest, install, and does `import clips` load the library it was compiled
# against" -- and NOT a substitute for the matrix. Anything that turns on the distro's
# compiler version, on apt package naming, or on the Windows/macOS loader will not show
# up here.
#
# ⚠ THE THING THIS HOST IS ACTUALLY GOOD FOR is the headers-vs-library pairing, because
# that is the bug CI cannot see. clips_build.py compiles the cffi shim against
# ../core-6.4.2/ (source tree) while the extension resolves libclips.so at import time
# from /usr/lib, and libclips carries no SOVERSION -- so every install overwrites the
# last and a mismatched wheel still builds, installs and imports in silence. The `wheel`
# stage resolves the extension's libclips with ldd and reads the version banner out of
# that binary, so the pairing is printed rather than assumed. (There is no runtime
# version call to use instead -- see the comment in that stage.)
{   # parsed-before-run guard -- DO NOT REMOVE.
    #
    # ⚠ sh/bash read a script INCREMENTALLY, executing each command as it is parsed.
    # Editing this file while an invocation is running therefore shifts the byte offsets
    # under that process, and it resumes mid-token: the symptom is "syntax error near
    # unexpected token" pointing at a line that is valid on disk. Hit for real in
    # idzip-c on 2026-09-02 -- a 42-minute data pull was running while the file was
    # edited, and it died at the very last stage.
    #
    # A brace group forces the whole body to be parsed before anything executes, so a
    # concurrent edit is harmless. The closing brace is the last line.
set -eu

HOST=${CLIPS_EC2_HOST:-}
KEY=${CLIPS_EC2_KEY:-$HOME/.ssh/lion.pem}
USER_AT=ec2-user
ONLY=""
VERSIONS="642"
SHUTDOWN_AFTER=""
REMOTE_DIR=clips-rules-rebuild
VENV=clips-venv

# The local repo root, derived from this script's location rather than from $PWD, so
# `tools/provision.sh` and `cd tools && ./provision.sh` both rsync the same tree.
REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)

usage() {
    cat >&2 <<EOF
usage: $0 --host <ip> [--key PEM] [--versions LIST] [--only STAGE]
                      [--shutdown-after DURATION]

  --host             public IP or DNS of the target (or \$CLIPS_EC2_HOST)
  --key              ssh private key (default $KEY)
  --versions         which version pairs to build, comma separated (default $VERSIONS):
                       631 640 641 642   or  all
                     ⚠ "all" is CI order and takes a while -- each pair is a full
                     ~150-object compile, twice (static and dynamic).
  --only             run exactly one stage: packages venv sync build wheel verify
  --shutdown-after   arm a billing backstop: 45m, 2h, 2h30m, 1d.
                     ⚠ On a SPOT host this TERMINATES; on on-demand it only STOPS,
                     and EBS keeps billing. The stage checks IMDS and says which.
                     Re-running REPLACES the schedule, so
                       --only shutdown --shutdown-after 45m
                     pushes an existing deadline back.
EOF
    exit 2
}

while [ $# -gt 0 ]; do
    case $1 in
        --host)            HOST=${2:-}; shift 2 ;;
        --key)             KEY=${2:-}; shift 2 ;;
        --versions)        VERSIONS=${2:-}; shift 2 ;;
        --only)            ONLY=${2:-}; shift 2 ;;
        --shutdown-after)  SHUTDOWN_AFTER=${2:-}; shift 2 ;;
        -h|--help)         usage ;;
        *) echo "unknown argument: $1" >&2; usage ;;
    esac
done

[ -n "$HOST" ] || { echo "--host is required" >&2; usage; }
[ -f "$KEY" ]  || { echo "no ssh key at $KEY" >&2; exit 1; }

# ⚠ Validate --only against the real stage list. In idzip-c a typo'd stage name
# silently ran NOTHING and exited 0, which reads exactly like success.
if [ -n "$ONLY" ]; then
    case " packages venv sync build wheel verify shutdown " in
        *" $ONLY "*) ;;
        *) echo "unknown stage: $ONLY" >&2
           echo "  stages: packages venv sync build wheel verify shutdown" >&2
           exit 1 ;;
    esac
fi

# Expand "all" to CI order. 6.31 and 6.40 are build-only regression checks; 6.4.1 is a
# build-only check too now that clipspy 1.0.6 pairs with 6.4.2; 6.4.2 is the published
# library and must be installed LAST so it is the libclips the wheel imports.
case $VERSIONS in
    # ⚠ 70 is NOT in `all`: it is a pre-release snapshot, not part of the published
    # matrix, and pairing it with a clipspy wheel is meaningless. Ask for it explicitly.
    all) VERSIONS="631,640,641,642" ;;
esac

# ⚠ 642 must be the last entry, whatever order the caller asked for. libclips has no
# SOVERSION, so the LAST install wins, and the wheel stage then imports whatever that
# was. Sorting here means `--versions 642,640` cannot quietly produce a 6.4.2-headers /
# 6.4.0-library wheel.
VERSIONS=$(printf '%s' "$VERSIONS" | tr ',' '\n' | grep -v '^$' | sort -u | tr '\n' ' ')
case " $VERSIONS " in
    *" 642 "*) VERSIONS="$(printf '%s' "$VERSIONS" | tr ' ' '\n' | grep -v '^642$' | tr '\n' ' ')642" ;;
esac

SSH="ssh -i $KEY -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
     -o ConnectTimeout=20 -o ServerAliveInterval=30 -o ServerAliveCountMax=120"

# ⚠ ssh -n in every loop and every non-heredoc call: without it ssh inherits and
# consumes the caller's stdin, which silently eats the rest of a `while read` loop.
# NOT -n when feeding a heredoc, where -n discards the heredoc itself.
remote() { $SSH -n "$USER_AT@$HOST" "$@"; }
remote_sh() { $SSH "$USER_AT@$HOST" "bash -s"; }

run_stage() { [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]; }

banner() { printf '\n=== %s\n' "$*"; }

# -------------------------------------------------------------------- shutdown first
# Armed before anything else and never gated by --only, except when --only shutdown
# asks for exactly this and nothing more.
if [ -n "$SHUTDOWN_AFTER" ]; then
    banner "arming shutdown backstop: +$SHUTDOWN_AFTER"
    remote_sh <<EOF
set -eu
# Translate 2h30m / 90m / 1d into minutes for shutdown(8).
dur='$SHUTDOWN_AFTER'
mins=0
num=\$(printf '%s' "\$dur" | grep -o '[0-9]\+d' | tr -d d); [ -n "\${num:-}" ] && mins=\$((mins + num * 1440))
num=\$(printf '%s' "\$dur" | grep -o '[0-9]\+h' | tr -d h); [ -n "\${num:-}" ] && mins=\$((mins + num * 60))
num=\$(printf '%s' "\$dur" | grep -o '[0-9]\+m' | tr -d m); [ -n "\${num:-}" ] && mins=\$((mins + num))
[ "\$mins" -gt 0 ] || { echo "could not parse duration '\$dur'" >&2; exit 1; }

# Re-running replaces the schedule rather than stacking another one.
sudo shutdown -c 2>/dev/null || true
sudo shutdown -h "+\$mins"

# ⚠ Say which it will be. A spot host TERMINATES on OS shutdown (the default
# interruption behaviour for a persistent=false request); an on-demand host only STOPS,
# and its EBS volume keeps billing. IMDSv2, so fetch a token first.
tok=\$(curl -sf -X PUT http://169.254.169.254/latest/api/token \
        -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' || true)
life=\$(curl -sf -H "X-aws-ec2-metadata-token: \$tok" \
        http://169.254.169.254/latest/meta-data/instance-life-cycle || echo unknown)
echo "backstop armed: +\$mins minutes (lifecycle=\$life)"
case "\$life" in
  spot) echo "  -> will TERMINATE (billing stops)" ;;
  *)    echo "  -> will only STOP; EBS KEEPS BILLING. Terminate it yourself." ;;
esac
EOF
    # Explicit `if` rather than `[ ... ] && exit 0`: the AND-list form happens to be
    # safe under `set -e` in both bash and dash (checked), but it reads like the
    # classic errexit footgun and invites someone to "fix" it.
    if [ "$ONLY" = "shutdown" ]; then exit 0; fi
fi

# ------------------------------------------------------------------------- packages
if run_stage packages; then
    banner "packages"
    remote_sh <<'EOF'
set -eu
# Idempotent: dnf install on an already-installed package is a fast no-op.
#   gcc/gcc-c++/make/cmake  the core build
#   git/rsync/zip           sync + the packaging step CI performs
#   python3-devel/libffi-devel  cffi compiles a C extension; both headers are needed
#   patch                   ⚠ REQUIRED, and AL2023 does NOT ship it. patch-642 and
#                           patch-70 both default ON and resolve patch(1) with
#                           find_program, so without it the configure dies with
#                           "no `patch` program was found" before compiling anything.
#                           Found the hard way on 2026-12-23: the first Linux 7.0 run
#                           failed every leg on this. The FATAL_ERROR did its job --
#                           silently skipping the patches would have been far worse.
#   glibc-static            ⚠ REQUIRED for the static leg, and AL2023 does NOT ship it.
#     -Dstatic-cli=ON passes `-static`, and without libc.a/libm.a the clipscli link
#     dies with "cannot find -lm / -lc" at 100% -- after everything else has built, so
#     it reads like a CLIPS problem rather than a missing package. CI's Ubuntu images
#     have the static libs already, which is why this only bites here.
#     [hit on both legs, 2026-12-22]
# ⚠ NO `cmake` FROM dnf. Amazon Linux 2023 ships CMake 3.22.2 and offers nothing
# newer in any repo -- verified on release 2023.12.20260817 (a Dec-2026 build):
# `dnf list --showduplicates cmake` returns only 3.22.2 revisions, there is no
# cmake3 package, and no other repos are enabled. AL pins major versions for the
# life of the release, and AL2023 IS the current generation, so there is no newer
# Amazon Linux to move to. This repo requires >= 3.26 (see the top-level
# CMakeLists), so the distro package cannot build it at all:
#     CMake Error: CMake 3.26 or higher is required. You are running version 3.22.2
# CMake comes from pip in the venv stage instead -- see there.
sudo dnf -y -q install gcc gcc-c++ make git rsync zip patch \
                       python3 python3-devel python3-pip libffi-devel glibc-static
echo "toolchain:"
echo "  $(gcc --version | head -1)"
# (cmake is NOT printed here -- it is not installed by dnf any more; the venv
#  stage reports the pip one.)
echo "  $(python3 --version)"
echo "  $(uname -srm), $(nproc) cpus"
EOF
fi

# ----------------------------------------------------------------------------- venv
if run_stage venv; then
    banner "venv"
    # ⚠ A venv, not system pip. AL2023 ships a python that other system tooling imports,
    # and `pip install --break-system-packages` into it is exactly the kind of mess a
    # throwaway host should not need. CI uses system pip because its runner is already
    # disposable and the distro differs; here the venv keeps the import test honest --
    # nothing but our wheel and cffi is in it.
    remote_sh <<EOF
set -eu
if [ ! -x "\$HOME/$VENV/bin/python" ]; then
    python3 -m venv "\$HOME/$VENV"
fi
# NO BACKTICKS IN THIS HEREDOC, NOT EVEN IN A COMMENT -- the delimiter is unquoted
# so the body is expanded locally and a backtick is command substitution. This very
# comment broke the stage once (bash: syntax error near unexpected token newline),
# which is the THIRD time today; spot.sh and the wheel stage carry the same warning.
#
# cmake comes from PyPI, not dnf (see the packages stage). The PyPI cmake package
# ships upstream CMake binaries as wheels and is the usual way to get a current
# CMake on an LTS distro that pins an old one. Kitware's own apt repo is
# Debian/Ubuntu-only -- there is no dnf equivalent and no EPEL for AL2023 -- so the
# realistic alternatives are pip or the cmake.org tarball; pip wins because this
# stage already exists.
"\$HOME/$VENV/bin/pip" -q install --upgrade pip setuptools wheel cffi pytest cmake
echo "venv: \$("\$HOME/$VENV/bin/python" --version) with cffi \$("\$HOME/$VENV/bin/python" -c 'import cffi;print(cffi.__version__)')"
"\$HOME/$VENV/bin/cmake" --version | head -1 | sed 's/^/cmake (pip): /'
EOF
fi

# ----------------------------------------------------------------------------- sync
if run_stage sync; then
    banner "sync  ($REPO_ROOT -> $USER_AT@$HOST:$REMOTE_DIR)"
    remote "mkdir -p '$REMOTE_DIR'"
    # --delete so a removed file locally is removed remotely: a stale source file left
    # behind is how a "fixed" tree keeps reproducing the old failure.
    # The excludes are build output and editor state; cmake-build-debug is CLion's and
    # is both large and useless here.
    rsync -az --delete \
          -e "ssh -i $KEY -o BatchMode=yes -o StrictHostKeyChecking=accept-new" \
          --exclude '.git/' \
          --exclude 'cmake-build-*/' \
          --exclude 'build/' \
          --exclude 'dist/' \
          --exclude '*.egg-info/' \
          --exclude '__pycache__/' \
          --exclude '.idea/' \
          "$REPO_ROOT/" "$USER_AT@$HOST:$REMOTE_DIR/"
    remote "du -sh '$REMOTE_DIR'"
fi

# ---------------------------------------------------------------------------- build
if run_stage build; then
    for v in $VERSIONS; do
        # ⚠ These are provision.sh's OWN short ids, which are not all the same as the
        # CLIPS_CORE ids the build uses. Map, don't assume.
        case $v in
            631) CORE=631   ;;
            640) CORE=640   ;;
            641) CORE=641-6 ;;
            642) CORE=642   ;;
            70)  CORE=70    ;;
            *) echo "unknown version '$v' (want: 631 640 641 642 70 or all)" >&2; exit 1 ;;
        esac
        for link in static dynamic; do
            banner "build $v ($link)"
            remote_sh <<EOF
set -eu
cd "\$HOME/$REMOTE_DIR"
d=cmake-build-$link-$v-release
mkdir -p "\$d"
cd "\$d"
# One core per configure, named with -DCLIPS_CORE (2026-12-23). The old form was
# -Dbuild-NNN=ON plus -Dbuild-642=OFF, where the trailing OFF existed only to cancel
# build-642's ON default; forget it and two cores collided on the clips / clips-static /
# clipscli targets. The two forms are now mutually exclusive and the configure refuses
# both together, even when they agree.
# NO BACKTICKS IN THIS HEREDOC -- it is unquoted, so the LOCAL shell expands them.
"\$HOME/$VENV/bin/cmake" -DCLIPS_CORE=$CORE \
      -Dstatic-cli=$( [ "$link" = static ] && echo ON || echo OFF ) \
      -DCMAKE_INSTALL_PREFIX=/usr ..
"\$HOME/$VENV/bin/cmake" --build . --config Release -j"\$(nproc)"
EOF
            # ctest only where the tree actually has tests: 6.31 ships none, and the
            # static legs build the same test binaries as the dynamic ones.
            if [ "$link" = dynamic ] && [ "$v" != 631 ]; then   # 6.31 ships no tests
                banner "ctest $v"
                remote_sh <<EOF
set -eu
cd "\$HOME/$REMOTE_DIR/cmake-build-dynamic-$v-release"
"\$HOME/$VENV/bin/ctest" --output-on-failure
EOF
            fi
            banner "install $v ($link)"
            remote_sh <<EOF
set -eu
cd "\$HOME/$REMOTE_DIR/cmake-build-$link-$v-release"
sudo "\$HOME/$VENV/bin/cmake" --install .
sudo ldconfig
file /usr/bin/clipscli
EOF
        done
    done
fi

# ---------------------------------------------------------------------------- wheel
if run_stage wheel; then
    # Which clipspy goes with which core is one line in that clipspy's clips_build.py
    # (include_dirs). Derive the pairing from the LAST version built rather than
    # hardcoding it, so this stage cannot drift from --versions.
    case $(printf '%s' "$VERSIONS" | awk '{print $NF}') in
        631) PY=clipspy-0.3.3 ;;
        640) PY=clipspy-1.0.0 ;;
        641) PY=clipspy-1.0.5 ;;   # 1.0.6 moved to 6.4.2; 1.0.5 is the last on 6.4.1
        642) PY=clipspy-1.0.6 ;;
        *)   PY=clipspy-1.0.6 ;;
    esac
    banner "wheel  ($PY)"
    remote_sh <<EOF
set -eu
cd "\$HOME/$REMOTE_DIR/$PY"
PY="\$HOME/$VENV/bin/python"
PIP="\$HOME/$VENV/bin/pip"

echo "pairing: \$(grep -n include_dirs clips/clips_build.py)"

rm -rf build dist
"\$PY" setup.py bdist_wheel
"\$PIP" install --force-reinstall --no-deps dist/*.whl
ls -la dist

# ⚠ cd OUT of the clipspy dir before importing. Every clipspy-*/ holds a local
# clips/ source package that SHADOWS the installed one, so an import run from in
# here tests the source tree and not the wheel -- and would happily "pass" with no
# compiled extension matching the installed library at all.
cd "\$HOME"

# ===== THE PAIRING CHECK =====
# The headers came from the vendored source tree; the .so comes from /usr/lib; nothing
# in the build checks that they are the same version. So resolve the chain explicitly
# and print both ends of it.
#
# ⚠ NO BACKTICKS ANYWHERE IN THIS HEREDOC, NOT EVEN IN A COMMENT. The delimiter is
# unquoted (it has to be -- the body interpolates $REMOTE_DIR, $PY and $VENV), so the
# body is expanded LOCALLY and a backtick in a comment is still command substitution.
# This exact comment used to quote a Python call in backticks, and bash duly tried to
# RUN it: "command substitution: syntax error near unexpected token". The identical
# trap is called out in spot.sh and in idzip-c provision.sh; it got repeated here
# anyway. [2026-12-22]
#
# ⚠ There is NO way to ask CLIPS its version at runtime -- no such UDF, and the cdef
# exposes no version symbol, so env.eval of a version function fails with EXPRNPSR3
# (confirmed 2026-12-22). The version string is only reachable as the BANNER baked
# into the binary, so read it out of the library the extension actually resolved.
# That is the real answer to "which core is this wheel talking to".
ext=\$("\$PY" -c "import clips, os; print(os.path.dirname(clips.__file__))")
echo "installed package: \$ext"
so=\$(ls "\$ext"/_clips*.so)
echo "extension:         \$so"
lib=\$(ldd "\$so" | awk '/libclips/ {print \$3}')
echo "resolved libclips: \${lib:-<none>}"
if [ -n "\${lib:-}" ]; then
    echo "library banner:    \$(strings "\$lib" | grep -oE 'CLIPS \(6\.[0-9.]+ [0-9/]+\)' | head -1)"
else
    echo "library banner:    UNRESOLVED -- ldd found no libclips; ldconfig not run?" >&2
    exit 1
fi
echo "headers built against: \$(grep -o '\.\./core-[0-9.]*' "\$HOME/$REMOTE_DIR/$PY/clips/clips_build.py")"

"\$PY" - <<'PYEOF'
import clips
env = clips.Environment()
print("clipspy      :", clips.__version__)
print("eval (+ 1 2) :", env.eval("(+ 1 2)"))
env.build('(defrule r (f ?x) => (printout t "fired " ?x crlf))')
env.assert_string("(f 42)")
env.run()
PYEOF
EOF
fi

# --------------------------------------------------------------------------- verify
if run_stage verify; then
    case $(printf '%s' "$VERSIONS" | awk '{print $NF}') in
        631) PY=clipspy-0.3.3 ;;
        640) PY=clipspy-1.0.0 ;;
        641) PY=clipspy-1.0.5 ;;
        642) PY=clipspy-1.0.6 ;;
        *)   PY=clipspy-1.0.6 ;;
    esac
    banner "verify  (clipspy test suite + clipscli)"
    remote_sh <<EOF
set -eu
PY="\$HOME/$VENV/bin/python"
# From \$HOME, so the installed package is what gets imported -- but point pytest at
# the test directory explicitly. (Running it from inside the clipspy dir would import
# the source tree instead; see the wheel stage.)
cd "\$HOME"
"\$PY" -m pytest "\$HOME/$REMOTE_DIR/$PY/test" -q

echo
echo "clipscli (banner names the installed core):"
printf '(printout t (+ 2 3) crlf)\n(exit)\n' | /usr/bin/clipscli | tail -5
EOF
fi

banner "done on $HOST"
cat <<EOF

Next:
  tools/spot.sh --list                 # confirm what is running, with \$/hr and spend
  tools/spot.sh --terminate <id>       # ⚠ it bills until you do this
EOF

}   # end parsed-before-run guard -- DO NOT REMOVE (see the top of this file).
