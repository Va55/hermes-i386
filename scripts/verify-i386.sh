#!/bin/bash
# verify-i386.sh — check a hermes-agent installation on 32-bit x86.
#
#   bash scripts/verify-i386.sh [HERMES_SRC] [NODE_PREFIX]
#
# Environment:
#   HERMES_SRC      checkout to check        (default: $HOME/hermes-agent)
#   PREFIX          Node prefix              (default: $HOME/node22)
#   HERMES_VENV     venv to inspect          (default: $HERMES_SRC/venv, then
#                                             $HOME/hermes-agent/venv)
#   HERMES_LAUNCHER launcher script          (default: ~/hermes-tui, then
#                                             ~/.local/bin/hermes, /usr/local/bin/hermes)
#
# Exits non-zero if any hard check fails. Warnings do not fail.
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib.sh"

hi_detect_platform

SRC="${1:-${HERMES_SRC:-$HOME/hermes-agent}}"
PREFIX="${2:-${PREFIX:-$HOME/node22}}"

pass=0; fail=0; warnn=0
ok()   { printf '  [ok] %s\n' "$*"; pass=$((pass+1)); }
bad()  { printf '  [!!] %s\n' "$*"; fail=$((fail+1)); }
warn() { printf '  [--] %s\n' "$*"; warnn=$((warnn+1)); }
sec()  { printf '\n=== %s ===\n' "$*"; }

echo "hermes-i386 verification"
echo "  platform: ${DISTRO} / ${LIBC}"
echo "  src:      $SRC"
echo "  prefix:   $PREFIX"

# --- host -------------------------------------------------------------------
sec "host"
if hi_require_i386_host; then
    ok "host architecture: $(uname -m 2>/dev/null || echo unknown) (32-bit x86)"
else
    bad "host architecture is not 32-bit x86 (set HERMES_I386_ALLOW_NON_I386=1 to override)"
fi

# --- node -------------------------------------------------------------------
sec "node"
NODE_BIN="$PREFIX/bin/node"
NODE_RUNS=0
if [ -x "$NODE_BIN" ]; then
    ok "node binary: $NODE_BIN"
elif command -v node >/dev/null 2>&1; then
    NODE_BIN="$(command -v node)"
    warn "using PATH node: $NODE_BIN (prefix node not found)"
else
    bad "no node binary (looked in $PREFIX/bin and PATH)"
    NODE_BIN=""
fi

if [ -n "$NODE_BIN" ]; then
    NV="$("$NODE_BIN" --version 2>/dev/null)"
    NA="$("$NODE_BIN" -p 'process.arch' 2>/dev/null)"
    if [ -n "$NV" ]; then
        ok "version: $NV"
        NODE_RUNS=1
    else
        bad "node does not run: $NODE_BIN"
        if [ "$LIBC" = "musl" ] && grep -aq 'ld-linux\.so' "$NODE_BIN" 2>/dev/null; then
            warn "  it is a glibc-linked binary on a musl system — install a musl node (apk add nodejs)"
        fi
    fi
    [ "$NA" = "ia32" ] && ok "arch: ia32" || warn "arch: $NA (expected ia32)"

    if [ "$NODE_RUNS" -eq 1 ]; then
        RANGE="$(hi_pkg_engine "$SRC" node)"
        [ -n "$RANGE" ] || RANGE="^22.22.0 || ^24.11.0 || >=26.0.0"
        if hi_version_satisfies "$NV" "$RANGE"; then
            ok "engines.node ($RANGE): SATISFIED"
        else
            bad "engines.node ($RANGE): NOT satisfied by $NV"
        fi

        if "$NODE_BIN" -e 'new RegExp("\\p{RGI_Emoji}","v")' >/dev/null 2>&1; then
            ok "v-flag regex: SUPPORTED"
        else
            bad "v-flag regex: unsupported — the TUI bundle will not start (needs Node >= 20)"
        fi

        HEAP="$("$NODE_BIN" -e 'console.log((require("v8").getHeapStatistics().heap_size_limit/1048576).toFixed(0))' 2>/dev/null)"
        [ -n "$HEAP" ] && ok "default V8 heap limit: ${HEAP} MB (hermes requests 8192; the 32-bit clamp is required)"
    fi
fi

# --- npm --------------------------------------------------------------------
sec "npm"
if [ "$NODE_RUNS" -eq 1 ]; then
    NPM_BIN="$PREFIX/bin/npm"
    [ -x "$NPM_BIN" ] || NPM_BIN="$(command -v npm 2>/dev/null || true)"
    if [ -n "$NPM_BIN" ]; then
        # run npm through the node we just validated
        NPMV="$(PATH="$(dirname "$NODE_BIN"):$PATH" "$NPM_BIN" --version 2>/dev/null)"
        if [ -n "$NPMV" ]; then
            ok "npm: $NPMV"
            RANGE="$(hi_pkg_engine "$SRC" npm)"
            case "$RANGE" in
                ""|*[A-Za-z]*)  # absent or not a range (newer upstream refuses npm)
                    [ -n "$RANGE" ] && warn "engines.npm is not a version range: $RANGE"
                    ;;
                *)
                    if hi_version_satisfies "$NPMV" "$RANGE"; then
                        ok "engines.npm ($RANGE): SATISFIED"
                    else
                        warn "engines.npm ($RANGE): $NPMV is NOT satisfied (npm install would refuse)"
                    fi
                    ;;
            esac
        else
            warn "npm present but does not run with $NODE_BIN"
        fi
    else
        warn "npm not found"
    fi
else
    warn "npm check skipped — no working node"
fi

# --- hermes -----------------------------------------------------------------
sec "hermes-agent"
if [ -f "$SRC/pyproject.toml" ]; then
    ok "checkout: $SRC"
else
    bad "no pyproject.toml at $SRC"
fi

VENV="${HERMES_VENV:-}"
if [ -z "$VENV" ]; then
    if [ -x "$SRC/venv/bin/python" ]; then
        VENV="$SRC/venv"
    elif [ -x "$HOME/hermes-agent/venv/bin/python" ]; then
        VENV="$HOME/hermes-agent/venv"
    else
        VENV="$SRC/venv"
    fi
fi
if [ -x "$VENV/bin/python" ]; then
    ok "venv: $VENV ($("$VENV/bin/python" --version 2>&1))"
else
    bad "no venv at $VENV (set HERMES_VENV if it lives elsewhere)"
fi

if [ -x "$VENV/bin/hermes" ]; then
    HV_OUT="$("$VENV/bin/hermes" --version 2>&1)"; HV_RC=$?
    HV="$(printf '%s\n' "$HV_OUT" | head -1)"
    if [ "$HV_RC" -ne 0 ]; then
        bad "hermes --version failed (exit $HV_RC): ${HV:-no output}"
    elif [ -z "$HV" ]; then
        warn "hermes --version produced no output"
    elif printf '%s' "$HV_OUT" | grep -qiE 'traceback|error'; then
        bad "hermes --version reported an error: $HV"
    else
        ok "hermes: $HV"
    fi
elif [ -x "$VENV/bin/python" ]; then
    HV="$("$VENV/bin/python" -c 'import hermes_cli; print(getattr(hermes_cli,"__version__","?"))' 2>&1 | tail -1)"
    case "$HV" in
        *Error*|*Traceback*) warn "hermes CLI entry point missing ($HV)" ;;
        *) ok "hermes_cli importable (version $HV)" ;;
    esac
else
    warn "cannot check hermes (no venv)"
fi

# --- python deps ------------------------------------------------------------
sec "python dependencies"
if [ -x "$VENV/bin/python" ]; then
    # NOTE: distribution name != import name. "firecrawl-anydoc" provides the
    # top-level module `anydoc`; hermes says so itself in tools/lazy_deps.py.
    if "$VENV/bin/python" - <<'PY'
import sys
hard = ["hermes_cli", "hermes_state", "tui_gateway", "openai", "cryptography",
        "psutil", "PIL", "pydantic"]
# hermes parses YAML through ruamel.yaml; pyyaml is a fallback / only pinned by
# some refs, anydoc/truststore/defusedxml only by others. Warn, do not fail.
optional = ["yaml", "ruamel.yaml", "anydoc", "truststore", "defusedxml"]
bad = []
for m in hard:
    try:
        __import__(m)
        print(f"  [ok] {m}")
    except Exception as e:
        print(f"  [!!] {m}: {type(e).__name__}: {str(e)[:60]}")
        bad.append(m)
for m in optional:
    try:
        __import__(m)
        print(f"  [ok] {m}")
    except Exception:
        print(f"  [--] {m}: not installed (optional / ref-dependent)")
print(f"  --- {len(hard) - len(bad)}/{len(hard)} required imports resolve")
sys.exit(1 if bad else 0)
PY
    then
        ok "required imports resolve"
    else
        bad "required import(s) failed — see the [!!] lines above"
    fi
else
    warn "skipped"
fi
# pillow-heif drives HEIC decoding. Absence is not fatal (hermes runs), but
# this stack has a specific failure mode worth catching: a *successful* build
# that loads the WRONG system libheif and dies on an undefined symbol.
if [ -x "$VENV/bin/python" ]; then
    ph_out="$("$VENV/bin/python" - <<'PY' 2>/dev/null
try:
    import pillow_heif
except ImportError:
    print("ABSENT")
else:
    try:
        pillow_heif.register_heif_opener()
        print(f"OK|{pillow_heif.__version__}|{pillow_heif.libheif_version()}")
    except Exception as e:
        print(f"BROKEN|{type(e).__name__}: {e}")
PY
)"
    case "$ph_out" in
        OK*)
            ok "pillow-heif $(printf '%s' "$ph_out" | cut -d'|' -f2) (libheif $(printf '%s' "$ph_out" | cut -d'|' -f3)) — HEIC decoding works" ;;
        BROKEN*)
            bad "pillow-heif is installed but unusable: ${ph_out#BROKEN|}"
            warn "  usually the wrong libheif is being loaded; re-run scripts/install-pillow-heif-i386.sh" ;;
        *)
            warn "pillow-heif ABSENT — HEIC images cannot be decoded (hermes runs otherwise)"
            warn "  fix: bash scripts/install-pillow-heif-i386.sh" ;;
    esac
fi

# --- 32-bit heap clamp ------------------------------------------------------
sec "32-bit heap clamp"
LAUNCH="$SRC/hermes_cli/main_tui_launch.py"
if [ -f "$LAUNCH" ]; then
    if grep -Eq 'sys\.maxsize *< *2 *\*\* *32' "$LAUNCH"; then
        ok "patch applied in $LAUNCH"
    else
        bad "patch NOT applied — the TUI will abort with 'Reached heap limit'"
    fi
else
    warn "main_tui_launch.py not found (hermes layout changed?)"
fi
LAUNCHER="${HERMES_LAUNCHER:-}"
if [ -z "$LAUNCHER" ]; then
    for c in "$HOME/hermes-tui" "$HOME/.local/bin/hermes" /usr/local/bin/hermes; do
        [ -x "$c" ] && LAUNCHER="$c" && break
    done
fi
if [ -n "$LAUNCHER" ] && [ -x "$LAUNCHER" ]; then
    ok "launcher: $LAUNCHER"
    if grep -q 'max-old-space-size' "$LAUNCHER" 2>/dev/null; then
        ok "launcher pins --max-old-space-size"
    else
        warn "launcher does not pin --max-old-space-size (the heap patch still applies)"
    fi
else
    warn "no launcher found (~/hermes-tui, ~/.local/bin/hermes, /usr/local/bin/hermes)"
fi

# --- TUI assets -------------------------------------------------------------
sec "TUI assets"
BUNDLED="$SRC/hermes_cli/tui_dist/entry.js"
SRC_BUNDLE="$SRC/ui-tui/dist/entry.js"
if [ -f "$BUNDLED" ]; then
    ok "hermes_cli/tui_dist/entry.js ($(stat -c %s "$BUNDLED" 2>/dev/null || echo '?') bytes) — prebuilt, no npm needed"
    KIT_SUMS="$HERE/../dist/SHA256SUMS"
    if [ -f "$KIT_SUMS" ]; then
        KIT_WANT="$(awk '$2 == "ui-tui-entry.js" || $2 == "*ui-tui-entry.js" { print $1; exit }' "$KIT_SUMS")"
        KIT_HAVE="$(hi_sha256_of "$BUNDLED" 2>/dev/null || true)"
        if [ -n "$KIT_WANT" ] && [ "$KIT_HAVE" = "$KIT_WANT" ]; then
            ok "TUI bundle matches kit dist/SHA256SUMS"
        else
            warn "TUI bundle checksum differs from kit dist/ui-tui-entry.js (custom/older bundle?)"
        fi
    fi
elif [ -f "$SRC_BUNDLE" ]; then
    ok "ui-tui/dist/entry.js ($(stat -c %s "$SRC_BUNDLE" 2>/dev/null || echo '?') bytes)"
else
    bad "no TUI bundle — copy dist/ui-tui-entry.js to hermes_cli/tui_dist/entry.js, or run: cd $SRC && npm install --workspace ui-tui && npm run build --workspace ui-tui"
fi

# --- config -----------------------------------------------------------------
sec "config"
HHOME="${HERMES_HOME:-$HOME/.hermes}"
[ -d "$HHOME" ] && ok "$HHOME exists" || warn "$HHOME missing"
[ -f "$HHOME/config.yaml" ] && ok "config.yaml present" || warn "no config.yaml"
[ -f "$HHOME/.env" ] && ok ".env present" || warn "no .env (add your API key)"
if [ -f "$HHOME/.env" ]; then
    env_perm="$(stat -c %a "$HHOME/.env" 2>/dev/null || true)"
    case "$env_perm" in
        600|400) ok ".env permissions ${env_perm}" ;;
        "") ;;
        *) warn ".env permissions are ${env_perm} (expected 600)" ;;
    esac
fi
if [ -f "$HHOME/config.yaml" ]; then
    n="$(awk '
        /^[A-Za-z_][A-Za-z0-9_]*:/ { in_ts = ($1 == "toolsets:") }
        in_ts && /^[[:space:]]*-[[:space:]]/ { c++ }
        END { print c + 0 }
    ' "$HHOME/config.yaml" 2>/dev/null)"
    [ "${n:-0}" -gt 0 ] && ok "$n toolset entries in config.yaml" \
                        || warn "config.yaml lists no toolsets — a typo silently yields 0 tools"
fi

# --- summary ----------------------------------------------------------------
printf '\n=== summary ===\n'
printf '  %d passed, %d failed, %d warnings\n' "$pass" "$fail" "$warnn"
if [ "$fail" -gt 0 ]; then
    echo "  RESULT: FAIL"
    exit 1
fi
echo "  RESULT: PASS"
exit 0
