cask "orbit" do
  version "0.1.1"
  sha256 "cc3b723bd43e16cf6332207d5503919bc46390c5d8f1be8b63137cebe3c813b4"

  url "https://github.com/nhm7/orbit/releases/download/v#{version}/Orbit-#{version}-arm64-macos.zip"
  name "Orbit"
  desc "Lightweight native macOS utilities for cloud sync, 24x7 power, delayed upgrades, and cache cleanup"
  homepage "https://github.com/nhm7/orbit"

  depends_on arch: :arm64
  depends_on macos: ">= :tahoe"

  app "Orbit.app"

  zap trash: [
    "~/Library/Application Support/Orbit",
    "~/Library/Logs/Orbit",
  ]
end
