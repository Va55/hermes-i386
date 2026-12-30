# dist/ — prebuilt artifacts

All files here are listed in `SHA256SUMS`; `make checksum` verifies them and the
installers verify the individual file before extracting it.

## node22.22.0-i386.tar.gz

Purpose-built **Node.js 22.22.0 for i386 (ia32)**, targeting Debian 12 bookworm.

Built from source in a bookworm i386 chroot on an 8-core amd64 host, because:

- nodejs.org stopped publishing `linux-x86` tarballs after v8 (404 for v10+)
- Debian's own i386 Node 24 requires **GLIBC_2.43**, which no released Debian has

Built in a bookworm chroot so the binary's GLIBC ceiling stays at **2.34**,
which runs on bookworm (2.36) and newer.

| Property | Value |
|---|---|
| Version | 22.22.0 |
| Arch | ia32 (Intel i386) |
| V8 | 12.4.254.21-node.33 |
| GLIBC ceiling | 2.34 |
| Bundled npm | 10.9.4 |
| Linkage | dynamic, glibc-linked (interpreter `/lib/ld-linux.so.2`); glibc only — **not** static, **not** musl |
| Runs on | Debian-family i386 with glibc >= 2.34 (bookworm, trixie, sid). Does **not** run on Alpine/musl |
| Size | ~43 MB compressed (node + npm + npx + corepack, stripped) |

### Install

```sh
tar xzf node22.22.0-i386.tar.gz -C ~/
# -> ~/node22/bin/{node,npm,npx,corepack}
export PATH="$HOME/node22/bin:$PATH"
node --version   # v22.22.0
```

Or use `scripts/install-node-i386.sh`, which verifies the checksum, creates the
`/usr/local/bin` symlinks for the default prefix, refuses on musl, and runs the
capability checks.

### Reproducing

`scripts/build-node-i386.sh 22.22.0` rebuilds this from source (the tarball is
verified against nodejs.org's `SHASUMS256.txt`). Expect ~63 minutes on 8 cores.
See `docs/BUILD-NOTES.md`. After a rebuild, regenerate `SHA256SUMS`.

### Trust

This is a locally-built binary, not a distribution artifact. If you would rather
not trust a prebuilt blob, build it yourself — the script is the whole recipe.

## ui-tui-entry.js

Prebuilt **hermes-agent TUI bundle** (architecture-independent JavaScript),
built from upstream tag **`v2026.9.24`** (`f97608f`, v0.21.5) with Node 26 /
npm 11 on an amd64 host:

```sh
git clone --depth 1 --branch v2026.9.24 https://github.com/NousResearch/hermes-agent.git
cd hermes-agent
npm install --workspace ui-tui --no-audit --no-fund     # added 163 packages in 7 s
npm run build --workspace ui-tui                        # esbuild 0.28.1
# -> ui-tui/dist/entry.js (3.8 MB)
```

`provision-hermes-i386.sh` installs it to
`$HERMES_SRC/hermes_cli/tui_dist/entry.js`. `main_tui_launch.py` checks that
path (and `HERMES_TUI_DIR`/`ui-tui/dist/entry.js`) before any npm/esbuild path,
so the i386 target needs **no npm at all**. A rebuild is only needed when the
pinned upstream ref changes.

## libheif-1.23.0-i386.tar.gz

Prebuilt **libheif 1.23.0 for i386**, decode-only (LIGHT mode), **glibc-linked**
— for Debian 12 bookworm only.

pillow-heif cannot be installed on i386 without a new enough libheif: there are
no i686 wheels for `pillow-heif >= 1.3.0`, and bookworm ships libheif 1.15.1
(too old for pillow-heif 1.4.0). Debian trixie (1.23.6) and Alpine 3.25 (1.23.7)
are new enough and use their own packages — this cache is only used when
`pkg-config` cannot find libheif >= 1.23.0 and the host is glibc.

Built by pillow-heif's own `libheif/build_libs.py` in 32-bit LIGHT mode
(`-DWITH_X265=OFF`): it decodes `.heic` but cannot write it. hermes only decodes.

| Property | Value |
|---|---|
| libheif | 1.23.0 |
| Arch | i386 |
| libc | glibc (`NEEDED libc.so.6`, `ld-linux.so.2`, `libde265.so.0`) — **not** musl |
| Encoder | none (x265 off) |
| Decoder | libde265 (HEVC) |
| Contains | `lib/libheif.so{,.1,.1.23.0}`, `include/libheif/*.h`, `lib/pkgconfig/libheif.pc` |
| Size | ~1.1 MB |

Symlinks are relative inside `lib/` (`libheif.so -> libheif.so.1 ->
libheif.so.1.23.0`). The first release had them pointing at
`libheif-1.23.0-i386/libheif.so.1` — dangling once installed — which made the
pillow-heif link step fail with `cannot find -lheif`.

Consumed automatically by `scripts/install-pillow-heif-i386.sh`; pass
`--no-cache` to force a source build instead.

```sh
# what the installer does with it
tar xzf libheif-1.23.0-i386.tar.gz -C /tmp/x
sudo cp -a /tmp/x/libheif-1.23.0-i386/lib/.     /usr/local/lib/
sudo cp -a /tmp/x/libheif-1.23.0-i386/include/. /usr/local/include/
sudo ldconfig
```

The installer then links pillow-heif with `LDFLAGS=-Wl,-rpath,/usr/local/lib`.
That is not optional — without it the loader can pick the system libheif (see
`docs/FINDINGS.md` §7(d)).

## Checksums

`SHA256SUMS` lists every file above. Regenerate after any rebuild:

```sh
cd dist && sha256sum node22.22.0-i386.tar.gz libheif-1.23.0-i386.tar.gz ui-tui-entry.js > SHA256SUMS
sha256sum -c SHA256SUMS
```
