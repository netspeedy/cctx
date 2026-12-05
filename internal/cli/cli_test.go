package cli

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func isolatedEnv(t *testing.T, values map[string]string) map[string]string {
	t.Helper()
	env := map[string]string{"HOME": filepath.Join(t.TempDir(), "home")}
	for key, value := range values {
		env[key] = value
	}
	return env
}

func runCLI(t *testing.T, env map[string]string, args ...string) (stdout, stderr string, code int) {
	t.Helper()
	var out, errOut bytes.Buffer
	code = MainWithEnv(args, env, &out, &errOut)
	return out.String(), errOut.String(), code
}

func TestSwitchEvalFileSurvivesAHostileProfilesPath(t *testing.T) {
	t.Parallel()
	root := filepath.Join(t.TempDir(), "it's a $(dir) `x`")
	evalFile := filepath.Join(t.TempDir(), "eval")
	env := isolatedEnv(t, map[string]string{"CCTX_PROFILES": root, "CCTX_EVAL_FILE": evalFile})
	if _, stderr, code := runCLI(t, env, "new", "work"); code != 0 {
		t.Fatalf("new failed: %s", stderr)
	}
	if _, stderr, code := runCLI(t, env, "work"); code != 0 {
		t.Fatalf("switch failed: %s", stderr)
	}
	out, err := exec.Command("sh", "-c", `. "$1"; printf '%s' "$CLAUDE_CONFIG_DIR"`, "sh", evalFile).Output()
	if err != nil {
		t.Fatal(err)
	}
	if want := filepath.Join(root, "work"); string(out) != want {
		t.Fatalf("got %q, want %q", out, want)
	}
}

func TestSwitchWithoutTheShellFunctionExplainsHowToLoadIt(t *testing.T) {
	t.Parallel()
	env := isolatedEnv(t, nil)
	runCLI(t, env, "new", "work")
	_, stderr, code := runCLI(t, env, "work")
	if code == 0 || !strings.Contains(stderr, `eval "$(cctx init)"`) {
		t.Fatalf("code %d, stderr %q", code, stderr)
	}
}

func TestProfileColor(t *testing.T) {
	t.Parallel()
	env := isolatedEnv(t, nil)
	if _, stderr, code := runCLI(t, env, "new", "work"); code != 0 {
		t.Fatalf("new failed: %s", stderr)
	}
	steps := []struct {
		args []string
		want string
	}{
		{[]string{"profile", "work"}, "work shows in colour 166, picked from its name.\n"},
		{[]string{"profile", "work", "--color", "#D75F00"}, "work now shows in colour #d75f00.\n"},
		{[]string{"profile", "work", "--color", "pink"}, ""},
		{[]string{"profile", "work"}, "work shows in colour #d75f00.\n"},
		{[]string{"profile", "work", "--color", "Auto"}, "work now shows in colour 166, picked from its name.\n"},
	}
	for _, step := range steps {
		stdout, stderr, code := runCLI(t, env, step.args...)
		if step.want == "" {
			if code == 0 {
				t.Errorf("%v succeeded, want an error", step.args)
			}
			continue
		}
		if code != 0 || stdout != step.want {
			t.Errorf("%v: code %d, stdout %q, stderr %q; want %q", step.args, code, stdout, stderr, step.want)
		}
	}
}

func TestNewRejectsExistingAndReservedNames(t *testing.T) {
	t.Parallel()
	env := isolatedEnv(t, nil)
	if _, _, code := runCLI(t, env, "new", "work"); code != 0 {
		t.Fatal("first new failed")
	}
	if _, _, code := runCLI(t, env, "new", "work"); code == 0 {
		t.Error("new over an existing profile succeeded")
	}
	if _, _, code := runCLI(t, env, "new", "pull"); code == 0 {
		t.Error("new with a command's name succeeded")
	}
}

// TestShellIntegration drives the real binary through bash and zsh, which is
// the only place the contract between cctx and its shell function is tested.
func TestShellIntegration(t *testing.T) {
	bin := filepath.Join(t.TempDir(), "bin")
	build := exec.Command("go", "build", "-o", filepath.Join(bin, "cctx"), "../../cmd/cctx")
	if out, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build: %v\n%s", err, out)
	}
	shells := map[string][]string{
		"bash": {"bash", "--norc", "--noprofile", "-c"},
		"zsh":  {"zsh", "-f", "-c"},
	}
	for name, argv := range shells {
		t.Run(name, func(t *testing.T) {
			if _, err := exec.LookPath(argv[0]); err != nil {
				if os.Getenv("CI") != "" {
					t.Fatalf("%s isn't installed on this runner", name)
				}
				t.Skipf("%s isn't installed", name)
			}
			sub := strings.Join(argv, " ")
			// Aliases defined before the eval line get expanded into the shell
			// function, so the integration must not depend on rm or mktemp.
			script := `
[ -n "${BASH_VERSION:-}" ] && shopt -s expand_aliases
alias rm=false mktemp=false
eval "$(cctx init ` + name + `)"
cctx new work >/dev/null && cctx new personal >/dev/null
export CCTX_DEFAULT=personal
cctx work 2>/dev/null; echo "1 ${CLAUDE_CONFIG_DIR##*/}|$CCTX_PROFILE|$(NO_COLOR=1 cctx_ps1)|$(cctx_ps1)"
cctx profile work --color 173 >/dev/null; echo "1b $(cctx_ps1)"
cctx personal 2>/dev/null; cctx - 2>/dev/null; echo "2 $CCTX_PROFILE|$(cctx_ps1)"
CLAUDE_CONFIG_DIR=/elsewhere/50%off; echo "2b $(NO_COLOR=1 cctx_ps1)|$(cctx_ps1)"
cctx -u 2>/dev/null; echo "3 [${CLAUDE_CONFIG_DIR:-}]|${CCTX_PROFILE+set}|$(cctx_ps1)"
` + sub + ` 'eval "$(cctx init ` + name + `)"; echo "4 [${CLAUDE_CONFIG_DIR:-}]"'
env -u CCTX_PROFILE -u CCTX_PREVIOUS ` + sub + ` 'eval "$(cctx init ` + name + `)"; echo "5 $CCTX_PROFILE|$(cctx_ps1)"'
echo "6 $(find "$TMPDIR" -name 'cctx.*' | wc -l | tr -d ' ')"
`
			cmd := exec.Command(argv[0], append(argv[1:], script)...)
			cmd.Env = []string{
				"HOME=" + filepath.Join(t.TempDir(), "home"),
				"PATH=" + bin + string(os.PathListSeparator) + "/usr/bin:/bin",
				"TMPDIR=" + t.TempDir(),
			}
			out, err := cmd.CombinedOutput()
			if err != nil {
				t.Fatalf("%v\n%s", err, out)
			}
			// zsh expands % in a prompt, and each shell has its own markers for
			// escapes that take up no room.
			open, closing, foreign := "\x01", "\x02", "50%off"
			if name == "zsh" {
				open, closing, foreign = "%{", "%}", "50%%off"
			}
			segment := func(sgr, profile string) string {
				if sgr != "" {
					sgr = ";" + sgr
				}
				return open + "\x1b[2m" + closing + "(claude:" + open + "\x1b[22" + sgr + "m" + closing + profile +
					open + "\x1b[39;2m" + closing + ")" + open + "\x1b[22m" + closing + " "
			}
			want := strings.Join([]string{
				"1 work|work|(claude:work) |" + segment("38;5;166", "work"),
				"1b " + segment("38;5;173", "work"),
				"2 work|" + segment("38;5;173", "work"),
				"2b (claude:" + foreign + ") |" + segment("", foreign),
				"3 []|set|" + segment("", "none"),
				"4 []",
				"5 personal|",
				"6 0",
			}, "\n") + "\n"
			if string(out) != want {
				t.Fatalf("got:\n%s\nwant:\n%s", out, want)
			}
		})
	}
}
