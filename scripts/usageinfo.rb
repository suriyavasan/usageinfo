cask "usageinfo" do
  version "1.0.1"
  sha256 "9651b1d296f9bb0bac876d017781e4bbd5c34a94948a26cd3dcff887905afdee"

  url "https://github.com/suriyavasan/usageinfo/releases/download/v#{version}/UsageInfo-#{version}-arm64.dmg"
  name "UsageInfo"
  desc "Native macOS menu bar monitor & local usage analytics for AI coding plans"
  homepage "https://github.com/suriyavasan/usageinfo"

  depends_on macos: :sonoma
  depends_on arch: :arm64

  app "UsageInfo.app"
  binary "#{appdir}/UsageInfo.app/Contents/Resources/usageinfo"

  postflight_steps do
    run "/usr/bin/xattr",
        args: ["-dr", "com.apple.quarantine", "{{appdir}}/UsageInfo.app"],
        writable_paths: ["UsageInfo.app"],
        writable_base: :appdir,
        must_succeed: false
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
