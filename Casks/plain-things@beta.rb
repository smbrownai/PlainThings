cask "plain-things@beta" do
  version "0.9.7.6,20261226203347"
  sha256 "5ff1a70760b8ffbcc9cb65c61e60b42667cc31c789f3d961d611b674cd82d6a3"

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
