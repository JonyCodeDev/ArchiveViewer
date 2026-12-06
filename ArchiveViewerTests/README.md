# Test fixtures

`Fixtures/` contains small public fixtures from `libarchive/libarchive`, fetched from its official GitHub repository on 2026-09-09. `SOURCES.json` records each upstream URL, immutable Git blob SHA and decoded-file SHA-256. The downloaded `.uu` encoding was decoded without modifying archive bytes. `LICENSE.libarchive` preserves the project license. The package is test data only, not a runtime dependency.

Password fixtures use public test passwords documented in upstream `libarchive/test/test_read_format_rar_encryption.c`: `password`, and `password2` for `d.txt` in non-solid, non-header-encrypted archives. These are not user credentials.

RAR5 compressed and solid fixture output is independently verified using the upstream documented integer sequence `max(0, k*k - 3*k + 1 + magic)`, encoded little-endian. Tests compare bytes and/or SHA-256 against regenerated data. Unicode fixtures containing links are intentionally tested separately for ordinary-file extraction and link rejection.

Negative tests mutate only headers or data of the existing RAR4 fixture and recompute header CRCs to produce duplicate names, traversal, payload corruption, and an empty archive. No compressor is included. All generated files are private temporary test files and are deleted after each test.

The optional large test uses `Scripts/GenerateLargeFixture.swift` to expand an existing STORE header into a sparse zero-data fixture. The standard and sanitizer runs omit this expensive test explicitly; `Scripts/test.sh large` runs it separately and records actual bytes, hashes, duration and peak RSS. Size-combination unit tests also cover 4, 10 and 50 GiB; these unit tests alone do not establish real 50 GiB extraction.

Presentation tests verify localization completeness, retained state on language changes, and native AppKit-hosted SwiftUI rendering in both languages. They do not substitute for the separately documented interactive UI checks.

ZIP fixtures come from the official `zlib-ng/minizip-ng` 4.2.2 fuzz corpus. `SOURCES.json` records their release, source URL and SHA-256; `LICENSE.minizip-ng` preserves the zlib license. The public encrypted fixtures use password `test123`. Coverage includes Store/Deflate, ZIP64, empty archives, PKWARE encryption, WinZip AES, path traversal, symbolic links, overwrite policy, cancellation and mapped selection.

`split_test.z01`, `split_test.z02` and `split_test.zip` were generated with Info-ZIP 3.0 from a deterministic 150,000-byte payload. The manifest records each volume hash and the extracted payload hash. They verify normal split extraction and a missing-volume failure; they are small test data and contain no user files.

7z fixtures are small public `libarchive/libarchive` test archives decoded byte-for-byte from upstream `.uu` files; the same `LICENSE.libarchive` applies. `SOURCES.json` records their URLs and SHA-256 hashes. Public test password `12345678` covers both encrypted content and encrypted headers. The split-volume test divides the official solid fixture into consecutive 90-byte parts at runtime; this validates the numbered random-read view without committing generated volumes. Known extracted SHA-256 hashes and the source of each expectation are documented in `SevenZipTests.swift`. Tests do not use libarchive to decode in the App.

Additional upstream fixtures cover BZip2, Deflate, PPMd and BCJ2 decoding with expected extracted hashes. The Zstandard fixture verifies that an excluded extension method reports an unsupported-codec error without publishing a partial file; the decoder may already have created an empty archive directory.

`archiveviewer-unicode.7z` was generated from a 33-byte test string and an empty directory using the official 7-Zip 26.03 macOS tool. `SOURCES.json` records the generator archive URL and hash, invocation, fixture hash and expected extracted hash. The generator is not required to build, run or test ArchiveViewer and is not included in the App.
