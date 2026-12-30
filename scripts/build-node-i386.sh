#!/bin/bash
# build-node-i386.sh — build Node.js for i386 (ia32) targeting Debian bookworm.
#
# Run this on a FAST amd64 host with root. It creates (or reuses) a bookworm
# i386 chroot so the resulting binary links against glibc 2.36 and therefore
# runs on Debian 12 i386 targets. Building on the i386 target itself is not
# practical (~30-50x slower).
#
#   sudo bash build-node-i386.sh [VERSION] [CHROOT]
#   sudo bash build-node-i386.sh 22.22.0
#
# Output: <CHROOT>/tmp/node<VERSION>-i386.tar.gz  (node + npm + npx + corepack + LICENSE)
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

NODE_VER="${1:-22.22.0}"
CHROOT="${2:-/srv/i386-bookworm}"
DEBOOTSTRAP_URL="${DEBOOTSTRAP_URL:-https://deb.debian.org/debian}"
if ! printf '%s' "$NODE_VER" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    echo "error: VERSION must be a plain x.y.z semver (got '$NODE_VER')" >&2
    exit 2
fi
hi_validate_destructive_path "$CHROOT" CHROOT || { echo "error: refusing unsafe CHROOT '$CHROOT'" >&2; exit 2; }
# Pinned upstream tarball hash for the version shipped by this kit. Other
# versions fall back to nodejs.org's same-origin SHASUMS256.txt check; set
# NODE_SOURCE_SHA256 to pin one explicitly.
NODE_SOURCE_SHA256="${NODE_SOURCE_SHA256:-}"
if [ -z "$NODE_SOURCE_SHA256" ] && [ "$NODE_VER" = "22.22.0" ]; then
    NODE_SOURCE_SHA256="4c138012bb5352f49822a8f3e6d1db71e00639d0c36d5b6756f91e4c6f30b683"
fi
if [ -n "$NODE_SOURCE_SHA256" ] && ! printf '%s' "$NODE_SOURCE_SHA256" | grep -Eq '^[0-9a-f]{64}$'; then
    echo "error: NODE_SOURCE_SHA256 must be 64 lowercase hex characters" >&2
    exit 2
fi
MAJOR="${NODE_VER%%.*}"
PREFIX="/opt/node${MAJOR}"
ARTIFACT="${CHROOT}/tmp/node${NODE_VER}-i386.tar.gz"

if [ "$(id -u)" != "0" ]; then
    echo "error: must run as root (needs debootstrap/mount/chroot)" >&2
    exit 1
fi

# Keep bind mounts private to this build; exiting destroys them even on signals.
if [ "${HERMES_I386_MOUNT_NS:-0}" != "1" ] && command -v unshare >/dev/null 2>&1 \
   && unshare --mount true 2>/dev/null; then
    export HERMES_I386_MOUNT_NS=1
    exec unshare --mount --propagation private -- /bin/bash "$0" "$@"
fi

echo "=== build-node-i386: Node v${NODE_VER} -> ${PREFIX} ==="
echo "    chroot: $CHROOT"
echo

# --- 1. bookworm i386 chroot ------------------------------------------------
if [ ! -x "${CHROOT}/bin/bash" ]; then
    echo "--- creating bookworm i386 chroot ---"
    command -v debootstrap >/dev/null || {
        apt-get update -qq
        apt-get install -y -qq debootstrap
    }
    debootstrap --arch=i386 --variant=minbase \
        --include=build-essential,python3,git,curl,ca-certificates,xz-utils,wget,pkg-config,file,binutils,gnupg \
        bookworm "$CHROOT" "$DEBOOTSTRAP_URL"
else
    echo "--- reusing existing chroot (debian $(cat "${CHROOT}/etc/debian_version" 2>/dev/null)) ---"
fi

# unmount mounts on exit so the chroot is left clean (private mount ns also
# tears everything down if the script is killed)
cleanup_mounts() {
    for m in dev/pts dev/shm sys proc dev; do
        if mountpoint -q "${CHROOT}/${m}" 2>/dev/null; then
            umount "${CHROOT}/${m}" 2>/dev/null || true
        fi
    done
}
trap cleanup_mounts EXIT

# Minimal /dev: only the nodes a build needs, not the host's whole /dev.
mkdir -p "${CHROOT}/dev" "${CHROOT}/proc" "${CHROOT}/sys"
if ! mountpoint -q "${CHROOT}/dev" 2>/dev/null; then
    mount -t tmpfs -o mode=755,size=4m tmpfs "${CHROOT}/dev" 2>/dev/null || true
fi
if mountpoint -q "${CHROOT}/dev" 2>/dev/null; then
    mkdir -p "${CHROOT}/dev/pts" "${CHROOT}/dev/shm"
    make_dev_node() {  # <name> <c|b> <major> <minor> <mode>
        local path="${CHROOT}/dev/$1"
        [ -e "$path" ] && return 0
        mknod -m "$5" "$path" "$2" "$3" "$4" 2>/dev/null && return 0
        if [ -e "/dev/$1" ]; then
            : > "$path"; mount --bind "/dev/$1" "$path" 2>/dev/null || rm -f "$path"
        fi
    }
    make_dev_node null c 1 3 666
    make_dev_node zero c 1 5 666
    make_dev_node full c 1 7 666
    make_dev_node random c 1 8 666
    make_dev_node urandom c 1 9 666
    make_dev_node tty c 5 0 666
    [ -e "${CHROOT}/dev/ptmx" ] || ln -sf pts/ptmx "${CHROOT}/dev/ptmx" 2>/dev/null || true
    [ -e "${CHROOT}/dev/fd" ] || ln -sf /proc/self/fd "${CHROOT}/dev/fd" 2>/dev/null || true
    mountpoint -q "${CHROOT}/dev/pts" 2>/dev/null || \
        mount -t devpts -o gid=5,mode=620 devpts "${CHROOT}/dev/pts" 2>/dev/null || true
    mountpoint -q "${CHROOT}/dev/shm" 2>/dev/null || \
        mount -t tmpfs -o mode=1777,size=512m tmpfs "${CHROOT}/dev/shm" 2>/dev/null || true
else
    echo "warning: could not mount a tmpfs on ${CHROOT}/dev" >&2
fi

# proc/sys: fresh proc mount, remounted read-only; never expose host block devices.
if ! mountpoint -q "${CHROOT}/proc" 2>/dev/null; then
    mount -t proc proc "${CHROOT}/proc" 2>/dev/null || true
    mount -o remount,bind,ro "${CHROOT}/proc" 2>/dev/null || true
fi
if ! mountpoint -q "${CHROOT}/sys" 2>/dev/null; then
    mount --bind /sys "${CHROOT}/sys" 2>/dev/null || true
    mount -o remount,bind,ro "${CHROOT}/sys" 2>/dev/null || true
fi
cp -f /etc/resolv.conf "${CHROOT}/etc/resolv.conf" 2>/dev/null || true

# Ensure gpg exists in reused chroots (fresh ones include it above).
if ! chroot "$CHROOT" /bin/bash -c 'command -v gpg >/dev/null 2>&1'; then
    echo "--- installing gnupg into chroot for release-signature verification ---"
    chroot "$CHROOT" apt-get update -qq
    chroot "$CHROOT" apt-get install -y -qq gnupg
fi
KEYS_SRC="$HERE/../keys/nodejs-release-keys"
[ -d "$KEYS_SRC" ] && ls "$KEYS_SRC"/*.asc >/dev/null 2>&1 \
    || { echo "error: missing Node release keys in $KEYS_SRC" >&2; exit 1; }
mkdir -p "${CHROOT}/root/nodejs-release-keys"
cp -f "$KEYS_SRC"/*.asc "${CHROOT}/root/nodejs-release-keys/"

# --- 2. fetch + configure ---------------------------------------------------
echo
echo "--- fetching source (verified against nodejs.org SHASUMS256.txt) ---"
chroot "$CHROOT" /bin/bash -c "
set -e
cd /root
BASE=https://nodejs.org/dist/v${NODE_VER}
if [ ! -f node-v${NODE_VER}.tar.xz ]; then
    curl -fSL --retry 3 -o node-v${NODE_VER}.tar.xz \"\$BASE/node-v${NODE_VER}.tar.xz\"
fi
[ -f SHASUMS256.txt ] || curl -fSL --retry 3 -o SHASUMS256.txt \"\$BASE/SHASUMS256.txt\"
[ -f SHASUMS256.txt.sig ] || curl -fSL --retry 3 -o SHASUMS256.txt.sig \"\$BASE/SHASUMS256.txt.sig\"
gpg --batch --quiet --import /root/nodejs-release-keys/*.asc
gpg --batch --verify SHASUMS256.txt.sig SHASUMS256.txt
grep \" node-v${NODE_VER}.tar.xz\$\" SHASUMS256.txt | sha256sum -c -
if [ -n \"${NODE_SOURCE_SHA256}\" ]; then
    printf \"%s  node-v${NODE_VER}.tar.xz\\n\" \"${NODE_SOURCE_SHA256}\" | sha256sum -c -
fi
[ -d node-v${NODE_VER} ] || tar xf node-v${NODE_VER}.tar.xz
echo \"    source: \$(ls -la node-v${NODE_VER}.tar.xz | awk '{print \$5}') bytes (sha256 verified)\"
"

echo
echo "--- configuring for ia32 ---"
echo "    --openssl-no-asm : Node's bundled OpenSSL asm ships unexpanded perlasm"
echo "                       (%ifdef __CET__) that GNU as cannot parse"
echo "    -msse2           : deps/zlib/slide_hash_simd.h uses SSE2 intrinsics,"
echo "                       not enabled by default on i386"
chroot "$CHROOT" /bin/bash -c "
set -e
cd /root/node-v${NODE_VER}
rm -rf out
export CFLAGS='-msse2' CXXFLAGS='-msse2'
./configure --dest-cpu=ia32 --openssl-no-asm --prefix=${PREFIX}
"

# --- 3. build ---------------------------------------------------------------
echo
echo "--- building with $(nproc) jobs (expect 30-70 minutes) ---"
chroot "$CHROOT" /bin/bash -c "
set -e
cd /root/node-v${NODE_VER}
export CFLAGS='-msse2' CXXFLAGS='-msse2'
time make -j\$(nproc)
"

# --- 4. assemble distributable ---------------------------------------------
# NOTE: do not use 'make install' -- it re-triggers a full ICU build.
echo
echo "--- assembling node + npm ---"
chroot "$CHROOT" /bin/bash -c "
set -e
S=/root/node-v${NODE_VER}
P=${PREFIX}
rm -rf \$P
mkdir -p \$P/bin \$P/lib/node_modules

cp \$S/out/Release/node \$P/bin/node
strip \$P/bin/node
[ -f \$S/LICENSE ] && cp \$S/LICENSE \$P/LICENSE

cp -r \$S/deps/npm \$P/lib/node_modules/npm
ln -sf ../lib/node_modules/npm/bin/npm-cli.js \$P/bin/npm
ln -sf ../lib/node_modules/npm/bin/npx-cli.js \$P/bin/npx

if [ -d \$S/deps/corepack ]; then
    cp -r \$S/deps/corepack \$P/lib/node_modules/corepack
    ln -sf ../lib/node_modules/corepack/dist/corepack.js \$P/bin/corepack
fi

cd /opt && tar czf /tmp/node${NODE_VER}-i386.tar.gz \$(basename \$P)
"

chmod 644 "$ARTIFACT" 2>/dev/null || true

# --- 5. verify --------------------------------------------------------------
echo
echo "--- verification ---"
chroot "$CHROOT" /bin/bash -c "
  export PATH=${PREFIX}/bin:\$PATH
  echo \"    node : \$(node --version)\"
  echo \"    npm  : \$(npm --version)\"
  echo \"    arch : \$(node -p 'process.arch + \" / \" + process.platform + \" / v8 \" + process.versions.v8')\"
"
echo "    glibc ceiling : $(objdump -T "${CHROOT}${PREFIX}/bin/node" 2>/dev/null \
        | grep -oE 'GLIBC_[0-9]+\.[0-9]+' | sort -uV | tail -1)"
echo "    artifact      : $ARTIFACT ($(stat -c %s "$ARTIFACT" 2>/dev/null || echo '?') bytes)"
echo
echo "  NOTE: copy this artifact to dist/node${NODE_VER}-i386.tar.gz and regenerate"
echo "        dist/SHA256SUMS (make build-node does both automatically)."
echo
echo "=== done ==="
