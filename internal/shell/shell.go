// Package shell writes the shell code that the cctx shell function sources,
// and the integration that defines that function.
package shell

import (
	"fmt"
	"path/filepath"
	"strings"
)

// Quote makes a value safe to paste into sh, bash or zsh as one word.
func Quote(value string) string {
	return "'" + strings.ReplaceAll(value, "'", `'\''`) + "'"
}

// Switch is the shell code that moves a terminal to a profile. An empty dir
// means no profile: CLAUDE_CONFIG_DIR is unset and CCTX_PROFILE is exported
// empty, which tells shells started from this one that "no profile" was
// chosen on purpose.
func Switch(name, dir, previous string) string {
	var b strings.Builder
	if dir == "" {
		b.WriteString("unset CLAUDE_CONFIG_DIR\n")
	} else {
		fmt.Fprintf(&b, "export CLAUDE_CONFIG_DIR=%s\n", Quote(dir))
	}
	fmt.Fprintf(&b, "export CCTX_PREVIOUS=%s\n", Quote(previous))
	fmt.Fprintf(&b, "export CCTX_PROFILE=%s\n", Quote(name))
	return b.String()
}

// Detect picks the shell to write the integration for. parent is the name of
// the process that ran cctx, which for `eval "$(cctx init)"` is the shell
// itself; login shells show up as "-zsh". loginShell is $SHELL, the fallback.
func Detect(parent, loginShell string) (string, error) {
	for _, candidate := range []string{parent, loginShell} {
		name := strings.TrimPrefix(filepath.Base(strings.TrimSpace(candidate)), "-")
		if name == "zsh" || name == "bash" {
			return name, nil
		}
	}
	return "", fmt.Errorf("couldn't tell which shell this is (parent process %q, SHELL %q); run `cctx init zsh` or `cctx init bash`", parent, loginShell)
}

// Integration is what `cctx init` prints for a shell.
func Integration(shellName string) (string, error) {
	switch shellName {
	case "zsh":
		return common + zshCompletion, nil
	case "bash":
		return common + bashCompletion, nil
	default:
		return "", fmt.Errorf("cctx supports zsh and bash, not %q", shellName)
	}
}

const common = `# cctx shell integration, loaded by: eval "$(cctx init)"

# "command" keeps aliases and functions named mktemp or rm out of this.
cctx() {
  local __cctx_eval __cctx_status
  __cctx_eval="$(command mktemp "${TMPDIR:-/tmp}/cctx.XXXXXX")" || return 1
  CCTX_EVAL_FILE="$__cctx_eval" command cctx "$@"
  __cctx_status=$?
  if [ -s "$__cctx_eval" ]; then
    . "$__cctx_eval"
  fi
  command rm -f "$__cctx_eval"
  return $__cctx_status
}

cctx_ps1() {
  if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    if [ -n "${CCTX_PROFILE:-}" ]; then
      [ "${CCTX_PROFILE}" = "${CCTX_DEFAULT:-}" ] || printf '(claude:%s) ' "${CCTX_PROFILE}"
    else
      printf '(claude:%s) ' "${CLAUDE_CONFIG_DIR##*/}"
    fi
  elif [ -n "${CCTX_DEFAULT:-}" ]; then
    printf '(claude:none) '
  fi
}

# A new shell starts on CCTX_DEFAULT unless it inherited a choice: a profile,
# or "no profile" from cctx -u, which leaves CCTX_PROFILE set but empty.
if [ -z "${CCTX_PROFILE+set}" ] && [ -z "${CLAUDE_CONFIG_DIR:-}" ] && [ -n "${CCTX_DEFAULT:-}" ]; then
  cctx --quiet "${CCTX_DEFAULT}"
fi
`

const zshCompletion = `
_cctx() {
  local -a candidates
  candidates=(${(f)"$(command cctx __complete 2>/dev/null)"})
  compadd -a candidates
}
if (( $+functions[compdef] )); then
  compdef _cctx cctx
fi
`

const bashCompletion = `
_cctx() {
  if [ "${COMP_CWORD}" -eq 1 ]; then
    COMPREPLY=($(compgen -W "$(command cctx __complete 2>/dev/null)" -- "${COMP_WORDS[COMP_CWORD]}"))
  fi
}
complete -F _cctx cctx
`
