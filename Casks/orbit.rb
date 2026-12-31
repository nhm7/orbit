cask "orbit" do
  version "0.1.28"
  sha256 "ecb04e9bd6f45d0743182f30a24a38335fcfbcc02e2f3b225ebce70dc2af57e2"

  url "https://github.com/nhm7/orbit/releases/download/v#{version}/Orbit-#{version}-arm64-macos.zip"
  name "Orbit"
  desc "Lightweight native macOS utilities for cloud sync, Keep Awake, delayed upgrades, and cache cleanup"
  homepage "https://github.com/nhm7/orbit"

  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "Orbit.app"

  zap trash: [
    "~/Library/Application Support/Orbit",
    "~/Library/Logs/Orbit",
  ]
end
