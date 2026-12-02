---
title: Prompt and completion
description: What the cctx_ps1 prompt segment prints in each state, how to add it in zsh and bash, and how tab completion and the fzf picker work.
---

`eval "$(cctx init)"` defines a prompt segment, `cctx_ps1`, and tab completion for `cctx`, as well as
the `cctx` function itself.

## The prompt segment

`cctx_ps1` prints the profile in brackets when the terminal is somewhere other than usual, and
nothing otherwise. "Usual" is `CCTX_DEFAULT` when you've set one, and no profile when you haven't.
With `work` and `personal` profiles, it prints:

| The terminal is on | With `CCTX_DEFAULT=personal` | Without `CCTX_DEFAULT` |
| --- | --- | --- |
| `personal` | nothing | `(claude:personal) ` |
| `work` | `(claude:work) ` | `(claude:work) ` |
| no profile, after `cctx -u` | `(claude:none) ` | nothing |
| a `CLAUDE_CONFIG_DIR` you set yourself, such as `~/elsewhere` | `(claude:elsewhere) ` | `(claude:elsewhere) ` |

The segment ends in a space, so it sits in front of your existing prompt without running into it.

### Adding it to your prompt

Put this after the `eval` line. In zsh, `~/.zshrc`:

```bash
setopt prompt_subst
PROMPT='$(cctx_ps1)'"${PROMPT}"
```

zsh only runs commands in `PROMPT` with `prompt_subst` set. In bash, `~/.bashrc`:

```bash
PS1='$(cctx_ps1)'"${PS1}"
```

The single quotes matter: they keep `$(cctx_ps1)` from running once when the file loads, so it runs
each time the prompt is drawn instead.

## Tab completion

After `cctx `, Tab offers your profiles and then cctx's commands. They come from
`cctx __complete`, which the completion calls each time:

```text title="Output of cctx __complete"
personal
work
new
rules
pull
migrate
init
version
help
```

In bash, completion works as soon as the `eval` line runs, and completes the first word after
`cctx`. In zsh it needs the completion system loaded first, so `compinit` has to run before the
`eval` line:

```bash
autoload -Uz compinit && compinit
eval "$(cctx init)"
```

## The fzf picker

In a terminal with fzf installed, `cctx` on its own opens a picker over your profiles instead of
listing them, and switches to the one you pick. If you leave the picker without picking, cctx prints
the list instead. Set `CCTX_IGNORE_FZF` to anything to always get the plain list:

```bash
export CCTX_IGNORE_FZF=1
```

When the output isn't a terminal, such as in a pipe, `cctx` always prints the list.
