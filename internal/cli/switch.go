package cli

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"

	"github.com/netspeedy/cctx/internal/profiles"
	"github.com/netspeedy/cctx/internal/shell"
)

func (a *app) list() error {
	names, err := profiles.List(a.env)
	if err != nil {
		return err
	}
	if len(names) == 0 {
		root, _ := profiles.Root(a.env)
		_, err := fmt.Fprintf(a.stdout, "No profiles in %s yet. Create one with: cctx new NAME\n", a.tilde(root))
		return err
	}
	if a.interactive && a.env["CCTX_IGNORE_FZF"] == "" && a.env["CCTX_EVAL_FILE"] != "" {
		if picked, ok := a.pick(names); ok {
			return a.switchTo(picked)
		}
	}
	active, err := profiles.Current(a.env)
	if err != nil {
		return err
	}
	for _, name := range names {
		marker := "  "
		if name == active.Name {
			marker = "* "
		}
		suffix := ""
		if name == a.env["CCTX_DEFAULT"] {
			suffix = " (default)"
		}
		if _, err := fmt.Fprintf(a.stdout, "%s%s%s\n", marker, name, suffix); err != nil {
			return err
		}
	}
	return nil
}

// pick runs fzf over the profile names. ok is false when fzf isn't
// installed or nothing was picked.
func (a *app) pick(names []string) (string, bool) {
	path, err := exec.LookPath("fzf")
	if err != nil {
		return "", false
	}
	cmd := exec.Command(path, "--height=~40%", "--reverse", "--prompt=profile> ")
	cmd.Stdin = strings.NewReader(strings.Join(names, "\n") + "\n")
	cmd.Stderr = os.Stderr
	var out bytes.Buffer
	cmd.Stdout = &out
	if cmd.Run() != nil {
		return "", false
	}
	picked := strings.TrimSpace(out.String())
	return picked, picked != ""
}

func (a *app) switchTo(name string) error {
	if err := profiles.ValidateName(name); err != nil {
		return err
	}
	ok, err := profiles.Exists(a.env, name)
	if err != nil {
		return err
	}
	if !ok {
		root, _ := profiles.Root(a.env)
		return fmt.Errorf("there's no profile called %q in %s; create it with: cctx new %s", name, a.tilde(root), name)
	}
	dir, err := profiles.Dir(a.env, name)
	if err != nil {
		return err
	}
	sgr := profileSGR(name, dir)
	if err := a.writeEval(shell.Switch(name, dir, a.previousName(), sgr)); err != nil {
		return err
	}
	if a.quiet {
		return nil
	}
	_, err = fmt.Fprintf(a.stderr, "%s Switched to profile \"%s\".\n", a.tick(), a.paint(name, sgr, a.stderrTerminal))
	return err
}

// tick marks a switch that worked, as kubectx does.
func (a *app) tick() string {
	return a.paint("✔", "32", a.stderrTerminal)
}

func (a *app) unset(args []string) error {
	if len(args) > 0 {
		return fmt.Errorf("-u takes no arguments: %w", errUsage)
	}
	if err := a.writeEval(shell.Switch("", "", a.previousName(), "")); err != nil {
		return err
	}
	dir, _ := profiles.DefaultDir(a.env)
	_, err := fmt.Fprintf(a.stderr, "%s Using no profile: Claude Code's own %s.\n", a.tick(), a.tilde(dir))
	return err
}

func (a *app) previous(args []string) error {
	if len(args) > 0 {
		return fmt.Errorf("- takes no arguments: %w", errUsage)
	}
	previous, ok := a.env["CCTX_PREVIOUS"]
	if !ok {
		return errors.New("this terminal hasn't switched profile yet, so there's nothing to go back to")
	}
	if previous == "" {
		return a.unset(nil)
	}
	return a.switchTo(previous)
}

// previousName is what to record as the profile being left: its name, or
// empty for no profile.
func (a *app) previousName() string {
	active, err := profiles.Current(a.env)
	if err != nil || active.Foreign {
		return ""
	}
	return active.Name
}

func (a *app) current(args []string) error {
	if len(args) > 0 {
		return fmt.Errorf("-c takes no arguments: %w", errUsage)
	}
	active, err := profiles.Current(a.env)
	if err != nil {
		return err
	}
	switch {
	case active.Foreign:
		_, err = fmt.Fprintf(a.stdout, "%s (CLAUDE_CONFIG_DIR, not a cctx profile)\n", a.tilde(active.Dir))
	case active.Name == "":
		return fmt.Errorf("no profile is active; Claude Code is using its own %s", a.tilde(active.Dir))
	default:
		_, err = fmt.Fprintln(a.stdout, active.Name)
	}
	return err
}

// writeEval hands shell code to the cctx shell function, which sources it
// once cctx exits. Without the function there's no way to change the
// terminal's environment, so it's an error.
func (a *app) writeEval(code string) error {
	path := a.env["CCTX_EVAL_FILE"]
	if path == "" {
		return errors.New("the cctx shell function isn't loaded in this terminal, so it can't switch. Add this line to ~/.zshrc or ~/.bashrc and open a new terminal:\n  eval \"$(cctx init)\"")
	}
	return os.WriteFile(path, []byte(code), 0o600)
}

func (a *app) complete() error {
	names, err := profiles.List(a.env)
	if err != nil {
		return nil
	}
	names = append(names, "new", "profile", "rules", "pull", "migrate", "init", "version", "help")
	_, err = fmt.Fprintln(a.stdout, strings.Join(names, "\n"))
	return err
}
