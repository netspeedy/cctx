// Package migrate copies Claude Code history and files from one Claude folder
// into a profile, and later removes the originals once their copies are
// confirmed identical.
package migrate

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"syscall"

	"github.com/netspeedy/cctx/internal/fsutil"
	"github.com/netspeedy/cctx/internal/settings"
)

// Options says what to move and where.
type Options struct {
	// Source is the Claude folder to read from; Target is the profile.
	Source string
	Target string
	// Projects are folders whose project history moves; Excludes are folders
	// under them that stay behind.
	Projects []string
	Excludes []string
	// Paths are files or folders, relative to the Claude folder, that move
	// as they are.
	Paths []string
	// Settings merges the source's settings.json into the target's.
	Settings bool
	// Prune deletes source items whose copies in the target are identical,
	// instead of copying.
	Prune  bool
	DryRun bool
}

// What happens to one file.
const (
	Copy       = "copy"
	Already    = "already copied"
	Differs    = "differs from the copy, left alone"
	Open       = "open session, left alone"
	Delete     = "delete"
	NotCopied  = "not copied yet, left alone"
	CopyDiffer = "copy differs, left alone"
	Broken     = "broken link, left alone"
	Unmatched  = "links to a file this run doesn't copy, left alone"
)

// Item is one file or symlink.
type Item struct {
	Rel    string
	Action string
	link   bool
	// target is where the profile's copy of a link points.
	target string
}

// Group is a project folder, a session's file history, or a --path.
type Group struct {
	Rel string
	// Where is the working folder the project belongs to, when known.
	Where string
	// MatchedBy is "recorded folder" or "folder name" for projects.
	MatchedBy string
	Items     []Item
}

// Counts tallies a group's items by action.
func (g Group) Counts() map[string]int {
	counts := map[string]int{}
	for _, item := range g.Items {
		counts[item.Action]++
	}
	return counts
}

// Report is the plan, and after a real run, what was done.
type Report struct {
	Groups []Group
	// Unplaced lists project folders with no transcripts whose folder name
	// didn't match any folder under --project.
	Unplaced []string
	// SettingsKeys lists the top-level keys the settings merge added to.
	SettingsKeys []string
}

// Run works out what to do and, unless DryRun is set, does it.
func Run(opts Options) (Report, error) {
	if opts.Source == "" || opts.Target == "" {
		return Report{}, errors.New("source and target are required")
	}
	if filepath.Clean(opts.Target) == filepath.Clean(opts.Source) {
		return Report{}, errors.New("source and target are the same folder")
	}
	open, err := openSessions(opts.Source)
	if err != nil {
		return Report{}, err
	}
	var report Report
	if len(opts.Projects) > 0 {
		groups, unplaced, err := projectGroups(opts)
		if err != nil {
			return Report{}, err
		}
		report.Groups = append(report.Groups, groups...)
		report.Unplaced = unplaced
	}
	for _, rel := range opts.Paths {
		rel = filepath.Clean(rel)
		if filepath.IsAbs(rel) || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			return Report{}, fmt.Errorf("--path %q must be relative to the Claude folder", rel)
		}
		group, err := pathGroup(opts.Source, rel)
		if err != nil {
			return Report{}, err
		}
		report.Groups = append(report.Groups, group)
	}
	moving := map[string]bool{}
	for gi := range report.Groups {
		for ii := range report.Groups[gi].Items {
			item := &report.Groups[gi].Items[ii]
			if item.link {
				continue
			}
			action, err := decide(opts, item.Rel, open)
			if err != nil {
				return Report{}, err
			}
			item.Action = action
			if action == Copy {
				moving[item.Rel] = true
			}
		}
	}
	// Links are decided last, because a link into the Claude folder is only
	// copied when the file it points at is in the profile or about to be.
	for gi := range report.Groups {
		for ii := range report.Groups[gi].Items {
			item := &report.Groups[gi].Items[ii]
			if !item.link {
				continue
			}
			action, target, err := decideLink(opts, item.Rel, open, moving)
			if err != nil {
				return Report{}, err
			}
			item.Action, item.target = action, target
		}
	}
	if opts.Settings && !opts.Prune {
		keys, err := mergeSettings(opts)
		if err != nil {
			return Report{}, err
		}
		report.SettingsKeys = keys
	}
	if opts.DryRun {
		return report, nil
	}
	return report, apply(opts, report)
}

func decide(opts Options, rel string, open map[string]bool) (string, error) {
	if id := sessionOf(rel); id != "" && open[id] {
		return Open, nil
	}
	src := filepath.Join(opts.Source, rel)
	dst := filepath.Join(opts.Target, rel)
	_, statErr := os.Stat(dst)
	exists := statErr == nil
	if statErr != nil && !errors.Is(statErr, os.ErrNotExist) {
		return "", statErr
	}
	if !exists {
		if opts.Prune {
			return NotCopied, nil
		}
		return Copy, nil
	}
	same, err := fsutil.Same(src, dst)
	if err != nil {
		return "", err
	}
	return compared(opts, same), nil
}

func compared(opts Options, same bool) string {
	switch {
	case opts.Prune && same:
		return Delete
	case opts.Prune:
		return CopyDiffer
	case same:
		return Already
	default:
		return Differs
	}
}

// decideLink works out what happens to a symlink. Claude Code links a forked
// session's subagent transcripts to the session it was forked from, so a link
// into the source folder is copied pointing at the same file in the target.
func decideLink(opts Options, rel string, open, moving map[string]bool) (string, string, error) {
	if id := sessionOf(rel); id != "" && open[id] {
		return Open, "", nil
	}
	src := filepath.Join(opts.Source, rel)
	if _, err := os.Stat(src); errors.Is(err, os.ErrNotExist) {
		return Broken, "", nil
	} else if err != nil {
		return "", "", err
	}
	target, err := os.Readlink(src)
	if err != nil {
		return "", "", err
	}
	target, ok := relink(opts, src, target, moving)
	if !ok {
		return Unmatched, "", nil
	}
	info, err := os.Lstat(filepath.Join(opts.Target, rel))
	if errors.Is(err, os.ErrNotExist) {
		if opts.Prune {
			return NotCopied, target, nil
		}
		return Copy, target, nil
	}
	if err != nil {
		return "", "", err
	}
	same := false
	if info.Mode()&os.ModeSymlink != 0 {
		current, err := os.Readlink(filepath.Join(opts.Target, rel))
		if err != nil {
			return "", "", err
		}
		same = current == target
	}
	return compared(opts, same), target, nil
}

// relink returns where the target's copy of a link should point, and false
// when the link leads into the source folder but the file it points at isn't
// in the target and isn't being copied.
func relink(opts Options, src, target string, moving map[string]bool) (string, bool) {
	abs := target
	if !filepath.IsAbs(abs) {
		abs = filepath.Join(filepath.Dir(src), target)
	}
	if fsutil.Within(abs, opts.Target) {
		return target, true
	}
	for _, form := range fsutil.Forms(opts.Source) {
		rel, err := filepath.Rel(form, abs)
		if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			continue
		}
		if !moving[rel] {
			if _, err := os.Lstat(filepath.Join(opts.Target, rel)); err != nil {
				return "", false
			}
		}
		if !filepath.IsAbs(target) {
			return target, true
		}
		return filepath.Join(opts.Target, rel), true
	}
	return target, true
}

func apply(opts Options, report Report) error {
	for _, group := range report.Groups {
		for _, item := range group.Items {
			src := filepath.Join(opts.Source, item.Rel)
			switch item.Action {
			case Copy:
				dst := filepath.Join(opts.Target, item.Rel)
				if item.link {
					if err := os.MkdirAll(filepath.Dir(dst), 0o700); err != nil {
						return err
					}
					if err := os.Symlink(item.target, dst); err != nil {
						return fmt.Errorf("linking %s: %w", item.Rel, err)
					}
					continue
				}
				if err := fsutil.CopyFile(src, dst); err != nil {
					return fmt.Errorf("copying %s: %w", item.Rel, err)
				}
			case Delete:
				if err := os.Remove(src); err != nil {
					return fmt.Errorf("removing %s: %w", item.Rel, err)
				}
			}
		}
		if opts.Prune {
			root := filepath.Join(opts.Source, group.Rel)
			if info, err := os.Stat(root); err == nil && info.IsDir() {
				if err := fsutil.RemoveEmptyDirs(root); err != nil {
					return err
				}
			}
		}
	}
	return nil
}

// sessionOf returns the session a file belongs to: a transcript
// projects/<project>/<id>.jsonl, anything under projects/<project>/<id>/, or
// anything under file-history/<id>/.
func sessionOf(rel string) string {
	parts := strings.Split(filepath.ToSlash(rel), "/")
	switch {
	case len(parts) >= 3 && parts[0] == "projects":
		if len(parts) == 3 && strings.HasSuffix(parts[2], ".jsonl") {
			return strings.TrimSuffix(parts[2], ".jsonl")
		}
		if len(parts) > 3 && parts[2] != "memory" {
			return parts[2]
		}
	case len(parts) >= 2 && parts[0] == "file-history":
		return parts[1]
	}
	return ""
}

// openSessions lists the sessions Claude Code records as running in
// <folder>/sessions/<pid>.json whose process is still alive.
func openSessions(folder string) (map[string]bool, error) {
	open := map[string]bool{}
	entries, err := os.ReadDir(filepath.Join(folder, "sessions"))
	if errors.Is(err, os.ErrNotExist) {
		return open, nil
	}
	if err != nil {
		return nil, err
	}
	for _, entry := range entries {
		if !strings.HasSuffix(entry.Name(), ".json") {
			continue
		}
		data, err := os.ReadFile(filepath.Join(folder, "sessions", entry.Name()))
		if err != nil {
			continue
		}
		var rec struct {
			PID       int    `json:"pid"`
			SessionID string `json:"sessionId"`
		}
		if json.Unmarshal(data, &rec) != nil || rec.SessionID == "" {
			continue
		}
		if rec.PID <= 0 || alive(rec.PID) {
			open[rec.SessionID] = true
		}
	}
	return open, nil
}

func alive(pid int) bool {
	err := syscall.Kill(pid, 0)
	return err == nil || errors.Is(err, syscall.EPERM)
}

// Encode turns a folder into the name Claude Code gives its project history
// folder: every character that isn't a letter or digit becomes a dash.
func Encode(path string) string {
	var b strings.Builder
	for _, r := range path {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') {
			b.WriteRune(r)
		} else {
			b.WriteByte('-')
		}
	}
	return b.String()
}

func projectGroups(opts Options) ([]Group, []string, error) {
	projectsDir := filepath.Join(opts.Source, "projects")
	entries, err := os.ReadDir(projectsDir)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil, nil
	}
	if err != nil {
		return nil, nil, err
	}
	var groups []Group
	var unplaced []string
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		name := entry.Name()
		folder := filepath.Join(projectsDir, name)
		where, matchedBy, err := placeProject(folder, name, opts.Projects)
		if err != nil {
			return nil, nil, err
		}
		if where == "" {
			if matchedBy == "unplaced" {
				unplaced = append(unplaced, name)
			}
			continue
		}
		if !inAny(where, opts.Projects) || inAny(where, opts.Excludes) {
			continue
		}
		rel := filepath.Join("projects", name)
		group := Group{Rel: rel, Where: where, MatchedBy: matchedBy}
		items, sessions, err := filesUnder(opts.Source, rel)
		if err != nil {
			return nil, nil, err
		}
		group.Items = items
		groups = append(groups, group)
		for _, id := range sessions {
			history := filepath.Join("file-history", id)
			if _, err := os.Stat(filepath.Join(opts.Source, history)); err != nil {
				continue
			}
			histItems, _, err := filesUnder(opts.Source, history)
			if err != nil {
				return nil, nil, err
			}
			groups = append(groups, Group{Rel: history, Where: where, MatchedBy: "session " + id, Items: histItems})
		}
	}
	return groups, unplaced, nil
}

// placeProject finds the working folder a project history belongs to. It
// uses the folder recorded in the transcripts when there are any, and
// otherwise matches the history folder's name against real folders under the
// --project roots. matchedBy is "unplaced" when a transcript-less folder
// matched nothing under any root it could belong to.
func placeProject(folder, name string, roots []string) (where, matchedBy string, err error) {
	cwd, err := recordedFolder(folder, name)
	if err != nil {
		return "", "", err
	}
	if cwd != "" {
		return cwd, "recorded folder", nil
	}
	if found := findByName(name, roots); found != "" {
		return found, "folder name", nil
	}
	for _, root := range roots {
		for _, form := range fsutil.Forms(root) {
			if strings.HasPrefix(name, Encode(form)) {
				return "", "unplaced", nil
			}
		}
	}
	return "", "", nil
}

// recordedFolder reads the working folder each transcript started in and
// prefers one whose encoding is the history folder's own name.
func recordedFolder(folder, name string) (string, error) {
	entries, err := os.ReadDir(folder)
	if err != nil {
		return "", err
	}
	var first string
	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".jsonl") {
			continue
		}
		cwd, err := firstCwd(filepath.Join(folder, entry.Name()))
		if err != nil {
			return "", err
		}
		if cwd == "" {
			continue
		}
		if Encode(cwd) == name {
			return cwd, nil
		}
		if first == "" {
			first = cwd
		}
	}
	return first, nil
}

func firstCwd(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer func() { _ = f.Close() }()
	reader := bufio.NewReader(f)
	for lines := 0; lines < 500; lines++ {
		line, err := reader.ReadString('\n')
		if strings.Contains(line, `"cwd"`) {
			var rec struct {
				Cwd string `json:"cwd"`
			}
			if json.Unmarshal([]byte(line), &rec) == nil && rec.Cwd != "" {
				return rec.Cwd, nil
			}
		}
		if errors.Is(err, io.EOF) {
			return "", nil
		}
		if err != nil {
			return "", err
		}
	}
	return "", nil
}

// findByName walks down from each root, following only folders whose
// encoded path is a prefix of name, until one encodes to name exactly.
func findByName(name string, roots []string) string {
	for _, root := range roots {
		for _, form := range fsutil.Forms(root) {
			if found := descend(form, name); found != "" {
				return found
			}
		}
	}
	return ""
}

func descend(dir, name string) string {
	enc := Encode(dir)
	if enc == name {
		return dir
	}
	if !strings.HasPrefix(name, enc+"-") {
		return ""
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return ""
	}
	for _, entry := range entries {
		child := filepath.Join(dir, entry.Name())
		info, err := os.Stat(child)
		if err != nil || !info.IsDir() {
			continue
		}
		if found := descend(child, name); found != "" {
			return found
		}
	}
	return ""
}

func inAny(path string, roots []string) bool {
	for _, root := range roots {
		if fsutil.Within(path, root) {
			return true
		}
	}
	return false
}

// filesUnder lists the files under rel, and the sessions whose transcripts
// sit directly in it.
func filesUnder(base, rel string) ([]Item, []string, error) {
	var items []Item
	var sessions []string
	root := filepath.Join(base, rel)
	err := filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		link := d.Type()&os.ModeSymlink != 0
		if d.IsDir() || (!link && !d.Type().IsRegular()) {
			return nil
		}
		r, err := filepath.Rel(base, path)
		if err != nil {
			return err
		}
		items = append(items, Item{Rel: r, link: link})
		if filepath.Dir(path) == root && strings.HasSuffix(d.Name(), ".jsonl") {
			sessions = append(sessions, strings.TrimSuffix(d.Name(), ".jsonl"))
		}
		return nil
	})
	sort.Strings(sessions)
	return items, sessions, err
}

func pathGroup(base, rel string) (Group, error) {
	info, err := os.Stat(filepath.Join(base, rel))
	if err != nil {
		return Group{}, fmt.Errorf("--path %s: %w", rel, err)
	}
	if !info.IsDir() {
		return Group{Rel: rel, Items: []Item{{Rel: rel}}}, nil
	}
	items, _, err := filesUnder(base, rel)
	return Group{Rel: rel, Items: items}, err
}

func mergeSettings(opts Options) ([]string, error) {
	src, err := settings.Load(filepath.Join(opts.Source, "settings.json"))
	if err != nil {
		return nil, err
	}
	targetPath := filepath.Join(opts.Target, "settings.json")
	dst, err := settings.Load(targetPath)
	if err != nil {
		return nil, err
	}
	var skip []string
	if dst.HasDirectoryMarketplaceUnder(opts.Target) {
		skip = append(skip, "hooks")
	}
	var keys []string
	for key := range src {
		if key != "hooks" || len(skip) == 0 {
			keys = append(keys, key)
		}
	}
	sort.Strings(keys)
	dst.Merge(src, skip...)
	if opts.DryRun {
		return keys, nil
	}
	return keys, dst.Save(targetPath)
}
