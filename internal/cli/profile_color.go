package cli

import (
	"fmt"
	"path/filepath"
	"strings"

	"github.com/spf13/pflag"

	"github.com/netspeedy/cctx/internal/color"
	"github.com/netspeedy/cctx/internal/profiles"
	"github.com/netspeedy/cctx/internal/shell"
)

func profileFlags(colour *string) *pflag.FlagSet {
	fs := newFlagSet("profile")
	fs.StringVar(colour, "color", "", "colour the profile's name shows in, in the prompt, or auto")
	return fs
}

func (a *app) profile(args []string) error {
	var colour string
	fs := profileFlags(&colour)
	if err := parse(fs, args); err != nil {
		return err
	}
	if fs.NArg() != 1 {
		return fmt.Errorf("profile takes one profile name: %w", errUsage)
	}
	name, dir, err := a.profileArg(fs.Arg(0))
	if err != nil {
		return err
	}
	verb := "shows"
	if fs.Changed("color") {
		value := ""
		if !strings.EqualFold(strings.TrimSpace(colour), color.Auto) {
			if value, err = color.Normalize(colour); err != nil {
				return err
			}
		}
		if err := profiles.SetColor(dir, value); err != nil {
			return err
		}
		if err := a.recolorTerminal(name, dir); err != nil {
			return err
		}
		verb = "now shows"
	}
	value, picked, err := profileColor(name, dir)
	if err != nil {
		return err
	}
	how := ""
	if picked {
		how = ", picked from its name"
	}
	_, err = fmt.Fprintf(a.stdout, "%s %s in colour %s%s.\n", a.paint(name, value), verb, value, how)
	return err
}

// profileColor is the colour a profile shows in, and whether it was picked
// from its name. A colour that can't be read comes back as the picked one,
// with the error.
func profileColor(name, dir string) (value string, picked bool, err error) {
	value, err = profiles.Color(dir)
	if err == nil && value != "" {
		if _, err = color.SGR(value); err == nil {
			return value, false, nil
		}
		err = fmt.Errorf("%s: %w", filepath.Join(dir, profiles.ConfigFile), err)
	}
	return color.Pick(name), true, err
}

// profileSGR is what a switch exports for the prompt. It never fails, because
// a new terminal switches as it starts and a broken colour mustn't stop that.
func profileSGR(name, dir string) string {
	value, _, _ := profileColor(name, dir)
	sgr, _ := color.SGR(value)
	return sgr
}

// recolorTerminal updates the prompt of a terminal that's on the profile
// whose colour just changed. Other terminals pick it up when they next switch.
func (a *app) recolorTerminal(name, dir string) error {
	if a.env["CCTX_EVAL_FILE"] == "" {
		return nil
	}
	active, err := profiles.Current(a.env)
	if err != nil || active.Name != name {
		return nil
	}
	return a.writeEval(shell.Recolor(profileSGR(name, dir)))
}

// paint shows text in a colour when the output is a terminal that wants it.
func (a *app) paint(text, value string) string {
	if !a.interactive || a.env["NO_COLOR"] != "" {
		return text
	}
	sgr, err := color.SGR(value)
	if err != nil {
		return text
	}
	return "\x1b[" + sgr + "m" + text + "\x1b[39m"
}
