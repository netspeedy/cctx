// Package rules manages a profile's rules folder: a git checkout of Markdown
// rules that Claude Code loads from <profile>/rules by itself.
package rules

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/netspeedy/cctx/internal/fsutil"
	"github.com/netspeedy/cctx/internal/settings"
)

// metaFiles sit in a rules repo for people browsing it, not for Claude.
var metaFiles = []string{"README.md", "CHANGELOG.md", "LICENSE.md", "CONTRIBUTING.md", "SECURITY.md", "AGENTS.md", "CLAUDE.md"}

// Dir is a profile's rules folder.
func Dir(profileDir string) string {
	return filepath.Join(profileDir, "rules")
}

// Clone checks a repository out as the profile's rules folder and updates the
// profile to match.
func Clone(profileDir, url string) (Applied, error) {
	dir := Dir(profileDir)
	entries, err := os.ReadDir(dir)
	switch {
	case errors.Is(err, os.ErrNotExist):
	case err != nil:
		return Applied{}, err
	case len(entries) > 0:
		return Applied{}, fmt.Errorf("%s already has rules in it; remove it first if you want to clone a different repository", dir)
	}
	if out, err := git(profileDir, "clone", "--quiet", url, "rules"); err != nil {
		return Applied{}, fmt.Errorf("git clone %s failed: %s", url, out)
	}
	return Apply(profileDir)
}

// Applied is what Apply did with the rules folder's skills.
type Applied struct {
	// Linked are skills newly linked into the profile.
	Linked []string
	// Taken are skills left unlinked because the profile's skills folder
	// already has something else by that name.
	Taken []string
}

// Apply sets a profile up for its rules folder: excludes for the files in it
// that aren't rules, its plugin marketplace if it has one, and a link in the
// profile's skills folder for each of its skills. Claude Code lists a plugin's
// skills under the plugin's name, and linked ones under their own. Apply never
// replaces anything already in the profile, and only rewrites settings.json
// when something in it changes.
func Apply(profileDir string) (Applied, error) {
	path := filepath.Join(profileDir, "settings.json")
	doc, err := settings.Load(path)
	if err != nil {
		return Applied{}, err
	}
	before, err := json.Marshal(doc)
	if err != nil {
		return Applied{}, err
	}
	dir := Dir(profileDir)
	doc.AddExcludes(Excludes(dir)...)
	market, err := readMarketplace(dir)
	if err != nil {
		return Applied{}, err
	}
	if market != nil {
		doc.AddDirectoryMarketplace(market.Name, dir, market.plugins())
	}
	after, err := json.Marshal(doc)
	if err != nil {
		return Applied{}, err
	}
	if !bytes.Equal(before, after) {
		if err := doc.Save(path); err != nil {
			return Applied{}, err
		}
	}
	return linkSkills(profileDir)
}

// linkSkills links each skill in the rules folder's skills/ into the
// profile's skills folder. The links are relative, so they survive the profile
// folder moving.
func linkSkills(profileDir string) (Applied, error) {
	var applied Applied
	source := filepath.Join(Dir(profileDir), "skills")
	entries, err := os.ReadDir(source)
	if errors.Is(err, os.ErrNotExist) {
		return applied, nil
	}
	if err != nil {
		return applied, err
	}
	skills := filepath.Join(profileDir, "skills")
	for _, entry := range entries {
		name := entry.Name()
		skill := filepath.Join(source, name)
		if info, err := os.Stat(filepath.Join(skill, "SKILL.md")); err != nil || !info.Mode().IsRegular() {
			continue
		}
		link := filepath.Join(skills, name)
		if _, err := os.Lstat(link); err == nil {
			if !sameFile(link, skill) {
				applied.Taken = append(applied.Taken, name)
			}
			continue
		} else if !errors.Is(err, os.ErrNotExist) {
			return applied, err
		}
		if err := os.MkdirAll(skills, 0o700); err != nil {
			return applied, err
		}
		if err := os.Symlink(filepath.Join("..", "rules", "skills", name), link); err != nil {
			return applied, fmt.Errorf("linking the %s skill into %s: %w", name, skills, err)
		}
		applied.Linked = append(applied.Linked, name)
	}
	return applied, nil
}

func sameFile(a, b string) bool {
	infoA, err := os.Stat(a)
	if err != nil {
		return false
	}
	infoB, err := os.Stat(b)
	return err == nil && os.SameFile(infoA, infoB)
}

// Excludes lists the paths in a rules folder Claude Code shouldn't load, in
// every form the folder's path can take, because ~/.claude is often a
// symlink and an exclude has to match the path Claude Code sees.
func Excludes(rulesDir string) []string {
	var out []string
	for _, form := range fsutil.Forms(rulesDir) {
		for _, name := range metaFiles {
			out = append(out, filepath.Join(form, name))
		}
		out = append(out,
			filepath.Join(form, "plugins", "**"),
			filepath.Join(form, "skills", "**"),
			filepath.Join(form, ".github", "**"),
		)
	}
	return out
}

// DefaultFolderExcludes keeps a profile from loading the instructions in
// Claude Code's default folder. Claude Code reads .claude/CLAUDE.md in every
// folder above the working one, and the home folder is above every project,
// so without these a profile would pick up ~/.claude's instructions. The
// profiles live under that folder too, so it's never excluded as a whole.
func DefaultFolderExcludes(defaultDir string) []string {
	var out []string
	for _, form := range fsutil.Forms(defaultDir) {
		out = append(out,
			filepath.Join(form, "CLAUDE.md"),
			filepath.Join(form, "CLAUDE.local.md"),
			filepath.Join(form, "AGENTS.md"),
			filepath.Join(form, "rules", "**"),
		)
	}
	return out
}

type marketplace struct {
	Name    string `json:"name"`
	Plugins []struct {
		Name string `json:"name"`
	} `json:"plugins"`
}

func (m *marketplace) plugins() []string {
	var names []string
	for _, p := range m.Plugins {
		if p.Name != "" {
			names = append(names, p.Name)
		}
	}
	return names
}

func readMarketplace(rulesDir string) (*marketplace, error) {
	data, err := os.ReadFile(filepath.Join(rulesDir, ".claude-plugin", "marketplace.json"))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var m marketplace
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, fmt.Errorf("the rules folder's .claude-plugin/marketplace.json isn't valid JSON: %w", err)
	}
	if m.Name == "" {
		return nil, errors.New("the rules folder's .claude-plugin/marketplace.json has no name")
	}
	return &m, nil
}

// Status describes a rules checkout without fetching anything.
type Status struct {
	Present  bool
	Git      bool
	Remote   string
	Branch   string
	Behind   int
	Ahead    int
	Changed  int
	Upstream bool
}

// Inspect reports on a profile's rules folder.
func Inspect(profileDir string) (Status, error) {
	dir := Dir(profileDir)
	if _, err := os.Stat(dir); errors.Is(err, os.ErrNotExist) {
		return Status{}, nil
	} else if err != nil {
		return Status{}, err
	}
	st := Status{Present: true}
	if out, err := git(dir, "rev-parse", "--is-inside-work-tree"); err != nil || out != "true" {
		return st, nil
	}
	st.Git = true
	st.Remote, _ = git(dir, "remote", "get-url", "origin")
	st.Branch, _ = git(dir, "rev-parse", "--abbrev-ref", "HEAD")
	if counts, err := git(dir, "rev-list", "--left-right", "--count", "HEAD...@{upstream}"); err == nil {
		if _, err := fmt.Sscanf(counts, "%d %d", &st.Ahead, &st.Behind); err == nil {
			st.Upstream = true
		}
	}
	if changes, err := git(dir, "status", "--porcelain"); err == nil && changes != "" {
		st.Changed = len(strings.Split(changes, "\n"))
	}
	return st, nil
}

// PullResult is what happened to one profile's rules on a pull.
type PullResult struct {
	Outcome string
	Applied Applied
	Err     error
}

// Pull fast-forwards a profile's rules checkout, then applies it even when
// nothing new came in, so a newer cctx sets up a checkout it hadn't before.
// It never merges, rebases or stashes: anything that can't fast-forward is
// reported as a failure.
func Pull(profileDir string) PullResult {
	st, err := Inspect(profileDir)
	if err != nil {
		return PullResult{Err: err}
	}
	switch {
	case !st.Present:
		return PullResult{Outcome: "no rules folder"}
	case !st.Git:
		return PullResult{Outcome: "rules folder isn't a git checkout"}
	}
	dir := Dir(profileDir)
	before, _ := git(dir, "rev-parse", "--short", "HEAD")
	if out, err := git(dir, "pull", "--ff-only", "--quiet"); err != nil {
		return PullResult{Err: errors.New(firstLine(out))}
	}
	after, _ := git(dir, "rev-parse", "--short", "HEAD")
	outcome := "already up to date"
	if before != after {
		outcome = fmt.Sprintf("updated %s..%s", before, after)
	}
	applied, err := Apply(profileDir)
	if err != nil {
		return PullResult{Err: err}
	}
	return PullResult{Outcome: outcome, Applied: applied}
}

func git(dir string, args ...string) (string, error) {
	cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
	var out bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &out
	err := cmd.Run()
	return strings.TrimSpace(out.String()), err
}

// firstLine picks git's error out of its output, skipping the "hint:" lines
// git prints before it.
func firstLine(s string) string {
	for _, line := range strings.Split(s, "\n") {
		line = strings.TrimSpace(line)
		if line != "" && !strings.HasPrefix(line, "hint:") {
			return line
		}
	}
	return "git pull failed"
}
