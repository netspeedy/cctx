// Package cli implements the cctx command line.
package cli

import (
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strconv"
	"strings"

	"github.com/netspeedy/cctx/internal/profiles"
)

type app struct {
	env    profiles.Env
	stdout io.Writer
	stderr io.Writer
	// parentName names the process that ran cctx, for `cctx init`.
	parentName func() string
	// interactive reports whether stdout is a terminal, for the fzf picker.
	interactive bool
	// stderrTerminal reports whether stderr is a terminal, where the switch
	// messages can be in colour.
	stderrTerminal bool
	// quiet drops the "Switched to" note, for the switch a new shell makes
	// to CCTX_DEFAULT. Errors still show.
	quiet bool
}

// Main runs cctx with the current process's environment.
func Main(args []string, stdout, stderr io.Writer) int {
	a := &app{
		env:            envMap(os.Environ()),
		stdout:         stdout,
		stderr:         stderr,
		parentName:     parentProcessName,
		interactive:    isTerminal(stdout),
		stderrTerminal: isTerminal(stderr),
	}
	return a.run(args)
}

// MainWithEnv runs cctx with an explicit environment and no terminal, for
// tests.
func MainWithEnv(args []string, env map[string]string, stdout, stderr io.Writer) int {
	a := &app{
		env:        env,
		stdout:     stdout,
		stderr:     stderr,
		parentName: func() string { return "" },
	}
	return a.run(args)
}

var (
	// errUsage marks an error that should be followed by a pointer to the help.
	errUsage = errors.New("usage")
	// errHelp means a subcommand was given -h or --help.
	errHelp = errors.New("help requested")
)

func (a *app) run(args []string) int {
	err := a.dispatch(args)
	if errors.Is(err, errHelp) {
		if a.usage() != nil {
			return 1
		}
		return 0
	}
	if err != nil {
		msg := err.Error()
		if errors.Is(err, errUsage) {
			msg = strings.TrimSuffix(msg, ": "+errUsage.Error())
			_, _ = fmt.Fprintf(a.stderr, "cctx: %s\nRun `cctx help` for usage.\n", msg)
		} else {
			_, _ = fmt.Fprintf(a.stderr, "cctx: %s\n", msg)
		}
		return 1
	}
	return 0
}

func (a *app) dispatch(args []string) error {
	if len(args) > 0 && args[0] == "--quiet" {
		a.quiet = true
		args = args[1:]
	}
	if len(args) == 0 {
		return a.list()
	}
	cmd, rest := args[0], args[1:]
	switch cmd {
	case "help", "-h", "--help":
		return a.usage()
	case "version", "--version":
		return a.version(rest)
	case "-c", "--current":
		return a.current(rest)
	case "-u", "--unset":
		return a.unset(rest)
	case "-":
		return a.previous(rest)
	case "new":
		return a.newProfile(rest)
	case "profile":
		return a.profile(rest)
	case "rules":
		return a.rules(rest)
	case "pull":
		return a.pull(rest)
	case "migrate":
		return a.migrate(rest)
	case "init":
		return a.initShell(rest)
	case "__complete":
		return a.complete()
	}
	if strings.HasPrefix(cmd, "-") {
		return fmt.Errorf("unknown option %s: %w", cmd, errUsage)
	}
	if len(rest) > 0 {
		return fmt.Errorf("switching takes one profile name, got %q: %w", strings.Join(args, " "), errUsage)
	}
	return a.switchTo(cmd)
}

func envMap(values []string) map[string]string {
	result := make(map[string]string, len(values))
	for _, item := range values {
		if key, value, ok := strings.Cut(item, "="); ok {
			result[key] = value
		}
	}
	return result
}

func isTerminal(w io.Writer) bool {
	f, ok := w.(*os.File)
	if !ok {
		return false
	}
	info, err := f.Stat()
	return err == nil && info.Mode()&os.ModeCharDevice != 0
}

func parentProcessName() string {
	out, err := exec.Command("ps", "-o", "comm=", "-p", strconv.Itoa(os.Getppid())).Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(out))
}

// tilde shortens a path under the home folder for messages.
func (a *app) tilde(path string) string {
	home, err := a.env.Home()
	if err != nil || home == "" {
		return path
	}
	if path == home {
		return "~"
	}
	if rest, ok := strings.CutPrefix(path, home+"/"); ok {
		return "~/" + rest
	}
	return path
}

func (a *app) usage() error {
	_, err := io.WriteString(a.stdout, usageText)
	return err
}

const usageText = `cctx switches Claude Code between profiles, one terminal at a time.

Usage:
  cctx                         List profiles and mark the active one
  cctx NAME                    Switch this terminal to profile NAME
  cctx -                       Switch back to the previous profile
  cctx -c, --current           Print the active profile
  cctx -u, --unset             Use no profile (Claude Code's own ~/.claude)

  cctx new NAME [--rules URL]  Create a profile, optionally with a rules repo
  cctx profile NAME [--color COLOUR]
                               Show or set the colour NAME shows in, in the prompt
  cctx rules [PROFILE]         Show a profile's rules checkout
  cctx rules clone [--profile P] URL
                               Clone a rules repo into a profile that has none
  cctx pull [PROFILE | --all]  Fast-forward rules checkouts
  cctx migrate TO [options]    Copy history from ~/.claude into a profile
  cctx init [zsh | bash]       Print the shell integration
  cctx version [--output json] Print the version

Shell integration, in ~/.zshrc or ~/.bashrc:
  eval "$(cctx init)"

Environment:
  CCTX_DEFAULT    Profile new terminals start on
  CCTX_PROFILES   Folder that holds the profiles (default ~/.claude/profiles)
  CCTX_IGNORE_FZF Set to list profiles instead of opening the fzf picker
  NO_COLOR        Set to leave the prompt segment uncoloured

A COLOUR is 0 to 255, #rrggbb, black, red, green, yellow, blue, magenta, cyan
or white, or auto for the one cctx picks from the profile's name.

Run ` + "`cctx migrate --help`" + ` for the migrate options.
`
