// Package color handles the colour a profile's name shows in, in the prompt
// segment: checking the colours people give, turning them into terminal
// escape parameters, and picking one for a profile that has none.
package color

import (
	"fmt"
	"hash/fnv"
	"strconv"
	"strings"
)

// Names are the eight colours a terminal's theme defines, in ANSI order.
var Names = []string{"black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"}

// Auto is the value that hands a profile back to its picked colour.
const Auto = "auto"

// Palette is what Pick chooses from: 256-colour numbers that read on dark and
// light backgrounds and stay clear of red, which prompts use for failure.
// Neighbouring entries differ in hue. Changing the list, its order or the hash
// changes the colour of every profile that hasn't set one.
var Palette = []int{166, 98, 64, 168, 30, 133, 136, 32}

// Pick returns the colour a profile shows in when it hasn't set one.
func Pick(name string) string {
	h := fnv.New32a()
	_, _ = h.Write([]byte(name))
	return strconv.Itoa(Palette[h.Sum32()%uint32(len(Palette))])
}

// Normalize checks a colour given to `cctx color` and returns the form cctx
// saves: a number from 0 to 255, one of Names, or #rrggbb in lower case.
func Normalize(value string) (string, error) {
	v := strings.ToLower(strings.TrimSpace(value))
	if _, err := SGR(v); err != nil {
		return "", err
	}
	if n, err := strconv.Atoi(v); err == nil {
		return strconv.Itoa(n), nil
	}
	return v, nil
}

// SGR returns the escape parameters that make a saved colour the foreground.
// 0 to 15 and the names use the 16-colour codes, so a terminal without 256
// colours still shows them.
func SGR(value string) (string, error) {
	for i, name := range Names {
		if value == name {
			return strconv.Itoa(30 + i), nil
		}
	}
	if hex, ok := strings.CutPrefix(value, "#"); ok {
		if len(hex) == 6 {
			if rgb, err := strconv.ParseUint(hex, 16, 32); err == nil {
				return fmt.Sprintf("38;2;%d;%d;%d", rgb>>16, rgb>>8&0xff, rgb&0xff), nil
			}
		}
		return "", fmt.Errorf("%q isn't a colour: a hex colour is # and six hex digits, such as #d75f00", value)
	}
	n, err := strconv.Atoi(value)
	switch {
	case err != nil:
		return "", fmt.Errorf("%q isn't a colour: use a number from 0 to 255, #rrggbb, or one of %s", value, strings.Join(Names, ", "))
	case n < 0 || n > 255:
		return "", fmt.Errorf("%d isn't a colour: numbered colours go from 0 to 255", n)
	case n < 8:
		return strconv.Itoa(30 + n), nil
	case n < 16:
		return strconv.Itoa(90 + n - 8), nil
	default:
		return "38;5;" + strconv.Itoa(n), nil
	}
}
