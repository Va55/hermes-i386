#!/bin/bash
# install-pillow-heif-i386.sh — get pillow-heif (HEIC decoding) working on 32-bit Linux.
#
#   bash install-pillow-heif-i386.sh [VENV] [options]
#
# Options:
#   --prefix DIR      libheif install prefix          (default: /usr/local)
#   --libheif VER     libheif version to build        (default: 1.23.0)
#   --pillow-heif VER pillow-heif version             (default: 1.4.0)
#   --no-cache        ignore the prebuilt libheif in dist/
#   --skip-build      assume libheif is already discoverable
#
# ---------------------------------------------------------------------------
# Why this is not just `pip install pillow-heif`
# ---------------------------------------------------------------------------
#
# 1. NO i686 WHEELS. PyPI's last i686 wheel is 0.12.0; every release from 1.3.0
#    onward is sdist-only for 32-bit Linux, so it must compile.
#
# 2. THE libheif FLOOR. pillow-heif >= 1.5 requires libheif >= 1.23.1; even
#    1.4.0 calls heif_context_set_security_limits, which does not exist before
#    ~1.17. What the distro ships:
#        Debian bookworm (12)  libheif 1.15.1   -> TOO OLD (build from source)
#        Debian trixie   (13)  libheif 1.23.6   -> fine, used as-is
#        Alpine 3.25           libheif 1.23.7   -> fine, used as-is
#    On Alpine (musl) the distro package is the ONLY option: the prebuilt
#    libheif in dist/ is glibc-linked (NEEDED libc.so.6) and cannot load there.
#
# 3. LIGHT MODE for the source build. pillow-heif ships libheif/build_libs.py,
#    which picks light mode on 32-bit Python (or with PH_LIGHT_ACTION=1):
#    -DWITH_X265=OFF, decode-only, no nasm needed. hermes only decodes HEIC.
#
# 4. THE RUNTIME TRAP. After a successful build the extension can still fail
#    with `undefined symbol: heif_camera_extrinsic_matrix_release` because the
#    loader prefers the system libheif over the fresh one. The fix is an rpath
#    baked into the extension: LDFLAGS/LD_RUN_PATH = -Wl,-rpath,<prefix>/lib.
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib.sh"

hi_detect_platform

# Only treat $1 as the venv path if it is not an option.
VENV=""
if [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; then
    VENV="$1"; shift
fi

PREFIX="/usr/local"
LIBHEIF_VER="1.23.0"
PH_VER="1.4.0"
USE_CACHE=1
SKIP_BUILD=0

while [ $# -gt 0 ]; do
    case "$1" in
        --prefix)      PREFIX="${2:?}"; shift 2 ;;
        --libheif)     LIBHEIF_VER="${2:?}"; shift 2 ;;
        --pillow-heif) PH_VER="${2:?}"; shift 2 ;;
        --no-cache)    USE_CACHE=0; shift ;;
        --skip-build)  SKIP_BUILD=1; shift ;;
        -h|--help)     sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 1 ;;
    esac
done

[ -n "$VENV" ] || VENV="$HOME/hermes-agent/venv"
PY="$VENV/bin/python"
PIP="$VENV/bin/pip"

step() { printf '\n=== %s ===\n' "$*"; }
ok()   { printf '  + %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*" >&2; }
die()  { printf '\n  FATAL: %s\n' "$*" >&2; exit 1; }

# scratch dir (no predictable /tmp paths)
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# run a command as root only when needed
as_root() {
    if [ "$(id -u)" = "0" ]; then
        "$@"
    elif sudo -n true 2>/dev/null; then
        sudo -n "$@"
    else
        die "need root (or passwordless sudo) for: $*"
    fi
}

echo "install-pillow-heif-i386"
echo "  platform    : ${DISTRO} / ${LIBC}"
echo "  venv        : $VENV"
echo "  prefix      : $PREFIX"
echo "  libheif     : $LIBHEIF_VER"
echo "  pillow-heif : $PH_VER"

[ -x "$PY" ] || die "no python at $PY (pass the venv path as arg 1)"

# --- 1. preconditions -------------------------------------------------------
step "preconditions"
missing=0
for t in cmake pkg-config make gcc; do
    if command -v "$t" >/dev/null 2>&1; then
        ok "$t"
    else
        warn "$t MISSING"; missing=1
    fi
done
command -v wget >/dev/null 2>&1 || command -v curl >/dev/null 2>&1 \
    || { warn "need wget or curl (libheif download)"; missing=1; }

if command -v cmake >/dev/null 2>&1; then
    cv="$(cmake --version | head -1 | awk '{print $3}')"
    if [ "$(printf '%s\n3.16.3\n' "$cv" | sort -V | head -1)" = "3.16.3" ]; then
        ok "cmake $cv (>= 3.16.3)"
    else
        warn "cmake $cv is too old (build_libs.py needs >= 3.16.3)"; missing=1
    fi
fi

# libde265 is what actually decodes HEVC; reuse the system one if present.
# (Do not pipe gcc into grep -q: it exits non-zero by design and pipefail would
# turn that into a false "not found".)
de265_out="$(gcc -lde265 -o /dev/null -x c /dev/null 2>&1 || true)"
if printf '%s' "$de265_out" | grep -q "main"; then
    ok "libde265 present (libheif links it, no rebuild)"
else
    warn "libde265-dev not found — libheif will build libde265 from source too"
    case "$DISTRO" in
        alpine) warn "  install it to save time: sudo apk add --no-cache libde265-dev" ;;
        *)      warn "  install it to save time: sudo apt-get install -y libde265-dev" ;;
    esac
fi
[ "$missing" -eq 0 ] || die "install the missing build tools first (cmake pkg-config make gcc)"

# --- 2. is a good enough libheif already there? -----------------------------
need_build=1
if [ "$SKIP_BUILD" -eq 1 ]; then
    need_build=0
    ok "skipping the libheif build (--skip-build)"
elif pkg-config --exists libheif 2>/dev/null; then
    have="$(pkg-config --modversion libheif 2>/dev/null)"
    if [ "$(printf '%s\n%s\n' "$LIBHEIF_VER" "$have" | sort -V | head -1)" = "$LIBHEIF_VER" ]; then
        need_build=0
        ok "pkg-config already resolves libheif $have (>= $LIBHEIF_VER) — no build needed"
    else
        ok "pkg-config resolves libheif $have — too old, will build $LIBHEIF_VER"
    fi
fi

# --- 3. obtain libheif ------------------------------------------------------
if [ "$need_build" -eq 1 ]; then
    if [ "$LIBC" = "musl" ]; then
        # the cached tarball is glibc-linked; do not even try it here
        cat >&2 <<EOF

  FATAL: this system is musl and no pkg-config libheif >= $LIBHEIF_VER was found.
         The prebuilt libheif in dist/ is glibc-linked (NEEDED libc.so.6) and
         cannot load on Alpine. Install the distribution package instead:

             sudo apk add --no-cache libheif-dev libde265-dev

         (Alpine 3.25 ships libheif 1.23.7.) Then re-run this script.
EOF
        exit 1
    fi
    CACHE="$HERE/../dist/libheif-${LIBHEIF_VER}-i386.tar.gz"

    if [ "$USE_CACHE" -eq 1 ] && [ -f "$CACHE" ]; then
        step "installing prebuilt libheif $LIBHEIF_VER from dist/"
        ok "cache: $CACHE ($(stat -c %s "$CACHE") bytes)"
        hi_verify_sha256 "$CACHE" "$HERE/../dist/SHA256SUMS" || die "libheif cache failed checksum verification (pass --no-cache to build from source)"
        tar xzf "$CACHE" -C "$WORK" || die "could not extract $CACHE"
        SRC="$WORK/libheif-${LIBHEIF_VER}-i386"
        [ -d "$SRC/lib" ] || die "unexpected cache layout"
        as_root mkdir -p "$PREFIX/lib" "$PREFIX/include"
        as_root cp -a "$SRC/lib/." "$PREFIX/lib/"
        as_root cp -a "$SRC/include/." "$PREFIX/include/"
        # rewrite the pkg-config prefix if installing somewhere non-default
        if [ -f "$PREFIX/lib/pkgconfig/libheif.pc" ] && [ "$PREFIX" != "/usr/local" ]; then
            as_root sed -i "s|^prefix=.*|prefix=$PREFIX|" "$PREFIX/lib/pkgconfig/libheif.pc"
            ok "rewrote libheif.pc prefix -> $PREFIX"
        fi
        as_root ldconfig 2>/dev/null || true
        # the tarball used to contain dangling symlinks; refuse to continue if so
        if [ ! -e "$PREFIX/lib/libheif.so" ]; then
            die "$PREFIX/lib/libheif.so does not resolve (broken symlink in cache tarball)"
        fi
        ok "installed from cache"
    else
        step "building libheif $LIBHEIF_VER from source"
        warn "this is the slow part: ~10-15 min on a Core Duo"
        [ -f "$CACHE" ] && warn "cache exists but --no-cache was given"

        "$PIP" download --no-deps --no-binary :all: "pillow-heif==$PH_VER" -d "$WORK/dl" >/dev/null 2>&1 \
            || die "could not download the pillow-heif sdist"
        tar xzf "$WORK"/dl/pillow_heif-*.tar.gz -C "$WORK" \
            || die "could not extract the pillow-heif sdist"
        BL="$WORK/pillow_heif-$PH_VER/libheif"
        [ -f "$BL/build_libs.py" ] || die "build_libs.py not found in the sdist"

        # Build unprivileged into $WORK/inst, then install with root only for the copy:
        # do not execute a freshly downloaded build script as root.
        mkdir -p "$WORK/inst" "$WORK/build"
        ( cd "$BL" && env \
              INSTALL_DIR_LIBS="$WORK/inst" \
              BUILD_DIR="$WORK/build" \
              PH_LIGHT_ACTION=1 \
              python3 build_libs.py ) > "$WORK/build.log" 2>&1 \
            || { tail -15 "$WORK/build.log" | sed 's/^/    /'; die "libheif build failed (log above)"; }
        [ -f "$WORK/inst/lib/libheif.so" ] || die "build produced no libheif in $WORK/inst/lib"
        as_root mkdir -p "$PREFIX/lib" "$PREFIX/include"
        as_root cp -a "$WORK/inst/lib/." "$PREFIX/lib/"
        as_root cp -a "$WORK/inst/include/." "$PREFIX/include/"
        as_root ldconfig 2>/dev/null || true
        ok "libheif $LIBHEIF_VER built and installed to $PREFIX"
    fi
fi

# --- 4. verify libheif is discoverable and linkable --------------------------
step "libheif visibility"
pkg-config --exists libheif 2>/dev/null \
    || die "pkg-config cannot find libheif — check $PREFIX/lib/pkgconfig (or LIBHEIF_PATH)"
ok "pkg-config libheif: $(pkg-config --modversion libheif)"
ok "  cflags: $(pkg-config --cflags-only-I libheif)"
ok "  libs:   $(pkg-config --libs-only-L libheif)"
if ! printf 'int main(void){return 0;}\n' | gcc -x c - -lheif -o "$WORK/linktest" > "$WORK/link.log" 2>&1; then
    sed 's/^/    /' "$WORK/link.log"
    die "cannot link -lheif — the library is present but ld cannot resolve it"
fi
ok "link test: -lheif resolves"

# --- 5. build pillow-heif WITH an rpath -------------------------------------
# The rpath is what makes the extension load OUR libheif rather than the system
# one, independent of ld.so.conf ordering. Both exports matter: plain shell
# assignment is not inherited by pip.
step "building pillow-heif $PH_VER (with rpath)"
export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
export LD_RUN_PATH="$PREFIX/lib"
ok "LDFLAGS=$LDFLAGS"
if "$VENV/bin/pip" install --no-cache-dir --force-reinstall --no-deps \
        "pillow-heif==$PH_VER" > "$WORK/ph-install.log" 2>&1; then
    ok "installed"
else
    tail -20 "$WORK/ph-install.log" | sed 's/^/    /'
    die "pillow-heif build failed (see the output above)"
fi

# --- 6. functional verification ---------------------------------------------
step "verification"
SO="$("$PY" - <<'PY' 2>/dev/null
import sysconfig, glob, os
for p in sysconfig.get_paths().values():
    for f in glob.glob(os.path.join(p, "_pillow_heif*.so")):
        print(f); raise SystemExit
PY
)"
if [ -n "$SO" ]; then
    ok "extension: $SO"
    rp="$(readelf -d "$SO" 2>/dev/null | grep -iE 'rpath|runpath' | sed 's/.*\[\(.*\)\]/\1/')"
    if [ -n "$rp" ]; then
        ok "rpath: $rp"
    else
        warn "NO rpath — it may load the wrong libheif"
    fi
    loaded="$(ldd "$SO" 2>/dev/null | awk '/libheif/{print $3}')"
    ok "loads libheif from: ${loaded:-<unresolved>}"
    case "$loaded" in
        "$PREFIX"/*) ok "resolves to our build ($PREFIX)" ;;
        "")          warn "libheif not resolved" ;;
        *)           warn "resolves to $loaded, NOT $PREFIX — version skew likely" ;;
    esac
else
    warn "could not locate the built extension"
fi

if "$PY" - <<'PY'
import pillow_heif
pillow_heif.register_heif_opener()
print("  + pillow_heif", pillow_heif.__version__)
print("  + libheif   ", pillow_heif.libheif_version())
PY
then
    ok "import + register_heif_opener() OK"
else
    die "pillow-heif does not import — see the error above"
fi

printf '\n=== done ===\n'
printf '  pillow-heif %s against libheif %s\n' "$PH_VER" "$LIBHEIF_VER"
printf '  NOTE: light mode has no HEVC *encoder* (x265). Decoding HEIC works;\n'
printf '        writing .heic does not. hermes only decodes.\n'
