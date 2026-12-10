class Conform < Formula
  desc "Reduce files to a size limit and convert formats, entirely offline"
  homepage "https://github.com/vardhanak/conform"
  url "https://github.com/vardhanak/conform/archive/refs/tags/v0.4.4.tar.gz"
  sha256 "0910478d2255c9063eaacef04345e6c233a5308c1f8f41303dda2c6986b8cb88"
  license "MIT"
  head "https://github.com/vardhanak/conform.git", branch: "main"

  depends_on macos: :ventura

  def install
    system "swift", "build", "--disable-sandbox", "-c", "release"
    bin.install ".build/release/conform"
  end

  def caveats
    <<~EOS
      To add Conform to the Quick Actions menu in Finder, or to update it
      after an upgrade, run:
        conform setup
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/conform --version")
    (testpath/"note.md").write("# Title\n\n| A | B |\n|---|---|\n| 1 | 2 |\n")
    system bin/"conform", "convert", testpath/"note.md", "--to", "docx"
    assert_path_exists testpath/"note.docx"
  end
end
