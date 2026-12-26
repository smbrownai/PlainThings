cask "plain-things@beta" do
  version "0.9.7.5,20261226085622"
  sha256 "0449ddb367b27f267373260f7500e0a1e19ffe4b3489d39e90a55b56b806974e"

  url "https://github.com/smbrownai/PlainThings/releases/download/v#{version.csv.first}-#{version.csv.second}/PlainThings-#{version.csv.first}-#{version.csv.second}-macOS-arm64.zip"
  name "Plain Things"
  desc "Persistent text buffers with optional AI assistance"
  homepage "https://github.com/smbrownai/PlainThings"

  livecheck do
    skip "Updated with verified project releases"
  end

  depends_on arch: :arm64
  depends_on macos: :golden_gate

  app "Plain Things.app"
end
