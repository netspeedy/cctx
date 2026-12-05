package color

import (
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

func TestSGR(t *testing.T) {
	t.Parallel()
	for value, want := range map[string]string{
		"red":     "31",
		"white":   "37",
		"0":       "30",
		"8":       "90",
		"15":      "97",
		"16":      "38;5;16",
		"255":     "38;5;255",
		"#d75f00": "38;2;215;95;0",
	} {
		if got, err := SGR(value); err != nil || got != want {
			t.Errorf("SGR(%q) = %q, %v; want %q", value, got, err, want)
		}
	}
	for _, value := range []string{"", "256", "-1", "pink", "#d75f0", "#d75f0g", "0x10", "1.5"} {
		if got, err := SGR(value); err == nil {
			t.Errorf("SGR(%q) = %q, want an error", value, got)
		}
	}
}

func TestNormalize(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct{ value, want string }{
		{" Red ", "red"},
		{"#D75F00", "#d75f00"},
		{"042", "42"},
	} {
		if got, err := Normalize(tc.value); err != nil || got != tc.want {
			t.Errorf("Normalize(%q) = %q, %v; want %q", tc.value, got, err, tc.want)
		}
	}
}

// A picked colour is what people see every day without having chosen it, so
// a change to the palette or the hash shouldn't slip in unnoticed.
func TestPickedColoursStayTheSame(t *testing.T) {
	t.Parallel()
	for name, want := range map[string]string{"work": "166", "personal": "133", "acme": "32"} {
		if got := Pick(name); got != want {
			t.Errorf("Pick(%q) = %s, want %s", name, got, want)
		}
	}
}

func TestDocsShowThePickedColours(t *testing.T) {
	t.Parallel()
	component := filepath.Join("..", "..", "website", "src", "components", "ColourSwatches.astro")
	data, err := os.ReadFile(component)
	if err != nil {
		t.Fatal(err)
	}
	match := regexp.MustCompile(`const picked = \[([\d, ]+)\];`).FindSubmatch(data)
	numbers := make([]string, len(Palette))
	for i, n := range Palette {
		numbers[i] = strconv.Itoa(n)
	}
	if want := strings.Join(numbers, ", "); match == nil || string(match[1]) != want {
		t.Errorf("%s should list the picked colours as [%s]", component, want)
	}
}
