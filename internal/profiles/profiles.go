// Package profiles finds Claude Code profiles on disk and works out which one
// a shell is using.
package profiles

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

var namePattern = regexp.MustCompile(`^[a-z0-9][a-z0-9._-]*$`)

// Reserved names can't be profiles because they're cctx's own subcommands.
var Reserved = []string{"help", "init", "migrate", "new", "profile", "pull", "rules", "version"}

// Env is the environment a command runs with.
type Env map[string]string

// Home returns the user's home folder.
func (e Env) Home() (string, error) {
	home := e["HOME"]
	if home == "" {
		return "", errors.New("HOME isn't set")
	}
	return filepath.Clean(home), nil
}

// DefaultDir is Claude Code's own folder, used when no profile is active.
func DefaultDir(env Env) (string, error) {
	home, err := env.Home()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, ".claude"), nil
}

// Root is the folder that holds one subfolder per profile.
func Root(env Env) (string, error) {
	if root := env["CCTX_PROFILES"]; root != "" {
		root, err := expand(env, root)
		if err != nil {
			return "", err
		}
		if !filepath.IsAbs(root) {
			return "", fmt.Errorf("CCTX_PROFILES must be an absolute path, got %q", env["CCTX_PROFILES"])
		}
		return filepath.Clean(root), nil
	}
	dir, err := DefaultDir(env)
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "profiles"), nil
}

func expand(env Env, path string) (string, error) {
	if path == "~" || strings.HasPrefix(path, "~/") {
		home, err := env.Home()
		if err != nil {
			return "", err
		}
		return filepath.Join(home, strings.TrimPrefix(path, "~")), nil
	}
	return path, nil
}

// ValidateName reports why a name can't be a profile, if it can't.
func ValidateName(name string) error {
	if !namePattern.MatchString(name) {
		return fmt.Errorf("%q isn't a valid profile name: use lower-case letters, digits, dots, dashes and underscores, starting with a letter or digit", name)
	}
	for _, reserved := range Reserved {
		if name == reserved {
			return fmt.Errorf("%q is a cctx command, so it can't be a profile name", name)
		}
	}
	return nil
}

// Dir is the folder a profile's CLAUDE_CONFIG_DIR points at. The path is
// cleaned but symlinks aren't resolved: Claude Code keys each profile's
// Keychain login to this exact string, so it must never change.
func Dir(env Env, name string) (string, error) {
	if err := ValidateName(name); err != nil {
		return "", err
	}
	root, err := Root(env)
	if err != nil {
		return "", err
	}
	return filepath.Join(root, name), nil
}

// List returns the names of the profiles under the root, sorted.
func List(env Env) ([]string, error) {
	root, err := Root(env)
	if err != nil {
		return nil, err
	}
	entries, err := os.ReadDir(root)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var names []string
	for _, entry := range entries {
		if ValidateName(entry.Name()) != nil {
			continue
		}
		// Stat rather than entry.IsDir, so a link to a folder counts, as it does
		// when switching to the profile by name.
		info, err := os.Stat(filepath.Join(root, entry.Name()))
		if err != nil || !info.IsDir() {
			continue
		}
		names = append(names, entry.Name())
	}
	sort.Strings(names)
	return names, nil
}

// Exists reports whether a profile folder is there.
func Exists(env Env, name string) (bool, error) {
	dir, err := Dir(env, name)
	if err != nil {
		return false, err
	}
	info, err := os.Stat(dir)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return info.IsDir(), nil
}

// Active describes the profile a shell is using.
type Active struct {
	// Name is empty when no profile is active.
	Name string
	// Dir is CLAUDE_CONFIG_DIR, or the default folder when that's unset.
	Dir string
	// Foreign is true when CLAUDE_CONFIG_DIR points somewhere that isn't a
	// cctx profile.
	Foreign bool
}

// Current works the active profile out from CLAUDE_CONFIG_DIR rather than
// trusting CCTX_PROFILE, which a user can set by hand.
func Current(env Env) (Active, error) {
	configDir := env["CLAUDE_CONFIG_DIR"]
	if configDir == "" {
		dir, err := DefaultDir(env)
		return Active{Dir: dir}, err
	}
	configDir = filepath.Clean(configDir)
	root, err := Root(env)
	if err != nil {
		return Active{}, err
	}
	if filepath.Dir(configDir) == root {
		name := filepath.Base(configDir)
		if ValidateName(name) == nil {
			return Active{Name: name, Dir: configDir}, nil
		}
	}
	return Active{Dir: configDir, Foreign: true}, nil
}
