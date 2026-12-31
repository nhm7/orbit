cask "orbit" do
  version "0.1.4"
  sha256 "629a87b60ae291dd091ed657b463e00615824a52653ec660a513f831dea5faca"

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
