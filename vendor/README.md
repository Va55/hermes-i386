# Vendored hermes-agent source

This directory preserves the pinned upstream source needed to build and
provision hermes-i386 if the upstream repository/tag becomes unavailable.

| Field | Value |
|---|---|
| Upstream repository | https://github.com/NousResearch/hermes-agent |
| Tag | `v2026.9.24` |
| Commit | `f97608f178d1ffeca59860195ab7da295f7c8e5f` |
| Git tree | `5849eacde63aaea608ca418821cc84771fce3bec` |
| Version | `v0.21.5` (commit subject: `chore: release v0.21.5 (2026.9.24)`) |
| Commit date | 2026-09-24T02:59:46-07:00 |
| License | MIT — see `hermes-agent-v2026.9.24/LICENSE` |
| Snapshot date | 2026-12-30 |

`hermes-agent-v2026.9.24/` is the exact working tree of that commit, with
`.git/` removed and a `.upstream-commit` provenance marker added. It is the
last upstream version that supports i686/i386 (see `docs/FINDINGS.md` §10).

`provision-hermes-i386.sh` verifies the marker and falls back to this snapshot
automatically if the upstream clone fails. To use it explicitly, copy it out
of the repository first (provisioning patches/installs into the source tree):

```sh
cp -a vendor/hermes-agent-v2026.9.24 /opt/hermes-agent
HERMES_SRC=/opt/hermes-agent bash scripts/provision-hermes-i386.sh
```

`scripts/build-tui-bundle.sh` can also consume a copy via `HERMES_SRC=...`.
