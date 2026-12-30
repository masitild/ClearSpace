cask "clearspace" do
  version "0.5.0"
  sha256 :no_check

  url "https://github.com/masitild/ClearSpace/releases/download/v#{version}/ClearSpace-#{version}-macos-arm64.zip"
  name "ClearSpace"
  desc "Safety-first macOS disk space inspector with snapshots, duplicates, and optional Move to Trash"
  homepage "https://github.com/masitild/ClearSpace"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sonoma"

  app "ClearSpace.app"

  zap trash: [
    "~/Library/Application Support/ClearSpace",
    "~/Library/Preferences/com.clearspace.inspector.plist",
  ]

  caveats <<~EOS
    ClearSpace always launches in Read-Only Safe Mode.
    You can unlock session-only Cleanup Mode (Move to Trash only) via the shield button (⌘⇧S).

    If this release was built with ad-hoc signing (not notarized), macOS Gatekeeper
    may warn on first launch. Right-click ClearSpace.app in /Applications and choose Open,
    or allow it in System Settings → Privacy & Security.
  EOS
end
