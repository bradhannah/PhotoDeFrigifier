cask "photodefrigifier" do
  version "0.3.0"
  sha256 "60c24aa994d05ab71bafcab7dc816bcb3529b157606010a5979ca0a48256db8d"

  url "https://github.com/bradhannah/PhotoDeFrigifier/releases/download/v#{version}/PhotoDeFrigifier-macos-arm64.zip"
  name "PhotoDeFrigifier"
  desc "One-photo-at-a-time clean-up for an Apple Photos library"
  homepage "https://github.com/bradhannah/PhotoDeFrigifier"

  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "PhotoDeFrigifier.app"

  # The app is signed ad hoc and not notarised, so macOS would refuse to open a quarantined copy.
  # The flag comes off the staged copy, before the app is moved into place.
  preflight_steps do
    run "/usr/bin/xattr",
        args:         ["-dr", "com.apple.quarantine", "{{staged_path}}/PhotoDeFrigifier.app"],
        must_succeed: false
  end

  uninstall quit: "com.photodefrigifier.app"

  # The review store (~/Library/Application Support/PhotoDeFrigifier) is left out on purpose.
  # It is the record of every photo reviewed, and zap must not take it.
  zap trash: [
    "~/Library/Caches/com.photodefrigifier.app",
    "~/Library/HTTPStorages/com.photodefrigifier.app",
    "~/Library/Preferences/com.photodefrigifier.app.plist",
    "~/Library/Saved Application State/com.photodefrigifier.app.savedState",
  ]

  caveats <<~EOS
    PhotoDeFrigifier is not notarised by Apple, so this cask takes the quarantine flag off it.
    If macOS still refuses to open it, run:
      xattr -dr com.apple.quarantine "#{appdir}/PhotoDeFrigifier.app"

    macOS asks for Photos access again after each upgrade.

    Your review store in ~/Library/Application Support/PhotoDeFrigifier is kept when you
    uninstall, even with --zap.
  EOS
end
