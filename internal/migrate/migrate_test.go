package migrate

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func write(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func transcript(cwd, session string) string {
	return fmt.Sprintf("{\"type\":\"summary\"}\n{\"cwd\":%q,\"sessionId\":%q,\"type\":\"user\"}\n", cwd, session)
}

type fixture struct {
	home, source, target, code string
}

// newFixture builds a Claude folder with:
//   - acme/api: a transcript project with a subagent file and file history
//   - acme/web: memory only, no transcripts, matched by folder name
//   - acme/legacy: excluded
//   - personal/blog: outside --project
//   - acme/api again, with an open session (this test process)
func newFixture(t *testing.T) fixture {
	t.Helper()
	home := t.TempDir()
	f := fixture{
		home:   home,
		source: filepath.Join(home, ".claude"),
		target: filepath.Join(home, ".claude", "profiles", "work"),
		code:   filepath.Join(home, "code"),
	}
	for _, dir := range []string{"acme/api", "acme/web", "acme/legacy", "personal/blog"} {
		if err := os.MkdirAll(filepath.Join(f.code, dir), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	api := filepath.Join(f.code, "acme", "api")
	apiDir := filepath.Join(f.source, "projects", Encode(api))
	write(t, filepath.Join(apiDir, "s1.jsonl"), transcript(api, "s1"))
	write(t, filepath.Join(apiDir, "s1", "subagents", "a.jsonl"), "{}\n")
	write(t, filepath.Join(apiDir, "memory", "MEMORY.md"), "- note\n")
	write(t, filepath.Join(apiDir, "open.jsonl"), transcript(api, "open"))
	write(t, filepath.Join(f.source, "file-history", "s1", "edit@v1"), "old\n")
	write(t, filepath.Join(f.source, "file-history", "open", "edit@v1"), "live\n")
	write(t, filepath.Join(f.source, "sessions", "1.json"), fmt.Sprintf(`{"pid": %d, "sessionId": "open"}`, os.Getpid()))

	web := filepath.Join(f.code, "acme", "web")
	write(t, filepath.Join(f.source, "projects", Encode(web), "memory", "MEMORY.md"), "- web\n")

	legacy := filepath.Join(f.code, "acme", "legacy")
	write(t, filepath.Join(f.source, "projects", Encode(legacy), "s2.jsonl"), transcript(legacy, "s2"))

	blog := filepath.Join(f.code, "personal", "blog")
	write(t, filepath.Join(f.source, "projects", Encode(blog), "s3.jsonl"), transcript(blog, "s3"))

	write(t, filepath.Join(f.source, "notes", "infra.md"), "hosts\n")
	write(t, filepath.Join(f.source, "settings.json"), `{"theme": "dark", "enabledPlugins": {"codex@openai-codex": true}, "hooks": {"Stop": []}}`)
	write(t, filepath.Join(f.target, "settings.json"), `{"enabledPlugins": {"base@acme": true}, "extraKnownMarketplaces": {"acme": {"source": {"source": "directory", "path": "`+filepath.Join(f.target, "rules")+`"}}}}`)
	return f
}

func (f fixture) opts() Options {
	return Options{
		Source:   f.source,
		Target:   f.target,
		Projects: []string{filepath.Join(f.code, "acme")},
		Excludes: []string{filepath.Join(f.code, "acme", "legacy")},
		Paths:    []string{"notes"},
		Settings: true,
	}
}

func exists(path string) bool {
	_, err := os.Stat(path)
	return !errors.Is(err, os.ErrNotExist)
}

func TestMigrateCopiesWhatMatchesAndLeavesTheRest(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	report, err := Run(f.opts())
	if err != nil {
		t.Fatal(err)
	}
	api := Encode(filepath.Join(f.code, "acme", "api"))
	web := Encode(filepath.Join(f.code, "acme", "web"))
	for _, rel := range []string{
		"projects/" + api + "/s1.jsonl",
		"projects/" + api + "/s1/subagents/a.jsonl",
		"projects/" + api + "/memory/MEMORY.md",
		"file-history/s1/edit@v1",
		"projects/" + web + "/memory/MEMORY.md",
		"notes/infra.md",
	} {
		if !exists(filepath.Join(f.target, rel)) {
			t.Errorf("%s wasn't copied", rel)
		}
		if !exists(filepath.Join(f.source, rel)) {
			t.Errorf("%s was removed from the source by a copy run", rel)
		}
	}
	for _, rel := range []string{
		"projects/" + api + "/open.jsonl",
		"file-history/open/edit@v1",
		"projects/" + Encode(filepath.Join(f.code, "acme", "legacy")) + "/s2.jsonl",
		"projects/" + Encode(filepath.Join(f.code, "personal", "blog")) + "/s3.jsonl",
	} {
		if exists(filepath.Join(f.target, rel)) {
			t.Errorf("%s was copied but shouldn't have been", rel)
		}
	}

	var webGroup Group
	for _, g := range report.Groups {
		if strings.HasSuffix(g.Rel, web) {
			webGroup = g
		}
	}
	if webGroup.MatchedBy != "folder name" {
		t.Errorf("memory-only project matched by %q", webGroup.MatchedBy)
	}

	data, err := os.ReadFile(filepath.Join(f.target, "settings.json"))
	if err != nil {
		t.Fatal(err)
	}
	var merged map[string]any
	if err := json.Unmarshal(data, &merged); err != nil {
		t.Fatal(err)
	}
	enabled := merged["enabledPlugins"].(map[string]any)
	if enabled["base@acme"] != true || enabled["codex@openai-codex"] != true {
		t.Errorf("plugins not merged entry by entry: %v", enabled)
	}
	if _, ok := merged["hooks"]; ok {
		t.Error("inline hooks were copied into a profile whose rules plugin provides them")
	}
}

func TestMigrateNeverOverwritesADifferentCopy(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	api := Encode(filepath.Join(f.code, "acme", "api"))
	write(t, filepath.Join(f.target, "projects", api, "memory", "MEMORY.md"), "- edited in the profile\n")
	if _, err := Run(f.opts()); err != nil {
		t.Fatal(err)
	}
	data, _ := os.ReadFile(filepath.Join(f.target, "projects", api, "memory", "MEMORY.md"))
	if string(data) != "- edited in the profile\n" {
		t.Fatalf("the profile's own copy was overwritten: %q", data)
	}
}

func TestDryRunChangesNothing(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	opts := f.opts()
	opts.DryRun = true
	before, _ := os.ReadFile(filepath.Join(f.target, "settings.json"))
	if _, err := Run(opts); err != nil {
		t.Fatal(err)
	}
	if exists(filepath.Join(f.target, "notes")) || exists(filepath.Join(f.target, "projects")) {
		t.Error("a dry run copied files")
	}
	after, _ := os.ReadFile(filepath.Join(f.target, "settings.json"))
	if string(before) != string(after) {
		t.Error("a dry run changed settings.json")
	}
}

func TestPruneDeletesOnlyVerifiedCopiesOfClosedSessions(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	if _, err := Run(f.opts()); err != nil {
		t.Fatal(err)
	}
	api := Encode(filepath.Join(f.code, "acme", "api"))
	// The memory note changes in the source after the copy, so its copy no
	// longer matches.
	write(t, filepath.Join(f.source, "projects", api, "memory", "MEMORY.md"), "- changed since\n")

	opts := f.opts()
	opts.Prune = true
	opts.Settings = false
	if _, err := Run(opts); err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"projects/" + api + "/s1.jsonl", "file-history/s1", "notes"} {
		if exists(filepath.Join(f.source, rel)) {
			t.Errorf("%s should have been pruned", rel)
		}
	}
	for _, rel := range []string{
		"projects/" + api + "/open.jsonl",
		"file-history/open/edit@v1",
		"projects/" + api + "/memory/MEMORY.md",
		"projects/" + Encode(filepath.Join(f.code, "acme", "legacy")) + "/s2.jsonl",
	} {
		if !exists(filepath.Join(f.source, rel)) {
			t.Errorf("%s was pruned but shouldn't have been", rel)
		}
	}
}

func actionFor(report Report, rel string) string {
	for _, g := range report.Groups {
		for _, item := range g.Items {
			if item.Rel == rel {
				return item.Action
			}
		}
	}
	return ""
}

func TestMigrateRelinksAForkedSessionAndLeavesBrokenLinks(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	api := Encode(filepath.Join(f.code, "acme", "api"))
	legacy := Encode(filepath.Join(f.code, "acme", "legacy"))
	// Claude Code writes a fork's links with the Claude folder's real path.
	realSource, err := filepath.EvalSymlinks(f.source)
	if err != nil {
		t.Fatal(err)
	}
	write(t, filepath.Join(f.source, "projects", api, "s4.jsonl"), transcript(filepath.Join(f.code, "acme", "api"), "s4"))
	links := map[string]string{
		"a.jsonl":      filepath.Join(realSource, "projects", api, "s1", "subagents", "a.jsonl"),
		"gone.jsonl":   filepath.Join(realSource, "projects", api, "s0", "subagents", "gone.jsonl"),
		"legacy.jsonl": filepath.Join(realSource, "projects", legacy, "s2.jsonl"),
	}
	dir := filepath.Join(f.source, "projects", api, "s4", "subagents")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	for name, target := range links {
		if err := os.Symlink(target, filepath.Join(dir, name)); err != nil {
			t.Fatal(err)
		}
	}
	rel := func(name string) string { return filepath.Join("projects", api, "s4", "subagents", name) }

	report, err := Run(f.opts())
	if err != nil {
		t.Fatal(err)
	}
	got, err := os.Readlink(filepath.Join(f.target, rel("a.jsonl")))
	if err != nil {
		t.Fatalf("the fork's link wasn't copied: %v", err)
	}
	if want := filepath.Join(f.target, "projects", api, "s1", "subagents", "a.jsonl"); got != want {
		t.Errorf("the copied link points at %s, want the profile's copy %s", got, want)
	}
	for name, action := range map[string]string{"gone.jsonl": Broken, "legacy.jsonl": Unmatched} {
		if a := actionFor(report, rel(name)); a != action {
			t.Errorf("%s: %q, want %q", name, a, action)
		}
		if _, err := os.Lstat(filepath.Join(f.target, rel(name))); !errors.Is(err, os.ErrNotExist) {
			t.Errorf("%s was copied", name)
		}
	}

	opts := f.opts()
	opts.Prune = true
	opts.Settings = false
	if _, err := Run(opts); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(filepath.Join(f.source, rel("a.jsonl"))); !errors.Is(err, os.ErrNotExist) {
		t.Error("the link whose copy matches wasn't pruned")
	}
	for _, name := range []string{"gone.jsonl", "legacy.jsonl"} {
		if _, err := os.Lstat(filepath.Join(f.source, rel(name))); err != nil {
			t.Errorf("%s was pruned without a copy: %v", name, err)
		}
	}
}

func TestRecordedFolderBeatsAnEncodingCollision(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	// "a-b/c" and "a/b-c" encode to the same history folder name.
	for _, dir := range []string{"a-b/c", "a/b-c"} {
		if err := os.MkdirAll(filepath.Join(home, dir), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	realDir := filepath.Join(home, "a", "b-c")
	source := filepath.Join(home, ".claude")
	name := Encode(realDir)
	if name != Encode(filepath.Join(home, "a-b", "c")) {
		t.Fatal("fixture doesn't collide")
	}
	write(t, filepath.Join(source, "projects", name, "s.jsonl"), transcript(realDir, "s"))
	where, by, err := placeProject(filepath.Join(source, "projects", name), name, []string{home})
	if err != nil {
		t.Fatal(err)
	}
	if where != realDir || by != "recorded folder" {
		t.Fatalf("got %q by %q", where, by)
	}
}
