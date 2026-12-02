cask "usageinfo" do
  version "1.0.0"
  sha256 "820e466d6278a48f7f006b4953b747a653fd0f34ee39291a925cb0ac42c49285"

  url "https://github.com/suriyavasan/usageinfo/releases/download/v#{version}/UsageInfo-#{version}-arm64.dmg"
  name "UsageInfo"
  desc "Native macOS menu bar monitor & local usage analytics for AI coding plans"
  homepage "https://github.com/suriyavasan/usageinfo"

  depends_on macos: ">= :sonoma"
  depends_on arch: :arm64

  app "UsageInfo.app"
  binary "#{appdir}/UsageInfo.app/Contents/Resources/usageinfo"

  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-dr", "com.apple.quarantine", "#{appdir}/UsageInfo.app"],
                   sudo: false
  end

  zap trash: [
    "~/Library/Application Support/UsageInfo",
    "~/.config/usageinfo",
  ]

  caveats <<~EOS
    UsageInfo is open-source and ad-hoc signed without a paid Apple Developer ID.
    Quarantine has been cleared automatically during installation.

    If macOS Gatekeeper ever blocks launching after an update, run:
      xattr -dr com.apple.quarantine "/Applications/UsageInfo.app"
  EOS
end
