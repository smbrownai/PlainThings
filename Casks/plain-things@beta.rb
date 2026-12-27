cask "plain-things@beta" do
  version "0.9.7.7,20261227080915"
  sha256 "76cfcdd38b7023056274e78ad83f429cd7f6427755a21d48c9747be857944e4c"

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
