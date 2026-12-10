<p align="center"><img src="assets/icon.png" width="128" alt="Conform icon"></p>

# Conform

Reduce files to a size limit and convert them between formats, directly from Finder.

Application portals, government forms, journals and email services all limit file size and
accepted formats. Conform produces a file that meets those requirements, and checks the result
before saving it. All processing happens on your Mac. Files are never uploaded.

## Using Conform

In Finder, Control-click a file or folder and choose **Quick Actions**:

- **Reduce Size with Conform…** Enter a maximum size, such as 2 MB, or choose a preset.
  A copy named `resume (under 2 MB).pdf` is saved next to the original.
- **Convert with Conform…** Choose a format and, optionally, a size limit. The converted file
  keeps the original name with the new extension, for example `notes.md` becomes `notes.pdf`.

Original files are never modified. If a file with the same name already exists, Conform asks
whether to replace it (the existing file is moved to the Trash) or keep both.

## Supported files

| File type | Reduce size | Convert to |
|---|---|---|
| Images: JPEG, PNG, HEIC, WebP, TIFF, GIF, BMP | Yes | JPEG, PNG, HEIC, TIFF, PDF |
| PDF documents | Yes | JPEG or PNG (one image per page), plain text |
| Word (.docx, .doc), RTF, OpenDocument, HTML, text | Through PDF | PDF |
| Markdown | Through PDF | PDF, Word (.docx), HTML |
| CSV, TSV | No | Excel (.xlsx); TSV also to CSV |
| Excel (.xlsx) | No | CSV (one file per sheet) |

Several images can be combined into a single PDF.

## How size reduction works

- **Images** are saved at the highest quality that fits the limit. Dimensions are reduced only
  when quality adjustments are not enough. Location and camera metadata are removed.
- **PDF documents** have their embedded images recompressed, while text and vector graphics are
  left unchanged. If that is not enough, pages are converted to images, and Conform reports it.
- **Sizes** use decimal units (1 MB = 1,000,000 bytes). A file within this limit also meets
  limits that treat 1 MB as 1,048,576 bytes.
- Every result is measured before it is saved. A result over the limit is discarded and reported.
- **Size ranges.** Some forms set a minimum as well, such as "photo between 20 KB and 50 KB". Enter
  a range like `20 KB – 50 KB` in the size field, or use `--max 20KB-50KB`. A smaller image is
  saved at higher quality, and enlarged only if that is not enough; files are never padded.
  Ranges apply to images; PDF documents can only be reduced.

Word documents are converted with the same engine Finder uses for Quick Look previews, which
preserves styles, tables and images. If LibreOffice is installed, Conform uses it for an exact
layout. Markdown is converted to Word with Conform's own document writer, or with Pandoc when it
is installed.

## Installation

Requires macOS 13 Ventura or later, and the Xcode Command Line Tools (Homebrew installs them).

```bash
brew install vardhanak/conform/conform
conform setup
```

`conform setup` adds the Quick Actions to Finder and switches them on. Homebrew does not allow a
formula to change your Finder menus during installation, so this step is run separately.

If the actions do not appear under **Quick Actions**, relaunch Finder (hold Option, Control-click
Finder in the Dock and choose Relaunch). You can also turn them on or off in
System Settings > General > Login Items & Extensions > Finder.

Homebrew builds Conform on your Mac, so macOS does not show an unidentified developer warning.
Conform's windows follow your light or dark appearance, and use Liquid Glass on macOS 26 and later.

To install from source instead:

```bash
git clone https://github.com/vardhanak/conform.git
cd conform
sudo make install
conform setup
```

To uninstall, run `conform uninstall`, then `brew uninstall conform`.

## Command line

```bash
conform reduce resume.pdf --max 2MB
conform reduce photo.jpg --max 20KB-50KB
conform reduce ~/Desktop/Photos --max 200KB
conform convert scan.png --to jpeg --max 100KB
conform convert *.jpg --to pdf --combine --max 5MB
conform convert notes.md --to docx
conform convert letter.docx --to pdf --replace
conform presets add "Visa photo" 240KB
```

Run `conform --help` for all commands and options.

## Development

```bash
make          # build
make test     # run the test script against sample files
```

| Source file | Responsibility |
|---|---|
| `ImageEngine.swift` | Image decoding, resizing and encoding to a size limit |
| `PDFEngine.swift` | PDF compression, and conversion between PDF, images and text |
| `DocEngine.swift` | Word and RTF to PDF, Markdown to PDF |
| `Markdown.swift` | Markdown to HTML, using the parser included in macOS |
| `DocxWriter.swift` | Markdown to Word |
| `SheetEngine.swift` | CSV and TSV to Excel, Excel to CSV |
| `Jobs.swift` | Runs reduce and convert jobs, checks results, handles name conflicts |
| `UI.swift` | Dialogs shown from Finder |
| `FinderSetup.swift` | Installs the Quick Actions in `~/Library/Services` |

## Releasing

1. Update `conformVersion` in `Sources/conform/Util.swift`.
2. Tag and push: `git tag v0.2.0 && git push origin v0.2.0`.
3. Run `scripts/release.sh <version>`. It updates `Formula/conform.rb` and publishes it to the
   [Homebrew tap](https://github.com/vardhanak/homebrew-conform). Then commit and push the formula here.

## License

MIT
