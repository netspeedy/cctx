//go:build !darwin

package fsutil

import "errors"

func cloneFile(string, string) error {
	return errors.New("cloning isn't supported here")
}
