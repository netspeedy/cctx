<p align="center">
  <img src="assets/cctx-readme-hero.svg" width="960" alt="cctx - work stays work, personal stays personal. Each profile keeps its own login, memory and rules, and cctx work switches one terminal and leaves the rest.">
</p>

<p align="center">
  <a href="https://github.com/netspeedy/cctx/actions/workflows/build-and-validate.yml"><img src="https://img.shields.io/github/actions/workflow/status/netspeedy/cctx/build-and-validate.yml?branch=main&style=flat-square&label=validate" alt="Validate"></a>
  <a href="https://github.com/netspeedy/cctx/releases"><img src="https://img.shields.io/github/v/release/netspeedy/cctx?sort=semver&style=flat-square" alt="Release"></a>
  <a href="https://github.com/netspeedy/homebrew-tap"><img src="https://img.shields.io/badge/Homebrew-tap-FBB040?style=flat-square&logo=homebrew&logoColor=black" alt="Homebrew tap"></a>
  <a href="go.mod"><img src="https://img.shields.io/github/go-mod/go-version/netspeedy/cctx?style=flat-square&logo=go&logoColor=white&color=00ADD8" alt="Go version from go.mod"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/netspeedy/cctx?style=flat-square" alt="MIT licence"></a>
</p>

---

cctx switches Claude Code between profiles, one terminal at a time, the way kubectx switches Kubernetes contexts. Each profile is its own Claude Code folder, so it keeps its own login, memory, session history, settings and MCP servers, and two terminals can sit on two different profiles at once.

A profile can also carry rules: a git checkout of Markdown files that Claude Code loads in every session on that profile. A team keeps its rules in a private repository, everyone clones it into their own profile, and `cctx pull` keeps them current, while each person's logins and history stay their own.

**Quick links:** [Install](#install) · [Try it](#try-it) · [Docs](https://netspeedy.github.io/cctx/) · [Moving an existing setup](https://netspeedy.github.io/cctx/guides/moving-an-existing-setup/) · [Sharing rules](https://netspeedy.github.io/cctx/guides/sharing-rules/) · [CLI reference](https://netspeedy.github.io/cctx/reference/cli/) · [Releases](https://github.com/netspeedy/cctx/releases)

## Install

cctx is a single binary for macOS and Linux:

```bash
brew install netspeedy/tap/cctx
```

> Recent Homebrew won't install from a third-party tap until you trust it. If the install is refused, run `brew trust netspeedy/tap` once and try again.

Or build it with Go:

```bash
go install github.com/netspeedy/cctx/cmd/cctx@latest
```

The [releases](https://github.com/netspeedy/cctx/releases) also have tarballs for each platform, with a `SHA256SUMS` file.

Switching changes your shell's environment, which a program can't do by itself, so cctx comes with a small shell function. Add this line to `~/.zshrc` or `~/.bashrc` and open a new terminal:

```bash
eval "$(cctx init)"
```

`cctx init` works out whether it's running in zsh or bash. `cctx init zsh` and `cctx init bash` choose one explicitly.

## Try it

<img src="assets/cctx-try-it.svg" width="100%" alt="A terminal creates work and personal profiles with cctx new, switches to work so the prompt shows (claude:work), sets work's colour to 173 with cctx profile, switches to personal, then goes back to work with cctx -.">

```bash
cctx new work
cctx new personal
cctx work
cctx profile work --color 173
cctx personal
cctx -
```

Start `claude` after switching and run `/login` once. From then on, every terminal on that profile uses that login.

## Profiles

A profile is a folder under `~/.claude/profiles/`. Switching sets `CLAUDE_CONFIG_DIR` to it in the current terminal, and Claude Code keeps everything for that profile there. Sessions that are already running keep the profile they started with.

| Command | What it does |
|---|---|
| `cctx` | Lists profiles and marks the active one. In a terminal with fzf installed it opens a picker instead; set `CCTX_IGNORE_FZF` to turn that off. |
| `cctx NAME` | Switches this terminal to the profile. |
| `cctx -` | Switches back to the previous profile. |
| `cctx -c` | Prints the active profile. |
| `cctx -u` | Uses no profile: Claude Code's own `~/.claude`. |
| `cctx new NAME` | Creates a profile, with `--rules URL` to clone a rules repository into it. |
| `cctx profile NAME` | Shows the colour the profile's name has in your prompt, and sets it with `--color`. |

New terminals start with no profile. To start them on one, set `CCTX_DEFAULT` before the `eval` line:

```bash
export CCTX_DEFAULT=personal
eval "$(cctx init)"
```

A terminal opened from another one, such as a subshell or a new tmux pane, keeps the profile it inherited, including "no profile" after `cctx -u`.

The integration also defines `cctx_ps1` for your prompt. It prints `(claude:NAME)` when the terminal is on a profile other than `CCTX_DEFAULT`, `(claude:none)` after `cctx -u` when a default is set, and nothing otherwise. For example, in zsh:

```bash
setopt prompt_subst
PROMPT='$(cctx_ps1)'"${PROMPT}"
```

The name shows in a colour cctx picks for each profile, so you can tell them apart at a glance. Choose your own with a number from 0 to 255, `#rrggbb` or a name such as `green`, or set `NO_COLOR` to leave the prompt uncoloured:

```bash
cctx profile work --color 173
```

The [colour reference](https://netspeedy.github.io/cctx/reference/prompt-and-completion/#colours) shows every colour you can use.

Tab completion for profile names comes with it in both shells.

Profiles live somewhere else if you set `CCTX_PROFILES` to an absolute path.

## Rules

Claude Code loads every Markdown file in a profile's `rules/` folder, in every project. With cctx, that folder is a git checkout:

```bash
cctx new work --rules git@github.com:acme/claude-rules.git
```

A rules repository holds Markdown files at the top level or in folders. `README.md`, `CHANGELOG.md`, `LICENSE.md`, `CONTRIBUTING.md`, `SECURITY.md`, `AGENTS.md` and `CLAUDE.md` are for people browsing the repository, and cctx adds them to the profile's `claudeMdExcludes` so Claude Code doesn't load them. Skills go in `skills/`, one folder each with its `SKILL.md`, and cctx links each one into the profile's `skills/` folder so it shows as a plain `/name`. A repository can also carry a Claude Code plugin with hooks under `plugins/`, described by `.claude-plugin/marketplace.json`; cctx registers it and switches its plugins on in the profile's settings. Keep rules repositories private, because rules tend to describe your own systems.

| Command | What it does |
|---|---|
| `cctx rules [PROFILE]` | Shows the profile's rules checkout: remote, branch, and whether it's behind or has local changes. |
| `cctx rules clone [--profile P] URL` | Clones a rules repository into a profile that doesn't have one. |
| `cctx pull [PROFILE \| --all]` | Fast-forwards rules checkouts with `git pull --ff-only` and links any new skills. It never merges, rebases or stashes, and reports anything that can't fast-forward. |

To change a rule, edit the file in the profile's `rules/` folder, commit and push. Everyone else picks it up with `cctx pull`. A change to a rules plugin needs `/reload-plugins`, or a new session, before Claude Code uses it. [Sharing rules with a team](https://netspeedy.github.io/cctx/guides/sharing-rules/) covers setting up a team's repository.

## Moving an existing setup

If your `~/.claude` already holds history for several kinds of work, `cctx migrate` copies the right parts into each profile:

```bash
cctx new work --rules git@github.com:acme/claude-rules.git
cctx migrate work --project ~/code/acme --settings --dry-run
cctx migrate work --project ~/code/acme --settings
```

`--project` picks the session history and memory of every Claude Code session started in that folder or under it, and `--exclude` leaves a folder under it out. `--path` copies a file or folder as it is, relative to the Claude folder, and `--settings` merges `settings.json` into the profile's. `--from PROFILE` copies from a profile instead of `~/.claude`.

A normal run only copies. Nothing in the source changes, files already in the profile are left alone, and sessions that are still open are skipped. Once the profile works, with your history showing in `claude --resume`, run the same command with `--prune` to remove the originals. It deletes only files whose copies in the profile are identical, and never touches an open session. Use `--dry-run` with either to see what would happen first.

Prompt history (the up-arrow list), `tasks/`, and the folders you've trusted aren't migrated, so Claude Code asks once about each folder again. The [moving an existing setup](https://netspeedy.github.io/cctx/guides/moving-an-existing-setup/) guide walks through a whole move, step by step, with the output to expect.

## How it works

Claude Code reads one environment variable, `CLAUDE_CONFIG_DIR`, to decide which folder holds its login, settings, memory and history. cctx sets it for the terminal you're in, through the shell function, and unsets it for `cctx -u`.

On macOS, Claude Code keeps each folder's login in its own Keychain item, named after the folder's path, so each profile signs in once and never disturbs another profile's login. You can see them with:

```bash
security dump-keychain | grep -o '"svce"<blob>="Claude Code-credentials[^"]*"'
```

The item without a suffix belongs to `~/.claude`. Because the name comes from the path, renaming a profile folder means signing in again, and deleting one leaves its Keychain item behind.

Claude Code also reads `.claude/CLAUDE.md` from every folder above the one you're working in. Your home folder is above all of them, so `cctx new` adds the default folder's `CLAUDE.md`, `CLAUDE.local.md`, `AGENTS.md` and `rules/` to the new profile's `claudeMdExcludes`. That keeps anything in `~/.claude` out of your profiles.

cctx deletes nothing except what `migrate --prune` has confirmed is safely copied. To remove a profile, delete its folder.

## Limitations

The desktop app, and an IDE that wasn't started from a profile terminal, always use `~/.claude`. Programs you start from a profile terminal, such as `code .`, inherit its profile.

A new tmux pane inherits the tmux server's environment, not the terminal you split from.

cctx supports zsh and bash.

## Development

```bash
make lint-install   # once: the pinned golangci-lint, into ./bin
make check          # formatting, vet, lint, tests, govulncheck, actionlint and shellcheck
make build          # dist/cctx
make install        # into GOBIN, or ~/go/bin
```

The tests include an end-to-end run of the shell integration under bash and zsh against the built binary. Shellcheck runs in a pinned container, so `make check` needs Docker.

Issues and pull requests are welcome.

## License

MIT. See [LICENSE](LICENSE).
