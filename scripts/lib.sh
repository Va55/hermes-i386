#!/bin/bash
# lib.sh — shared helpers for the hermes-i386 scripts. Source this file.
#
# shellcheck shell=bash

# --- pinned upstream ---------------------------------------------------------
# Upstream ref this kit is developed and verified against.
#
#   v2026.9.24 = "chore: release v0.21.5 (2026.9.24)"
#
# It is the last upstream release that still supports i386 end to end:
#   * package.json engines.node "^22.22.0 || ^24.11.0 || >=26.0.0"
#   * npm workspaces (not pnpm-only); ui-tui/dist/entry.js + hermes_cli/tui_dist/entry.js
#     are honoured as prebuilt bundles, so the TUI runs without npm at all
#   * hermes_cli/main_tui_launch.py:_resolve_tui_heap_mb() matches the heap-clamp patch
#
# Newer upstream (2026-12+) drops i386: hermes_cli/pm/store.py:current_target()
# raises RuntimeError("unsupported architecture: i686"), package.json requires
# Node >= 26 and refuses npm in favour of pnpm. Do not bump this without porting
# those changes (see docs/FINDINGS.md §10).
HERMES_I386_REF="${HERMES_I386_REF:-v2026.9.24}"
HERMES_I386_REPO="${HERMES_I386_REPO:-https://github.com/NousResearch/hermes-agent.git}"

# --- output ------------------------------------------------------------------
hi_say()  { printf '\n=== %s ===\n' "$*"; }
hi_ok()   { printf '  + %s\n' "$*"; }
hi_warn() { printf '  ! %s\n' "$*" >&2; }
hi_die()  { printf '\n  FATAL: %s\n' "$*" >&2; exit 1; }

# --- platform ----------------------------------------------------------------
# Sets DISTRO (alpine|debian|unknown) and LIBC (musl|glibc).
#
# NOTE: never write `ldd --version | grep -qi musl`. `grep -q` exits at the first
# match, SIGPIPEs ldd, and under `set -o pipefail` the pipeline then reports
# failure — which silently left LIBC="glibc" on every Alpine box. The musl
# loader file is the primary signal; the ldd grep is the fallback (and it reads
# the whole stream, so pipefail cannot bite).
hi_detect_platform() {
    DISTRO="unknown"
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        case "${ID:-}" in
            alpine) DISTRO="alpine" ;;
            debian|ubuntu|raspbian) DISTRO="debian" ;;
        esac
    fi
    LIBC="glibc"
    if ls /lib/ld-musl-*.so.1 >/dev/null 2>&1; then
        LIBC="musl"
    elif command -v ldd >/dev/null 2>&1; then
        if ldd --version 2>&1 | grep -i musl >/dev/null; then
            LIBC="musl"
        fi
    fi
    export DISTRO LIBC
}

# Exit 0 when <node-binary> can actually load on this host. On musl a
# glibc-linked binary (PT_INTERP /lib/ld-linux.so.2) cannot run.
hi_node_runtime_ok() {
    local bin="$1"
    [ -x "$bin" ] || return 1
    if [ "${LIBC:-glibc}" = "musl" ] && grep -aq 'ld-linux\.so' "$bin" 2>/dev/null; then
        return 1
    fi
    "$bin" --version >/dev/null 2>&1
}

# --- checksums ---------------------------------------------------------------
hi_sha256_of() {  # <file>
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        return 1
    fi
}

# Verify <file> against the SHA256SUMS next to it (or $2). Returns 1 on mismatch.
hi_verify_sha256() {
    local f="$1" sums="${2:-$(dirname "$1")/SHA256SUMS}"
    local base want have
    base="$(basename "$f")"
    [ -f "$f" ] || { hi_warn "cannot checksum missing file $f"; return 1; }
    if [ ! -f "$sums" ]; then
        hi_warn "no $(basename "$sums") next to $base — skipping checksum check"
        return 0
    fi
    want="$(awk -v b="$base" '$2 == b || $2 == ("*" b) { print $1; exit }' "$sums")"
    if [ -z "$want" ]; then
        hi_warn "no SHA256SUMS entry for $base — skipping checksum check"
        return 0
    fi
    have="$(hi_sha256_of "$f")" || { hi_warn "no sha256sum/shasum — skipping checksum check"; return 0; }
    if [ "$have" != "$want" ]; then
        hi_warn "checksum mismatch for $base"
        hi_warn "  want: $want"
        hi_warn "  got : $have"
        return 1
    fi
    hi_ok "sha256 $base OK"
    return 0
}

# --- disk --------------------------------------------------------------------
hi_free_mb() {  # <dir>
    df -Pm "$1" 2>/dev/null | awk 'NR==2 { print $4 }'
}

hi_require_free_mb() {  # <dir> <mb> <why>
    local dir="$1" need="$2" why="${3:-}"
    local have
    have="$(hi_free_mb "$dir")"
    [ -n "$have" ] || return 0
    if [ "$have" -lt "$need" ]; then
        hi_warn "only ${have} MB free on $dir, need ~${need} MB${why:+ ($why)}"
        return 1
    fi
    hi_ok "${have} MB free on $dir (need ~${need} MB)"
    return 0
}

# --- version matching --------------------------------------------------------
# hi_version_satisfies <version> <range>: exit 0 when satisfied (or unparseable).
# Supports `||`, comparators, `^x.y.z` and `>=x.y.z,<a.b.c`.
hi_version_satisfies() {
    case "${2:-}" in
        *[A-Za-z\ ]*[A-Za-z]*)
            # non-semver range (e.g. "npm is refused here: ..."): cannot judge
            [ "${2#*\"}" != "$2" ] && return 0
            ;;
    esac
    python3 - "$1" "$2" <<'PY'
import re, sys

def parse(v):
    nums = [int(n) for n in re.findall(r"\d+", v)]
    while len(nums) < 3:
        nums.append(0)
    return tuple(nums[:3])

def term_ok(v, term):
    term = term.strip()
    if not term or term == "*":
        return True
    m = re.match(r"^(>=|<=|>|<|=|\^|~)?\s*v?([0-9]+(?:\.[0-9]+|\.x|\.\*)*)$", term)
    if not m:
        return True  # unparseable term: do not block the install
    op, raw = (m.group(1) or "="), m.group(2)
    if "x" in raw or "*" in raw:
        parts = [int(x) for x in raw.split(".") if x.isdigit()]
        t = tuple(parts)
        return v[:len(t)] == t if op == "=" else True
    t = parse(raw)
    if op == "=":
        return v == t
    if op == ">=":
        return v >= t
    if op == ">":
        return v > t
    if op == "<=":
        return v <= t
    if op == "<":
        return v < t
    if op in ("^", "~"):
        if v < t:
            return False
        if t[0] > 0:
            return v[0] == t[0]
        if t[1] > 0:
            return v[0] == 0 and v[1] == t[1]
        return v[:2] == (0, 0)
    return True

version, rng = sys.argv[1], (sys.argv[2] or "").strip().strip('"').strip("'")
if not re.search(r"\d", version) or not rng:
    sys.exit(0)
v = parse(version)
for alt in rng.split("||"):
    terms = [t for t in re.split(r"[,\s]+", alt.strip()) if t]
    if terms and all(term_ok(v, t) for t in terms):
        sys.exit(0)
sys.exit(1)
PY
}

# --- misc --------------------------------------------------------------------
# Print a python expression result from the hermes checkout's package.json,
# e.g. hi_pkg_engine <dir> node
hi_pkg_engine() {  # <src-dir> <node|npm>
    local f="$1/package.json"
    [ -f "$f" ] || return 0
    python3 - "$f" "$2" <<'PY' 2>/dev/null
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(0)
e = (d.get("engines") or {}).get(sys.argv[2])
if isinstance(e, str):
    print(e)
PY
}
