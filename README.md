# ArchiveViewer

**English** · [简体中文](README.zh-CN.md)

ArchiveViewer is a native macOS app for browsing and extracting RAR (including RAR5), ZIP, and 7z archives on Apple Silicon.

![ArchiveViewer welcome window in English](docs/screenshot.png)

## Features

- Lightweight. The Apple Silicon Release app bundle is under 3 MB.
- Browse folders and sort archive entries in a native macOS file list.
- Extract an entire archive, extract a selection, or drag files and folders into Finder to extract them.
- Open password-protected and split archives. ZIP supports traditional PKWARE and WinZip AES encryption. 7z supports AES-encrypted data and headers.

## Build and run

The app targets **macOS 26.0** on **Apple Silicon (`arm64`)**. Building requires Xcode with the macOS SDK. The project uses Swift 6 language mode.

The Release build and standard tests were verified on **macOS 27.2.1** with **Xcode 27.2** and the **macOS 27.2 SDK**.

Run these commands from the repository root.

```sh
./Scripts/build.sh Release
open build/Release/ArchiveViewer.app
```

The script creates a locally ad-hoc-signed app. You can also open [ArchiveViewer.xcodeproj](ArchiveViewer.xcodeproj) in Xcode and run the shared `ArchiveViewer` scheme.

## Using ArchiveViewer

1. Open an archive with `⌘O` or drop it from Finder into the ArchiveViewer window.
2. Double-click a folder to browse it. Use the path bar or `⌘↑` to move back up.
3. Choose **Extract All** (`⌘E`), or select files and folders and choose **Extract Selected** (`⇧⌘E`). The extraction dialog shows the destination, which defaults to a folder beside the archive, and lets you choose another location.

Keep all volumes of a split archive in the same folder. Open the first volume of a split RAR archive, the final `.zip` file of a split ZIP archive, or one of the numbered volumes of a split 7z archive, such as `.7z.001`.

## Tests

```sh
./Scripts/test.sh standard
```

The standard XCTest suite covers reading and extracting archives, passwords and split volumes, output path handling, and the interface. The [test guide](ArchiveViewerTests/README.md) describes the fixtures and additional test modes. The [historical validation report](TEST_REPORT.md) is in Chinese.

## Reporting an issue

Include the ArchiveViewer version, macOS version, archive format, and steps to reproduce the issue.

## License

ArchiveViewer's original source code is available under the [MIT License](LICENSE). Vendored components and upstream test fixtures retain their respective licenses.

| Component | License and provenance |
| --- | --- |
| UnRAR | [UnRAR license](ThirdParty/UnRAR/license.txt) · [Source record](ThirdParty/UnRAR/SOURCE_VERSION.txt) |
| minizip-ng 4.2.2 | [zlib license](ThirdParty/minizip-ng/LICENSE) · [Source and changes](ThirdParty/minizip-ng/SOURCE_VERSION.txt) |
| 7-Zip 26.03 | [File-level licenses](ThirdParty/7zip/DOC/License.txt) · [GNU LGPL 2.1](ThirdParty/7zip/DOC/copying.txt) · [Source and changes](ThirdParty/7zip/SOURCE_VERSION.txt) |
| Upstream test fixtures | [libarchive license](ArchiveViewerTests/Fixtures/LICENSE.libarchive) · [minizip-ng license](ArchiveViewerTests/Fixtures/LICENSE.minizip-ng) · [Fixture manifest](ArchiveViewerTests/Fixtures/SOURCES.json) |

The UnRAR license restricts use of its source to recreate the RAR compression algorithm. Distribution of app binaries statically linked with 7-Zip is subject to the applicable LGPL provisions for source availability and relinking.
