---
title: Limitations
description: Where a profile doesn't reach, such as the desktop app, IDEs and new tmux panes, and the shells cctx supports.
---

A profile is an environment variable in one terminal, so it reaches the programs started from that
terminal and nothing else.

## The desktop app and IDEs

The Claude desktop app, and an IDE that wasn't started from a profile terminal, always use
`~/.claude`. Programs you start from a profile terminal, such as `code .`, inherit its profile.

## tmux

A new tmux pane inherits the tmux server's environment, not the terminal you split it from. It starts
on whatever profile the server was started with, which is the terminal that first ran `tmux`. Run
`cctx NAME` in the new pane to move it.

## Shells

cctx supports zsh and bash. `cctx init` refuses any other shell, and switching needs the shell
function that it prints.

## Renaming a profile

On macOS, Claude Code names each profile's Keychain login after the profile's folder, so a profile
whose folder is renamed or moved has to sign in again, and its old login stays in the Keychain until
you remove it. Deleting a profile's folder leaves its login behind in the same way.
[How it works](/cctx/how-it-works/#one-login-per-profile) has more.
