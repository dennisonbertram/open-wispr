# Homebrew Cask for OpenWispr (Developer ID signed & notarized DMG).
# `zap` mirrors the in-app Uninstall / Wipe All Data (REQ-016 / TEST-015):
# models + audio + SQLite database, preferences, caches, saved state, and BYO keys.
cask "open-wispr" do
  version "1.1.0"
  sha256 "c0839ce6c6d308a3d9b2c8716bba7b49c8cd62cf7dfe0ab1bb366073413179a2"

  url "https://github.com/dennisonbertram/open-wispr/releases/download/v#{version}/OpenWispr-#{version}.dmg"
  name "OpenWispr"
  desc "Free, 100% local voice dictation and bot-free meeting transcription (Apple Silicon)"
  homepage "https://github.com/dennisonbertram/open-wispr"

  livecheck do
    skip "Auto-update checks are disabled by design (0 bytes outbound by default)."
  end

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "OpenWispr.app"

  zap trash: [
    "~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.openwispr.meet.json",
    "~/Library/Application Support/OpenWispr",
    "~/Library/Caches/OpenWispr",
    "~/Library/Preferences/com.openwispr.app.plist",
    "~/Library/Saved Application State/com.openwispr.app.savedState",
  ]
end
