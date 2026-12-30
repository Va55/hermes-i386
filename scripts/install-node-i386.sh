#!/bin/bash
# install-node-i386.sh — install the prebuilt i386 Node (Debian/glibc) on a target.
#
#   bash install-node-i386.sh [OPTIONS] [TARBALL] [PREFIX]
#
# Options:
#   --link        symlink node/npm/npx/corepack into /usr/local/bin (default
#                 when passwordless sudo is available AND PREFIX is the default
#                 $HOME/node22; custom prefixes are never linked)
#   --no-link     never touch /usr/local/bin (use for throwaway prefixes/tests)
#   --no-checksum skip the dist/SHA256SUMS verification (not recommended)
#   -h, --help    this message
#
# Defaults: TARBALL=../dist/node22.22.0-i386.tar.gz, PREFIX=$HOME/node22
#
# The prebuilt Node in dist/ is **glibc-linked** (interpreter /lib/ld-linux.so.2).
# It does NOT run on Alpine/musl; on musl this script refuses with instructions
# instead of half-installing a binary that cannot execute.
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib.sh"

hi_detect_platform

DO_LINK="auto"
DO_CHECKSUM=1
TARBALL=""
PREFIX=""

while [ $# -gt 0 ]; do
    case "$1" in
        --link)        DO_LINK=1; shift ;;
        --no-link)     DO_LINK=0; shift ;;
        --no-checksum) DO_CHECKSUM=0; shift ;;
        -h|--help)     sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*)            echo "unknown option: $1" >&2; exit 2 ;;
        *)
            if [ -z "$TARBALL" ]; then TARBALL="$1"
            elif [ -z "$PREFIX" ]; then PREFIX="$1"
            else echo "unexpected argument: $1" >&2; exit 2; fi
            shift ;;
    esac
done

# find a tarball if not given
if [ -z "$TARBALL" ]; then
    for c in "$HERE/../dist"/node*-i386.tar.gz ./node*-i386.tar.gz; do
        [ -f "$c" ] && TARBALL="$c" && break
    done
fi
[ -n "$TARBALL" ] && [ -f "$TARBALL" ] || {
    echo "error: no tarball found. Pass one explicitly." >&2
    echo "usage: $0 [--link|--no-link] [tarball] [prefix]" >&2
    exit 1
}

# derive a prefix from the tarball name if not given
DEFAULT_PREFIX="$HOME/node22"
if [ -z "$PREFIX" ]; then
    base="$(basename "$TARBALL")"            # node22.22.0-i386.tar.gz
    PREFIX="$HOME/node$(echo "${base#node}" | cut -d. -f1)"   # -> $HOME/node22
fi

echo "=== install-node-i386 ==="
echo "    platform: ${DISTRO} / ${LIBC}"
echo "    tarball : $TARBALL"
echo "    prefix  : $PREFIX"
echo

# --- musl: the prebuilt artifact is glibc-only --------------------------------
if [ "$LIBC" = "musl" ]; then
    cat >&2 <<EOF
FATAL: this system is musl (Alpine), but the prebuilt Node in dist/ is
       glibc-linked (interpreter /lib/ld-linux.so.2) and cannot run here.

Use the distribution's musl-linked Node instead:
    sudo apk add --no-cache nodejs
(Alpine 3.25 ships Node 26, Alpine 3.24 Node 24 — both satisfy the pinned
 hermes-agent engines.node "^22.22.0 || ^24.11.0 || >=26.0.0".)

Then run provision-hermes-i386.sh (or scripts/provision-all.sh --skip-node) with
node on PATH. To build a musl Node from source instead, see
scripts/build-node-i386.sh and docs/BUILD-NOTES.md.
EOF
    exit 1
fi

# --- checksum -----------------------------------------------------------------
if [ "$DO_CHECKSUM" -eq 1 ]; then
    sums=""
    for c in "$(dirname "$TARBALL")/SHA256SUMS" "$HERE/../dist/SHA256SUMS"; do
        [ -f "$c" ] && sums="$c" && break
    done
    if [ -n "$sums" ]; then
        hi_verify_sha256 "$TARBALL" "$sums" || hi_die "refusing to install a tarball that fails its checksum (use --no-checksum to override)"
    else
        hi_warn "no SHA256SUMS found — installing without checksum verification"
    fi
fi

# --- extract -------------------------------------------------------------------
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
tar xzf "$TARBALL" -C "$TMP" || hi_die "could not extract $TARBALL"

# the archive may contain node22/ or the files directly
SRC="$TMP"
if [ -d "$TMP/node22" ]; then
    SRC="$TMP/node22"
else
    for d in "$TMP"/node2*; do
        [ -d "$d" ] && SRC="$d" && break
    done
fi
[ -x "$SRC/bin/node" ] || hi_die "no bin/node in tarball"

rm -rf "$PREFIX"
mkdir -p "$PREFIX"
cp -a "$SRC"/. "$PREFIX"/ || hi_die "could not copy into $PREFIX"

NODE_BIN="$PREFIX/bin/node"
chmod +x "$NODE_BIN" "$PREFIX"/bin/* 2>/dev/null || true

echo "--- installed ---"
hi_node_runtime_ok "$NODE_BIN" || hi_die "installed node does not run on this host"
"$NODE_BIN" --version | sed 's/^/    node: /'
echo "    arch: $("$NODE_BIN" -p 'process.arch + " / " + process.platform' 2>/dev/null)"

# --- link into PATH ------------------------------------------------------------
echo
if [ "$DO_LINK" = "0" ]; then
    echo "--- --no-link: /usr/local/bin untouched ---"
elif [ "$DO_LINK" = "auto" ] && [ "$PREFIX" != "$DEFAULT_PREFIX" ]; then
    echo "--- custom prefix: /usr/local/bin untouched; add this to your shell profile ---"
    echo "    export PATH=\"$PREFIX/bin:\$PATH\""
elif sudo -n true 2>/dev/null; then
    for b in node npm npx corepack; do
        [ -e "$PREFIX/bin/$b" ] && sudo -n ln -sf "$PREFIX/bin/$b" "/usr/local/bin/$b"
    done
    echo "--- linked into /usr/local/bin (apt binaries untouched) ---"
    echo "    node -> /usr/local/bin/node ($("$NODE_BIN" --version 2>/dev/null))"
    echo "    npm  -> /usr/local/bin/npm  ($(PATH="$PREFIX/bin:$PATH" "$PREFIX/bin/npm" --version 2>/dev/null))"
else
    echo "--- no passwordless sudo; add this to your shell profile ---"
    echo "    export PATH=\"$PREFIX/bin:\$PATH\""
fi

# --- sanity: the whole point ----------------------------------------------------
echo
echo "--- capability checks ---"
"$NODE_BIN" -e 'new RegExp("\\p{RGI_Emoji}","v"); console.log("    v-flag regex    : SUPPORTED")' 2>&1 | tail -1
"$NODE_BIN" -e 'const v=process.versions.node.split(".");
const maj=+v[0], min=+v[1];
console.log("    engines ^22.22.0:", maj>22||(maj===22&&min>=22) ? "SATISFIED" : "not satisfied ("+maj+"."+min+")");'
"$NODE_BIN" -e 'console.log("    heap limit      :", (require("v8").getHeapStatistics().heap_size_limit/1048576).toFixed(0), "MB")'
echo
echo "=== done ==="
