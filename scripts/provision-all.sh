#!/bin/bash
# provision-all.sh — one-shot setup: verify artifacts, install Node, provision hermes, verify.
#
#   bash scripts/provision-all.sh [options]
#
# Options:
#   --skip-node        do not (re)install Node
#   --prefix DIR       Node install location        (default: $HOME/node22)
#   --src DIR          hermes-agent checkout        (default: $HOME/hermes-agent)
#   --ref REF          hermes-agent tag/commit      (default: pinned v2026.9.24)
#   --tarball FILE     Node artifact                (default: dist/nodeNN-i386.tar.gz)
#   --no-verify        skip the final verification
#   -h, --help         this message
#
# Idempotent: safe to re-run.
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
. "$HERE/lib.sh"

hi_detect_platform

SKIP_NODE=0
DO_VERIFY=1
PREFIX="${PREFIX:-$HOME/node22}"
SRC="${HERMES_SRC:-$HOME/hermes-agent}"
REF="${HERMES_REF:-$HERMES_I386_REF}"
TARBALL="${TARBALL:-}"

usage() { sed -n '2,17p' "$HERE/provision-all.sh" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
    case "$1" in
        --skip-node) SKIP_NODE=1; shift ;;
        --no-verify) DO_VERIFY=0; shift ;;
        --prefix)    PREFIX="${2:?--prefix needs a directory}"; shift 2 ;;
        --src)       SRC="${2:?--src needs a directory}"; shift 2 ;;
        --ref)       REF="${2:?--ref needs a ref}"; shift 2 ;;
        --tarball)   TARBALL="${2:?--tarball needs a file}"; shift 2 ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

while [ "${#PREFIX}" -gt 1 ] && [ "${PREFIX%/}" != "$PREFIX" ]; do PREFIX="${PREFIX%/}"; done
while [ "${#SRC}" -gt 1 ] && [ "${SRC%/}" != "$SRC" ]; do SRC="${SRC%/}"; done
hi_require_i386_host || hi_die "host is not 32-bit x86 (set HERMES_I386_ALLOW_NON_I386=1 to override)"
hi_validate_destructive_path "$PREFIX" PREFIX || hi_die "refusing unsafe PREFIX '$PREFIX'"
hi_validate_destructive_path "$SRC" HERMES_SRC || hi_die "refusing unsafe HERMES_SRC '$SRC'"

# locate the artifact if not given
if [ -z "$TARBALL" ]; then
    for c in "$ROOT/dist"/node*-i386.tar.gz "$ROOT/dist"/node2*.tar.gz; do
        [ -f "$c" ] && TARBALL="$c" && break
    done
fi

step() { printf '\n\033[1m>>> %s\033[0m\n' "$*"; }
die()  { printf '\n[FAILED] %s\n' "$*" >&2; exit 1; }

printf 'hermes-i386 — one-shot provisioning\n'
printf '  platform    : %s / %s\n' "$DISTRO" "$LIBC"
printf '  node prefix : %s\n' "$PREFIX"
printf '  hermes src  : %s\n' "$SRC"
printf '  hermes ref  : %s\n' "$REF"
printf '  artifact    : %s\n' "${TARBALL:-(none)}"

# --- 0. artifact checksums ---------------------------------------------------
if [ -f "$ROOT/dist/SHA256SUMS" ]; then
    step "0/3 artifact checksums"
    hi_verify_dist "$ROOT/dist" || die "dist/SHA256SUMS verification failed"
else
    die "missing $ROOT/dist/SHA256SUMS — refusing to install unverified artifacts"
fi

# --- 1. node ----------------------------------------------------------------
if [ "$SKIP_NODE" -eq 1 ]; then
    step "1/3 node (skipped)"
elif [ "$LIBC" = "musl" ]; then
    # the prebuilt Node is glibc-only — on musl use the distribution's node
    if command -v node >/dev/null 2>&1 && [ "$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)" -ge 20 ]; then
        step "1/3 node: using system node $(node --version) (musl; prebuilt dist/ node is glibc-only)"
    else
        die "on musl the prebuilt Node cannot run — install node first: sudo apk add --no-cache nodejs"
    fi
elif [ -x "$PREFIX/bin/node" ] && \
     "$PREFIX/bin/node" -e 'const [a,b]=process.versions.node.split(".").map(Number);
                            process.exit((a>22||(a===22&&b>=22))?0:1)' 2>/dev/null; then
    step "1/3 node already satisfies the engines floor ($("$PREFIX/bin/node" --version))"
else
    step "1/3 installing Node for i386"
    [ -n "$TARBALL" ] && [ -f "$TARBALL" ] || die "no Node tarball found in $ROOT/dist"
    bash "$HERE/install-node-i386.sh" "$TARBALL" "$PREFIX" || die "node install failed"
fi

# --- 2. hermes --------------------------------------------------------------
step "2/3 provisioning hermes-agent"
if [ -x "$PREFIX/bin/node" ] && hi_node_runtime_ok "$PREFIX/bin/node"; then
    export PATH="$PREFIX/bin:$PATH"
fi
PREFIX="$PREFIX" HERMES_SRC="$SRC" HERMES_REF="$REF" \
    bash "$HERE/provision-hermes-i386.sh" || die "provisioning failed"

# --- 3. verify --------------------------------------------------------------
if [ "$DO_VERIFY" -eq 1 ]; then
    step "3/3 verifying"
    bash "$HERE/verify-i386.sh" "$SRC" "$PREFIX"
    rc=$?
else
    step "3/3 verify (skipped)"
    rc=0
fi

printf '\n\033[1m>>> done\033[0m\n'
if [ "$rc" -eq 0 ]; then
    cat <<EOF
  Launch:   ~/hermes-tui        (or add the venv bin to PATH and run: hermes --tui)
  Expect ~25 s to the first prompt on a slow CPU while the tool-registry
  capability probes run; the banner shows '0 tools · 0 skills' until they
  finish, then updates to the real counts.
EOF
else
    printf '  Verification reported failures — see the [!!] lines above.\n' >&2
fi
exit "$rc"
