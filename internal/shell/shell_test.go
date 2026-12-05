package shell

import (
	"os/exec"
	"strings"
	"testing"
)

func TestQuoteSurvivesHostileValues(t *testing.T) {
	t.Parallel()
	for _, value := range []string{
		"/Users/a b/.claude/profiles/work",
		"it's",
		`$(touch /tmp/cctx-pwned)`,
		"`id`",
		"a\"b\\c",
		"line\nbreak",
		"",
	} {
		out, err := exec.Command("sh", "-c", "v="+Quote(value)+"; printf '%s' \"$v\"").Output()
		if err != nil {
			t.Fatalf("%q: %v", value, err)
		}
		if string(out) != value {
			t.Errorf("%q came back as %q", value, out)
		}
	}
}

func TestSwitchToNoProfileUnsetsAndMarks(t *testing.T) {
	t.Parallel()
	code := Switch("", "", "work", "")
	for _, want := range []string{"unset CLAUDE_CONFIG_DIR CCTX_PROFILE_COLOR", "export CCTX_PROFILE=''", "export CCTX_PREVIOUS='work'"} {
		if !strings.Contains(code, want) {
			t.Errorf("missing %q in:\n%s", want, code)
		}
	}
}

func TestDetect(t *testing.T) {
	t.Parallel()
	cases := []struct {
		parent, login, want string
	}{
		{"zsh", "", "zsh"},
		{"-zsh", "/bin/bash", "zsh"},
		{"/opt/homebrew/bin/bash", "", "bash"},
		{"sh", "/bin/zsh", "zsh"},
		{"", "/usr/local/bin/bash", "bash"},
	}
	for _, tc := range cases {
		got, err := Detect(tc.parent, tc.login)
		if err != nil || got != tc.want {
			t.Errorf("Detect(%q, %q) = %q, %v; want %q", tc.parent, tc.login, got, err, tc.want)
		}
	}
	if _, err := Detect("fish", "/usr/bin/fish"); err == nil {
		t.Error("expected an error for fish")
	}
}
