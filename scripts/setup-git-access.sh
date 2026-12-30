#!/bin/bash
# setup-git-access.sh — make `git clone` of this repo work on a fresh machine.
#
#   bash setup-git-access.sh [GIT_HOST]
#
# The public GitHub copy clones over HTTPS with no setup. If you instead host
# this kit as a self-contained mirror on your own git server, a new machine
# needs two things, and each fails with a different (and easily-misread) error:
#
#   1. the host's SSH host key in known_hosts, or git dies with
#          Host key verification failed
#   2. an SSH key authorized on that host, or git dies with
#          Permission denied (publickey)
#
# This script handles (1), creates a key for (2), and tells you exactly what to
# paste on the git host to finish (2).
#
# HONESTY NOTE: ssh-keyscan is trust-on-first-use, not verification — it records
# whatever key the host presents on an unauthenticated connection. Set
# GIT_HOST_FINGERPRINT=SHA256:... (from an out-of-band source) to verify the
# scanned key before it is accepted.
#
set -uo pipefail

for c in ssh ssh-keygen ssh-keyscan; do
    command -v "$c" >/dev/null 2>&1 || { echo "error: required command not found: $c" >&2; exit 1; }
done

# --- defaults: your own git server (no internal values baked in) -----------
GIT_HOST="${1:?usage: $0 GIT_HOST [GIT_USER] [GIT_PATH]}"
GIT_USER="${2:-${GIT_USER:-git}}"
GIT_PATH="${3:-${GIT_PATH:-hermes-i386.git}}"

echo "hermes-i386 git access setup"
echo "  target: $GIT_USER@$GIT_HOST:$GIT_PATH"
echo

# --- 1. record the host key (trust-on-first-use) ----------------------------
echo "=== host key (TOFU) ==="
mkdir -p ~/.ssh && chmod 700 ~/.ssh
touch ~/.ssh/known_hosts && chmod 600 ~/.ssh/known_hosts

if ssh-keygen -F "$GIT_HOST" >/dev/null 2>&1; then
    echo "  $GIT_HOST already in known_hosts"
    if [ -n "${GIT_HOST_FINGERPRINT:-}" ] \
       && ! ssh-keygen -F "$GIT_HOST" -l 2>/dev/null | grep -qF -- "$GIT_HOST_FINGERPRINT"; then
        echo "error: existing known_hosts entry for $GIT_HOST does not match GIT_HOST_FINGERPRINT" >&2
        exit 1
    fi
else
    KEYS_TMP="$(mktemp)"
    if ssh-keyscan -H "$GIT_HOST" > "$KEYS_TMP" 2>/dev/null && [ -s "$KEYS_TMP" ]; then
        if [ -n "${GIT_HOST_FINGERPRINT:-}" ]; then
            if ! ssh-keygen -lf "$KEYS_TMP" 2>/dev/null | grep -qF -- "$GIT_HOST_FINGERPRINT"; then
                rm -f "$KEYS_TMP"
                echo "error: scanned host key does not match GIT_HOST_FINGERPRINT" >&2
                exit 1
            fi
            echo "  scanned key matches GIT_HOST_FINGERPRINT"
        fi
        cat "$KEYS_TMP" >> ~/.ssh/known_hosts
        echo "  recorded the key presented by $GIT_HOST (TOFU; verify fingerprint out of band)"
        echo "  fingerprint: $(ssh-keygen -F "$GIT_HOST" -l 2>/dev/null | head -1 | awk '{print $2, $4}')"
    else
        echo "  WARNING: could not fetch the host key for $GIT_HOST"
        echo "           (is it reachable? otherwise copy its /etc/ssh/ssh_host_*_key.pub)"
    fi
    rm -f "$KEYS_TMP"
fi

# --- 2. ensure a client key exists -----------------------------------------
echo
echo "=== client key ==="
KEY=""
for k in id_ed25519 id_rsa; do
    [ -f "$HOME/.ssh/$k" ] && KEY="$HOME/.ssh/$k" && break
done

if [ -z "$KEY" ]; then
    if [ -t 0 ]; then
        # interactive: let ssh-keygen prompt for a passphrase
        ssh-keygen -t ed25519 -f "$HOME/.ssh/id_ed25519" \
            -C "hermes-i386@$(hostname 2>/dev/null || echo unknown)" || {
            echo "error: ssh-keygen failed" >&2; exit 1; }
        echo "  generated $KEY (passphrase-protected; load it with ssh-add)"
    elif [ "${GIT_ACCESS_EMPTY_PASSPHRASE:-0}" = "1" ]; then
        ssh-keygen -t ed25519 -N "" -f "$HOME/.ssh/id_ed25519" \
            -C "hermes-i386@$(hostname 2>/dev/null || echo unknown)" >/dev/null 2>&1 || {
            echo "error: ssh-keygen failed" >&2; exit 1; }
        echo "  generated $KEY (EMPTY passphrase — explicitly requested)"
    else
        echo "error: non-interactive and no SSH key exists; pre-create one or set GIT_ACCESS_EMPTY_PASSPHRASE=1" >&2
        exit 1
    fi
    chmod 600 "$HOME/.ssh/id_ed25519" 2>/dev/null || true
    KEY="$HOME/.ssh/id_ed25519"
else
    echo "  using existing $KEY"
fi

# --- 3. connectivity --------------------------------------------------------
echo
echo "=== connectivity ==="
SSH_ERR="$(ssh -o BatchMode=yes -o ConnectTimeout=8 "$GIT_USER@$GIT_HOST" true 2>&1)"
SSH_RC=$?
if [ "$SSH_RC" -eq 0 ]; then
    echo "  authorized — clone with:"
    echo "    git clone $GIT_USER@$GIT_HOST:$GIT_PATH"
else
    if printf '%s' "$SSH_ERR" | grep -qiE 'host key verification failed|REMOTE HOST IDENTIFICATION HAS CHANGED'; then
        echo "  WARNING: host key verification failed — compare the fingerprint out of band and fix ~/.ssh/known_hosts"
    fi
    echo "  not authorized yet. Append this public key to"
    echo "    $GIT_USER@$GIT_HOST:~/.ssh/authorized_keys"
    echo
    sed 's/^/    /' "${KEY}.pub"
    echo
    echo "  From a machine that already has access:"
    echo "    ssh $GIT_USER@$GIT_HOST \"echo '\$(cat ${KEY}.pub)' >> ~/.ssh/authorized_keys\""
    echo
    echo "  Then re-run this script, or go straight to:"
    echo "    git clone $GIT_USER@$GIT_HOST:$GIT_PATH"
fi
