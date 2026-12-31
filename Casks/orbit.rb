cask "orbit" do
  version "0.1.17"
  sha256 "e2f61d8bd4fdc5acdf265a71b0e14b67f625baee0e19c9712cdb1bee1bcf35d3"

  url "https://github.com/nhm7/orbit/releases/download/v#{version}/Orbit-#{version}-arm64-macos.zip"
  name "Orbit"
  desc "Lightweight native macOS utilities for cloud sync, 24x7 power, delayed upgrades, and cache cleanup"
  homepage "https://github.com/nhm7/orbit"

  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "Orbit.app"

  zap trash: [
    "~/Library/Application Support/Orbit",
    "~/Library/Logs/Orbit",
  ]
end
