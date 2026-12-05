package profiles

import (
	"fmt"
	"path/filepath"

	"github.com/netspeedy/cctx/internal/settings"
)

// ConfigFile is cctx's own file in a profile's folder. Claude Code doesn't
// read it.
const ConfigFile = "cctx.json"

// Color returns the colour set for the profile in dir, or "" when it has none.
func Color(dir string) (string, error) {
	path := filepath.Join(dir, ConfigFile)
	doc, err := settings.Load(path)
	if err != nil {
		return "", err
	}
	value, ok := doc["color"]
	if !ok {
		return "", nil
	}
	s, ok := value.(string)
	if !ok {
		return "", fmt.Errorf("%s: color should be a string, such as \"173\"", path)
	}
	return s, nil
}

// SetColor saves the profile's colour, or takes it out when value is empty,
// keeping anything else in the file.
func SetColor(dir, value string) error {
	path := filepath.Join(dir, ConfigFile)
	doc, err := settings.Load(path)
	if err != nil {
		return err
	}
	if value == "" {
		if _, ok := doc["color"]; !ok {
			return nil
		}
		delete(doc, "color")
	} else {
		doc["color"] = value
	}
	return doc.Save(path)
}
