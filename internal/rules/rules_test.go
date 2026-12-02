package rules

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/netspeedy/cctx/internal/settings"
)

func run(t *testing.T, dir string, args ...string) {
	t.Helper()
	cmd := exec.Command(args[0], args[1:]...)
	cmd.Dir = dir
	cmd.Env = append(os.Environ(),
		"GIT_AUTHOR_NAME=t", "GIT_AUTHOR_EMAIL=t@example.com",
		"GIT_COMMITTER_NAME=t", "GIT_COMMITTER_EMAIL=t@example.com",
		"GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1")
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%v: %v\n%s", args, err, out)
	}
}

func write(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

// rulesRepo makes a bare repository with a rule, a README and a plugin
// marketplace, and returns its path and a working clone to push from.
func rulesRepo(t *testing.T) (bare, work string) {
	t.Helper()
	base := t.TempDir()
	bare = filepath.Join(base, "rules.git")
	work = filepath.Join(base, "work")
	run(t, base, "git", "init", "-q", "--bare", "-b", "main", bare)
	run(t, base, "git", "clone", "-q", bare, work)
	write(t, filepath.Join(work, "RULES.md"), "Be kind.\n")
	write(t, filepath.Join(work, "README.md"), "For people.\n")
	write(t, filepath.Join(work, ".claude-plugin", "marketplace.json"), `{"name": "acme", "plugins": [{"name": "base", "source": "./plugins/base"}]}`)
	run(t, work, "git", "add", "-A")
	run(t, work, "git", "commit", "-q", "-m", "rules")
	run(t, work, "git", "push", "-q", "origin", "HEAD:main")
	return bare, work
}

func TestCloneWritesExcludesAndPlugin(t *testing.T) {
	t.Parallel()
	bare, _ := rulesRepo(t)
	profile := filepath.Join(t.TempDir(), "work")
	if err := os.MkdirAll(profile, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := Clone(profile, bare); err != nil {
		t.Fatal(err)
	}
	doc, err := settings.Load(filepath.Join(profile, "settings.json"))
	if err != nil {
		t.Fatal(err)
	}
	excludes := strings.Join(doc.Excludes(), "\n")
	for _, want := range []string{filepath.Join(profile, "rules", "README.md"), filepath.Join(profile, "rules", "plugins", "**")} {
		if !strings.Contains(excludes, want) {
			t.Errorf("excludes missing %s:\n%s", want, excludes)
		}
	}
	if strings.Contains(excludes, "RULES.md") {
		t.Error("a real rule was excluded")
	}
	if enabled, _ := doc["enabledPlugins"].(map[string]any); enabled["base@acme"] != true {
		t.Errorf("plugin not enabled: %v", doc["enabledPlugins"])
	}
	if err := Clone(profile, bare); err == nil {
		t.Error("a second clone into a profile with rules should fail")
	}
}

func TestExcludesCoverTheResolvedPathToo(t *testing.T) {
	t.Parallel()
	realDir := t.TempDir()
	link := filepath.Join(t.TempDir(), "claude")
	if err := os.Symlink(realDir, link); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(realDir, "rules"), 0o700); err != nil {
		t.Fatal(err)
	}
	got := strings.Join(Excludes(filepath.Join(link, "rules")), "\n")
	resolved, _ := filepath.EvalSymlinks(realDir)
	for _, want := range []string{filepath.Join(link, "rules", "README.md"), filepath.Join(resolved, "rules", "README.md")} {
		if !strings.Contains(got, want) {
			t.Errorf("missing %s in:\n%s", want, got)
		}
	}
}

func TestPullFastForwardsAndReportsFailures(t *testing.T) {
	t.Parallel()
	bare, work := rulesRepo(t)
	profile := filepath.Join(t.TempDir(), "work")
	if err := os.MkdirAll(profile, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := Clone(profile, bare); err != nil {
		t.Fatal(err)
	}
	if got := Pull(profile); got.Err != nil || got.Outcome != "already up to date" {
		t.Fatalf("got %+v", got)
	}

	write(t, filepath.Join(work, "INFRA.md"), "Hosts.\n")
	run(t, work, "git", "add", "-A")
	run(t, work, "git", "commit", "-q", "-m", "infra")
	run(t, work, "git", "push", "-q", "origin", "HEAD:main")
	if got := Pull(profile); got.Err != nil || !strings.HasPrefix(got.Outcome, "updated ") {
		t.Fatalf("got %+v", got)
	}

	// A local commit and a new upstream commit can't fast-forward.
	write(t, filepath.Join(profile, "rules", "LOCAL.md"), "Mine.\n")
	run(t, filepath.Join(profile, "rules"), "git", "add", "-A")
	run(t, filepath.Join(profile, "rules"), "git", "commit", "-q", "-m", "local")
	write(t, filepath.Join(work, "MORE.md"), "More.\n")
	run(t, work, "git", "add", "-A")
	run(t, work, "git", "commit", "-q", "-m", "more")
	run(t, work, "git", "push", "-q", "origin", "HEAD:main")
	if got := Pull(profile); got.Err == nil {
		t.Fatalf("diverged pull should fail, got %+v", got)
	}

	if got := Pull(t.TempDir()); got.Err != nil || got.Outcome != "no rules folder" {
		t.Fatalf("got %+v", got)
	}
}
