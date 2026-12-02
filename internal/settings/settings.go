// Package settings reads and updates a Claude Code settings.json without
// losing anything cctx doesn't manage.
package settings

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

// Settings is a settings.json document. Keys cctx doesn't know are kept as
// they are.
type Settings map[string]any

// Load reads a settings file. A missing file is an empty document.
func Load(path string) (Settings, error) {
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return Settings{}, nil
	}
	if err != nil {
		return nil, err
	}
	if len(bytes.TrimSpace(data)) == 0 {
		return Settings{}, nil
	}
	var doc Settings
	if err := json.Unmarshal(data, &doc); err != nil {
		return nil, fmt.Errorf("%s isn't valid JSON: %w", path, err)
	}
	if doc == nil {
		doc = Settings{}
	}
	return doc, nil
}

// Save writes the document through a temporary file in the same folder, so a
// running Claude Code session never reads half a file.
func (s Settings) Save(path string) error {
	data, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	data = append(data, '\n')
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".settings-*.json")
	if err != nil {
		return err
	}
	// Once the rename succeeds there's nothing left to remove.
	defer func() { _ = os.Remove(tmp.Name()) }()
	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Chmod(0o600); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

// Merge adds what's in src to s. Objects merge key by key, lists gain the
// items they don't have yet, and on any other clash the value already in s
// wins. Keys named in skip are left out at the top level.
func (s Settings) Merge(src Settings, skip ...string) {
	skipped := make(map[string]bool, len(skip))
	for _, key := range skip {
		skipped[key] = true
	}
	for key, value := range src {
		if skipped[key] {
			continue
		}
		s[key] = mergeValue(s[key], value)
	}
}

func mergeValue(dst, src any) any {
	if dst == nil {
		return src
	}
	switch d := dst.(type) {
	case map[string]any:
		srcMap, ok := src.(map[string]any)
		if !ok {
			return dst
		}
		for key, value := range srcMap {
			d[key] = mergeValue(d[key], value)
		}
		return d
	case []any:
		srcList, ok := src.([]any)
		if !ok {
			return dst
		}
		for _, item := range srcList {
			if !containsValue(d, item) {
				d = append(d, item)
			}
		}
		return d
	default:
		return dst
	}
}

func containsValue(list []any, value any) bool {
	want, err := json.Marshal(value)
	if err != nil {
		return false
	}
	for _, item := range list {
		got, err := json.Marshal(item)
		if err == nil && bytes.Equal(got, want) {
			return true
		}
	}
	return false
}

// AddExcludes appends paths to claudeMdExcludes, skipping any already there.
func (s Settings) AddExcludes(paths ...string) {
	list, _ := s["claudeMdExcludes"].([]any)
	for _, path := range paths {
		if !containsValue(list, path) {
			list = append(list, path)
		}
	}
	s["claudeMdExcludes"] = list
}

// Excludes returns claudeMdExcludes as strings.
func (s Settings) Excludes() []string {
	list, _ := s["claudeMdExcludes"].([]any)
	var out []string
	for _, item := range list {
		if str, ok := item.(string); ok {
			out = append(out, str)
		}
	}
	return out
}

// AddDirectoryMarketplace registers a plugin marketplace that lives in a
// local folder and switches its plugins on. Plugins already listed, enabled
// or not, are left as they are.
func (s Settings) AddDirectoryMarketplace(name, dir string, plugins []string) {
	markets, _ := s["extraKnownMarketplaces"].(map[string]any)
	if markets == nil {
		markets = map[string]any{}
	}
	markets[name] = map[string]any{
		"source": map[string]any{"source": "directory", "path": dir},
	}
	s["extraKnownMarketplaces"] = markets

	enabled, _ := s["enabledPlugins"].(map[string]any)
	if enabled == nil {
		enabled = map[string]any{}
	}
	for _, plugin := range plugins {
		key := plugin + "@" + name
		if _, ok := enabled[key]; !ok {
			enabled[key] = true
		}
	}
	s["enabledPlugins"] = enabled
}

// HasDirectoryMarketplaceUnder reports whether a registered directory
// marketplace lives inside dir.
func (s Settings) HasDirectoryMarketplaceUnder(dir string) bool {
	markets, _ := s["extraKnownMarketplaces"].(map[string]any)
	for _, entry := range markets {
		entryMap, _ := entry.(map[string]any)
		source, _ := entryMap["source"].(map[string]any)
		if source["source"] != "directory" {
			continue
		}
		path, _ := source["path"].(string)
		if path == dir || within(path, dir) {
			return true
		}
	}
	return false
}

func within(path, dir string) bool {
	rel, err := filepath.Rel(dir, path)
	return err == nil && rel != ".." && !filepath.IsAbs(rel) && rel != "." && !startsWithParent(rel)
}

func startsWithParent(rel string) bool {
	return len(rel) >= 3 && rel[:3] == ".."+string(filepath.Separator)
}
