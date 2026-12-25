# Changelog

All notable changes to cctx are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## Unreleased

## [0.5.0] - 2026-12-25

### Fixed

- `cctx`, its tab completion and `cctx pull --all` include a profile whose folder is a link to a folder elsewhere. They used to leave it out, though `cctx NAME` switched to it.

## [0.4.2] - 2026-12-14

### Security

- cctx is built with Go 1.27.5, the toolchain go.mod names. Releases up to 0.4.1 were built with Go 1.27.0 and missed the fixes Go has shipped since, including [GO-2026-7038](https://pkg.go.dev/vuln/GO-2026-7038).

## [0.4.1] - 2026-12-10

## [0.4.0] - 2026-12-09

### Added

- A rules repository can keep skills in a top-level `skills/` folder. cctx links each one into the profile's `skills/` folder, where Claude Code lists it as a plain `/name` instead of `/plugin:name`. It never replaces a skill the profile already has under that name, and says so instead.

### Changed

- `cctx pull` sets up the profile for its rules even when the checkout is already up to date, so a profile cloned with an older cctx picks up its skills. It only rewrites `settings.json` when something in it changes.

## [0.3.0] - 2026-12-05

### Changed

- Switching prints a tick before its message, `✔ Switched to profile "work".`, and `cctx -u` does the same. In a terminal the tick is green and the profile's name is in its prompt colour; `NO_COLOR` leaves both plain.

## [0.2.0] - 2026-12-05

### Added

- The prompt segment shows each profile's name in a colour of its own, with the brackets drawn faint. cctx picks a colour from the name, and `cctx profile NAME --color COLOUR` sets your own: a number from 0 to 255, `#rrggbb` or a colour name, or `auto` to go back to the picked one. Set `NO_COLOR` to leave the segment uncoloured.

### Changed

- `profile` is now a cctx command, so it can't be a profile's name. A profile folder called `profile` no longer shows in the list.

### Fixed

- The prompt segment named the profile a terminal last switched to even after `CLAUDE_CONFIG_DIR` was changed by hand. It now shows the folder that's actually in use.
- In zsh, a `%` in the name of a folder you set as `CLAUDE_CONFIG_DIR` was read as a prompt escape instead of shown.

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

