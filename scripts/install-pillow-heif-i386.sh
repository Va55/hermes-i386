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

hi_require_i386_host || hi_die "host is not 32-bit x86 (set HERMES_I386_ALLOW_NON_I386=1 to override)"

[ -n "$VENV" ] || VENV="$HOME/hermes-agent/venv"
PY="$VENV/bin/python"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"

step() { printf '\n=== %s ===\n' "$*"; }
ok()   { printf '  + %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*" >&2; }
die()  { printf '\n  FATAL: %s\n' "$*" >&2; exit 1; }

# scratch dir (no predictable /tmp paths); keep logs when the install fails
WORK="$(mktemp -d)"
cleanup_work() {
    local rc=$?
    if [ "$rc" -eq 0 ]; then
        rm -rf "$WORK"
    elif [ -d "$WORK" ]; then
        warn "pillow-heif install failed — logs kept in $WORK"
    fi
}
trap cleanup_work EXIT

# can the current user create/write inside a path (walking up to an existing ancestor)?
can_write_path() {
    local p="$1"
    while [ ! -e "$p" ] && [ "$p" != "/" ]; do p="$(dirname "$p")"; done
    [ -w "$p" ]
}

# run a command as root only when needed; user-writable --prefix needs no sudo
as_root() {
    if [ "$(id -u)" = "0" ]; then
        "$@"
    elif can_write_path "$PREFIX/lib"; then
        "$@"
    elif sudo -n true 2>/dev/null; then
        sudo -n "$@"
    else
        die "need root (or passwordless sudo) for: $*"
    fi
}

# System-installed libheif files must not stay owned by the invoking user.
fix_libheif_ownership() {
    local f
    [ "$(id -u)" = "0" ] || [ "$PREFIX" = "/usr/local" ] || return 0
    for f in "$PREFIX/lib"/libheif.so* "$PREFIX/lib/pkgconfig/libheif.pc"; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        as_root chown -h root:root "$f" || warn "could not chown $f to root:root"
    done
    if [ -d "$PREFIX/include/libheif" ]; then
        as_root chown -R root:root "$PREFIX/include/libheif" \
            || warn "could not chown $PREFIX/include/libheif to root:root"
    fi
}

# Point the installed pkg-config file at the final --prefix (CMake staging
# always installs into a temp directory, and the cached .pc assumes /usr/local).
rewrite_libheif_pc() {
    local pc="$PREFIX/lib/pkgconfig/libheif.pc" esc
    [ -f "$pc" ] || return 0
    esc="$(printf '%s' "$PREFIX" | sed 's/[\\&|]/\\\\&/g')"
    as_root sed -i "s|^prefix=.*|prefix=$esc|" "$pc"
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
for t in cmake pkg-config make gcc python3; do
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
has_libde265_runtime() {
    if command -v ldconfig >/dev/null 2>&1 && ldconfig -p 2>/dev/null | grep -q 'libde265\.so'; then
        return 0
    fi
    find /lib /usr/lib -maxdepth 4 -name 'libde265.so*' 2>/dev/null | grep -q . && return 0
    return 1
}
libde265_rt=0
has_libde265_runtime && libde265_rt=1
[ "$missing" -eq 0 ] || die "install the missing build tools first (cmake pkg-config make gcc python3)"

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
        if [ "$libde265_rt" -eq 0 ]; then
            die "the prebuilt libheif needs libde265.so.0 at runtime, but it is not installed — install libde265 (e.g. libde265-dev / libde265-0) or pass --no-cache to build libde265 from source"
        fi
        ok "cache: $CACHE ($(stat -c %s "$CACHE") bytes)"
        hi_verify_sha256 "$CACHE" "$HERE/../dist/SHA256SUMS" || die "libheif cache failed checksum verification (pass --no-cache to build from source)"
        tar xzf "$CACHE" -C "$WORK" || die "could not extract $CACHE"
        SRC="$WORK/libheif-${LIBHEIF_VER}-i386"
        [ -d "$SRC/lib" ] || die "unexpected cache layout"
        as_root mkdir -p "$PREFIX/lib" "$PREFIX/include"
        as_root cp -a "$SRC/lib/." "$PREFIX/lib/"
        as_root cp -a "$SRC/include/." "$PREFIX/include/"
        fix_libheif_ownership
        rewrite_libheif_pc
        ok "pkg-config prefix -> $PREFIX"
        as_root ldconfig 2>/dev/null || true
        # the tarball used to contain dangling symlinks; refuse to continue if so
        if [ ! -e "$PREFIX/lib/libheif.so" ]; then
            die "$PREFIX/lib/libheif.so does not resolve (broken symlink in cache tarball)"
        fi
        ok "installed from cache"
    else
        step "building libheif $LIBHEIF_VER from source"
        warn "this is the slow part: ~10-15 min on a Core Duo (parallel make uses nproc)"
        [ -f "$CACHE" ] && warn "cache exists but --no-cache was given; using source build"

        src_sha="${LIBHEIF_SHA256:-}"
        if [ -z "$src_sha" ] && [ "$LIBHEIF_VER" = "1.23.0" ]; then
            src_sha="50ea4fbd1e19c7b8820271d6d0c73f2623fec5d659ce9fae57e48dbeb94fab9a"
        fi
        if [ -z "$src_sha" ]; then
            die "no pinned source SHA256 for libheif $LIBHEIF_VER — set LIBHEIF_SHA256=<sha256>"
        fi
        printf '%s' "$src_sha" | grep -Eq '^[0-9a-f]{64}$' \
            || die "LIBHEIF_SHA256 must be 64 lowercase hex characters"

        # Prefer the source archive shipped inside the checksummed cache tarball.
        mkdir -p "$WORK/dl"
        src_archive="$WORK/dl/libheif-src.tar.gz"
        if [ -f "$CACHE" ]; then
            hi_verify_sha256 "$CACHE" "$HERE/../dist/SHA256SUMS" \
                || die "libheif cache failed checksum verification"
            tar xzf "$CACHE" -C "$WORK" \
                "libheif-${LIBHEIF_VER}-i386/SOURCES/libheif-v${LIBHEIF_VER}-source.tar.gz" \
                2>/dev/null || true
            embedded="$WORK/libheif-${LIBHEIF_VER}-i386/SOURCES/libheif-v${LIBHEIF_VER}-source.tar.gz"
            [ -f "$embedded" ] && cp "$embedded" "$src_archive"
        fi
        if [ ! -f "$src_archive" ]; then
            url="https://github.com/strukturag/libheif/archive/refs/tags/v${LIBHEIF_VER}.tar.gz"
            if command -v curl >/dev/null 2>&1; then
                curl -fsSL --retry 3 -o "$src_archive" "$url" || die "could not download libheif $LIBHEIF_VER source"
            else
                wget -q -O "$src_archive" "$url" || die "could not download libheif $LIBHEIF_VER source"
            fi
        fi
        printf '%s  %s\n' "$src_sha" "$src_archive" | sha256sum -c - \
            || die "libheif $LIBHEIF_VER source failed SHA256 verification"

        pkg-config --exists libde265 2>/dev/null \
            || die "libde265 development files not found — install libde265-dev before building libheif from source"

        mkdir -p "$WORK/heif-src" "$WORK/heif-build" "$WORK/inst"
        tar xzf "$src_archive" -C "$WORK/heif-src" --strip-components=1 \
            || die "could not extract libheif source"
        cmake -S "$WORK/heif-src" -B "$WORK/heif-build" \
            -DCMAKE_BUILD_TYPE=Release \
            -DCMAKE_INSTALL_PREFIX="$WORK/inst" \
            -DCMAKE_INSTALL_LIBDIR=lib \
            -DWITH_OPENJPH_DECODER=OFF -DWITH_OPENJPH_ENCODER=OFF \
            -DWITH_OpenH264_DECODER=OFF -DWITH_OpenH264_ENCODER=OFF \
            -DWITH_HEADER_COMPRESSION=OFF \
            -DWITH_LIBDE265=ON -DWITH_LIBDE265_PLUGIN=OFF \
            -DWITH_X265=OFF -DWITH_X265_PLUGIN=OFF \
            -DWITH_AOM_DECODER=OFF -DWITH_AOM_DECODER_PLUGIN=OFF \
            -DWITH_AOM_ENCODER=OFF -DWITH_AOM_ENCODER_PLUGIN=OFF \
            -DWITH_RAV1E=OFF -DWITH_RAV1E_PLUGIN=OFF \
            -DWITH_DAV1D=OFF -DWITH_DAV1D_PLUGIN=OFF \
            -DWITH_SvtEnc=OFF -DWITH_SvtEnc_PLUGIN=OFF \
            -DWITH_KVAZAAR=OFF -DWITH_KVAZAAR_PLUGIN=OFF \
            -DWITH_JPEG_DECODER=OFF -DWITH_JPEG_ENCODER=OFF \
            -DWITH_OpenJPEG_DECODER=OFF -DWITH_OpenJPEG_ENCODER=OFF \
            -DENABLE_PLUGIN_LOADING=OFF -DWITH_LIBSHARPYUV=OFF \
            -DWITH_EXAMPLES=OFF -DWITH_EXAMPLE_HEIF_VIEW=OFF \
            -DWITH_GDK_PIXBUF=OFF -DBUILD_TESTING=OFF \
            > "$WORK/configure.log" 2>&1 \
            || { tail -20 "$WORK/configure.log" | sed 's/^/    /'; die "libheif cmake configure failed"; }
        cmake --build "$WORK/heif-build" -j"$(nproc 2>/dev/null || echo 2)" \
            > "$WORK/build.log" 2>&1 \
            || { tail -20 "$WORK/build.log" | sed 's/^/    /'; die "libheif build failed"; }
        cmake --install "$WORK/heif-build" --prefix "$WORK/inst" \
            >> "$WORK/build.log" 2>&1 \
            || { tail -20 "$WORK/build.log" | sed 's/^/    /'; die "libheif install to staging failed"; }
        [ -f "$WORK/inst/lib/libheif.so" ] || die "build produced no libheif in $WORK/inst/lib"
        as_root mkdir -p "$PREFIX/lib" "$PREFIX/include"
        as_root cp -a "$WORK/inst/lib/." "$PREFIX/lib/"
        as_root cp -a "$WORK/inst/include/." "$PREFIX/include/"
        rewrite_libheif_pc
        fix_libheif_ownership
        as_root ldconfig 2>/dev/null || true
        ok "libheif $LIBHEIF_VER built from verified source and installed to $PREFIX"

    fi
fi

# --- 4. verify libheif is discoverable and linkable --------------------------
step "libheif visibility"
pkg-config --exists libheif 2>/dev/null \
    || die "pkg-config cannot find libheif — check $PREFIX/lib/pkgconfig (or LIBHEIF_PATH)"
ok "pkg-config libheif: $(pkg-config --modversion libheif)"
LIBHEIF_PREFIX="$(pkg-config --variable=prefix libheif 2>/dev/null || true)"
[ -n "$LIBHEIF_PREFIX" ] || LIBHEIF_PREFIX="$PREFIX"
# Repair ownership if an older kit installed these files as the invoking user.
fix_libheif_ownership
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
export LDFLAGS="-L$LIBHEIF_PREFIX/lib -Wl,-rpath,$LIBHEIF_PREFIX/lib"
export LD_RUN_PATH="$LIBHEIF_PREFIX/lib"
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
        "$LIBHEIF_PREFIX"/*) ok "resolves to $LIBHEIF_PREFIX" ;;
        "")          warn "libheif not resolved" ;;
        *)           warn "resolves to $loaded, NOT $LIBHEIF_PREFIX — version skew likely" ;;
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

ACTUAL_LIBHEIF="$("$PY" -c 'import pillow_heif; print(pillow_heif.libheif_version())' 2>/dev/null || echo "$LIBHEIF_VER")"
printf '\n=== done ===\n'
printf '  pillow-heif %s against libheif %s\n' "$PH_VER" "$ACTUAL_LIBHEIF"
printf '  NOTE: light mode has no HEVC *encoder* (x265). Decoding HEIC works;\n'
printf '        writing .heic does not. hermes only decodes.\n'
