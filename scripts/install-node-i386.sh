#!/bin/bash
# install-node-i386.sh — install the prebuilt i386 Node (Debian/glibc) on a target.
#
#   bash install-node-i386.sh [OPTIONS] [TARBALL] [PREFIX]
#
# Options:
#   --link        symlink node/npm/npx/corepack into /usr/local/bin (OPT-IN;
#                 the links point into user-writable PREFIX — prefer PATH)
#   --no-link     never touch /usr/local/bin (default)
#   --system      install root-owned into /opt/node<MAJOR> and link
#                 /usr/local/bin/* (run with sudo; implies --link)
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

DO_LINK="0"
DO_CHECKSUM=1
DO_SYSTEM=0
TARBALL=""
PREFIX=""
PREFIX_SET=0

while [ $# -gt 0 ]; do
    case "$1" in
        --link)        DO_LINK=1; shift ;;
        --no-link)     DO_LINK=0; shift ;;
        --no-checksum) DO_CHECKSUM=0; shift ;;
        --system)      DO_SYSTEM=1; shift ;;
        -h|--help)     sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*)            echo "unknown option: $1" >&2; exit 2 ;;
        *)
            if [ -z "$TARBALL" ]; then TARBALL="$1"
            elif [ -z "$PREFIX" ]; then PREFIX="$1"; PREFIX_SET=1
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
if [ "$DO_SYSTEM" = "1" ]; then
    [ "$PREFIX_SET" = "0" ] || { echo "error: --system cannot be combined with an explicit PREFIX" >&2; exit 2; }
    [ "$(id -u)" = "0" ] || { echo "error: --system installs root-owned files in /opt and /usr/local/bin; run with sudo" >&2; exit 2; }
    base="$(basename "$TARBALL")"
    sys_major="$(echo "${base#node}" | cut -d. -f1)"
    case "$sys_major" in ''|*[!0-9]*) echo "error: cannot derive Node major from tarball name '$base'" >&2; exit 2 ;; esac
    PREFIX="/opt/node${sys_major}"
    DO_LINK=1
elif [ -z "$PREFIX" ]; then
    base="$(basename "$TARBALL")"            # node22.22.0-i386.tar.gz
    PREFIX="$HOME/node$(echo "${base#node}" | cut -d. -f1)"   # -> $HOME/node22
fi

while [ "${#PREFIX}" -gt 1 ] && [ "${PREFIX%/}" != "$PREFIX" ]; do PREFIX="${PREFIX%/}"; done
hi_require_i386_host || hi_die "host is not 32-bit x86 (set HERMES_I386_ALLOW_NON_I386=1 to override)"
hi_validate_destructive_path "$PREFIX" PREFIX || hi_die "refusing unsafe PREFIX '$PREFIX'"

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
        hi_verify_sha256 "$TARBALL" "$sums" || hi_die "refusing to install a tarball that fails its checksum (use --no-checksum to explicitly override)"
    else
        hi_die "no SHA256SUMS found — refusing to install an unverified tarball (use --no-checksum to explicitly override)"
    fi
fi

# --- extract -------------------------------------------------------------------
TMP="$(mktemp -d)"
STAGE=""
BACKUP=""
cleanup_tmp() {
    rm -rf "$TMP" "${STAGE:-}"
}
trap cleanup_tmp EXIT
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

PARENT="$(dirname "$PREFIX")"
mkdir -p "$PARENT" || hi_die "cannot create parent directory $PARENT"
STAGE="$(mktemp -d "$PARENT/.node-stage.XXXXXX")" || hi_die "cannot create staging directory in $PARENT"
cp -a "$SRC"/. "$STAGE"/ || hi_die "could not copy into staging directory $STAGE"
if [ "$DO_SYSTEM" = "1" ]; then chown -R 0:0 "$STAGE" || hi_die "could not chown staging directory"; fi
chmod +x "$STAGE/bin/node" "$STAGE"/bin/* 2>/dev/null || true
hi_node_runtime_ok "$STAGE/bin/node" || hi_die "staged node does not run on this host (existing $PREFIX left untouched)"

if [ -e "$PREFIX" ] || [ -L "$PREFIX" ]; then
    BACKUP="$(mktemp -d "$PARENT/.node-backup.XXXXXX")" || hi_die "cannot create backup directory in $PARENT"
    rmdir "$BACKUP" || true
    mv "$PREFIX" "$BACKUP" || hi_die "could not move existing $PREFIX aside"
fi
if ! mv "$STAGE" "$PREFIX"; then
    [ -n "$BACKUP" ] && mv "$BACKUP" "$PREFIX" 2>/dev/null || true
    hi_die "could not move staged node into $PREFIX"
fi
STAGE=""
if [ -n "$BACKUP" ]; then rm -rf "$BACKUP" || true; BACKUP=""; fi

NODE_BIN="$PREFIX/bin/node"

echo "--- installed ---"
hi_node_runtime_ok "$NODE_BIN" || hi_die "installed node does not run on this host"
"$NODE_BIN" --version | sed 's/^/    node: /'
echo "    arch: $("$NODE_BIN" -p 'process.arch + " / " + process.platform' 2>/dev/null)"

# --- link into PATH ------------------------------------------------------------
echo
if [ "$DO_LINK" = "0" ] && [ "${HERMES_I386_ALLOW_SUDO_LINK:-0}" = "1" ]; then
    DO_LINK="auto"
fi
if [ "$DO_LINK" = "0" ]; then
    echo "--- /usr/local/bin untouched (default); add PATH instead: ---"
    echo "    export PATH=\"$PREFIX/bin:\$PATH\""
    echo "    (or pass --link / set HERMES_I386_ALLOW_SUDO_LINK=1 to link into /usr/local/bin)"
elif [ "$DO_LINK" = "auto" ] && [ "$PREFIX" != "$DEFAULT_PREFIX" ]; then
    echo "--- custom prefix: /usr/local/bin untouched; add this to your shell profile ---"
    echo "    export PATH=\"$PREFIX/bin:\$PATH\""
elif [ "$(id -u)" = "0" ] || sudo -n true 2>/dev/null; then
    link_failed=0
    for b in node npm npx corepack; do
        [ -e "$PREFIX/bin/$b" ] || continue
        hi_link_usr_local "$PREFIX/bin/$b" "$b" || link_failed=1
    done
    if [ "$link_failed" -eq 0 ]; then
        echo "--- linked into /usr/local/bin (apt binaries untouched) ---"
        echo "    node -> /usr/local/bin/node ($("$NODE_BIN" --version 2>/dev/null))"
        echo "    npm  -> /usr/local/bin/npm  ($(PATH="$PREFIX/bin:$PATH" "$PREFIX/bin/npm" --version 2>/dev/null))"
    else
        hi_warn "some /usr/local/bin links were not created (see warnings above)"
    fi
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
