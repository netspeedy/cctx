---
title: How it works
description: What a switch changes, where each profile's login lives, how the rules folder is kept clean, and what no profile means.
---

cctx doesn't run Claude Code or sit between you and it. It sets one environment variable in the
terminal you're in, and keeps a few settings in each profile in order. Everything else is Claude
Code's own behaviour.

## One environment variable

Claude Code reads `CLAUDE_CONFIG_DIR` to decide which folder holds its login, settings, memory and
history. Switching sets it for the current terminal, along with two variables of cctx's own:

```bash
cctx work
```

```text title="Output"
✔ Switched to profile "work".
```

```bash
env | grep -E "^(CLAUDE_CONFIG_DIR|CCTX_)" | sort
```

```text title="Output"
CCTX_PREVIOUS=
CCTX_PROFILE=work
CCTX_PROFILE_COLOR=38;5;166
CLAUDE_CONFIG_DIR=/home/me/.claude/profiles/work
```

`CCTX_PROFILE` is the profile's name, for the prompt segment and for shells started from this one,
and `CCTX_PROFILE_COLOR` is the colour the prompt segment shows it in. `CCTX_PREVIOUS` is where the
terminal was before, which is what `cctx -` goes back to. Programs you start from this terminal
inherit all of them, so a Claude Code session started here stays on `work` even if the terminal
switches later.

The `cctx` binary can't change its parent shell's environment, so the shell function does it. The
function gives the binary a temporary file, the binary writes the `export` lines into it, and the
function sources the file once the binary exits. Every value in that file is quoted, so a folder name
with spaces or quotes in it is safe.

## No profile

No profile means Claude Code's own `~/.claude`, exactly as it is without cctx. `cctx -u` unsets
`CLAUDE_CONFIG_DIR` and leaves `CCTX_PROFILE` set but empty:

```bash
cctx -u
```

```text title="Output"
✔ Using no profile: Claude Code's own ~/.claude.
```

```bash
env | grep -E "^(CLAUDE_CONFIG_DIR|CCTX_)" | sort
```

```text title="Output"
CCTX_PREVIOUS=work
CCTX_PROFILE=
```

The empty `CCTX_PROFILE` tells shells started from this one that no profile was chosen on purpose,
so they don't switch to `CCTX_DEFAULT`. `cctx -c` says no profile is active, and exits with status 1:

```bash
cctx -c
```

```text title="Output"
cctx: no profile is active; Claude Code is using its own ~/.claude
```

If `CLAUDE_CONFIG_DIR` points somewhere that isn't a cctx profile, because you set it yourself, cctx
says so and leaves it alone:

```bash
CLAUDE_CONFIG_DIR=~/elsewhere cctx -c
```

```text title="Output"
~/elsewhere (CLAUDE_CONFIG_DIR, not a cctx profile)
```

## One login per profile

On macOS, Claude Code keeps each folder's login in its own Keychain item, named after the folder's
path. So each profile signs in once, and signing in or out on one profile never touches another's
login. You can list the items with:

```bash
security dump-keychain | grep -o '"svce"<blob>="Claude Code-credentials[^"]*"'
```

There's one line for each folder that has signed in. The item named `Claude Code-credentials` with
nothing after it belongs to `~/.claude`, and each profile's has a suffix after that name.

Because the name comes from the path, cctx always exports the profile's folder exactly as it builds
it, without resolving symlinks. Renaming or moving a profile's folder means signing in again, and
deleting one leaves its Keychain item behind.

## The rules folder

Claude Code loads every Markdown file in `rules/` inside its folder, in every project, so a profile's
`rules/` folder applies to every session on that profile. cctx makes that folder a git checkout and
adds the files in it that aren't rules, such as `README.md`, `plugins/` and `skills/`, to
`claudeMdExcludes` in the profile's `settings.json`. That setting lists files and patterns Claude Code
doesn't load. [Sharing rules with a team](/cctx/guides/sharing-rules/) shows the list.

Claude Code looks for your own skills in `skills/` inside its folder, so cctx links each skill in the
rules folder's `skills/` there.

## Keeping ~/.claude out of profiles

Claude Code also reads instructions from the folders above the one you're working in, and your home
folder is above all of them. Without something to stop it, every profile would pick up
`~/.claude/CLAUDE.md` and `~/.claude/rules/`. So `cctx new` starts every profile with those
excluded:

```bash
cat ~/.claude/profiles/work/settings.json
```

```text title="Output"
{
  "claudeMdExcludes": [
    "/home/me/.claude/CLAUDE.md",
    "/home/me/.claude/CLAUDE.local.md",
    "/home/me/.claude/AGENTS.md",
    "/home/me/.claude/rules/**"
  ]
}
```

The profiles live inside `~/.claude`, so cctx excludes those four rather than the whole folder. If
`~/.claude` is a symlink, the list also has each path with the symlink resolved, since an exclusion
has to match the path Claude Code sees.

## What cctx deletes

Nothing, apart from what `cctx migrate --prune` has confirmed is safely copied. cctx has no command to
remove a profile: delete its folder under `~/.claude/profiles`.
