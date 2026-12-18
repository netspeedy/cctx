GO ?= go
PKG ?= github.com/netspeedy/cctx
VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || printf '%s' dev)
COMMIT ?= $(shell git rev-parse --short HEAD 2>/dev/null || printf '%s' local)
BUILD_DATE ?= $(shell date -u +%Y-%m-%dT%H:%M:%SZ)
GOFLAGS ?= -trimpath
GOLANGCI_LINT ?= $(CURDIR)/bin/golangci-lint
GOLANGCI_LINT_VERSION ?= $(shell tr -d '[:space:]' < .golangci-lint-version 2>/dev/null)
GOVULNCHECK_VERSION ?= v1.11.0
ACTIONLINT_VERSION ?= v1.7.12
SHELLCHECK_IMAGE ?= koalaman/shellcheck:v0.12.0@sha256:58f379f5dc85dd049c9795f66706745f7cf9c8638f5149f4a5b87c0d42de4149
WEBSITE_DIR ?= website
SHELL_SCRIPTS := scripts/toolchain/install-golangci-lint.sh scripts/toolchain/refresh-go-toolchain.sh scripts/ci/affected-jobs.sh scripts/ci/plan-jobs.sh scripts/dependabot/merge-when-green.sh scripts/dependabot/merge-when-green_test.sh scripts/dependabot/refresh-from-main.sh scripts/dependabot/refresh-stale.sh scripts/release/automated-only.sh scripts/release/automated-pr.sh scripts/release/automated-pr-issue.sh scripts/release/changelog.sh scripts/release/check-changelog.sh scripts/release/check-changelog_test.sh scripts/release/check-formula.sh scripts/release/commit-changelog.sh scripts/release/docs-archive-commit.sh scripts/release/docs-archive-commit_test.sh scripts/release/fake-gh.sh scripts/release/github-commit.sh scripts/release/next-release.sh scripts/release/next-release_test.sh scripts/release/open-automation-pr.sh scripts/release/release-level.sh scripts/release/release-line.sh scripts/release/release-line_test.sh scripts/release/release-notes.sh scripts/release/render-formula.sh scripts/release/wait-for-runs.sh scripts/release/wait-for-runs_test.sh scripts/release/wait-for-tag-workflow-runs.sh
FORMULA_PLATFORMS := darwin-arm64 darwin-amd64 linux-arm64 linux-armv7 linux-amd64
LDFLAGS ?= -s -w \
	-X $(PKG)/internal/buildinfo.Version=$(VERSION) \
	-X $(PKG)/internal/buildinfo.Commit=$(COMMIT) \
	-X $(PKG)/internal/buildinfo.BuildDate=$(BUILD_DATE)

.PHONY: all check fmt fmt-check lint-install lint lint-fix vet test vuln build build-cross install actionlint shellcheck dependabot-merge-test changelog-check-test release-scripts-test formula-check refresh-go-toolchain website-install website-dev website-build website-check website-test readme-hero clean

all: check build

## check: everything CI runs
check: fmt-check vet lint test vuln actionlint shellcheck dependabot-merge-test changelog-check-test release-scripts-test formula-check

fmt:
	gofmt -w cmd internal
	@if [ -x "$(GOLANGCI_LINT)" ]; then "$(GOLANGCI_LINT)" fmt; \
	else printf 'note: run `make lint-install` to also apply gofumpt and goimports\n'; fi

fmt-check:
	@unformatted="$$(gofmt -l cmd internal)"; \
	if [ -n "$$unformatted" ]; then printf 'gofmt needed:\n%s\n' "$$unformatted" >&2; exit 1; fi

lint-install:
	test -n "$(GOLANGCI_LINT_VERSION)"
	bash scripts/toolchain/install-golangci-lint.sh "$(GOLANGCI_LINT_VERSION)" "$(CURDIR)/bin"

lint:
	@test -x "$(GOLANGCI_LINT)" || (printf 'missing %s; run `make lint-install`\n' "$(GOLANGCI_LINT)" >&2 && exit 1)
	"$(GOLANGCI_LINT)" run

lint-fix:
	@test -x "$(GOLANGCI_LINT)" || (printf 'missing %s; run `make lint-install`\n' "$(GOLANGCI_LINT)" >&2 && exit 1)
	"$(GOLANGCI_LINT)" fmt
	"$(GOLANGCI_LINT)" run --fix

vet:
	$(GO) vet ./...

## test: the unit tests and the bash and zsh end-to-end test
test:
	$(GO) test -count=1 ./...

vuln:
	$(GO) run golang.org/x/vuln/cmd/govulncheck@$(GOVULNCHECK_VERSION) ./...

build:
	mkdir -p dist
	CGO_ENABLED=0 $(GO) build $(GOFLAGS) -ldflags '$(LDFLAGS)' -o dist/cctx ./cmd/cctx

## build-cross: GOOS, GOARCH and OUTPUT are required
build-cross:
	test -n "$(GOOS)" && test -n "$(GOARCH)" && test -n "$(OUTPUT)"
	mkdir -p "$$(dirname "$(OUTPUT)")"
	CGO_ENABLED=0 GOOS=$(GOOS) GOARCH=$(GOARCH) GOARM=$(GOARM) \
		$(GO) build $(GOFLAGS) -ldflags '$(LDFLAGS)' -o "$(OUTPUT)" ./cmd/cctx

## install: into GOBIN, or ~/go/bin when that's unset
install:
	CGO_ENABLED=0 $(GO) install $(GOFLAGS) -ldflags '$(LDFLAGS)' ./cmd/cctx

actionlint:
	$(GO) run github.com/rhysd/actionlint/cmd/actionlint@$(ACTIONLINT_VERSION)

# Runs in a pinned container, so CI and laptops use the same shellcheck. Each
# script goes in on stdin rather than through a bind mount.
shellcheck:
	@status=0; for f in $(SHELL_SCRIPTS); do \
		if ! out=$$(docker run --rm -i $(SHELLCHECK_IMAGE) - < "$$f"); then \
			printf '%s:\n%s\n' "$$f" "$$out"; status=1; \
		fi; \
	done; \
	if [ $$status -eq 0 ]; then echo "shellcheck: $(words $(SHELL_SCRIPTS)) scripts clean"; fi; \
	exit $$status

dependabot-merge-test:
	bash scripts/dependabot/merge-when-green_test.sh

changelog-check-test:
	bash scripts/release/check-changelog_test.sh

release-scripts-test:
	bash scripts/release/docs-archive-commit_test.sh
	bash scripts/release/next-release_test.sh
	bash scripts/release/release-line_test.sh
	bash scripts/release/wait-for-runs_test.sh

## formula-check: renders the Homebrew formula for made-up checksums and checks
## each platform gets its own tarball and checksum (needs ruby)
formula-check:
	@tmp="$$(mktemp -d)" && trap 'rm -rf "$$tmp"' EXIT && \
		for platform in $(FORMULA_PLATFORMS); do \
			printf '%s  cctx-%s.tar.gz\n' "$$(printf '%s' "$$platform" | shasum -a 256 | cut -d' ' -f1)" "$$platform"; \
		done >"$$tmp/SHA256SUMS" && \
		bash scripts/release/render-formula.sh v0.0.0 "$$tmp/SHA256SUMS" >"$$tmp/cctx.rb" && \
		bash scripts/release/check-formula.sh "$$tmp/cctx.rb" v0.0.0 "$$tmp/SHA256SUMS"

## refresh-go-toolchain: moves the Go toolchain and the tooling pins to their latest releases
refresh-go-toolchain:
	bash scripts/toolchain/refresh-go-toolchain.sh

website-install:
	npm --prefix $(WEBSITE_DIR) ci

website-dev:
	@test -d $(WEBSITE_DIR)/node_modules || (printf 'missing website dependencies; run `make website-install`\n' >&2 && exit 1)
	npm --prefix $(WEBSITE_DIR) run dev

website-build:
	@test -d $(WEBSITE_DIR)/node_modules || (printf 'missing website dependencies; run `make website-install`\n' >&2 && exit 1)
	npm --prefix $(WEBSITE_DIR) run build

## website-check: run after website-build; it reads website/dist
website-check:
	@test -d $(WEBSITE_DIR)/node_modules || (printf 'missing website dependencies; run `make website-install`\n' >&2 && exit 1)
	npm --prefix $(WEBSITE_DIR) run check

## website-test: the site in headless Chrome, which it installs first
website-test:
	@test -d $(WEBSITE_DIR)/node_modules || (printf 'missing website dependencies; run `make website-install`\n' >&2 && exit 1)
	npm --prefix $(WEBSITE_DIR) run test

readme-hero:
	uv run scripts/readme/build_readme_hero.py
	uv run scripts/readme/build_try_it.py

clean:
	rm -rf dist bin
