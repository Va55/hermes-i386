#!/bin/bash
# provision-hermes-i386.sh — set up hermes-agent on an i386 Linux host (Debian/Alpine).
#
# Assumes Node >= 20 is installed (see install-node-i386.sh on Debian; on Alpine
# use the distribution's musl-linked nodejs). Idempotent: safe to re-run.
#
# Environment overrides:
#   HERMES_SRC    existing hermes-agent checkout to use (default: $HOME/hermes-agent)
#   HERMES_REPO   git URL to clone when no checkout exists
#   HERMES_REF    branch/tag to check out when cloning (default: pinned v2026.9.24)
#   HERMES_HOME   config directory (default: $HOME/.hermes)
#   PREFIX        Node prefix to put first on PATH (default: $HOME/node22)
#   PYTHON        Python 3.11-3.13 interpreter (default: auto-detect python3,
#                 python3.13, python3.12, python3.11)
#   HERMES_LAUNCHER launcher path (default: $HOME/hermes-tui)
#   HERMES_VENDOR_SRC vendored source snapshot fallback
#                  (default: ../vendor/hermes-agent-v2026.9.24)
#   HERMES_TUI_DEV=1 install dist/ui-tui-entry.dev.js if present
#   HERMES_REQUIREMENTS_LOCK hash-enforced requirements lock file
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib.sh"

hi_detect_platform
hi_require_i386_host || hi_die "host is not 32-bit x86 (set HERMES_I386_ALLOW_NON_I386=1 to override)"

TARGET="${HERMES_SRC:-$HOME/hermes-agent}"
REPO="${HERMES_REPO:-$HERMES_I386_REPO}"
REF="${HERMES_REF:-$HERMES_I386_REF}"
HHOME="${HERMES_HOME:-$HOME/.hermes}"
PREFIX="${PREFIX:-$HOME/node22}"
LAUNCHER="${HERMES_LAUNCHER:-$HOME/hermes-tui}"
VENDOR_SRC="${HERMES_VENDOR_SRC:-$HERE/../vendor/hermes-agent-v2026.9.24}"

while [ "${#TARGET}" -gt 1 ] && [ "${TARGET%/}" != "$TARGET" ]; do TARGET="${TARGET%/}"; done
while [ "${#PREFIX}" -gt 1 ] && [ "${PREFIX%/}" != "$PREFIX" ]; do PREFIX="${PREFIX%/}"; done
VENV="$TARGET/venv"
hi_validate_destructive_path "$TARGET" HERMES_SRC || hi_die "refusing unsafe HERMES_SRC '$TARGET'"

# make the kit's Node visible in non-login shells (ssh 'cmd', cron, systemd) —
# but only if it actually runs here (a leftover glibc node on musl must not win)
if [ -x "$PREFIX/bin/node" ] && hi_node_runtime_ok "$PREFIX/bin/node"; then
    export PATH="$PREFIX/bin:$PATH"
fi

# scratch dir (no predictable /tmp paths); keep logs when provisioning fails
WORK="$(mktemp -d)"
cleanup_work() {
    local rc=$?
    if [ "$rc" -eq 0 ]; then
        rm -rf "$WORK"
    elif [ -d "$WORK" ]; then
        hi_warn "provisioning failed — logs kept in $WORK"
    fi
}
trap cleanup_work EXIT

say()  { hi_say "$@"; }
warn() { hi_warn "$@"; }
ok()   { hi_ok "$@"; }

# --- 0. preconditions -------------------------------------------------------
say "preconditions"
echo "  platform: ${DISTRO} / ${LIBC}"

fail=0
for c in git node patch; do
    if command -v "$c" >/dev/null 2>&1; then
        ok "$c: $(command -v "$c")"
    else
        warn "$c: MISSING"; fail=1
    fi
done
PY_BIN="${PYTHON:-}"
if [ -n "$PY_BIN" ]; then
    if command -v "$PY_BIN" >/dev/null 2>&1 || [ -x "$PY_BIN" ]; then
        ok "PYTHON override: $PY_BIN"
    else
        warn "PYTHON=$PY_BIN: not found"; fail=1
    fi
else
    for cand in python3 python3.13 python3.12 python3.11; do
        if command -v "$cand" >/dev/null 2>&1 \
            && "$cand" -c 'import sys; sys.exit(0 if (3, 11) <= sys.version_info[:2] < (3, 14) else 1)' 2>/dev/null; then
            PY_BIN="$(command -v "$cand")"
            break
        fi
    done
fi
if [ -n "$PY_BIN" ] && "$PY_BIN" -c 'import sys; sys.exit(0 if (3, 11) <= sys.version_info[:2] < (3, 14) else 1)' 2>/dev/null; then
    ok "python: $PY_BIN ($("$PY_BIN" -c 'import platform; print(platform.python_version())' 2>/dev/null))"
else
    warn "Python >= 3.11,<3.14 is required by the pinned pyproject.toml (found ${PY_BIN:-$(python3 --version 2>&1 || true)})"; fail=1
fi
# npm is only needed for the fallback TUI build (the kit ships a prebuilt bundle)
if command -v npm >/dev/null 2>&1; then
    ok "npm: $(command -v npm)"
else
    warn "npm: missing (fine — the prebuilt TUI bundle is used)"
fi
if [ "$fail" -ne 0 ]; then
    echo
    case "$DISTRO" in
        alpine)
            echo "Install the missing tools first (Alpine, musl):"
            echo "  sudo apk add --no-cache python3 python3-dev build-base linux-headers \\"
            echo "       openssl-dev libffi-dev zlib-dev \\"
            echo "       libjpeg-turbo-dev tiff-dev freetype-dev \\"
            echo "       cmake pkgconf git curl ca-certificates patch libde265-dev libheif-dev \\"
            echo "       nodejs rust cargo"
            echo
            echo "  (rust+cargo from apk: rustup has no i686-unknown-linux-musl target, so the"
            echo "   pip/maturin Rust bootstrap cannot build cryptography/pydantic-core on Alpine)"
            if [ "$DISTRO" = "alpine" ]; then
                echo
                echo "  Alpine 3.25 ships Python 3.14, which is outside the pinned"
                echo "  requires-python (>=3.11,<3.14). Install Python 3.13/3.12 separately"
                echo "  and re-run with PYTHON=/path/to/python3.13 (or put python3.13 on PATH)."
            fi
            ;;
        *)
            echo "Install the missing tools first (Debian):"
            echo "  sudo apt-get install -y build-essential python3 python3-venv python3-dev patch \\"
            echo "       libssl-dev libffi-dev pkg-config git curl ca-certificates \\"
            echo "       zlib1g-dev libjpeg62-turbo-dev libtiff-dev libfreetype6-dev cmake libde265-dev"
            ;;
    esac
    exit 1
fi

if [ "$LIBC" = "musl" ] && ! hi_node_runtime_ok "$(command -v node)"; then
    warn "node $(command -v node) is glibc-linked and cannot run on musl."
    warn "Install a musl-linked node: sudo apk add --no-cache nodejs"
    exit 1
fi

NODE_VER="$(node --version 2>/dev/null || echo v0)"
NODE_MAJOR="$(printf '%s' "$NODE_VER" | sed 's/^v//' | cut -d. -f1)"
if [ "${NODE_MAJOR:-0}" -lt 20 ]; then
    warn "node $NODE_VER is too old — the TUI needs >= 20 (22 recommended)."
    warn "Debian: run install-node-i386.sh first. Alpine: apk add nodejs."
    exit 1
fi
ok "node $NODE_VER (need >= 20 for the 'v' regex flag)"

# python3-venv present? (importing venv alone is not enough on Debian — ensurepip is split)
if ! "$PY_BIN" -c 'import venv, ensurepip' 2>/dev/null; then
    case "$DISTRO" in
        alpine) warn "$PY_BIN lacks venv/ensurepip; install Python with ensurepip enabled" ;;
        *)      warn "python3-venv is missing: sudo apt-get install -y python3-venv" ;;
    esac
    exit 1
fi

# disk: shallow checkout ~300 MB + venv with source-built wheels + pip cache
mkdir -p "$(dirname "$TARGET")" 2>/dev/null || true
NEED_MB="${HERMES_MIN_FREE_MB:-2500}"
hi_require_free_mb "$(dirname "$TARGET")" "$NEED_MB" \
    "shallow checkout + source-built wheels; pip also downloads a Rust toolchain into ~/.cache/puccinialin" \
    || { warn "free some space, lower HERMES_MIN_FREE_MB, or point HERMES_SRC at a bigger filesystem"; exit 1; }

# --- 1. source --------------------------------------------------------------
say "source"
if [ -d "$TARGET/.git" ] || [ -f "$TARGET/pyproject.toml" ]; then
    ok "using existing checkout: $TARGET"
    if [ -f "$TARGET/pyproject.toml" ]; then
        V="$("$PY_BIN" - "$TARGET" <<'PY'
import sys, re
try:
    import tomllib
    print(tomllib.load(open(sys.argv[1] + "/pyproject.toml", "rb")).get("project", {}).get("version", "?"))
except Exception:
    print("?")
PY
)"
        ok "hermes-agent version: $V"
    fi
elif [ ! -e "$TARGET" ] || [ -z "$(ls -A "$TARGET" 2>/dev/null)" ]; then
    ok "cloning $REPO @ $REF (shallow)"
    if ! git clone --depth 1 --branch "$REF" "$REPO" "$TARGET" 2>"$WORK/clone.log"; then
        if [ "$REF" = "$HERMES_I386_REF" ] && [ -f "$VENDOR_SRC/pyproject.toml" ]; then
            cat "$WORK/clone.log" >&2
            warn "upstream clone failed; using vendored snapshot $VENDOR_SRC"
            rm -rf "$TARGET"
            cp -a "$VENDOR_SRC" "$TARGET" || { warn "could not copy vendored snapshot"; exit 1; }
        elif printf '%s' "$REF" | grep -Eq '^[0-9a-f]{7,40}$'; then
            # commit SHA: --branch cannot take it
            rm -rf "$TARGET"
            ok "ref looks like a commit — init + fetch --depth 1"
            mkdir -p "$TARGET"
            ( cd "$TARGET" && git init -q && git remote add origin "$REPO" \
                && git fetch -q --depth 1 origin "$REF" && git checkout -q FETCH_HEAD ) || {
                    cat "$WORK/clone.log" >&2; warn "clone of $REF failed"; exit 1; }
        else
            cat "$WORK/clone.log" >&2; warn "clone of $REF failed"; exit 1
        fi
    fi
    if [ -d "$TARGET/.git" ]; then
        HEAD_SHA="$(git -C "$TARGET" rev-parse --short HEAD 2>/dev/null)"
        ok "checked out $HEAD_SHA ($(git -C "$TARGET" describe --tags --always 2>/dev/null))"
    elif [ -f "$TARGET/.upstream-commit" ]; then
        ok "using vendored snapshot $(sed -n '1p' "$TARGET/.upstream-commit" | tr -d '[:space:]')"
    fi
else
    warn "$TARGET exists and is not an empty directory (no .git, no pyproject.toml)"
    warn "move it aside or set HERMES_SRC to another path"
    exit 1
fi

[ -f "$TARGET/pyproject.toml" ] || { warn "no pyproject.toml in $TARGET"; exit 1; }
case "$REF" in
    "$HERMES_I386_REF")
        if [ -n "${HERMES_I386_COMMIT:-}" ]; then
            if git -C "$TARGET" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
                HEAD_FULL="$(git -C "$TARGET" rev-parse HEAD 2>/dev/null || true)"
                case "$HEAD_FULL" in
                    "$HERMES_I386_COMMIT"*) ok "checkout HEAD matches pinned commit ${HERMES_I386_COMMIT:0:12}" ;;
                    *)
                        if [ "${HERMES_ALLOW_REF_MISMATCH:-0}" = "1" ]; then
                            warn "checkout HEAD ${HEAD_FULL:-unknown} != pinned ${HERMES_I386_COMMIT} (allowed by HERMES_ALLOW_REF_MISMATCH=1)"
                        else
                            warn "checkout HEAD ${HEAD_FULL:-unknown} does not match pinned ${HERMES_I386_COMMIT}"
                            warn "update/reclone $TARGET or set HERMES_ALLOW_REF_MISMATCH=1 to proceed anyway"
                            exit 1
                        fi
                        ;;
                esac
            elif [ -f "$TARGET/.upstream-commit" ]; then
                VCOMMIT="$(sed -n '1p' "$TARGET/.upstream-commit" | tr -d '[:space:]')"
                if [ "$VCOMMIT" = "$HERMES_I386_COMMIT" ]; then
                    ok "vendored source matches pinned commit ${HERMES_I386_COMMIT:0:12}"
                elif [ "${HERMES_ALLOW_REF_MISMATCH:-0}" = "1" ]; then
                    warn "vendored source commit ${VCOMMIT:-unknown} != pinned ${HERMES_I386_COMMIT} (allowed by HERMES_ALLOW_REF_MISMATCH=1)"
                else
                    warn "vendored source commit ${VCOMMIT:-unknown} does not match pinned ${HERMES_I386_COMMIT}"
                    exit 1
                fi
            else
                warn "$TARGET has no .git or .upstream-commit — cannot verify it is the pinned commit ${HERMES_I386_COMMIT:0:12}"
            fi
        fi
        ;;
    *) warn "this kit is verified against $HERMES_I386_REF (${HERMES_I386_COMMIT:-pinned}); $REF may have dropped i386 support (see docs/FINDINGS.md §10)" ;;
esac
NODE_RANGE="$(hi_pkg_engine "$TARGET" node)"
if [ -n "$NODE_RANGE" ]; then
    if hi_version_satisfies "$NODE_VER" "$NODE_RANGE"; then
        ok "node $NODE_VER satisfies engines.node ($NODE_RANGE)"
    else
        warn "node $NODE_VER does NOT satisfy engines.node ($NODE_RANGE)"
        exit 1
    fi
fi

# --- 2. venv ----------------------------------------------------------------
say "venv"
if [ -x "$VENV/bin/python" ]; then
    if ! "$VENV/bin/python" -c 'import sys; sys.exit(0 if (3, 11) <= sys.version_info[:2] < (3, 14) else 1)' 2>/dev/null; then
        warn "existing venv uses unsupported Python ($("$VENV/bin/python" --version 2>&1)); remove $VENV or point PYTHON at a matching 3.11-3.13 interpreter"
        exit 1
    fi
    ok "reusing $VENV ($("$VENV/bin/python" --version 2>&1))"
else
    "$PY_BIN" -m venv "$VENV" || { warn "venv creation failed"; exit 1; }
    ok "created $VENV ($("$VENV/bin/python" --version 2>&1))"
fi
"$VENV/bin/pip" install -q --upgrade pip setuptools wheel || { warn "pip/setuptools/wheel upgrade failed"; exit 1; }
"$VENV/bin/pip" install -q packaging || { warn "could not install packaging"; exit 1; }   # used below to evaluate PEP 508 markers
ok "pip $("$VENV/bin/pip" --version | awk '{print $2}')"

# --- 3. core dependencies ---------------------------------------------------
# Generated from the pinned checkout's pyproject.toml — never hand-maintained.
# Markers are evaluated with the actual interpreter/platform environment. The
# pinned v2026.9.24 pyproject has requires-python >=3.11,<3.14 and no
# python_version>=3.14 dependency guards; HERMES_MARKER_PYTHON_VERSION can
# override python_version explicitly if an experimental ref needs it.
say "core dependencies (from pyproject.toml)"
"$VENV/bin/python" - "$TARGET/pyproject.toml" "$WORK/requirements.txt" "${HERMES_MARKER_PYTHON_VERSION:-}" <<'PY'
import sys
try:
    import tomllib
except ModuleNotFoundError:  # py<3.11
    import tomli as tomllib
from packaging.markers import default_environment
from packaging.requirements import Requirement

src, out = sys.argv[1], sys.argv[2]
marker_py = sys.argv[3] if len(sys.argv) > 3 else ""
data = tomllib.load(open(src, "rb"))
deps = data.get("project", {}).get("dependencies", [])

env = default_environment()
if marker_py:
    parts = marker_py.split(".")
    while len(parts) < 3:
        parts.append("0")
    env.update({
        "python_version": ".".join(parts[:2]),
        "python_full_version": ".".join(parts[:3]),
        "implementation_version": ".".join(parts[:3]),
    })

kept, dropped = [], []
for raw in deps:
    try:
        r = Requirement(raw)
    except Exception:
        dropped.append((raw, "unparseable"))
        continue
    if r.marker is not None and not r.marker.evaluate(env):
        dropped.append((raw, "marker false here"))
        continue
    if r.name.lower() == "pillow-heif":
        dropped.append((raw, "handled separately (libheif)"))
        continue
    kept.append(str(r).split(";")[0].strip())

open(out, "w").write("\n".join(kept) + "\n")
print(f"  + {len(kept)} dependencies selected from {len(deps)} declared")
for raw, why in dropped:
    print(f"  - skipped {raw}  ({why})")
PY
[ -s "$WORK/requirements.txt" ] || { warn "no dependencies extracted from $TARGET/pyproject.toml"; exit 1; }

PIP_LOCK="${HERMES_REQUIREMENTS_LOCK:-}"
if [ -z "$PIP_LOCK" ] && [ -f "$HERE/../dist/requirements.lock" ]; then
    PIP_LOCK="$HERE/../dist/requirements.lock"
fi
if [ -n "$PIP_LOCK" ]; then
    [ -f "$PIP_LOCK" ] || { warn "HERMES_REQUIREMENTS_LOCK not found: $PIP_LOCK"; exit 1; }
    PIP_ARGS=(--require-hashes -r "$PIP_LOCK")
    ok "using hash-enforced requirements lock: $PIP_LOCK"
else
    PIP_ARGS=(-r "$WORK/requirements.txt")
fi
if "$VENV/bin/pip" install "${PIP_ARGS[@]}" > "$WORK/core.log" 2>&1; then
    ok "core deps installed"
else
    warn "core deps FAILED — see the tail below"
    tail -15 "$WORK/core.log" | sed 's/^/    /'
    exit 1
fi
ok "note: on i386 the C/Rust deps (cryptography, pydantic-core, Pillow, psutil, pyyaml, …)"
ok "      build from source; pip downloads a Rust toolchain into ~/.cache/puccinialin"

# --- 4. pillow-heif (HEIC decoding) -----------------------------------------
say "pillow-heif (HEIC decoding)"
if "$VENV/bin/python" -c 'import pillow_heif' >/dev/null 2>&1; then
    ok "already importable: $("$VENV/bin/python" -c 'import pillow_heif; print(pillow_heif.__version__)' 2>/dev/null)"
else
    # Not a plain `pip install`: there are no i686 wheels, and Debian bookworm's
    # libheif (1.15.1) is too old even for pillow-heif 1.4.0. Debian trixie
    # (1.23.6) and Alpine 3.25 (1.23.7) are new enough and are used as-is.
    # See install-pillow-heif-i386.sh.
    if [ -f "$HERE/install-pillow-heif-i386.sh" ]; then
        say "building HEIC support (see install-pillow-heif-i386.sh)"
        if bash "$HERE/install-pillow-heif-i386.sh" "$VENV"; then
            ok "pillow-heif installed"
        else
            warn "pillow-heif install failed"
            warn "hermes still runs; HEIC images just cannot be decoded"
        fi
    else
        warn "install-pillow-heif-i386.sh not found — skipping HEIC support"
    fi
fi

# --- 5. hermes itself -------------------------------------------------------
say "hermes-agent"
"$VENV/bin/pip" install -e "$TARGET" --no-deps > "$WORK/hermes.log" 2>&1 \
    && ok "installed (editable, --no-deps)" \
    || { warn "install failed"; tail -15 "$WORK/hermes.log" | sed 's/^/    /'; exit 1; }

# --- 6. the 32-bit heap clamp patch -----------------------------------------
say "32-bit heap clamp"
PATCH="$HERE/../patches/0001-32bit-heap-clamp.patch"
LAUNCH="$TARGET/hermes_cli/main_tui_launch.py"
if [ ! -f "$LAUNCH" ]; then
    warn "main_tui_launch.py not found — cannot apply the mandatory 32-bit heap clamp"
    exit 1
elif grep -q 'sys\.maxsize < 2 \*\* 32' "$LAUNCH"; then
    ok "already applied"
elif [ -f "$PATCH" ]; then
    if patch -p1 -d "$TARGET" --forward -F 3 < "$PATCH" > "$WORK/patch.log" 2>&1; then
        ok "applied $PATCH ($(grep -o 'offset [-0-9]* lines\|succeeded at [0-9]*' "$WORK/patch.log" | head -1))"
    else
        warn "mandatory heap-clamp patch failed — see below"
        warn "V8 will abort with 'Reached heap limit' without it"
        sed 's/^/    /' "$WORK/patch.log"
        exit 1
    fi
else
    warn "patch file not found at $PATCH"
    exit 1
fi

# --- 7. TUI bundle ------------------------------------------------------------
# The TUI bundle is architecture-independent JavaScript. Shipping the prebuilt
# bundle at hermes_cli/tui_dist/entry.js is the first thing main_tui_launch.py
# looks for, so the i386 target needs no npm/pnpm at all.
say "TUI bundle"
BUNDLE="$HERE/../dist/ui-tui-entry.js"
if [ "${HERMES_TUI_DEV:-0}" = "1" ] && [ -f "$HERE/../dist/ui-tui-entry.dev.js" ]; then
    BUNDLE="$HERE/../dist/ui-tui-entry.dev.js"
fi
if [ -f "$BUNDLE" ]; then
    hi_verify_sha256 "$BUNDLE" "$HERE/../dist/SHA256SUMS" || { warn "TUI bundle failed checksum verification — refusing to install it"; exit 1; }
    mkdir -p "$TARGET/hermes_cli/tui_dist" || { warn "could not create tui_dist directory"; exit 1; }
    cp "$BUNDLE" "$TARGET/hermes_cli/tui_dist/entry.js" || { warn "could not copy TUI bundle"; exit 1; }
    ok "installed prebuilt bundle -> hermes_cli/tui_dist/entry.js ($(stat -c %s "$TARGET/hermes_cli/tui_dist/entry.js" 2>/dev/null || echo '?') bytes)"
elif [ -f "$TARGET/hermes_cli/tui_dist/entry.js" ]; then
    ok "prebuilt bundle already present (hermes_cli/tui_dist/entry.js)"
elif [ -f "$TARGET/ui-tui/dist/entry.js" ]; then
    ok "prebuilt bundle already present (ui-tui/dist/entry.js)"
else
    warn "no prebuilt bundle in dist/ or checkout — falling back to npm"
    NPM_INSTALL=(npm install)
    if [ -f "$TARGET/package-lock.json" ]; then NPM_INSTALL=(npm ci); fi
    if ( cd "$TARGET" && "${NPM_INSTALL[@]}" --workspace ui-tui --no-audit --no-fund > "$WORK/npm.log" 2>&1 \
         && npm run build --workspace ui-tui >> "$WORK/npm.log" 2>&1 ); then
        ok "npm ${NPM_INSTALL[1]} + build --workspace ui-tui"
    else
        warn "npm install/build failed — see tail below"
        tail -8 "$WORK/npm.log" | sed 's/^/    /'
        warn "check that the pinned ref ($HERMES_I386_REF) still uses npm workspaces"
        exit 1
    fi
fi

# --- 8. launcher ------------------------------------------------------------
say "launcher"
NODE_BIN_DEFAULT="$PREFIX/bin/node"
HERMES_BIN="$VENV/bin/hermes"
mkdir -p "$(dirname "$LAUNCHER")" || { warn "could not create launcher directory for $LAUNCHER"; exit 1; }
"$VENV/bin/python" - "$LAUNCHER" "$NODE_BIN_DEFAULT" "$HERMES_BIN" <<'PY' || { warn "could not write launcher"; exit 1; }
import os, sys

path, node_bin, hermes_bin = sys.argv[1:4]

def shq(value):
    return "'" + value.replace("'", "'\"'\"'") + "'"

body = f"""#!/bin/bash
# Launch the hermes-agent TUI on i386 (generated by provision-hermes-i386.sh).
# Node >= 20 is required (the TUI uses the 'v' regex flag); Node 22.22+ / 24 / 26
# satisfy the pinned engines floor. On Debian 12 apt's node is 18 — the kit's
# node22 prefix is preferred below.
NODE_DEFAULT={shq(node_bin)}
NODE_BIN="${{HERMES_NODE:-$NODE_DEFAULT}}"
if [ ! -x "$NODE_BIN" ] && command -v node >/dev/null 2>&1; then
    NODE_BIN="$(command -v node)"
fi
export HERMES_NODE="$NODE_BIN"
# 32-bit V8 cannot reserve a multi-GB heap in a 4GB address space.
case " ${{NODE_OPTIONS:-}} " in
    *--max-old-space-size=*) ;;
    *) export NODE_OPTIONS="${{NODE_OPTIONS:+$NODE_OPTIONS }}--max-old-space-size=700" ;;
esac
exec {shq(hermes_bin)} --tui "$@"
"""
fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o755)
with os.fdopen(fd, "w") as fh:
    fh.write(body)
os.chmod(path, 0o755)
PY
ok "wrote $LAUNCHER (points at $TARGET)"

# put it on PATH (root-linking into a user-writable venv is opt-in)
if [ "${HERMES_I386_ALLOW_SUDO_LINK:-0}" = "1" ] && { [ "$(id -u)" = "0" ] || sudo -n true 2>/dev/null; }; then
    if hi_link_usr_local "$VENV/bin/hermes" hermes; then
        ok "linked /usr/local/bin/hermes -> $VENV/bin/hermes"
    else
        warn "did not create /usr/local/bin/hermes; add $VENV/bin to PATH or use ~/hermes-tui"
    fi
else
    warn "not linking /usr/local/bin/hermes (opt-in: HERMES_I386_ALLOW_SUDO_LINK=1); use ~/hermes-tui or add $VENV/bin to PATH"
fi

# --- 9. config stub ---------------------------------------------------------
say "config"
mkdir -p "$HHOME"
if [ ! -f "$HHOME/config.yaml" ]; then
    cat > "$HHOME/config.yaml" <<'CFG'
model:
  default: deepseek-chat
  provider: deepseek
  base_url: https://api.deepseek.com/v1

# Tool packages to load. These are the ids from tools/toolsets.py
# (CONFIGURABLE_TOOLSETS). A typo silently yields zero tools.
toolsets:
  - terminal
  - file
  - web
  - skills
  - memory
  - todo
  - vision
  - tts
  - clarify
CFG
    ok "wrote $HHOME/config.yaml (edit the model/provider)"
else
    ok "kept existing $HHOME/config.yaml"
fi
if [ ! -f "$HHOME/.env" ]; then
    : > "$HHOME/.env"
    ok "created $HHOME/.env (add your API key)"
fi
chmod 600 "$HHOME/.env" 2>/dev/null || true
chmod 600 "$HHOME/config.yaml" 2>/dev/null || true

# --- 10. verify -------------------------------------------------------------
say "verification"
if ! "$VENV/bin/python" - <<'PY'
hard = ["hermes_cli", "hermes_state", "tui_gateway", "openai", "cryptography",
        "psutil", "PIL", "pydantic"]
optional = ["yaml", "anydoc", "truststore", "defusedxml"]
bad = 0
for m in hard:
    try:
        __import__(m); print(f"  + {m}")
    except Exception as e:
        print(f"  ! {m}: {type(e).__name__}: {str(e)[:50]}"); bad += 1
for m in optional:
    try:
        __import__(m); print(f"  + {m}")
    except Exception:
        print(f"  - {m}: not installed (optional / ref-dependent)")
print(f"  --- {len(hard)-bad}/{len(hard)} required imports resolve")
raise SystemExit(1 if bad else 0)
PY
then
    warn "required Python imports failed — see above"
    exit 1
fi
HV_OUT="$("$VENV/bin/hermes" --version 2>&1)"; HV_RC=$?
HV="$(printf '%s\n' "$HV_OUT" | head -1)"
if [ "$HV_RC" -eq 0 ] && [ -n "$HV" ]; then
    printf '  + hermes: %s\n' "$HV"
else
    warn "hermes --version failed (exit $HV_RC): ${HV:-no output}"
    exit 1
fi

say "done"
cat <<EOF
  Launch with:   ~/hermes-tui        (or add $VENV/bin to PATH and run: hermes --tui)
  Expect ~25 s to first prompt on a slow CPU — the tool-registry capability
  probes run serially. The banner shows '0 tools · 0 skills' until they finish,
  then updates to the real counts.
EOF
