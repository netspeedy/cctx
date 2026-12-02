package cli

import (
	"encoding/json"
	"fmt"

	"github.com/spf13/pflag"

	"github.com/netspeedy/cctx/internal/buildinfo"
	"github.com/netspeedy/cctx/internal/shell"
)

func (a *app) initShell(args []string) error {
	if len(args) > 1 {
		return fmt.Errorf("init takes at most one shell name: %w", errUsage)
	}
	var name string
	if len(args) == 1 {
		name = args[0]
	} else {
		detected, err := shell.Detect(a.parentName(), a.env["SHELL"])
		if err != nil {
			return err
		}
		name = detected
	}
	script, err := shell.Integration(name)
	if err != nil {
		return err
	}
	_, err = fmt.Fprint(a.stdout, script)
	return err
}

func versionFlags(output *string) *pflag.FlagSet {
	fs := newFlagSet("version")
	fs.StringVar(output, "output", "text", "text or json")
	return fs
}

func (a *app) version(args []string) error {
	var output string
	fs := versionFlags(&output)
	if err := parse(fs, args); err != nil {
		return err
	}
	switch output {
	case "json":
		enc := json.NewEncoder(a.stdout)
		enc.SetIndent("", "  ")
		return enc.Encode(buildinfo.Current("cctx"))
	case "text":
		_, err := fmt.Fprintln(a.stdout, buildinfo.Summary("cctx"))
		return err
	default:
		return fmt.Errorf("--output is text or json, not %q: %w", output, errUsage)
	}
}
