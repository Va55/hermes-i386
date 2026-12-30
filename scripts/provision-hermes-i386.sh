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
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib.sh"

hi_detect_platform

TARGET="${HERMES_SRC:-$HOME/hermes-agent}"
REPO="${HERMES_REPO:-$HERMES_I386_REPO}"
REF="${HERMES_REF:-$HERMES_I386_REF}"
HHOME="${HERMES_HOME:-$HOME/.hermes}"
PREFIX="${PREFIX:-$HOME/node22}"
VENV="$TARGET/venv"

# make the kit's Node visible in non-login shells (ssh 'cmd', cron, systemd) —
# but only if it actually runs here (a leftover glibc node on musl must not win)
if [ -x "$PREFIX/bin/node" ] && hi_node_runtime_ok "$PREFIX/bin/node"; then
    export PATH="$PREFIX/bin:$PATH"
fi

# scratch dir (no predictable /tmp paths)
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

say()  { hi_say "$@"; }
warn() { hi_warn "$@"; }
ok()   { hi_ok "$@"; }

# --- 0. preconditions -------------------------------------------------------
say "preconditions"
echo "  platform: ${DISTRO} / ${LIBC}"

fail=0
for c in python3 git node; do
    if command -v "$c" >/dev/null 2>&1; then
        ok "$c: $(command -v "$c")"
    else
        warn "$c: MISSING"; fail=1
    fi
done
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
            echo "       cmake pkgconf git curl ca-certificates libde265-dev libheif-dev \\"
            echo "       nodejs rust cargo"
            echo
            echo "  (rust+cargo from apk: rustup has no i686-unknown-linux-musl target, so the"
            echo "   pip/maturin Rust bootstrap cannot build cryptography/pydantic-core on Alpine)"
            ;;
        *)
            echo "Install the missing tools first (Debian):"
            echo "  sudo apt-get install -y build-essential python3 python3-venv python3-dev \\"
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

# python3-venv present?
if ! python3 -c 'import venv' 2>/dev/null; then
    case "$DISTRO" in
        alpine) warn "python3-venv is missing: sudo apk add --no-cache python3" ;;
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
        V="$(python3 - "$TARGET" <<'PY'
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
        if printf '%s' "$REF" | grep -Eq '^[0-9a-f]{7,40}$'; then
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
    HEAD_SHA="$(git -C "$TARGET" rev-parse --short HEAD 2>/dev/null)"
    ok "checked out $HEAD_SHA ($(git -C "$TARGET" describe --tags --always 2>/dev/null))"
else
    warn "$TARGET exists and is not an empty directory (no .git, no pyproject.toml)"
    warn "move it aside or set HERMES_SRC to another path"
    exit 1
fi

[ -f "$TARGET/pyproject.toml" ] || { warn "no pyproject.toml in $TARGET"; exit 1; }
case "$REF" in
    v2026.*) ;;
    "$HERMES_I386_REF") ;;
    *) warn "this kit is verified against $HERMES_I386_REF; $REF may have dropped i386 support (see docs/FINDINGS.md §10)" ;;
esac

# --- 2. venv ----------------------------------------------------------------
say "venv"
if [ ! -x "$VENV/bin/python" ]; then
    python3 -m venv "$VENV" || { warn "venv creation failed"; exit 1; }
    ok "created $VENV"
else
    ok "reusing $VENV"
fi
"$VENV/bin/pip" install -q --upgrade pip setuptools wheel
"$VENV/bin/pip" install -q packaging   # used below to evaluate PEP 508 markers
ok "pip $("$VENV/bin/pip" --version | awk '{print $2}')"

# --- 3. core dependencies ---------------------------------------------------
# Generated from the pinned checkout's pyproject.toml — never hand-maintained.
# Markers are evaluated as-if Python 3.14 (the version hermes targets), on the
# current platform: win32/android/x86_64-only entries drop out, and the
# `python_version >= '3.14'` guards on Debian 12's 3.11 / Alpine's 3.12 do not
# silently drop every dependency.
say "core dependencies (from pyproject.toml)"
"$VENV/bin/python" - "$TARGET/pyproject.toml" "$WORK/requirements.txt" <<'PY'
import sys
try:
    import tomllib
except ModuleNotFoundError:  # py<3.11
    import tomli as tomllib
from packaging.markers import default_environment
from packaging.requirements import Requirement

src, out = sys.argv[1], sys.argv[2]
data = tomllib.load(open(src, "rb"))
deps = data.get("project", {}).get("dependencies", [])

env = default_environment()
# evaluate Python-version guards as the version hermes targets
env.update({
    "python_version": "3.14",
    "python_full_version": "3.14.0",
    "implementation_version": "3.14.0",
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

if "$VENV/bin/pip" install -r "$WORK/requirements.txt" > "$WORK/core.log" 2>&1; then
    ok "core deps installed"
else
    warn "core deps FAILED — see the tail below (full log: $WORK/core.log lost on exit)"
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
    if [ -x "$HERE/install-pillow-heif-i386.sh" ]; then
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
    warn "main_tui_launch.py not found — skipping patch"
elif grep -q 'sys\.maxsize < 2 \*\* 32' "$LAUNCH"; then
    ok "already applied"
elif [ -f "$PATCH" ]; then
    if patch -p1 -d "$TARGET" --forward -F 3 < "$PATCH" > "$WORK/patch.log" 2>&1; then
        ok "applied $PATCH ($(grep -o 'offset [-0-9]* lines\|succeeded at [0-9]*' "$WORK/patch.log" | head -1))"
    else
        warn "patch failed — see below"
        warn "V8 will abort with 'Reached heap limit' without it"
        sed 's/^/    /' "$WORK/patch.log"
    fi
else
    warn "patch file not found at $PATCH"
fi

# --- 7. TUI bundle ------------------------------------------------------------
# The TUI bundle is architecture-independent JavaScript. Shipping the prebuilt
# bundle at hermes_cli/tui_dist/entry.js is the first thing main_tui_launch.py
# looks for, so the i386 target needs no npm/pnpm at all.
say "TUI bundle"
BUNDLE="$HERE/../dist/ui-tui-entry.js"
if [ -f "$BUNDLE" ]; then
    mkdir -p "$TARGET/hermes_cli/tui_dist"
    cp "$BUNDLE" "$TARGET/hermes_cli/tui_dist/entry.js"
    ok "installed prebuilt bundle -> hermes_cli/tui_dist/entry.js ($(stat -c %s "$TARGET/hermes_cli/tui_dist/entry.js" 2>/dev/null || echo '?') bytes)"
elif [ -f "$TARGET/hermes_cli/tui_dist/entry.js" ]; then
    ok "prebuilt bundle already present (hermes_cli/tui_dist/entry.js)"
elif [ -f "$TARGET/ui-tui/dist/entry.js" ]; then
    ok "prebuilt bundle already present (ui-tui/dist/entry.js)"
else
    warn "no prebuilt bundle in dist/ or checkout — falling back to npm"
    if ( cd "$TARGET" && npm install --workspace ui-tui > "$WORK/npm.log" 2>&1 \
         && npm run build --workspace ui-tui >> "$WORK/npm.log" 2>&1 ); then
        ok "npm install + build --workspace ui-tui"
    else
        warn "npm install/build failed — see tail below"
        tail -8 "$WORK/npm.log" | sed 's/^/    /'
        warn "check that the pinned ref ($HERMES_I386_REF) still uses npm workspaces"
    fi
fi

# --- 8. launcher ------------------------------------------------------------
say "launcher"
NODE_BIN_DEFAULT="$PREFIX/bin/node"
cat > "$HOME/hermes-tui" <<LAUNCH
#!/bin/bash
# Launch the hermes-agent TUI on i386 (generated by provision-hermes-i386.sh).
# Node >= 20 is required (the TUI uses the 'v' regex flag); Node 22.22+ / 24 / 26
# satisfy the pinned engines floor. On Debian 12 apt's node is 18 — the kit's
# node22 prefix is preferred below.
NODE_BIN="\${HERMES_NODE:-$NODE_BIN_DEFAULT}"
if [ ! -x "\$NODE_BIN" ] && command -v node >/dev/null 2>&1; then
    NODE_BIN="\$(command -v node)"
fi
export HERMES_NODE="\$NODE_BIN"
# 32-bit V8 cannot reserve a multi-GB heap in a 4GB address space.
export NODE_OPTIONS="\${NODE_OPTIONS:---max-old-space-size=700}"
exec "$TARGET/venv/bin/hermes" --tui "\$@"
LAUNCH
chmod +x "$HOME/hermes-tui"
ok "wrote $HOME/hermes-tui (points at $TARGET)"

# put it on PATH
if sudo -n true 2>/dev/null; then
    sudo -n ln -sf "$VENV/bin/hermes" /usr/local/bin/hermes
    ok "linked /usr/local/bin/hermes -> $VENV/bin/hermes"
else
    warn "no passwordless sudo; add $VENV/bin to PATH or use ~/hermes-tui"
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
[ -f "$HHOME/.env" ] || { : > "$HHOME/.env"; chmod 600 "$HHOME/.env"; ok "created $HHOME/.env (add your API key)"; }

# --- 10. verify -------------------------------------------------------------
say "verification"
"$VENV/bin/python" - <<'PY'
mods = ["hermes_cli","hermes_state","tui_gateway","openai","cryptography",
        "yaml","psutil","PIL","pydantic","anydoc"]
bad = 0
for m in mods:
    try:
        __import__(m); print(f"  + {m}")
    except Exception as e:
        print(f"  ! {m}: {type(e).__name__}: {str(e)[:50]}"); bad += 1
print(f"  --- {len(mods)-bad} ok / {bad} failed")
PY
printf '  + hermes: %s\n' "$("$VENV/bin/hermes" --version 2>&1 | head -1)"

say "done"
cat <<EOF
  Launch with:   hermes --tui        (or ~/hermes-tui)
  Expect ~25 s to first prompt on a slow CPU — the tool-registry capability
  probes run serially. The banner shows '0 tools · 0 skills' until they finish,
  then updates to the real counts.
EOF
