// Package main provides the cctx executable entrypoint.
package main

import (
	"os"

	"github.com/netspeedy/cctx/internal/cli"
)

func main() {
	os.Exit(cli.Main(os.Args[1:], os.Stdout, os.Stderr))
}
