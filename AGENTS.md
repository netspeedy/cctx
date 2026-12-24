# Repository Guidelines

cctx switches Claude Code between profiles, one terminal at a time, by setting `CLAUDE_CONFIG_DIR` through a small shell function. A profile is a folder under `~/.claude/profiles/`, and its `rules/` folder is a git checkout of Markdown rules that Claude Code loads by itself.

This repository is public. Nothing in it names a real organisation, person, private repository, host or someone's own setup: not the code, tests, examples, docs, commit messages or pull requests. Examples use neutral names such as `work`, `personal` and `acme`, and paths such as `~/rules/acme`. The only exceptions are the repository's own GitHub address and the release plumbing it shares with the other tools published from the same account.

## Where things live

- `cmd/cctx/`: the entrypoint only. All logic is under `internal/`.
- `internal/cli`: the command line. `MainWithEnv` takes the environment as a map, so tests never touch the real one.
- `internal/profiles`: finding profiles, working out which one is active, and the `cctx.json` each profile keeps its colour in.
- `internal/color`: checking prompt colours, turning them into escape codes, and picking one from a profile's name.
- `internal/shell`: the `cctx init` integration and the code the shell function sources.
- `internal/rules`: cloning, inspecting and pulling a profile's rules, the settings they need, and linking their skills into the profile.
- `internal/migrate`: copying history between Claude folders and pruning the originals.
- `internal/settings`, `internal/fsutil`: settings.json handling and file helpers.

## Commands

Run `make check` before every push. It runs what CI runs.

```bash
make lint-install   # once per machine: the pinned golangci-lint, into ./bin
make fmt            # gofmt, then gofumpt and goimports through golangci-lint
make check          # everything CI runs
make test           # unit tests, plus the bash and zsh end-to-end test
make build          # dist/cctx
make install        # the binary, into GOBIN or ~/go/bin
```

In CI, `make shellcheck` and the toolchain refresh's shellcheck lookup reach Docker Hub through mirror.gcr.io, because Docker Hub refuses GitHub's runners often enough to break them. The "Use the Docker Hub mirror" step points dockerd at `DOCKER_HUB_MIRROR`, set in the workflow's `env`, and logs out of Docker Hub; the refresh also gives its Buildx builder the step's `buildkitd-config`, since `docker buildx imagetools` only follows a mirror through a builder. Anything the mirror can't serve still comes from Docker Hub, and an empty `DOCKER_HUB_MIRROR` turns the step off. Copy the step unchanged into any new job that pulls from Docker Hub.

The documentation site in `website/` has its own targets, which need Node and run `npm` there. `make website-check` reads the build, so run it after `make website-build`.

```bash
make website-install   # the site's npm dependencies, from package-lock.json
make website-dev       # a local server with live reload
make website-build     # website/dist
make website-check     # every page, search, icons, share card and internal links
make website-test      # the site in headless Chrome
```

## Rules that must not regress

- cctx never deletes a user's files, except `migrate --prune`. That deletes only a file whose copy in the target is byte-identical, or a symlink whose copy in the target points where `migrate` would point it, and never one that belongs to an open session. A broken link is never copied or deleted.
- cctx only ever adds links to a profile's `skills/` folder. It never replaces or removes anything there, even a link it made. `rules.Apply` runs on every pull, so it leaves `settings.json` untouched when nothing in it changes.
- The path exported as `CLAUDE_CONFIG_DIR` is the profile folder exactly as `profiles.Dir` builds it: cleaned, with symlinks left unresolved. Claude Code keys each profile's Keychain login to that string, so changing how it's built signs every user out.
- Every value written into the eval file goes through `shell.Quote`.
- Writes to `settings.json` go through `settings.Save`, which replaces the file atomically, and merges keep every key cctx doesn't manage.
- A profile without a colour of its own gets `color.Pick`'s. Changing `color.Palette`, its order or the hash recolours every such profile for every user, so `TestPickedColoursStayTheSame` pins it. The docs draw the same palette from `website/src/components/ColourSwatches.astro`, which `TestDocsShowThePickedColours` keeps in step.
- `cctx_ps1` wraps every escape in the shell's zero-width markers (`%{ %}` in zsh, `\001 \002` in bash) and doubles `%` in zsh, or line editing misplaces the cursor. `TestShellIntegration` checks the exact bytes in both shells.

## Code comments

Comment only where the code can't explain itself: a non-obvious reason, a workaround, a tricky edge case. No comment that restates the code, and no comment that narrates history or what a later change will do.

## Go rules

- Format with the pinned golangci-lint (gofumpt and goimports). Lint stays at zero issues; fix the cause rather than adding `//nolint`.
- Wrap errors with what was being attempted. Never panic for an expected condition.
- Error messages say what went wrong and what to do about it, in plain words.

## Tests

Test where a mistake would be silent, costly or likely to come back: path handling, the eval file's quoting, settings merges, what `migrate` copies and deletes, and the contract between the binary and the shell function. Help text and wording get no tests. Tests take their environment through `MainWithEnv` and a temporary `HOME`, never `t.Setenv`, so they run in parallel.

## Documentation

- Documentation is written for the people using cctx. It describes the tool as it is: never what's being built, what's coming next, or how the work was done.
- UK English and sentence-case headings.
- Update the README in the same change as the behaviour it describes.
- A change to the CLI's flags updates `website/src/content/docs/reference/cli.mdx` in the same change. Each command's flags are listed there in an export named after it, and `TestCLIReferenceCoversEveryFlag` in `internal/cli` fails when a flag is missing from the page or the page lists one the command doesn't take. A new subcommand with flags gets its FlagSet from a named constructor, and that constructor goes in the test's list.
- The README and every public doc are for people using cctx or contributing to it. Owner steps never go in them: releasing and promoting, rebuilding the banner and cards, uploading the social preview, how CI and the Pages deploy run. They go here. Don't point README readers at this file.

## Banner, cards and the docs site

- The mark, the README banner, the GitHub social card (`assets/cctx-social-card.png`), the site's share card (`website/public/og-image.png` and `.svg`), the favicons, the Apple touch icon and `website/src/assets/mark.svg` all come from `scripts/readme/build_readme_hero.py`. Change the generator, never the files, and rebuild with `make readme-hero`. It needs `uv` and Chrome or Chromium, and the first run downloads the pinned fonts. The build reads the banner's commands, prompt segment, switch message and profile folder from the code and stops if they no longer match, so rerun it after changing any of those. `--check` prints the layout's clearances without writing anything.
- The recording in the README's Try it, `assets/cctx-try-it.svg`, and its copy for the install guide, `website/src/assets/try-it.svg`, come from `scripts/readme/build_try_it.py`, which `make readme-hero` runs after the banner. It builds cctx from the checkout and runs `COMMANDS` through the zsh integration in a pseudo-terminal with a throwaway home folder, so it needs Go and zsh as well. It stops if the README's Try it block lists different commands. Rerun it after changing anything those commands print, the prompt segment or the colours, and keep the generated files out of hand edits like the banner.
- GitHub has no API for social previews, so whenever `assets/cctx-social-card.png` changes the owner uploads it by hand under Settings → General → Social preview.
- Each minor line keeps its own docs. When a new line's first stable release (`vX.Y.0`) is published, Release Assets archives the line it replaces. `scripts/release/docs-archive-commit.sh` names that line's last stable release, which can be a patch on `release/vX.Y`, and the commit its docs end at: the last one on `main` before the first commit that moved the minor or major, by the rule `next-release.sh` uses (`scripts/release/release-level.sh`). The job builds and checks that commit with `SITE_ARCHIVE` set to the old line and attaches `website/dist`, packed as `cctx-docs-vX.Y.tar.gz`, to the line's last release. Deploy Pages Site publishes every archive it finds under `/cctx/vX.Y/`. A failed archive doesn't fail the release: its job fails on its own and warns, and the old line is missing from the site until its archive is attached.
- To archive a line by hand, for example v0.4 once v0.5.0 is out, take the release and commit the script prints. The metadata file makes the pages name the line's last release; without it they'd name the newest tag the commit contains.

  ```bash
  git fetch --tags origin
  bash scripts/release/docs-archive-commit.sh v0.5.0   # line=, release= and commit=
  git switch --detach <commit>
  gh api repos/netspeedy/cctx/releases/tags/<release> --jq '{latest_release: {tag_name, html_url}}' > /tmp/v0.4.json
  make website-install
  SITE_ARCHIVE=v0.4 SITE_METADATA_FILE=/tmp/v0.4.json make website-build website-check
  tar -C website/dist -czf cctx-docs-v0.4.tar.gz .
  gh release upload <release> cctx-docs-v0.4.tar.gz --clobber
  gh workflow run deploy-pages-site.yml
  ```
- `website/package.json` overrides svgo's css-what and css-select, because svgo still asks for the unpatched css-what. When `make website-check` says the override can go or holds svgo back, remove or update it in the same pull request as the svgo bump, with a freshly written `website/package-lock.json`.
- Deploy Pages Site runs on every push to `main`, when a release is published and after each Release Assets run. It builds the latest line, unpacks the archived lines into it, runs `make website-check` over the result and deploys it. CI builds the site on the newest Node 26 release (`check-latest` in setup-node). Dependabot checks the site's npm dependencies daily and titles its pull requests `chore:`.

## Git and pull requests

- A branch per piece of work, then a pull request into `main`. CI must be green before merging.
- Conventional Commit subjects (`feat:`, `fix:`, `docs:`, `chore:`, `refactor:`, `test:`, `build:`, `ci:`, `deps:`). The subject names what the commit changes, specifically enough that someone scanning `git log` knows what's in it: `feat: add cctx migrate --prune`, never vague subjects such as "update files", "misc fixes" or "start the repository".
- Commit bodies and pull request descriptions say what changed and why, and how it was checked where that tells the reader something. They're written for people: no narration of the work in progress or of what a later change will do.
- The subjects decide releases. Once `main` passes Build and Validate, the release automation tags a release candidate, `vX.Y.Z-rc.N`. People move the minor and bots move the patch: a person's breaking change is a major release and their `feat:`, `fix:`, `deps:` or `build:` a minor one, while the same types from Dependabot, Renovate or this repository's workflows make a patch. `docs:`, `ci:`, `chore:` and the rest cut nothing. A candidate holding only bot updates is promoted to stable by itself; one with a person's change waits for someone to run Promote Release Candidate with its tag.
- A commit counts as a bot's only when GitHub signed it as well as named it (`scripts/release/automated-only.sh --commit`): its author email is one the script lists, GitHub's commits API reports it verified, and its committer is GitHub's `web-flow`, as on a squash merge. Anyone who can push can write a bot's email into a commit, so the email alone proves nothing. The check asks GitHub through `gh`, so every step that reaches it (`automated-only.sh`, `release-level.sh`, `release-line.sh`, `check-changelog.sh entries`) needs `GH_TOKEN`; a commit it can't get an answer about counts as a person's, and the run says why.
- The workflows never `git push` a commit to `main`, a release line or the tap. They make it locally and recreate it through GitHub's `createCommitOnBranch` with `scripts/release/github-commit.sh`, so GitHub signs it as netspeedy[bot]'s: the changelog commit (`commit-changelog.sh`), the line's cherry-picks (`release-line.sh build`, with an App token as `LINE_TOKEN`), the build tooling refresh's pull request (`open-automation-pr.sh`, which builds the commit on a scratch branch and then moves `automation/refresh-go-toolchain` to it) and Publish Homebrew Formula's commit to `netspeedy/homebrew-tap`, made in its clone of the tap with `GH_REPO` set to it and the script taken from the workflow's own commit. The API can't set file modes, so the script refuses a commit that adds an executable or a symlink or changes a mode, and checks the new commit's tree matches. The workflows sign in as the netspeedy GitHub App: each job that tags, commits, merges or opens a pull request mints an installation token from `NETSPEEDY_APP_PRIVATE_KEY`, kept in the `release` Environment, in the step before the token is used, because a token lasts an hour.
- Pull requests are squash-merged only; merge commits and rebase merges are turned off in the repository settings. A squash commit's author is whoever opened the pull request, but a rebase or merge keeps the commits' own authors, so a commit naming Dependabot could reach `main` through one.
- While a person's candidate waits, bot updates don't. Each run on `main` cherry-picks them onto `release/vX.Y`, the last stable release's line (`scripts/release/release-line.sh`), where they're validated, released as the next patch and promoted on their own. A bot commit that doesn't apply there holds the line, and the run opens an issue, "Bot updates are held on release/vX.Y". To release it, check out the line, run `git cherry-pick -x <commit>`, resolve the conflict and push: the line then picks up the updates after it, but because a person made that patch, it waits for Promote Release Candidate like any change a person makes. Only push to a line for that. A line only starts from a stable release that already has `release-line.sh`, and it stops once a newer minor is out. Only the highest stable release is marked latest, and the Homebrew formula and the docs site follow only that one.
- Dependabot pull requests merge themselves once their checks pass (Merge passing automated updates). Before it merges one, the sweep runs `automated-only.sh --commit` on every commit the branch adds over main (`scripts/release/automated-pr.sh`), because a squash makes a person's commit on that branch Dependabot's. If any commit fails, the pull request is left open for a person, and the run's log and summary name the commit and why. Anything else that needs a person (a pull request whose newest validation run for its head failed, timed out or was cancelled, with none passing or still going; a check that can't run because GitHub doesn't list or serve the commits or gives no verdict on one; a merge or approval GitHub refuses; or a run that fails) goes in the issue "The merge sweep needs attention", which the run's last step opens or adds to (`scripts/release/automated-pr-issue.sh`) and which closes itself once every pull request it names has merged, been closed or gone through a run cleanly. One that falls behind `main` gets `main` merged into it, marked `[dependabot skip]` so Dependabot keeps managing it, when its CI finishes or by the daily refresh at 06:20 UTC (`scripts/dependabot/refresh-stale.sh`). Never ask with a `@dependabot` comment from the automation: Dependabot ignores commands from bot accounts.
- Write user-facing changes under `## Unreleased` in `CHANGELOG.md` in the same pull request. Promotion moves them under the release's heading, so there's no release pull request, and a candidate with changes people made isn't tagged until Unreleased has entries.
- Only real people appear in Git history: no AI co-author trailers, session trailers or "generated with" footers in commits or pull requests.
- Don't commit, push or open pull requests unless asked.
