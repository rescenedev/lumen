cask "lumen-photos" do
  version "0.6.0"
  sha256 "d4a9cfe4bb99737593a55fb4923d78db4f3dbe623e1d69d41f5981237afe6c5e"

  url "https://github.com/rescenedev/lumen/releases/download/v#{version}/Lumen-#{version}.zip"
  name "Lumen"
  desc "Native macOS photo viewer and manager"
  homepage "https://github.com/rescenedev/lumen"

  app "Lumen.app"
  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  livecheck do
    url :url
    strategy :github_latest
  end
end
