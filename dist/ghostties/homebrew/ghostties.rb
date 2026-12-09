# frozen_string_literal: true

cask "ghostties" do
  version "0.5.0-beta.29"
  sha256 "608deafd4e4e17fec2603ac03383ce71fcf5d58e2eae3bd97facd4db54ce7dc1"

  # Releases before 0.6.1 are GitHub prereleases (-beta tags); 0.6.1 and later
  # are plain 0.x.y releases. See dist/ghostties/homebrew/README.md.
  url "https://github.com/SeanSmithWorks/ghostties/releases/download/v#{version}/Ghostties.dmg"
  name "Ghostties"
  desc "Terminal with a multi-agent workspace sidebar, built on Ghostty"
  homepage "https://ghostties.org/"

  # The default `github_latest`/`github_releases` behavior skips prereleases,
  # which would hide any -beta tag, so a custom block reads the release list
  # directly and keeps prereleases in scope. Plain 0.x.y tags match too.
  livecheck do
    url :url
    regex(/^v?(\d+(?:\.\d+)+(?:-beta\.\d+)?)$/i)
    strategy :github_releases do |json, regex|
      json.filter_map { |release| release["tag_name"][regex, 1] }
    end
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :ventura

  app "Ghostties.app"

  uninstall quit: "com.seansmithdesign.ghostties"

  zap trash: [
    "~/Library/Application Support/Ghostties",
    "~/Library/Caches/com.seansmithdesign.ghostties",
    "~/Library/HTTPStorages/com.seansmithdesign.ghostties",
    "~/Library/HTTPStorages/com.seansmithdesign.ghostties.binarycookies",
    "~/Library/Preferences/com.seansmithdesign.ghostties.plist",
    "~/Library/Saved Application State/com.seansmithdesign.ghostties.savedState",
  ]
end
