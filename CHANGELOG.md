# Changelog

All notable changes to cctx are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## Unreleased

### Added

- A documentation site at https://netspeedy.github.io/cctx/, with guides to setting up, moving an existing `~/.claude` into profiles and sharing rules with a team, and a reference for every command and flag.

## [0.1.0] - 2026-12-02

### Added

- Per-terminal Claude Code profiles: `cctx NAME`, `cctx -`, `cctx -c` and `cctx -u`, with an fzf picker, tab completion and a prompt segment from `eval "$(cctx init)"` in zsh or bash.
- `cctx new` creates a profile, and `CCTX_DEFAULT` picks the one new terminals start on.
- Rules repositories: `cctx new --rules`, `cctx rules`, `cctx rules clone` and `cctx pull`, with the files that aren't rules kept out of Claude Code's context and a repository's plugin switched on.
- `cctx migrate` copies session history, memory, files and settings from `~/.claude` or another profile, skipping open sessions, and `--prune` removes the originals once their copies are identical.

