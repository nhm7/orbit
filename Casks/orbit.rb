cask "orbit" do
  version "0.1.26"
  sha256 "248cb32da93d6328e258819ea0fb7e010b1983894bdad4a9b95a4e9acae2ce40"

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
