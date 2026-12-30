# hermes-i386

Provisioning kit for running **hermes-agent** on **i386 (32-bit x86) Linux**.

Developed and verified on a Lenovo ThinkPad X60s (Intel Core Duo L2500, 3.2 GB RAM)
with **Debian 12 "bookworm" i386** (glibc) and **Alpine Linux i386** (musl).
The scripts auto-detect the distro/libc and adapt accordingly.

> **Pinned upstream.** This kit provisions hermes-agent **`v2026.9.24`**
> (`f97608f`, "v0.21.5"), the last upstream release that still supports i386 end
> to end. Later upstream drops i686 in `hermes_cli/pm/store.py:current_target()`
> (only arm64/x64), requires Node `>=26` and refuses npm in favour of pnpm —
> see `docs/FINDINGS.md` §10. Override with `HERMES_REF=<tag|sha>` at your own
> risk; the dep list and TUI bundle are derived from the pinned ref.
>
> **Alpine note.** The prebuilt Node 22.22 in `dist/` is glibc-linked and does
> **not** run on musl (the installer refuses with instructions). On Alpine use
> the distribution's `nodejs` package (`apk add nodejs`): Alpine 3.25 ships Node
> 26 and Alpine 3.23/3.24 ship Node 24 — both satisfy the pinned
> `engines.node "^22.22.0 || ^24.11.0 || >=26.0.0"`. No npm is needed on the
> target at all: the TUI ships as a prebuilt bundle.
>
> **Python ceiling on Alpine 3.25.** The pinned hermes-agent
> `requires-python = ">=3.11,<3.14"`; Alpine 3.25's default Python is 3.14.
> Put a Python 3.13/3.12 interpreter on `PATH` as `python3.13` (or pass
> `PYTHON=/opt/python3.13/bin/python3.13`) and the kit auto-selects it; Alpine
> 3.23 with its default Python 3.12 needs no extra step.

---

## Why this exists

hermes-agent's `package.json` pins `engines.node: "^22.22.0 || ^24.11.0 || >=26.0.0"`
and `.npmrc` sets `engine-strict=true`, i.e. a hard gate — and there is no 32-bit
Node at that version from upstream:

| Source | i386 status |
|---|---|
| nodejs.org | No `linux-x86` builds from v10 onward (404); they existed up to v8 |
| unofficial-builds.nodejs.org | No `linux-x86` |
| Debian bookworm | Node **18.20.4** only |
| Debian trixie | Node **20.19.2** only (needs GLIBC 2.38) |
| Debian forky / sid | Node **24.24.0** exists for i386 — but requires **GLIBC 2.43** |

That last row is the trap: Debian's i386 Node 24 is dynamically linked against
glibc 2.43 — newer than any released Debian (bookworm 2.36, trixie 2.41).
It cannot be loaded, and no flag works around it.

**So this kit ships a purpose-built Node 22.22.0 for i386 (Debian/glibc).**
On Alpine, the distribution's musl-linked Node is new enough and is used instead.

---

## Contents

```
Makefile   make all / node / provision / verify / build-node / checksum ...
dist/      prebuilt Node 22.22.0 for i386 (glibc: Debian), prebuilt TUI bundle,
           prebuilt libheif 1.23.0 for i386 (glibc: Debian bookworm), SHA256SUMS
scripts/   lib.sh (shared helpers), install-node-i386.sh,
           provision-hermes-i386.sh, provision-all.sh, verify-i386.sh,
           build-node-i386.sh, install-pillow-heif-i386.sh, setup-git-access.sh
patches/   the one source patch hermes needs on 32-bit (V8 heap clamp)
docs/      the constraints we hit and why the workarounds exist
```

| Target | Does |
|---|---|
| `make all` | checksum + `node` + `provision` + `verify` |
| `make checksum` | verify the dist artifacts against `SHA256SUMS` |
| `make node` | install the prebuilt Node for i386 (Debian/glibc; skipped on musl) |
| `make provision` | venv, deps from pinned pyproject, heap patch, TUI bundle, launcher, config |
| `make verify` | check the installation (non-zero exit on failure) |
| `make build-node` | rebuild Node from source (needs root; ~63 min on 8 cores, ~10 min on 24 cores), copy to `dist/`, update `SHA256SUMS` |
| `make build-tui` | rebuild `dist/ui-tui-entry.js` from the pinned ref, production/minified, update `SHA256SUMS` |
| `make sign-checksum` | GPG-sign `dist/SHA256SUMS` → `dist/SHA256SUMS.sig` |
| `make check` | local CI gate: syntax, shellcheck, checksum, semver, help smoke tests |
| `make test-install` | self-test: install Node into a throwaway prefix (no system links) |
| `make pull` | update this checkout from origin |
| `make clean` | remove the installed Node prefix, its `/usr/local/bin` links, kit-generated launcher and `/usr/local/bin/hermes` link |

| Script | Does |
|---|---|
| `scripts/lib.sh` | shared helpers: platform detection, checksums, disk check, semver |
| `scripts/provision-all.sh` | the one-shot: checksums + Node + hermes + verify (what `make all` does) |
| `scripts/install-node-i386.sh` | install the prebuilt Node (verified), capability-check |
| `scripts/provision-hermes-i386.sh` | hermes itself: checkout, venv, deps, patch, bundle, launcher, config |
| `scripts/verify-i386.sh` | standalone verification, usable as a CI/preflight gate |
| `scripts/build-node-i386.sh` | rebuild Node from source in a bookworm i386 chroot |
| `scripts/setup-git-access.sh` | record the git host key + create/authorize a client key |
| `scripts/install-pillow-heif-i386.sh` | libheif + pillow-heif for HEIC decoding |
| `scripts/build-tui-bundle.sh` | rebuild the production/minified TUI bundle (or dev bundle) |
| `scripts/sign-dist.sh` | detach-sign `dist/SHA256SUMS` with GPG |

---

## Quick start on a new i386 machine

```sh
git clone https://github.com/Va55/hermes-i386.git
cd hermes-i386

make all          # verify artifacts + install Node + provision hermes + verify
```

On Alpine, install the toolchain + system node first (the script prints the exact
`apk add` line if anything is missing):

```sh
sudo apk add --no-cache python3 python3-dev build-base linux-headers \
     openssl-dev libffi-dev zlib-dev libjpeg-turbo-dev tiff-dev freetype-dev \
     cmake pkgconf git curl ca-certificates patch libde265-dev libheif-dev \
     nodejs rust cargo
make all          # node step is skipped on musl; system node is used
```

On Alpine 3.25, also provide Python 3.13/3.12 (the distro default is 3.14 and
the pinned hermes-agent requires `>=3.11,<3.14`). Build Python 3.13 into
`/opt/python3.13`, then either link `/usr/local/bin/python3.13` so the kit
auto-detects it or pass `PYTHON=`:

```sh
sudo apk add --no-cache build-base openssl-dev libffi-dev zlib-dev bzip2-dev \
     xz-dev sqlite-dev readline-dev ncurses-dev util-linux-dev gdbm-dev
curl -fsSLO https://www.python.org/ftp/python/3.13.18/Python-3.13.18.tgz
echo '99dbc847fb6a3fb26358370fb4c591215864116ebb584f2b89ab0b74c51dfa2a  Python-3.13.18.tgz' | sha256sum -c -
tar xzf Python-3.13.18.tgz && cd Python-3.13.18
./configure --prefix=/opt/python3.13 --with-ensurepip=install
make -j"$(nproc)" && sudo make install
sudo ln -sf /opt/python3.13/bin/python3.13 /usr/local/bin/python3.13
cd - && make all        # auto-detects python3.13
# or: PYTHON=/opt/python3.13/bin/python3.13 make all
```

(`rust cargo` from apk is required on Alpine: rustup has no
`i686-unknown-linux-musl` target, so pip's automatic Rust bootstrap — used for
cryptography / pydantic-core / firecrawl-anydoc — cannot work there.)

`git clone https://github.com/Va55/hermes-i386.git` needs no setup (public repo).

Both `make all` and `bash scripts/provision-all.sh` are idempotent — re-run them
freely.

### Individual steps

```sh
make node         # just install the prebuilt Node for i386
make provision    # just set up hermes-agent
make verify       # just check the resulting installation
```

`make verify` also works standalone against an existing install:

```sh
bash scripts/verify-i386.sh [HERMES_SRC] [NODE_PREFIX]
# env: HERMES_VENV=/path/to/venv  HERMES_LAUNCHER=/path/to/launcher
```

It exits non-zero on hard failures, so it is safe to use as a gate.

### Requirements

- A real 32-bit x86 host (`i386`/`i686`, `getconf LONG_BIT=32`). The scripts
  refuse to run on amd64/other hosts unless `HERMES_I386_ALLOW_NON_I386=1` is set.
  `patch` is required for the mandatory heap clamp.
- Python `>=3.11,<3.14` (the pinned pyproject's `requires-python`). The kit
  auto-detects a compatible `python3`/`python3.13`/`python3.12`/`python3.11`, or
  accepts `PYTHON=/path/to/python`. Hashed dependencies for i386 are in
  `dist/requirements.lock` (used automatically when present, with
  `pip --require-hashes`).
- The prebuilt Node/libheif are built with SSE2 enabled, so the CPU must support SSE2
  (any Pentium 4 / Core / later x86; not Geode/Pentium III).
- ~2.5 GB free disk on the target (`HERMES_MIN_FREE_MB` overrides; the check runs
  before cloning). A shallow checkout is ~300 MB; the C/Rust wheels compile from
  source and pip downloads a Rust toolchain into `~/.cache/puccinialin` (~0.9 GB).
- On i386, expect the first `make provision` to take **30-60 minutes** on a
  Core Duo-class CPU (Rust: cryptography, pydantic-core, firecrawl-anydoc, jiter;
  C: Pillow, psutil, pyyaml, uvloop, httptools, watchfiles, cffi, markupsafe).

If you need to rebuild Node from source (different version, different libc
target, or you do not trust the prebuilt binary), see
`scripts/build-node-i386.sh` and `docs/BUILD-NOTES.md`.

The pinned hermes-agent source (`v2026.9.24`, `f97608f`, `v0.21.5`) is
preserved in `vendor/hermes-agent-v2026.9.24/` with provenance in
`vendor/README.md`. If the upstream clone fails, `provision-hermes-i386.sh`
automatically falls back to that snapshot; it also accepts the marker there
as commit verification.

---

## What the target machine ends up with

- `~/node22/` — Node 22.22.0, ia32, glibc (Debian only), including its `LICENSE`
- PATH: add `~/node22/bin` to your shell profile. Root-linking into
  `/usr/local/bin/{node,npm,npx,corepack}` is **opt-in** (`--link` for
  `install-node-i386.sh`, or `HERMES_I386_ALLOW_SUDO_LINK=1`) because those
  links point into a user-writable prefix. Apt's node/npm are left untouched.
- System-wide alternative: `sudo bash scripts/install-node-i386.sh --system`
  installs root-owned Node into `/opt/node22` and links `/usr/local/bin/*`
  (no user-writable symlink target). For a root-owned hermes install, run
  `sudo HERMES_SRC=/opt/hermes-agent HERMES_HOME=/etc/hermes \
  HERMES_LAUNCHER=/usr/local/bin/hermes-tui HERMES_I386_ALLOW_SUDO_LINK=1 \
  bash scripts/provision-hermes-i386.sh` (no user-writable venv is exposed via
  `/usr/local/bin`).
- `~/hermes-agent/` — hermes-agent **v2026.9.24** checkout with a venv at `venv/`
- `hermes_cli/tui_dist/entry.js` — the prebuilt TUI bundle (no npm install needed)
- `~/hermes-tui` — launcher that pins `HERMES_NODE` and the 32-bit heap clamp
- `/usr/local/bin/hermes` is opt-in for the same reason
  (`HERMES_I386_ALLOW_SUDO_LINK=1`); otherwise use `~/hermes-tui` or add the
  venv's `bin` to PATH
- `~/.hermes/` — config directory (`.env` and `config.yaml` chmod 600)

---

## The things that are non-obvious

1. **The upstream ref is pinned to `v2026.9.24`** (commit `f97608f1`) and the
   checkout HEAD is verified against that commit. It is the last release with
   i386 support: `hermes_cli/pm/store.py:current_target()` only knows
   arm64/x64 in later versions and raises
   `RuntimeError: unsupported architecture: i686` when the TUI starts; later
   releases also require Node `>=26` and pnpm-only installs. The kit clones
   `--depth 1 --branch v2026.9.24`.

2. **The heap clamp patch is mandatory.** V8 on ia32 cannot reserve a multi-GB
   heap in a 4 GB address space. hermes asks for 8192 MB by default, so Node
   aborts within ~150 ms. No Node version fixes this — it is an address-space
   fact. `patches/0001-32bit-heap-clamp.patch` clamps the default to 700 MB for
   32-bit interpreters (`sys.maxsize < 2 ** 32`).

3. **The TUI is a prebuilt JS bundle.** `dist/ui-tui-entry.js` (built from the
   pinned ref with `NODE_ENV=production` defined for esbuild and minify enabled;
   ~1.3 MB instead of ~3.8 MB) is installed to `hermes_cli/tui_dist/entry.js`,
   which `main_tui_launch.py` prefers before any npm/esbuild path. So the i386
   target needs **no npm/pnpm at all**. `make build-tui` reproduces it;
   `TUI_BUNDLE_MODE=development make build-tui` produces an unminified
   development bundle (`dist/ui-tui-entry.dev.js`), installed with
   `HERMES_TUI_DEV=1`.

4. **Dependencies are generated from the pinned checkout's `pyproject.toml`**
   (PEP 508 markers evaluated with the actual venv interpreter/platform
   environment; `HERMES_MARKER_PYTHON_VERSION` overrides only if needed). No
   hand-maintained pin list to drift; `dist/requirements.lock` provides
   `--require-hashes` enforcement. `pillow-heif` is excluded and handled
   separately.

5. **`pillow-heif` needs a new enough libheif.** There are no i686 wheels for
   any pillow-heif in the pinned range. libheif 1.23.x is required:
   - Debian trixie (1.23.6) / Alpine 3.25 (1.23.7) — install `libheif-dev` and
     use the system library;
   - Debian bookworm (1.15.1) — too old, so `dist/libheif-1.23.0-i386.tar.gz`
     (glibc, i386) is installed to `/usr/local` and pillow-heif is compiled with
     an rpath so the loader picks it over the system copy.

6. **Artifacts are checksum-gated (fail-closed).** `make checksum` /
   `provision-all.sh` verify `dist/SHA256SUMS` and reject unlisted artifacts;
   `install-node-i386.sh` / `install-pillow-heif-i386.sh` refuse to install a
   file with a missing/mismatched checksum (override only with the explicit
   `--no-checksum` flag). `make sign-checksum` creates `dist/SHA256SUMS.sig`
   and, when present, it is verified with gpg; set
   `HERMES_I386_REQUIRE_SIGNED_DIST=1` to require a signature. Optional hashed
   Python installs are supported through `HERMES_REQUIREMENTS_LOCK=<lockfile>`
   (or `dist/requirements.lock`, consumed with `pip --require-hashes`).

7. **Licences travel with the binaries.** `dist/node22.22.0-i386.tar.gz` now
   includes Node's full `LICENSE`; `dist/libheif-1.23.0-i386.tar.gz` includes
   libheif/de265 `COPYING`, a `SOURCE-OFFER.txt` and the libheif source archive
   under `SOURCES/`; `dist/NOTICE-ui-tui.txt` carries the hermes-agent and
   bundled npm package licence notices for the TUI bundle.

---

## Verified end state

```
node -v          v22.22.0   (ia32 / linux / v8 12.4.254.21-node.33, glibc <= 2.34)
npm -v           10.9.4     (not required on the target)
hermes           Hermes Agent v0.21.5 (2026.9.24)
TUI bundle       hermes_cli/tui_dist/entry.js, started without npm
```

See `docs/FINDINGS.md` for the full constraint list and `docs/BUILD-NOTES.md`
for build timings and the two source fixes required.

---

## Related projects (same author, same 32-bit + musl stack)

- **hermes-i386 needs a browser for automation?** Your i386 agent has no headless
  browser out of the box — **no glibc** required and a **32-bit port** included:
  [Va55/lightpanda-static](https://github.com/Va55/lightpanda-static) — fully static,
  pure-musl Lightpanda builds (x86_64 & i386) that run on the same Debian/Alpine i386
  boxes this kit provisions. Its i386 V8 port pairs with this kit's i386 Node/V8.
