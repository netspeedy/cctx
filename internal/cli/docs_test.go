package cli

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/spf13/pflag"
)

// The website's CLI reference is written by hand so flags can be explained,
// which means nothing regenerates it when a flag changes. This keeps the page
// and the CLI in step: each command's flags are listed in the page's export of
// the same name, every flag must be documented there, and every documented
// flag must exist.
func TestCLIReferenceCoversEveryFlag(t *testing.T) {
	t.Parallel()
	page := filepath.Join("..", "..", "website", "src", "content", "docs", "reference", "cli.mdx")
	data, err := os.ReadFile(page)
	if err != nil {
		t.Fatalf("read the CLI reference: %v", err)
	}
	doc := string(data)
	flagEntry := regexp.MustCompile(`flag: "--([a-z0-9-]+)"`)

	exports := map[string]string{}
	for _, match := range regexp.MustCompile(`(?s)export const (\w+) = \[(.*?)\n\];`).FindAllStringSubmatch(doc, -1) {
		exports[match[1]] = match[2]
	}
	listed := 0
	for _, body := range exports {
		listed += len(flagEntry.FindAllString(body, -1))
	}
	if all := len(flagEntry.FindAllString(doc, -1)); all != listed {
		t.Errorf("%s has %d flag entries outside the per-command exports", page, all-listed)
	}

	commands := map[string]*pflag.FlagSet{
		"newFlags":        newProfileFlags(new(string)),
		"profileFlags":    profileFlags(new(string)),
		"rulesFlags":      rulesFlags(),
		"rulesCloneFlags": rulesCloneFlags(new(string)),
		"pullFlags":       pullFlags(new(bool)),
		"migrateFlags":    migrateFlags(&migrateOptions{}),
		"versionFlags":    versionFlags(new(string)),
	}
	for export, fs := range commands {
		body := exports[export]
		delete(exports, export)
		fs.VisitAll(func(flag *pflag.Flag) {
			if !strings.Contains(body, `flag: "--`+flag.Name+`"`) {
				t.Errorf("%s doesn't document --%s under %s, for cctx %s", page, flag.Name, export, fs.Name())
			}
			if flag.Shorthand != "" && !strings.Contains(body, `short: "-`+flag.Shorthand+`", flag: "--`+flag.Name+`"`) {
				t.Errorf("%s doesn't give -%s as the short form of --%s", page, flag.Shorthand, flag.Name)
			}
		})
		for _, match := range flagEntry.FindAllStringSubmatch(body, -1) {
			if fs.Lookup(match[1]) == nil {
				t.Errorf("%s documents --%s for cctx %s, which doesn't accept it", page, match[1], fs.Name())
			}
		}
	}
	for export := range exports {
		t.Errorf("%s lists flags in %s, which isn't a cctx command's export", page, export)
	}
}
