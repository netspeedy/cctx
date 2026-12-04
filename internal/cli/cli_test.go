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
cctx work 2>/dev/null; echo "1 ${CLAUDE_CONFIG_DIR##*/}|$CCTX_PROFILE|$(cctx_ps1)"
cctx personal 2>/dev/null; cctx - 2>/dev/null; echo "2 $CCTX_PROFILE"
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
			want := strings.Join([]string{
				"1 work|work|(claude:work) ",
				"2 work",
				"3 []|set|(claude:none) ",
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
