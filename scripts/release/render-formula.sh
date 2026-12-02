#!/usr/bin/env bash
# Print the Homebrew formula for a stable release, with each platform's tarball
# and its checksum from the release's SHA256SUMS. Publish Homebrew Formula
# writes this to netspeedy/homebrew-tap as Formula/cctx.rb.
#
# Usage: bash scripts/release/render-formula.sh vX.Y.Z <SHA256SUMS>
set -euo pipefail

usage="usage: $0 vX.Y.Z <SHA256SUMS>"
tag="${1:?${usage}}"
sums="${2:?${usage}}"
if [[ ! "${tag}" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
  echo "expected a stable release tag like v1.2.3, got: ${tag}" >&2
  exit 1
fi
version="${BASH_REMATCH[1]}"
base="https://github.com/netspeedy/cctx/releases/download/${tag}"

checksum() {
  local asset="cctx-$1.tar.gz" sum
  sum="$(awk -v asset="${asset}" '$2 == asset { print $1 }' "${sums}")"
  if [[ ! "${sum}" =~ ^[0-9a-f]{64}$ ]]; then
    echo "${sums} has no sha256 for ${asset}" >&2
    return 1
  fi
  printf '%s' "${sum}"
}

darwin_arm64="$(checksum darwin-arm64)"
darwin_amd64="$(checksum darwin-amd64)"
linux_arm64="$(checksum linux-arm64)"
linux_armv7="$(checksum linux-armv7)"
linux_amd64="$(checksum linux-amd64)"

cat <<EOF
class Cctx < Formula
  desc "Switch Claude Code between profiles, one terminal at a time"
  homepage "https://github.com/netspeedy/cctx"
  version "${version}"
  license "MIT"

  if OS.mac?
    if Hardware::CPU.arm?
      url "${base}/cctx-darwin-arm64.tar.gz"
      sha256 "${darwin_arm64}"
    else
      url "${base}/cctx-darwin-amd64.tar.gz"
      sha256 "${darwin_amd64}"
    end
  elsif OS.linux?
    if Hardware::CPU.arm? && Hardware::CPU.is_64_bit?
      url "${base}/cctx-linux-arm64.tar.gz"
      sha256 "${linux_arm64}"
    elsif Hardware::CPU.arm?
      url "${base}/cctx-linux-armv7.tar.gz"
      sha256 "${linux_armv7}"
    else
      url "${base}/cctx-linux-amd64.tar.gz"
      sha256 "${linux_amd64}"
    end
  end

  def install
    bin.install Dir["cctx-*"].first => "cctx"
  end

  def caveats
    <<~EOS
      Switching profiles needs cctx's shell function. Add this line to
      ~/.zshrc or ~/.bashrc, then open a new terminal:
        eval "\$(cctx init)"
    EOS
  end

  test do
    assert_match "Version: v#{version}", shell_output("#{bin}/cctx version")
  end
end
EOF
