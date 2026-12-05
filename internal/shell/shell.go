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
// chosen on purpose. sgr is the escape parameters for the profile's colour.
func Switch(name, dir, previous, sgr string) string {
	var b strings.Builder
	if dir == "" {
		b.WriteString("unset CLAUDE_CONFIG_DIR CCTX_PROFILE_COLOR\n")
	} else {
		fmt.Fprintf(&b, "export CLAUDE_CONFIG_DIR=%s\n", Quote(dir))
		b.WriteString(Recolor(sgr))
	}
	fmt.Fprintf(&b, "export CCTX_PREVIOUS=%s\n", Quote(previous))
	fmt.Fprintf(&b, "export CCTX_PROFILE=%s\n", Quote(name))
	return b.String()
}

// Recolor is the shell code that changes the colour of the profile a terminal
// is on, without switching.
func Recolor(sgr string) string {
	return fmt.Sprintf("export CCTX_PROFILE_COLOR=%s\n", Quote(sgr))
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
		return common + zshPrompt + zshCompletion, nil
	case "bash":
		return common + bashPrompt + bashCompletion, nil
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

# Sets the caller's __cctx_name, and __cctx_sgr for a profile's colour, or
# fails when the prompt shows nothing. CCTX_PROFILE only counts while
# CLAUDE_CONFIG_DIR still points at that profile, not after it's changed by hand.
__cctx_segment() {
  if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    __cctx_name="${CLAUDE_CONFIG_DIR%/}"
    __cctx_name="${__cctx_name##*/}"
    if [ -n "${CCTX_PROFILE:-}" ] && [ "${__cctx_name}" = "${CCTX_PROFILE}" ]; then
      [ "${CCTX_PROFILE}" != "${CCTX_DEFAULT:-}" ] || return 1
      __cctx_sgr="${CCTX_PROFILE_COLOR:-}"
    fi
  elif [ -n "${CCTX_DEFAULT:-}" ]; then
    __cctx_name=none
  else
    return 1
  fi
}

# A new shell starts on CCTX_DEFAULT unless it inherited a choice: a profile,
# or "no profile" from cctx -u, which leaves CCTX_PROFILE set but empty.
if [ -z "${CCTX_PROFILE+set}" ] && [ -z "${CLAUDE_CONFIG_DIR:-}" ] && [ -n "${CCTX_DEFAULT:-}" ]; then
  cctx --quiet "${CCTX_DEFAULT}"
fi
`

// The prompt segment's escapes go inside the markers each shell uses for text
// that takes up no room, or line editing loses track of the cursor. zsh also
// expands % in the prompt, so a folder name's % is doubled.
const zshPrompt = `
cctx_ps1() {
  local __cctx_name __cctx_sgr=""
  __cctx_segment || return 0
  __cctx_name="${__cctx_name//\%/%%}"
  if [ -n "${NO_COLOR:-}" ]; then
    printf '(claude:%s) ' "${__cctx_name}"
  else
    printf '%%{\033[2m%%}(claude:%%{\033[22%sm%%}%s%%{\033[39;2m%%})%%{\033[22m%%} ' "${__cctx_sgr:+;${__cctx_sgr}}" "${__cctx_name}"
  fi
}
`

const bashPrompt = `
cctx_ps1() {
  local __cctx_name __cctx_sgr=""
  __cctx_segment || return 0
  if [ -n "${NO_COLOR:-}" ]; then
    printf '(claude:%s) ' "${__cctx_name}"
  else
    printf '\001\033[2m\002(claude:\001\033[22%sm\002%s\001\033[39;2m\002)\001\033[22m\002 ' "${__cctx_sgr:+;${__cctx_sgr}}" "${__cctx_name}"
  fi
}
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
