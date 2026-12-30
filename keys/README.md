# Node.js release signing keys

Vendored from `https://github.com/nodejs/release-keys` commit
`aa9c60e03ede6da1e133786ee621a6083b3a5e71` (keys/ directory).
`scripts/build-node-i386.sh` imports these public keys inside the build chroot
and verifies `SHASUMS256.txt.sig` before accepting `SHASUMS256.txt` and the
Node.js source tarball.

No private keys are stored here.
