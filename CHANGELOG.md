# Changelog

All notable changes to cctx are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## Unreleased

## [0.1.2] - 2026-12-04

### Fixed

- The shell function from `cctx init` runs `mktemp` and `rm` past any aliases or functions of yours with those names. An alias defined before the `eval` line was built into the function, which could make switching fail or leave temporary files behind.

## [0.1.1] - 2026-12-04

### Added

- A documentation site at https://netspeedy.github.io/cctx/, with guides to setting up, moving an existing `~/.claude` into profiles and sharing rules with a team, and a reference for every command and flag.

### Fixed

- `cctx migrate` copies the links Claude Code keeps for a forked session's subagent transcripts, pointing them at the profile's copies, where it used to skip them without saying. A link to a file that no longer exists, or to one the run doesn't move, is listed and left alone.

## [0.1.0] - 2026-12-02

### Added

- Per-terminal Claude Code profiles: `cctx NAME`, `cctx -`, `cctx -c` and `cctx -u`, with an fzf picker, tab completion and a prompt segment from `eval "$(cctx init)"` in zsh or bash.
- `cctx new` creates a profile, and `CCTX_DEFAULT` picks the one new terminals start on.
- Rules repositories: `cctx new --rules`, `cctx rules`, `cctx rules clone` and `cctx pull`, with the files that aren't rules kept out of Claude Code's context and a repository's plugin switched on.
- `cctx migrate` copies session history, memory, files and settings from `~/.claude` or another profile, skipping open sessions, and `--prune` removes the originals once their copies are identical.

