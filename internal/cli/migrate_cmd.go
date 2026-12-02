package cli

import (
	"fmt"
	"io"
	"path/filepath"
	"sort"
	"strings"

	"github.com/spf13/pflag"

	"github.com/netspeedy/cctx/internal/migrate"
	"github.com/netspeedy/cctx/internal/profiles"
)

const migrateUsage = `Usage: cctx migrate TO [options]

Copies Claude Code history and files into profile TO. Nothing in the source
is changed, and anything already in TO is left alone. Once TO works, run the
same command again with --prune to delete the originals that were copied.

Options:
  --from PROFILE    Copy from this profile instead of ~/.claude
  --project DIR     Copy the history of sessions started in DIR or under it
  --exclude DIR     Leave out sessions started in DIR or under it
  --path PATH       Copy a file or folder, relative to the Claude folder
  --settings        Merge the source's settings.json into TO's
  --prune           Delete source files whose copies in TO are identical
  --dry-run         Show what would happen and change nothing

Sessions that are still open are always left alone.
`

type migrateOptions struct {
	from                      string
	projects, excludes, paths []string
	settings, prune, dryRun   bool
	help                      bool
}

func migrateFlags(o *migrateOptions) *pflag.FlagSet {
	fs := newFlagSet("migrate")
	fs.StringVar(&o.from, "from", "", "")
	fs.StringArrayVar(&o.projects, "project", nil, "")
	fs.StringArrayVar(&o.excludes, "exclude", nil, "")
	fs.StringArrayVar(&o.paths, "path", nil, "")
	fs.BoolVar(&o.settings, "settings", false, "")
	fs.BoolVar(&o.prune, "prune", false, "")
	fs.BoolVar(&o.dryRun, "dry-run", false, "")
	fs.BoolVarP(&o.help, "help", "h", false, "")
	return fs
}

func (a *app) migrate(args []string) error {
	var o migrateOptions
	fs := migrateFlags(&o)
	if err := parse(fs, args); err != nil {
		return err
	}
	if o.help {
		_, err := io.WriteString(a.stdout, migrateUsage)
		return err
	}
	if fs.NArg() != 1 {
		return fmt.Errorf("migrate takes one target profile: %w", errUsage)
	}
	if len(o.projects) == 0 && len(o.paths) == 0 && !o.settings {
		return fmt.Errorf("say what to migrate with --project, --path or --settings: %w", errUsage)
	}
	_, target, err := a.profileArg(fs.Arg(0))
	if err != nil {
		return err
	}
	source, err := profiles.DefaultDir(a.env)
	if err != nil {
		return err
	}
	if o.from != "" {
		if _, source, err = a.profileArg(o.from); err != nil {
			return err
		}
	}
	opts := migrate.Options{
		Source:   source,
		Target:   target,
		Paths:    o.paths,
		Settings: o.settings,
		Prune:    o.prune,
		DryRun:   o.dryRun,
	}
	if opts.Projects, err = a.absolute(o.projects); err != nil {
		return err
	}
	if opts.Excludes, err = a.absolute(o.excludes); err != nil {
		return err
	}
	report, err := migrate.Run(opts)
	if err != nil {
		return err
	}
	_, err = io.WriteString(a.stdout, a.formatReport(report, opts))
	return err
}

func (a *app) absolute(dirs []string) ([]string, error) {
	home, err := a.env.Home()
	if err != nil {
		return nil, err
	}
	out := make([]string, 0, len(dirs))
	for _, dir := range dirs {
		if dir == "~" || strings.HasPrefix(dir, "~/") {
			dir = filepath.Join(home, strings.TrimPrefix(dir, "~"))
		}
		abs, err := filepath.Abs(dir)
		if err != nil {
			return nil, err
		}
		out = append(out, abs)
	}
	return out, nil
}

func (a *app) formatReport(report migrate.Report, opts migrate.Options) string {
	var w strings.Builder
	order := []string{migrate.Copy, migrate.Delete, migrate.Already, migrate.Open, migrate.Differs, migrate.NotCopied, migrate.CopyDiffer}
	totals := map[string]int{}
	for _, group := range report.Groups {
		counts := group.Counts()
		var parts []string
		for _, action := range order {
			if counts[action] > 0 {
				parts = append(parts, fmt.Sprintf("%d %s", counts[action], action))
				totals[action] += counts[action]
			}
		}
		if len(parts) == 0 {
			parts = append(parts, "empty")
		}
		label := group.Rel
		if group.Where != "" && !strings.HasPrefix(group.MatchedBy, "session ") {
			label += fmt.Sprintf(" (%s, by %s)", a.tilde(group.Where), group.MatchedBy)
		}
		fmt.Fprintf(&w, "%s\n    %s\n", label, strings.Join(parts, ", "))
	}
	for _, name := range report.Unplaced {
		fmt.Fprintf(&w, "projects/%s\n    no transcripts, and no folder under --project matches its name, so it was left out; add it with --path projects/%s\n", name, name)
	}
	if len(report.SettingsKeys) > 0 {
		sort.Strings(report.SettingsKeys)
		fmt.Fprintf(&w, "settings.json\n    merged: %s\n", strings.Join(report.SettingsKeys, ", "))
	}
	var summary []string
	for _, action := range order {
		if totals[action] > 0 {
			summary = append(summary, fmt.Sprintf("%d %s", totals[action], action))
		}
	}
	if len(summary) == 0 {
		summary = append(summary, "nothing to do")
	}
	prefix := ""
	if opts.DryRun {
		prefix = "Dry run, nothing changed. "
	}
	fmt.Fprintf(&w, "\n%sFiles: %s.\n", prefix, strings.Join(summary, ", "))
	return w.String()
}
