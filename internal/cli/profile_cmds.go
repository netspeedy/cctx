package cli

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/spf13/pflag"

	"github.com/netspeedy/cctx/internal/profiles"
	"github.com/netspeedy/cctx/internal/rules"
	"github.com/netspeedy/cctx/internal/settings"
)

func newFlagSet(name string) *pflag.FlagSet {
	fs := pflag.NewFlagSet(name, pflag.ContinueOnError)
	fs.SetOutput(io.Discard)
	fs.SetInterspersed(true)
	return fs
}

func parse(fs *pflag.FlagSet, args []string) error {
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, pflag.ErrHelp) {
			return errHelp
		}
		return fmt.Errorf("%s: %w: %w", fs.Name(), err, errUsage)
	}
	return nil
}

func newProfileFlags(rulesURL *string) *pflag.FlagSet {
	fs := newFlagSet("new")
	fs.StringVar(rulesURL, "rules", "", "git URL of the profile's rules repository")
	return fs
}

func rulesFlags() *pflag.FlagSet {
	return newFlagSet("rules")
}

func rulesCloneFlags(profile *string) *pflag.FlagSet {
	fs := newFlagSet("rules clone")
	fs.StringVar(profile, "profile", "", "profile to clone into (default: the active one)")
	return fs
}

func pullFlags(all *bool) *pflag.FlagSet {
	fs := newFlagSet("pull")
	fs.BoolVar(all, "all", false, "pull every profile's rules")
	return fs
}

func (a *app) newProfile(args []string) error {
	var rulesURL string
	fs := newProfileFlags(&rulesURL)
	if err := parse(fs, args); err != nil {
		return err
	}
	if fs.NArg() != 1 {
		return fmt.Errorf("new takes one profile name: %w", errUsage)
	}
	name := fs.Arg(0)
	dir, err := profiles.Dir(a.env, name)
	if err != nil {
		return err
	}
	if _, err := os.Stat(dir); err == nil {
		return fmt.Errorf("%s already exists", a.tilde(dir))
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	defaultDir, err := profiles.DefaultDir(a.env)
	if err != nil {
		return err
	}
	doc := settings.Settings{}
	doc.AddExcludes(rules.DefaultFolderExcludes(defaultDir)...)
	if err := doc.Save(filepath.Join(dir, "settings.json")); err != nil {
		return err
	}
	if rulesURL != "" {
		if _, err := rules.Clone(dir, rulesURL); err != nil {
			return fmt.Errorf("created %s, but its rules didn't clone: %w", a.tilde(dir), err)
		}
	}
	_, err = fmt.Fprintf(a.stdout, "Created profile %q in %s. Switch to it with: cctx %s\n", name, a.tilde(dir), name)
	return err
}

// profileArg resolves an optional profile name, falling back to the active
// profile.
func (a *app) profileArg(name string) (string, string, error) {
	if name == "" {
		active, err := profiles.Current(a.env)
		if err != nil {
			return "", "", err
		}
		if active.Name == "" {
			return "", "", errors.New("no profile is active in this terminal; name one")
		}
		name = active.Name
	}
	ok, err := profiles.Exists(a.env, name)
	if err != nil {
		return "", "", err
	}
	if !ok {
		return "", "", fmt.Errorf("there's no profile called %q", name)
	}
	dir, err := profiles.Dir(a.env, name)
	return name, dir, err
}

func (a *app) rules(args []string) error {
	if len(args) > 0 && args[0] == "clone" {
		return a.rulesClone(args[1:])
	}
	fs := rulesFlags()
	if err := parse(fs, args); err != nil {
		return err
	}
	if fs.NArg() > 1 {
		return fmt.Errorf("rules takes at most one profile name: %w", errUsage)
	}
	name, dir, err := a.profileArg(fs.Arg(0))
	if err != nil {
		return err
	}
	st, err := rules.Inspect(dir)
	if err != nil {
		return err
	}
	rulesDir := a.tilde(rules.Dir(dir))
	var b strings.Builder
	switch {
	case !st.Present:
		fmt.Fprintf(&b, "%s has no rules yet. Add a repository with: cctx rules clone --profile %s URL\n", name, name)
	case !st.Git:
		fmt.Fprintf(&b, "%s: %s isn't a git checkout, so cctx pull leaves it alone.\n", name, rulesDir)
	default:
		fmt.Fprintf(&b, "%s: %s\n", name, rulesDir)
		fmt.Fprintf(&b, "  remote   %s\n", orNone(st.Remote))
		if st.Upstream {
			fmt.Fprintf(&b, "  branch   %s, %d behind and %d ahead as of the last fetch\n", st.Branch, st.Behind, st.Ahead)
		} else {
			fmt.Fprintf(&b, "  branch   %s, with no upstream\n", st.Branch)
		}
		if st.Changed > 0 {
			fmt.Fprintf(&b, "  changes  %d uncommitted\n", st.Changed)
		} else {
			b.WriteString("  changes  none\n")
		}
	}
	_, err = io.WriteString(a.stdout, b.String())
	return err
}

func orNone(s string) string {
	if s == "" {
		return "none"
	}
	return s
}

func (a *app) rulesClone(args []string) error {
	var profile string
	fs := rulesCloneFlags(&profile)
	if err := parse(fs, args); err != nil {
		return err
	}
	if fs.NArg() != 1 {
		return fmt.Errorf("rules clone takes one repository URL: %w", errUsage)
	}
	name, dir, err := a.profileArg(profile)
	if err != nil {
		return err
	}
	applied, err := rules.Clone(dir, fs.Arg(0))
	if err != nil {
		return err
	}
	out := fmt.Sprintf("Cloned %s into %s. New sessions on %s load it.\n", fs.Arg(0), a.tilde(rules.Dir(dir)), name)
	_, err = io.WriteString(a.stdout, out+a.takenSkills(name, dir, applied))
	return err
}

// linkedSkills ends a pull's line with the skills it linked.
func linkedSkills(names []string) string {
	switch len(names) {
	case 0:
		return ""
	case 1:
		return fmt.Sprintf(", linked the %s skill", names[0])
	default:
		return fmt.Sprintf(", linked the %s and %s skills", strings.Join(names[:len(names)-1], ", "), names[len(names)-1])
	}
}

func (a *app) takenSkills(profile, dir string, applied rules.Applied) string {
	var b strings.Builder
	for _, name := range applied.Taken {
		fmt.Fprintf(&b, "%s: %s already exists, so the rules' %s skill isn't linked. Move yours aside and run cctx pull to link the rules' copy.\n",
			profile, a.tilde(filepath.Join(dir, "skills", name)), name)
	}
	return b.String()
}

func (a *app) pull(args []string) error {
	var all bool
	fs := pullFlags(&all)
	if err := parse(fs, args); err != nil {
		return err
	}
	var names []string
	switch {
	case all && fs.NArg() > 0:
		return fmt.Errorf("pull takes a profile name or --all, not both: %w", errUsage)
	case all:
		list, err := profiles.List(a.env)
		if err != nil {
			return err
		}
		names = list
	case fs.NArg() > 1:
		return fmt.Errorf("pull takes at most one profile name: %w", errUsage)
	default:
		name, _, err := a.profileArg(fs.Arg(0))
		if err != nil {
			return err
		}
		names = []string{name}
	}
	failed := 0
	for _, name := range names {
		dir, err := profiles.Dir(a.env, name)
		if err != nil {
			return err
		}
		var line string
		if result := rules.Pull(dir); result.Err != nil {
			failed++
			line = fmt.Sprintf("%s: failed: %v\n", name, result.Err)
		} else {
			line = fmt.Sprintf("%s: %s%s\n", name, result.Outcome, linkedSkills(result.Applied.Linked)) + a.takenSkills(name, dir, result.Applied)
		}
		if _, err := io.WriteString(a.stdout, line); err != nil {
			return err
		}
	}
	if failed > 0 {
		return fmt.Errorf("%d of %d pulls failed", failed, len(names))
	}
	return nil
}
