#!/bin/bash
# build-tui-bundle.sh — rebuild dist/ui-tui-entry.js from the pinned hermes-agent ref.
#
# Uses esbuild with `process.env.NODE_ENV` defined as "production" and minify
# enabled by default. The upstream build.mjs leaves both dev and production
# React branches in the bundle; defining NODE_ENV removes the dev branch and
# minify cuts the bundle from ~3.8 MB to ~1.3 MB.
#
# Requirements: git, node, npm (Node/npm versions satisfying upstream engines).
#
# Environment:
#   HERMES_SRC        existing hermes-agent checkout (default: shallow clone of pinned ref)
#   HERMES_I386_REF   upstream tag/branch (default: pinned v2026.9.24)
#   TUI_BUNDLE_MODE   production (default -> dist/ui-tui-entry.js) or
#                     development (-> dist/ui-tui-entry.dev.js, unminified dev React)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

for c in git node npm python3; do
    command -v "$c" >/dev/null 2>&1 || hi_die "missing required command: $c"
done

WORK="$(mktemp -d)"
BUILD_TMP=""
cleanup() {
    local rc=$?
    [ -n "${BUILD_TMP:-}" ] && rm -f "$BUILD_TMP"
    if [ "$rc" -eq 0 ]; then rm -rf "$WORK"; else hi_warn "TUI build failed — logs kept in $WORK"; fi
}
trap cleanup EXIT

REF="${HERMES_REF:-$HERMES_I386_REF}"
if [ -n "${HERMES_SRC:-}" ]; then
    SRC="$HERMES_SRC"
    [ -d "$SRC/ui-tui" ] || hi_die "no ui-tui directory in HERMES_SRC=$SRC"
else
    SRC="$WORK/src"
    hi_say "cloning $HERMES_I386_REPO @ $REF"
    git clone --depth 1 --branch "$REF" "$HERMES_I386_REPO" "$SRC" 2>"$WORK/clone.log" \
        || { cat "$WORK/clone.log" >&2; hi_die "clone failed"; }
fi

if git -C "$SRC" rev-parse --is-inside-work-tree >/dev/null 2>&1 && [ "$REF" = "$HERMES_I386_REF" ]; then
    HEAD_FULL="$(git -C "$SRC" rev-parse HEAD 2>/dev/null || true)"
    case "$HEAD_FULL" in
        "$HERMES_I386_COMMIT"*) hi_ok "source HEAD matches pinned ${HERMES_I386_COMMIT:0:12}" ;;
        *)
            if [ "${HERMES_ALLOW_REF_MISMATCH:-0}" = "1" ]; then
                hi_warn "source HEAD ${HEAD_FULL:-unknown} != pinned ${HERMES_I386_COMMIT} (allowed)"
            else
                hi_die "source HEAD ${HEAD_FULL:-unknown} does not match pinned ${HERMES_I386_COMMIT}"
            fi
            ;;
    esac
else
    hi_warn "cannot verify source commit for $SRC"
fi

hi_say "installing ui-tui dependencies"
if [ -f "$SRC/package-lock.json" ]; then
    ( cd "$SRC" && npm ci --workspace ui-tui --no-audit --no-fund ) >"$WORK/npm.log" 2>&1 \
        || { tail -25 "$WORK/npm.log" | sed 's/^/    /'; hi_die "npm ci failed"; }
else
    ( cd "$SRC" && npm install --workspace ui-tui --no-audit --no-fund ) >"$WORK/npm.log" 2>&1 \
        || { tail -25 "$WORK/npm.log" | sed 's/^/    /'; hi_die "npm install failed"; }
fi

MODE="${TUI_BUNDLE_MODE:-production}"
case "$MODE" in
    production) REPO_OUT="$ROOT/dist/ui-tui-entry.js" ;;
    development) REPO_OUT="$ROOT/dist/ui-tui-entry.dev.js" ;;
    *) hi_die "TUI_BUNDLE_MODE must be 'production' or 'development' (got '$MODE')" ;;
esac
hi_say "building $MODE bundle"
BUILD_SRC="$SRC/ui-tui/scripts/build.mjs"
BUILD_TMP="$SRC/ui-tui/scripts/.build-prod.mjs"
[ -f "$BUILD_SRC" ] || hi_die "missing $BUILD_SRC"
python3 - "$BUILD_SRC" "$BUILD_TMP" "$MODE" <<'PY'
import sys
from pathlib import Path
src, dst, mode = sys.argv[1], sys.argv[2], sys.argv[3]
s = Path(src).read_text()
if "'process.env.NODE_ENV'" in s:
    Path(dst).write_text(s)
    raise SystemExit(0)
needle = "  logLevel: 'info'\n"
if mode == "production":
    define = "  define: { 'process.env.NODE_ENV': '\"production\"' },\n"
    minify = "  minify: true,\n"
else:
    define = "  define: { 'process.env.NODE_ENV': '\"development\"' },\n"
    minify = "  minify: false,\n"
replacement = (
    define
    + minify
    + "  legalComments: 'eof',\n"
    + "  logLevel: 'info'\n"
)
if needle not in s:
    raise SystemExit("could not find logLevel in upstream build.mjs")
Path(dst).write_text(s.replace(needle, replacement, 1))
PY
( cd "$SRC/ui-tui" && NODE_ENV=production node scripts/.build-prod.mjs ) >"$WORK/build.log" 2>&1 \
    || { tail -25 "$WORK/build.log" | sed 's/^/    /'; hi_die "esbuild build failed"; }
rm -f "$BUILD_TMP"
BUILD_TMP=""

OUT="$SRC/ui-tui/dist/entry.js"
[ -s "$OUT" ] || hi_die "build produced no $OUT"
cp "$OUT" "$REPO_OUT"
chmod 644 "$REPO_OUT"
hi_ok "wrote ${REPO_OUT#$ROOT/} ($(stat -c %s "$REPO_OUT") bytes)"
hi_update_dist_sums "$ROOT/dist"
hi_warn "remember to refresh dist/NOTICE-ui-tui.txt if dependencies changed"
