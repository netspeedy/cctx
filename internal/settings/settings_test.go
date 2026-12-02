package settings

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func decode(t *testing.T, s string) Settings {
	t.Helper()
	var doc Settings
	if err := json.Unmarshal([]byte(s), &doc); err != nil {
		t.Fatal(err)
	}
	return doc
}

func TestMergeKeepsTargetAndAddsSourceEntryByEntry(t *testing.T) {
	t.Parallel()
	target := decode(t, `{
		"model": "target-model",
		"enabledPlugins": {"base@acme": true},
		"extraKnownMarketplaces": {"acme": {"source": {"source": "directory", "path": "/p/rules"}}},
		"claudeMdExcludes": ["/p/rules/README.md"]
	}`)
	source := decode(t, `{
		"model": "source-model",
		"theme": "dark",
		"enabledPlugins": {"codex@openai-codex": true, "github@synced": false, "base@acme": false},
		"extraKnownMarketplaces": {"openai-codex": {"source": {"source": "github", "repo": "openai/codex-plugin-cc"}}},
		"claudeMdExcludes": ["/p/rules/README.md", "/other/**"],
		"hooks": {"PreToolUse": []}
	}`)
	target.Merge(source, "hooks")

	want := decode(t, `{
		"model": "target-model",
		"theme": "dark",
		"enabledPlugins": {"base@acme": true, "codex@openai-codex": true, "github@synced": false},
		"extraKnownMarketplaces": {
			"acme": {"source": {"source": "directory", "path": "/p/rules"}},
			"openai-codex": {"source": {"source": "github", "repo": "openai/codex-plugin-cc"}}
		},
		"claudeMdExcludes": ["/p/rules/README.md", "/other/**"]
	}`)
	if !reflect.DeepEqual(target, want) {
		got, _ := json.MarshalIndent(target, "", "  ")
		t.Fatalf("merge result:\n%s", got)
	}
}

func TestAddExcludesAndMarketplaceAreIdempotent(t *testing.T) {
	t.Parallel()
	doc := decode(t, `{"enabledPlugins": {"base@acme": false}}`)
	for i := 0; i < 2; i++ {
		doc.AddExcludes("/r/README.md", "/r/plugins/**")
		doc.AddDirectoryMarketplace("acme", "/r", []string{"base", "extra"})
	}
	if got := doc.Excludes(); len(got) != 2 {
		t.Fatalf("excludes duplicated: %v", got)
	}
	enabled := doc["enabledPlugins"].(map[string]any)
	if enabled["base@acme"] != false {
		t.Error("a plugin the user had switched off was switched back on")
	}
	if enabled["extra@acme"] != true {
		t.Error("a new plugin wasn't enabled")
	}
}

func TestSaveRoundTripsAndKeepsUnknownKeys(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "settings.json")
	if err := os.WriteFile(path, []byte(`{"someFutureKey": {"nested": [1, 2]}, "theme": "dark"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	doc, err := Load(path)
	if err != nil {
		t.Fatal(err)
	}
	doc.AddExcludes("/x")
	if err := doc.Save(path); err != nil {
		t.Fatal(err)
	}
	again, err := Load(path)
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := again["someFutureKey"]; !ok || again["theme"] != "dark" {
		t.Fatalf("lost keys: %v", again)
	}
}
