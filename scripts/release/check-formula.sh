#!/usr/bin/env bash
# Check that a rendered formula gives each platform the release builds its own
# tarball and that tarball's checksum. The formula is loaded in Ruby once per
# platform, with Homebrew's OS and CPU checks answered for that platform, so a
# swapped branch is caught as well as a wrong checksum. Needs ruby.
#
# Usage: bash scripts/release/check-formula.sh <formula> vX.Y.Z <SHA256SUMS>
set -euo pipefail

usage="usage: $0 <formula> vX.Y.Z <SHA256SUMS>"
formula="${1:?${usage}}"
tag="${2:?${usage}}"
sums="${3:?${usage}}"

ruby - "${formula}" "${tag}" "${sums}" <<'RUBY'
formula, tag, sums = ARGV

module OS
  class << self
    attr_accessor :kernel

    def mac? = kernel == "darwin"
    def linux? = kernel == "linux"
  end
end

module Hardware
  module CPU
    class << self
      attr_accessor :arch

      def arm? = arch.start_with?("arm")
      def intel? = arch == "amd64"
      def is_64_bit? = arch != "armv7"
    end
  end
end

class Formula
  class << self
    attr_reader :fields

    %i[desc homepage version license url sha256].each do |field|
      define_method(field) { |value| (@fields ||= {})[field] = value }
    end

    def test; end
  end
end

checksums = File.readlines(sums, chomp: true).to_h { |line| line.split.reverse }
version = tag.delete_prefix("v")
base = "https://github.com/netspeedy/cctx/releases/download/#{tag}/"
failures = []
%w[darwin-arm64 darwin-amd64 linux-arm64 linux-armv7 linux-amd64].each do |platform|
  OS.kernel, Hardware::CPU.arch = platform.split("-")
  Object.send(:remove_const, :Cctx) if Object.const_defined?(:Cctx)
  load formula
  fields = Cctx.fields
  asset = "cctx-#{platform}.tar.gz"
  failures << "the formula is version #{fields[:version]}, not #{version}" if fields[:version] != version
  failures << "#{platform} gets #{fields[:url]}, not #{base}#{asset}" if fields[:url] != base + asset
  failures << "#{platform} expects sha256 #{fields[:sha256]}, not #{checksums[asset]}" if fields[:sha256] != checksums[asset]
end
abort failures.uniq.map { |failure| "check-formula: #{failure}" }.join("\n") unless failures.empty?
puts "check-formula: each platform gets its own #{tag} tarball and checksum"
RUBY
