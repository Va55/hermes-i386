# hermes-i386 - provisioning kit for hermes-agent on 32-bit x86 (i386).
#
# On a fresh i386 machine:
#
#     git clone https://github.com/Va55/hermes-i386.git
#     cd hermes-i386
#     make all
#
# Overridable variables:
#
#     PREFIX=$(HOME)/node22              where Node is installed
#     HERMES_SRC=$(HOME)/hermes-agent    hermes checkout
#     HERMES_REF=v2026.9.24              pinned upstream tag/commit
#     TARBALL=dist/node22.22.0-i386.tar.gz
#     VERSION=22.22.0                    for build-node
#

SHELL := /bin/bash
.DEFAULT_GOAL := help
.NOTPARALLEL:

PREFIX     ?= $(HOME)/node22
TARBALL    ?= dist/node22.22.0-i386.tar.gz
HERMES_SRC ?= $(HOME)/hermes-agent
HERMES_REF ?= v2026.9.24
VERSION    ?= 22.22.0
CHROOT     ?= /srv/i386-bookworm

.PHONY: help all check node provision verify build-node build-tui checksum sign-checksum test-install pull clean git-access

help:
	@echo "hermes-i386 - provisioning kit for hermes-agent on 32-bit x86"
	@echo
	@echo "  make all           verify artifacts + install Node + provision + verify (recommended)"
	@echo "  make node          install the prebuilt Node for i386 (glibc; skipped on musl)"
	@echo "  make provision     set up hermes-agent (venv, deps, patch, TUI bundle, launcher, config)"
	@echo "  make verify        check the resulting installation"
	@echo "  make build-node    rebuild Node from source (needs root; ~63 min on 8 cores)"
	@echo "  make build-tui     rebuild dist/ui-tui-entry.js (production/minified)"
	@echo "  make sign-checksum GPG-sign dist/SHA256SUMS -> dist/SHA256SUMS.sig"
	@echo "  make checksum      verify the dist artifacts against SHA256SUMS"
	@echo "  make test-install  install Node into a throwaway prefix (no /usr/local/bin links)"
	@echo "  make pull          update this checkout from origin"
	@echo "  make git-access    set up SSH access so git clone works on a new box"
	@echo "  make clean         remove the installed Node prefix (and its /usr/local/bin links)"
	@echo
	@echo "Variables:"
	@echo "  PREFIX     = $(PREFIX)"
	@echo "  HERMES_SRC = $(HERMES_SRC)"
	@echo "  HERMES_REF = $(HERMES_REF)"
	@echo "  TARBALL    = $(TARBALL)"
	@echo "  VERSION    = $(VERSION)"

all: checksum node provision verify

check:
	@for f in scripts/*.sh; do bash -n "$$f" || exit 1; done
	@shellcheck -x -S warning scripts/*.sh
	@$(MAKE) checksum
	@bash -c 'set -e; . ./scripts/lib.sh; \
		hi_version_satisfies "22.22.0" "^22.22.0 || ^24.11.0 || >=26.0.0"; \
		! hi_version_satisfies "22.22.0-rc.1" "^22.22.0 || ^24.11.0 || >=26.0.0"; \
		! hi_version_satisfies "0.0.9" "^0.0.3"; \
		! hi_version_satisfies "1.3.0" "~1.2.3"; \
		! hi_version_satisfies "11.11.0" "<11.10.0 || >=11.17.0"'
	@bash scripts/provision-all.sh --help >/dev/null
	@bash scripts/install-node-i386.sh --help >/dev/null
	@bash scripts/install-pillow-heif-i386.sh --help >/dev/null
	@echo ">>> check OK"

checksum:
	@bash -c 'set -e; . ./scripts/lib.sh; hi_verify_dist ./dist'

node:
	@if ls /lib/ld-musl-*.so.1 >/dev/null 2>&1; then \
	    echo ">>> musl system: skipping the glibc prebuilt Node; using system node ($$(node --version 2>/dev/null || echo 'none — run: apk add nodejs'))"; \
	else \
	    echo ">>> installing Node $(VERSION) for i386"; \
	    bash scripts/install-node-i386.sh "$(TARBALL)" "$(PREFIX)"; \
	fi

provision: checksum
	@echo ">>> provisioning hermes-agent into $(HERMES_SRC) (ref $(HERMES_REF))"
	@PREFIX="$(PREFIX)" HERMES_SRC="$(HERMES_SRC)" HERMES_REF="$(HERMES_REF)" \
	    bash scripts/provision-hermes-i386.sh

verify:
	@bash scripts/verify-i386.sh "$(HERMES_SRC)" "$(PREFIX)"

build-tui:
	@echo ">>> rebuilding dist/ui-tui-entry.js from pinned upstream"
	@bash scripts/build-tui-bundle.sh

sign-checksum:
	@bash scripts/sign-dist.sh

build-node:
	@echo ">>> building Node $(VERSION) from source in $(CHROOT)"
	@echo "    requires root; expect ~63 minutes on 8 cores"
	@sudo bash scripts/build-node-i386.sh "$(VERSION)" "$(CHROOT)"
	@sudo cp "$(CHROOT)/tmp/node$(VERSION)-i386.tar.gz" "dist/node$(VERSION)-i386.tar.gz"
	@sudo chown "$$(id -u):$$(id -g)" "dist/node$(VERSION)-i386.tar.gz" 2>/dev/null || true
	@bash -c 'set -e; . ./scripts/lib.sh; hi_update_dist_sums ./dist'
	@echo ">>> copied dist/node$(VERSION)-i386.tar.gz and updated dist/SHA256SUMS"

test-install:
	@echo ">>> self-test: install Node into a throwaway prefix (no system links)"
	@TMP=$$(mktemp -d) && \
	 trap 'rm -rf "$$TMP"' EXIT && \
	 HERMES_I386_ALLOW_NON_I386="$${HERMES_I386_ALLOW_NON_I386:-1}" \
	 bash scripts/install-node-i386.sh --no-link "$(TARBALL)" "$$TMP/prefix" && \
	 "$$TMP/prefix/bin/node" --version && \
	 "$$TMP/prefix/bin/node" -e 'new RegExp("\\p{RGI_Emoji}","v"); console.log("v-flag regex: SUPPORTED")' && \
	 echo ">>> test-install OK"

pull:
	@git pull --ff-only

git-access:
	@bash scripts/setup-git-access.sh

clean:
	@PREFIX="$(PREFIX)" bash -c 'set -e; . ./scripts/lib.sh; hi_validate_destructive_path "$$PREFIX" PREFIX'
	@echo ">>> removing $(PREFIX)"
	@for b in node npm npx corepack; do \
	    if [ -L "/usr/local/bin/$$b" ]; then \
	        t=$$(readlink -f "/usr/local/bin/$$b" 2>/dev/null || true); \
	        case "$$t" in "$(PREFIX)"/*) sudo -n rm -f "/usr/local/bin/$$b" 2>/dev/null || true ;; esac; \
	    fi; \
	 done
	@if [ -f "$(HOME)/hermes-tui" ] && grep -q 'generated by provision-hermes-i386.sh' "$(HOME)/hermes-tui" 2>/dev/null; then \
	    rm -f "$(HOME)/hermes-tui"; echo ">>> removed generated $(HOME)/hermes-tui"; \
	 fi
	@if [ -L /usr/local/bin/hermes ]; then \
	    t=$$(readlink -f /usr/local/bin/hermes 2>/dev/null || true); \
	    case "$$t" in "$(HERMES_SRC)"/*) sudo -n rm -f /usr/local/bin/hermes 2>/dev/null || true ;; esac; \
	 fi
	@rm -rf "$(PREFIX)"
	@echo ">>> done (apt node/npm, hermes checkout, config and system libheif are untouched)"
