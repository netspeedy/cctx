# cctx website

This folder is the source of the cctx documentation site,
<https://netspeedy.github.io/cctx/>, built with Astro and Starlight. The pages are
Markdown and MDX in `src/content/docs`, and some of them use components that only
render on the site, so read the docs there rather than here.

The components and styles are shared with the other docs sites published from the
same account, and use the `ns-` prefix. What's particular to cctx,
such as its name, description, links and footer columns, is in `src/lib/site.ts`,
and the pages written for it are `HomeTop.astro`, `InstallTabs.astro` and
`src/pages/404.astro`.

The sidebar groups, their colours and icons, and which header tab shows which group
are defined in `src/lib/sections.ts` and matched to the sidebar in
`astro.config.mjs` by label.

## Working on it

You need Node, at least the version in `engines` in `package.json`. Run these from
the repository root:

```bash
make website-install   # npm ci, from package-lock.json
make website-dev       # local server with live reload
make website-build     # production build into website/dist/
make website-check     # every page, the search index, icons, share card and internal links
make website-test      # theme, header, tabs, version menu and an archived line in headless Chrome
```

`make website-check` reads `website/dist`, so it always runs after the build. `make
website-test` builds its own copies into `website/.test/`. For screenshots of the
built site in both themes at desktop and phone widths, run `npm --prefix website run
capture`, which writes them to `website/.captures/`.

The output on the home page and in the guides is what cctx printed with `HOME` set
to `/home/me`, so keep it in step with the code when an output changes. The CLI
reference is checked by `TestCLIReferenceCoversEveryFlag` in `internal/cli`, which
fails when a command gains or loses a flag without the same change to
`reference/cli.mdx`.

## Versioned docs

Only the latest release line's pages live here. Older lines are built from git and
served under their own path, such as `/cctx/v0.1/`, so don't copy pages into
per-version folders, and keep page links root-relative (`/cctx/...`) so those builds
can rewrite them.
