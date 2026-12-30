# Third-party notices

This repository redistributes prebuilt components in `dist/`. Their upstream
projects and licences are listed here; full licence texts and corresponding
source should accompany any binary redistribution.

## Node.js (`dist/node22.22.0-i386.tar.gz`)

Built from Node.js v22.22.0 (`https://nodejs.org/dist/v22.22.0/node-v22.22.0.tar.xz`).
Node.js is MIT-licensed and bundles further components (V8, OpenSSL, ICU, zlib,
npm, and others) under their own licences. See
`https://github.com/nodejs/node/blob/v22.22.0/LICENSE` for the full notice.
The hand-assembled tarball includes that LICENSE file at `node22/LICENSE`.

## libheif / libde265 (`dist/libheif-1.23.0-i386.tar.gz`)

Built from pillow-heif's libheif build helper. libheif is licensed under
LGPL-3.0-or-later (`https://github.com/strukturag/libheif/blob/v1.23.0/COPYING`);
it links dynamically to libde265, also LGPL-3.0-or-later
(`https://github.com/strukturag/libde265`). The cached tarball includes
`COPYING`, `COPYING.libde265`, `SOURCE-OFFER.txt`, and the corresponding
libheif source archive under `SOURCES/`.

## TUI bundle (`dist/ui-tui-entry.js`)

Built from `hermes-agent` tag `v2026.9.24` (`f97608f1`) and bundles third-party
npm packages (React, react-reconciler, Ink dependencies, undici, semver and
others) under their respective licences. See the upstream hermes-agent LICENSE
and package licences; the full bundled-package licence inventory is shipped in
`dist/NOTICE-ui-tui.txt` and regenerated when the bundle is rebuilt (check it
if dependencies change).

## Vendored source (`vendor/hermes-agent-v2026.9.24/`)

The pinned hermes-agent v2026.9.24 working tree is included for offline builds.
hermes-agent is MIT-licensed; see `vendor/hermes-agent-v2026.9.24/LICENSE` and
`vendor/README.md` for commit/tag provenance. It is unmodified upstream source
apart from the `.upstream-commit` marker file.
