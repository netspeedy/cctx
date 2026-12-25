package profiles

import (
	"os"
	"path/filepath"
	"testing"
)

func TestDirIsTheExactKeychainIdentity(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	cases := []struct {
		name string
		env  Env
		want string
	}{
		{"default root", Env{"HOME": home}, filepath.Join(home, ".claude", "profiles", "work")},
		{"trailing slash on HOME", Env{"HOME": home + "/"}, filepath.Join(home, ".claude", "profiles", "work")},
		{"CCTX_PROFILES with tilde", Env{"HOME": home, "CCTX_PROFILES": "~/p/"}, filepath.Join(home, "p", "work")},
		{"CCTX_PROFILES absolute", Env{"HOME": home, "CCTX_PROFILES": "/srv/profiles/./"}, "/srv/profiles/work"},
	}
	for _, tc := range cases {
		got, err := Dir(tc.env, "work")
		if err != nil {
			t.Fatalf("%s: %v", tc.name, err)
		}
		if got != tc.want {
			t.Errorf("%s: got %q, want %q", tc.name, got, tc.want)
		}
	}
}

func TestDirDoesNotResolveSymlinks(t *testing.T) {
	t.Parallel()
	realDir := t.TempDir()
	link := filepath.Join(t.TempDir(), "home")
	if err := os.Symlink(realDir, link); err != nil {
		t.Fatal(err)
	}
	got, err := Dir(Env{"HOME": link}, "work")
	if err != nil {
		t.Fatal(err)
	}
	if want := filepath.Join(link, ".claude", "profiles", "work"); got != want {
		t.Fatalf("got %q, want the unresolved %q", got, want)
	}
}

func TestRelativeProfilesRootIsRejected(t *testing.T) {
	t.Parallel()
	if _, err := Root(Env{"HOME": t.TempDir(), "CCTX_PROFILES": "profiles"}); err == nil {
		t.Fatal("expected an error for a relative CCTX_PROFILES")
	}
}

func TestValidateName(t *testing.T) {
	t.Parallel()
	for _, ok := range []string{"work", "acme-prod", "a1", "x.y_z"} {
		if err := ValidateName(ok); err != nil {
			t.Errorf("%q: unexpected error %v", ok, err)
		}
	}
	for _, bad := range []string{"", "Work", "-x", ".hidden", "a/b", "a b", "new", "pull", "../x"} {
		if err := ValidateName(bad); err == nil {
			t.Errorf("%q: expected an error", bad)
		}
	}
}

func TestCurrent(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	root := filepath.Join(home, ".claude", "profiles")
	cases := []struct {
		configDir   string
		wantName    string
		wantForeign bool
	}{
		{"", "", false},
		{filepath.Join(root, "work"), "work", false},
		{filepath.Join(root, "work") + "/", "work", false},
		{filepath.Join(home, "elsewhere"), "", true},
		{filepath.Join(root, "Bad Name"), "", true},
	}
	for _, tc := range cases {
		env := Env{"HOME": home}
		if tc.configDir != "" {
			env["CLAUDE_CONFIG_DIR"] = tc.configDir
		}
		got, err := Current(env)
		if err != nil {
			t.Fatal(err)
		}
		if got.Name != tc.wantName || got.Foreign != tc.wantForeign {
			t.Errorf("CLAUDE_CONFIG_DIR=%q: got %+v", tc.configDir, got)
		}
	}
}

func TestListSkipsFilesAndInvalidNames(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	root := filepath.Join(home, ".claude", "profiles")
	for _, dir := range []string{"work", "personal", "Not Valid", ".git"} {
		if err := os.MkdirAll(filepath.Join(root, dir), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(root, "notes.txt"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	names, err := List(Env{"HOME": home})
	if err != nil {
		t.Fatal(err)
	}
	if len(names) != 2 || names[0] != "personal" || names[1] != "work" {
		t.Fatalf("got %v", names)
	}
}

func TestListFollowsLinksToFolders(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	root := filepath.Join(home, ".claude", "profiles")
	if err := os.MkdirAll(filepath.Join(root, "work"), 0o700); err != nil {
		t.Fatal(err)
	}
	elsewhere := t.TempDir()
	if err := os.WriteFile(filepath.Join(elsewhere, "notes.txt"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	links := map[string]string{
		"acme":  elsewhere,
		"gone":  filepath.Join(elsewhere, "missing"),
		"notes": filepath.Join(elsewhere, "notes.txt"),
	}
	for name, target := range links {
		if err := os.Symlink(target, filepath.Join(root, name)); err != nil {
			t.Fatal(err)
		}
	}
	names, err := List(Env{"HOME": home})
	if err != nil {
		t.Fatal(err)
	}
	if len(names) != 2 || names[0] != "acme" || names[1] != "work" {
		t.Fatalf("got %v, want [acme work]", names)
	}
}
