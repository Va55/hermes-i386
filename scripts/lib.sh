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
# Full commit SHA for the annotated tag v2026.9.24 (don't rely on a mutable tag
# alone; verify the checkout against this value).
HERMES_I386_COMMIT="${HERMES_I386_COMMIT:-f97608f178d1ffeca59860195ab7da295f7c8e5f}"
HERMES_I386_REPO="${HERMES_I386_REPO:-https://github.com/NousResearch/hermes-agent.git}"

# --- output ------------------------------------------------------------------
hi_say()  { printf '\n=== %s ===\n' "$*"; }
hi_ok()   { printf '  + %s\n' "$*"; }
hi_warn() { printf '  ! %s\n' "$*" >&2; }
hi_die()  { printf '\n  FATAL: %s\n' "$*" >&2; exit 1; }

# --- safety guards -----------------------------------------------------------
# Refuse destructive paths: empty, "."/"..", root, system top-level dirs, HOME,
# or any ancestor of HOME. Use before rm -rf or before replacing a prefix.
hi_validate_destructive_path() {
    local p="${1:-}" label="${2:-path}" abs h
    [ -n "$p" ] || { hi_warn "refusing empty $label"; return 1; }
    case "$p" in
        "."|".."|"./"|"../") hi_warn "refusing unsafe $label: '$p'"; return 1 ;;
        *"/../"*|*"/.."|"../"*) hi_warn "refusing $label containing '..': '$p'"; return 1 ;;
    esac
    case "$p" in
        /*) abs="$p" ;;
        *)  abs="$(pwd)/$p" ;;
    esac
    while [ "${#abs}" -gt 1 ] && [ "${abs%/}" != "$abs" ]; do abs="${abs%/}"; done
    if command -v realpath >/dev/null 2>&1; then
        abs="$(realpath -m "$abs" 2>/dev/null || printf '%s' "$abs")"
    elif command -v readlink >/dev/null 2>&1; then
        abs="$(readlink -m "$abs" 2>/dev/null || printf '%s' "$abs")"
    fi
    case "$abs" in
        "/"|"/bin"|"/boot"|"/dev"|"/etc"|"/home"|"/lib"|"/lib64"|"/media"|"/mnt"|"/opt"|"/proc"|"/root"|"/run"|"/sbin"|"/srv"|"/sys"|"/tmp"|"/usr"|"/usr/bin"|"/usr/lib"|"/usr/lib32"|"/usr/lib64"|"/usr/local"|"/usr/local/bin"|"/usr/local/lib"|"/usr/local/share"|"/usr/sbin"|"/var"|"/var/tmp")
            hi_warn "refusing unsafe $label: '$abs'"; return 1 ;;
    esac
    h="${HOME:-}"
    if [ -n "$h" ]; then
        h="${h%/}"
        if [ "$abs" = "$h" ]; then
            hi_warn "refusing $label equal to HOME: '$abs'"; return 1
        fi
        case "$h" in
            "$abs"/*) hi_warn "refusing $label that is an ancestor of HOME: '$abs'"; return 1 ;;
        esac
    fi
    return 0
}

# Require a real 32-bit x86 host (set HERMES_I386_ALLOW_NON_I386=1 to override).
hi_require_i386_host() {
    local arch bits
    if [ "${HERMES_I386_ALLOW_NON_I386:-0}" = "1" ]; then
        hi_warn "HERMES_I386_ALLOW_NON_I386=1: skipping host architecture check ($(uname -m 2>/dev/null || echo unknown))"
        return 0
    fi
    arch="$(uname -m 2>/dev/null || echo unknown)"
    case "$arch" in
        i386|i486|i586|i686) ;;
        *) hi_warn "unsupported host architecture '$arch' — this kit targets 32-bit x86 (i386/i686)"; return 1 ;;
    esac
    if command -v getconf >/dev/null 2>&1; then
        bits="$(getconf LONG_BIT 2>/dev/null || true)"
        if [ "$bits" != "32" ]; then
            hi_warn "expected 32-bit userspace (getconf LONG_BIT=32), got '${bits:-unknown}'"; return 1
        fi
    fi
    return 0
}

# Safely link a binary into /usr/local/bin. Refuses to clobber regular files or
# symlinks belonging to another install unless HERMES_I386_FORCE_LINK=1.
hi_link_usr_local() {  # <target> <name>
    local target="$1" name="$2" dest cur canon
    dest="/usr/local/bin/$name"
    canon="$(readlink -f "$target" 2>/dev/null || printf '%s' "$target")"
    if [ -e "$dest" ] && [ ! -L "$dest" ]; then
        hi_warn "$dest exists and is not a symlink — leaving it untouched"
        return 1
    fi
    if [ -L "$dest" ]; then
        cur="$(readlink -f "$dest" 2>/dev/null || true)"
        if [ "$cur" != "$canon" ]; then
            if [ "${HERMES_I386_FORCE_LINK:-0}" = "1" ]; then
                hi_warn "replacing $dest -> ${cur:-<dangling>} (forced by HERMES_I386_FORCE_LINK=1)"
            else
                hi_warn "$dest already points to ${cur:-<dangling>}; leaving it untouched (set HERMES_I386_FORCE_LINK=1 to replace)"
                return 1
            fi
        fi
    fi
    if [ "$(id -u)" = "0" ]; then
        ln -sf "$target" "$dest" || { hi_warn "ln failed for $dest"; return 1; }
    else
        sudo -n ln -sf "$target" "$dest" || { hi_warn "sudo -n ln failed for $dest"; return 1; }
    fi
    case "$target" in
        "$HOME"/*) hi_warn "note: $dest points into user-writable $HOME; do not run it as root" ;;
    esac
    return 0
}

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
        hi_warn "missing checksum manifest $sums — refusing to skip verification"
        return 1
    fi
    want="$(awk -v b="$base" '$2 == b || $2 == ("*" b) { print $1; exit }' "$sums")"
    if [ -z "$want" ]; then
        hi_warn "no SHA256SUMS entry for $base — refusing to skip verification"
        return 1
    fi
    have="$(hi_sha256_of "$f")" || { hi_warn "no sha256sum/shasum available — cannot verify $base"; return 1; }
    if [ "$have" != "$want" ]; then
        hi_warn "checksum mismatch for $base"
        hi_warn "  want: $want"
        hi_warn "  got : $have"
        return 1
    fi
    hi_ok "sha256 $base OK"
    return 0
}

# Verify an entire dist directory against its SHA256SUMS and reject unlisted
# artifacts (*.tar.gz, *.js). Fails closed when the manifest is missing.
hi_verify_dist() {  # <dist-dir>
    local dir="$1" f b
    [ -f "$dir/SHA256SUMS" ] || { hi_warn "missing $dir/SHA256SUMS — refusing to continue"; return 1; }
    if [ -f "$dir/SHA256SUMS.sig" ]; then
        if command -v gpg >/dev/null 2>&1; then
            gpg --batch --verify "$dir/SHA256SUMS.sig" "$dir/SHA256SUMS" >/dev/null 2>&1 \
                || { hi_warn "SHA256SUMS signature verification FAILED"; return 1; }
            hi_ok "SHA256SUMS signature OK"
        else
            hi_warn "$dir/SHA256SUMS.sig exists but gpg is not installed"
            return 1
        fi
    elif [ "${HERMES_I386_REQUIRE_SIGNED_DIST:-0}" = "1" ]; then
        hi_warn "HERMES_I386_REQUIRE_SIGNED_DIST=1 but $dir/SHA256SUMS.sig is missing"
        return 1
    fi
    if command -v sha256sum >/dev/null 2>&1; then
        ( cd "$dir" && sha256sum -c SHA256SUMS ) || return 1
    else
        while read -r sum name; do
            [ -n "$sum" ] || continue
            name="${name#\*}"
            hi_verify_sha256 "$dir/$name" "$dir/SHA256SUMS" || return 1
        done < "$dir/SHA256SUMS"
    fi
    for f in "$dir"/*.tar.gz "$dir"/*.js; do
        [ -e "$f" ] || continue
        b="$(basename "$f")"
        awk -v b="$b" '($2 == b || $2 == ("*" b)) { found=1 } END { exit !found }' "$dir/SHA256SUMS" \
            || { hi_warn "unlisted artifact in $dir: $b — add it to SHA256SUMS or remove it"; return 1; }
    done
    return 0
}

# Regenerate SHA256SUMS for all distributable artifacts (*.tar.gz, *.js).
hi_update_dist_sums() {  # <dist-dir>
    local dir="$1" f b sum tmp
    [ -d "$dir" ] || { hi_warn "no such dist directory: $dir"; return 1; }
    tmp="$(mktemp "$dir/.SHA256SUMS.XXXXXX")" || return 1
    : > "$tmp"
    for f in "$dir"/*.tar.gz "$dir"/*.js "$dir"/NOTICE-ui-tui.txt "$dir"/requirements.lock; do
        [ -e "$f" ] || continue
        b="$(basename "$f")"
        sum="$(hi_sha256_of "$f")" || { rm -f "$tmp"; hi_warn "no sha256 tool available"; return 1; }
        printf '%s  %s\n' "$sum" "$b" >> "$tmp"
    done
    mv "$tmp" "$dir/SHA256SUMS" || { rm -f "$tmp"; return 1; }
    hi_ok "updated $dir/SHA256SUMS"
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
# hi_version_satisfies <version> <range>: exit 0 when satisfied.
# Supports `||`, comparators, wildcards, `^x.y.z`, `~x.y.z` and `>=x.y.z,<a.b.c`.
# Unparseable terms fail closed (no more silent "satisfied").
hi_version_satisfies() {
    python3 - "$1" "$2" <<'PY'
import re, sys

def parse(raw):
    s = raw.strip().lstrip("vV")
    s = s.split("+", 1)[0]
    pre = []
    if "-" in s:
        s, p = s.split("-", 1)
        for part in p.split("."):
            pre.append((0, int(part)) if part.isdigit() else (1, part))
    nums = []
    for part in s.split("."):
        nums.append(int(part) if part.isdigit() else 0)
    while len(nums) < 3:
        nums.append(0)
    # release sorts above prerelease of the same version
    return (tuple(nums[:3]), 0 if pre else 1, tuple(pre))

def term_ok(v, term):
    term = term.strip()
    if not term or term == "*":
        return True
    m = re.match(r"^(>=|<=|>|<|=|\^|~)?\s*v?([0-9]+(?:\.[0-9]+|\.x|\.X|\.\*)*)$", term)
    if not m:
        return False
    op, raw = (m.group(1) or "="), m.group(2)
    parts = raw.split(".")
    if any(p in ("x", "X", "*") for p in parts):
        known = [int(p) for p in parts if p.isdigit()]
        if not known:
            return op in ("=", ">=")
        lower_nums = known + [0] * (3 - len(known))
        lower = (tuple(lower_nums[:3]), 1, ())
        upper_nums = known[:]
        upper_nums[-1] += 1
        upper_nums += [0] * (3 - len(upper_nums))
        upper = (tuple(upper_nums[:3]), 1, ())
        if op in ("=", "^", "~"):
            return lower <= v < upper
        if op == ">=":
            return v >= lower
        if op == ">":
            return v >= upper
        if op == "<":
            return v < lower
        if op == "<=":
            return v < upper
        return False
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
    if op == "^":
        if v < t:
            return False
        if t[0][0] > 0:
            upper = (t[0][0] + 1, 0, 0)
        elif t[0][1] > 0:
            upper = (0, t[0][1] + 1, 0)
        else:
            upper = (0, 0, t[0][2] + 1)
        return v < (upper, 1, ())
    if op == "~":
        if v < t:
            return False
        nparts = len(raw.split("."))
        if nparts >= 2:
            upper = (t[0][0], t[0][1] + 1, 0)
        else:
            upper = (t[0][0] + 1, 0, 0)
        return v < (upper, 1, ())
    return False

version, rng = sys.argv[1], (sys.argv[2] or "").strip().strip('"').strip("'")
if not re.search(r"\d", version) or not rng:
    sys.exit(0)
v = parse(version)
for alt in rng.split("||"):
    alt = re.sub(r"(>=|<=|>|<|=|\^|~)\s+", r"\1", alt.strip())
    terms = [t for t in re.split(r"[,\s]+", alt) if t]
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
