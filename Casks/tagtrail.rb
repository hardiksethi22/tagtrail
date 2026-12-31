cask "tagtrail" do
  version "0.3.1"
  # Placeholder until release automation runs scripts/update-homebrew-cask.py with the exact archive SHA-256.
  sha256 :no_check

  url "https://github.com/hardiksethi22/tagtrail/releases/download/v#{version}/TagTrail-#{version}-macos-arm64.zip"
  name "TagTrail"
  desc "Private breadcrumb history for Google Find Hub trackers on macOS"
  homepage "https://github.com/hardiksethi22/tagtrail"

  depends_on macos: ">= :sonoma"
  depends_on arch: :arm64

  app "TagTrail.app"

  zap trash: [
    "~/Library/Application Support/TagTrail",
    "~/Library/Preferences/app.tagtrail.desktop.plist",
  ]

  caveats <<~EOS
    TagTrail is ad-hoc signed without an Apple Developer ID.
    If macOS Gatekeeper blocks the first launch, right-click TagTrail.app in
    /Applications and choose Open, or run:

      xattr -dr com.apple.quarantine "/Applications/TagTrail.app"
  EOS
end
