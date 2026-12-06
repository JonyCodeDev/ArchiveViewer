# ArchiveViewer

[English](README.md) · **简体中文**

ArchiveViewer 是面向 Apple Silicon 的原生 macOS 应用，可浏览和解压 RAR（含 RAR5）、ZIP 和 7z 压缩包。

![ArchiveViewer 简体中文启动界面](docs/screenshot.zh-CN.png)

## 功能

- 体积小，Apple Silicon 的 Release 版应用包不到 3 MB。
- 在 macOS 原生文件列表中浏览归档目录，并对归档条目排序。
- 支持全部解压、解压所选，也可以将文件和文件夹拖入 Finder 直接解压。
- 支持打开加密归档和分卷归档。ZIP 可读取使用传统 PKWARE 或 WinZip AES 加密的归档，7z 可读取经 AES 加密的数据和文件头。

## 构建与运行

应用面向 **Apple Silicon（`arm64`）**，部署目标为 **macOS 26.0**。构建需要带有 macOS SDK 的 Xcode，工程使用 Swift 6 语言模式。

Release 构建和标准测试已在 **macOS 27.2.1** 上验证，使用 **Xcode 27.2** 和 **macOS 27.2 SDK**。

在仓库根目录运行以下命令。

```sh
./Scripts/build.sh Release
open build/Release/ArchiveViewer.app
```

脚本生成带有本地 ad-hoc 签名的应用。也可用 Xcode 打开 [ArchiveViewer.xcodeproj](ArchiveViewer.xcodeproj)，运行共享的 `ArchiveViewer` Scheme。

## 使用方法

1. 按 `⌘O` 打开压缩包，或从 Finder 将压缩包拖入 ArchiveViewer 窗口。
2. 双击文件夹进入。通过路径栏或 `⌘↑` 返回上层。
3. 选择**全部解压**（`⌘E`），或选中文件与文件夹后选择**解压所选**（`⇧⌘E`）。解压对话框会显示输出目录，默认位于压缩包旁，也可指定其他位置。

请将分卷放在同一目录。分卷 RAR 打开首卷，分卷 ZIP 打开最后的 `.zip` 文件，分卷 7z 可打开任一编号分卷，例如 `.7z.001`。

## 测试

```sh
./Scripts/test.sh standard
```

标准 XCTest 测试覆盖归档读取与解压、加密与分卷、输出路径处理及界面行为。[测试说明](ArchiveViewerTests/README.md)记录了样本来源与其他测试模式，早期测试记录见[历史验证报告](TEST_REPORT.md)。

## 问题反馈

反馈问题时，请附上 ArchiveViewer 版本、macOS 版本、归档格式和复现步骤。

## 许可证

ArchiveViewer 的自有源码采用 [MIT 许可证](LICENSE)。随项目分发的第三方组件和上游测试样本沿用各自的许可证。

| 组件 | 许可与来源 |
| --- | --- |
| UnRAR | [UnRAR 许可证](ThirdParty/UnRAR/license.txt) · [源码记录](ThirdParty/UnRAR/SOURCE_VERSION.txt) |
| minizip-ng 4.2.2 | [zlib 许可证](ThirdParty/minizip-ng/LICENSE) · [源码与修改记录](ThirdParty/minizip-ng/SOURCE_VERSION.txt) |
| 7-Zip 26.03 | [各文件适用的许可](ThirdParty/7zip/DOC/License.txt) · [GNU LGPL 2.1](ThirdParty/7zip/DOC/copying.txt) · [源码与修改记录](ThirdParty/7zip/SOURCE_VERSION.txt) |
| 上游测试样本 | [libarchive 许可证](ArchiveViewerTests/Fixtures/LICENSE.libarchive) · [minizip-ng 许可证](ArchiveViewerTests/Fixtures/LICENSE.minizip-ng) · [样本来源清单](ArchiveViewerTests/Fixtures/SOURCES.json) |

UnRAR 的许可限制利用其源码重建 RAR 压缩算法。分发静态链接 7-Zip 的应用二进制时，须遵守 LGPL 关于提供源码和允许重新链接的适用条款。
