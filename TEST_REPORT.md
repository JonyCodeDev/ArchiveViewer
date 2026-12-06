# ArchiveViewer 验证报告

验证日期：2026-09-10。环境：Apple Silicon arm64、macOS 26.6.2、Xcode 26.6、SDK 26.5。交付版本：1.0（Build 2），本地 ad-hoc 签名。

## 构建与自动化

| 检查 | 结果 |
|---|---|
| Debug 构建及完整 XCTest | 35 项通过，0 失败，17.197 秒 |
| Release 构建 | 通过；产物 `build/Release/ArchiveViewer.app` |
| AddressSanitizer + UndefinedBehaviorSanitizer | 34 项通过，0 失败，4.929 秒；未运行大文件用例 |
| 架构与签名 | arm64 Mach-O；codesign deep/strict 验证通过 |
| 动态依赖 | 仅 Apple 系统框架、Swift 系统库及 libc++，无外部 UnRAR 动态库/解压程序 |
| 官方源码完整性 | 159 个原始文件与下载 tar 逐字节一致 |
| 文档与应用图标 | `.rar` 文档类型、导出 UTI、Viewer 角色及完整 16–1024 px ICNS 已在最终 Info.plist/Bundle 中验证 |

完整 XCTest 结果位于 `DerivedData/Logs/Test/Test-ArchiveViewer-2026.09.10_12-53-10-+0800.xcresult`。完整日志、Sanitizer 日志及动态依赖列表保存在 `build/Verification/`。构建日志在 `build/logs/`。这些生成物由 Git 忽略。

测试覆盖：API 10 链接、RAR/RAR5 元数据、空包、Unicode 文件名、普通压缩数据及独立预期数据 SHA-256、solid 选择性解压的前置依赖、目录补齐与重叠选择去重、密码与加密文件头、错误密码、多卷解压与缺卷、覆盖策略、目标符号链接、归档重定向拒绝、字典阈值、取消前置处理及数据处理、保留完成文件并清理部分文件、权限错误、无效归档、真实路径穿越条目、重复及大小写等价名称、损坏数据不发布、禁止覆盖打开的归档、异步服务、双语资源与渲染、切换语言保留状态、原生菜单标题。

Sanitizer 首次检查发现上游针对 arm64 的非对齐整数指针读取涉及 C++ 未定义行为。通过 `UnRARBuild/UnRARPlatform.hpp` 选择官方已有的逐字节读取实现解决，未修改第三方解码算法。修复后的最终 Sanitizer 批次通过。

## 真实大文件与数值边界

完整批次确实执行了 **10 GiB + 123 字节（10,737,418,363 字节）** 的 STORE 数据流式解压，并校验输出大小、进度及完整 SHA-256；SHA-256 与独立生成的零数据流相同。该用例耗时 16.399 秒，测试进程历史峰值 RSS 为 168,607,744 字节（包含同批次先前测试）。此前单独运行同用例的峰值为 109,871,104 字节；这些是本机测试记录，不是内存上限承诺或性能基准。

输入由开发脚本从已有 STORE 样本生成稀疏文件，没有压缩器加入产品。4 GiB、10 GiB 和 50 GiB 的高低位尺寸合并另有数值单测。**没有实际验证 50 GiB 文件解压**，也没有用超过 10 GiB 的高压缩率、超大字典或加密数据进行压力测试。

## 实际界面操作

已在交付 Release App 内验证：

- 通过原生打开面板浏览 RAR；双击目录进入并选择普通文件解压，20 字节输出内容及哈希正确。
- 加密文件头先输入错误密码，显示重试提示；输入公开测试密码后成功列出 4 个加密文件。
- Command+A 实际选中 solid 包全部 4 个条目；Command+E 打开最终路径确认面板，解压完成显示 4 个文件、0 跳过。
- 简体中文与跟随系统切换即时更新界面及菜单，4 个选择和完成状态保留。打开面板、解压弹窗和设置窗口切换后中文菜单未回退。
- 修复实际操作发现的全选快捷键与默认编辑菜单冲突，以及 AppKit 子菜单标题被 SwiftUI 重建后语言回退的问题。
- Finder/Stage Manager 图标修复后的常规回归批次执行 35 项（跳过已单独通过的 10 GiB 用例），0 失败；新增测试验证 RAR 文档声明及 1024 px 图标表示。

复现图标问题时，已安装的 Build 1 缺少 `CFBundleDocumentTypes` 和 UTI 声明，兼容 ICNS 为 54 KB。修复后的 Build 2 使用显式 Info.plist，导出了项目专用的 RAR 文件类型，并包含 870 KB 的完整 ICNS。测试脚本在退出时注销临时测试应用，清理对应的 Launch Services 注册信息。

测试后语言已恢复“跟随系统”。系统提供的文件选择面板内部按钮遵循 macOS 自身语言；App 界面、应用命令和标准菜单标题按设置切换。

## 限制及未验证项

- 磁盘耗尽有错误映射，但未实际填满磁盘；权限、损坏和取消使用自动化场景验证。
- 超过 1 GiB 字典的拒绝逻辑通过降低测试阈值验证；未申请真实超大字典内存进行压力测试。
- Unicode 正规化碰撞有预检保护，但目前自动化重名归档主要覆盖重复及大小写等价名称；未覆盖所有文件系统 Unicode/大小写规则。
- 未单独验证接近最大扩展路径缓冲区的超长文件名；不宣称所有文件名长度和所有历史 RAR 变体都通过。
- 取消和错误清理通过自动化测试；未穷举断电、进程强制终止或其他进程并发重命名目录的情形。
- 链接与其他重定向条目可展示但禁止解压。未公证、未对外分发，未安装或覆盖 `/Applications` 中的程序。

样本来源、许可证及哈希见 `ArchiveViewerTests/Fixtures/SOURCES.json`、`LICENSE.libarchive`；大文件不纳入 Git。复测方法见 `README.md` 和 `Scripts/test.sh`。


## Build 3：拖拽与选择性解压（2026-09-10）

实现：Finder 单个 RAR 拖入打开、原生 NSTableView 多选文件承诺拖出、选择性解压输出路径重定位。拖出共享一次 UnRAR 解码，并按接收方指定 URL 直接复用“解压所选”的安全落盘流程；保留 Build 2 图标修复。

- 最终常规 XCTest：44 项，0 失败，包含原有引擎和界面回归；结果见 `build/Tests-standard-20260910-234627.xcresult`（以 build 目录实际时间戳为准）。
- AddressSanitizer + UndefinedBehaviorSanitizer：43 项，0 失败，未发现 sanitizer 诊断。该批次在最终的暂存/交付完成数统计修正和新增拖动预询问测试之前；这些最终变更通过上述常规回归。
- Debug / Release Build 3 构建通过；本地签名、arm64 和动态依赖检查随交付进行。
- 新增自动化覆盖：多项目共享一次解压、原生 NSFilePromiseProvider 委托的名称与写入回调、Finder 指定的输出名称、回调只完成一次、取消拖动不解压、取消密码/字典提示结束回调、预询问不锁定界面、子目录路径映射及后代去重、solid 映射前后 SHA-256 一致、非法及重复输出路径、发布冲突/跳过及符号链接目标拒绝、拖入类型/数量验证。
- 实际界面已检查 Release 原生列表显示和归档打开。跨窗口 Finder 拖入/拖出自动操作未取得成功的交付结果；Stage Manager 保持用户当前配置，尚未完成真实 Finder 的单文件、多文件、目录、桌面、重名、密码及取消拖放验收。不得将自动化委托测试视为这些真实 Finder 场景通过。
- 试验性唯一剪贴板 NSFilePromiseReceiver 收发测试因未收到回调而超时，并出现系统 pastelocation 扩展诊断；已替换为可确定验证的原生委托写入测试，该试验不计为通过。
- 本次未重跑真实 10 GiB 解压，也未测试拖出大文件的临时磁盘峰值；既有大文件验证结论仅适用于此前批次。

2026-09-11 修复 Finder 拖出后停在“保存已验证文件”状态的问题。原因是文件承诺完成回调在 `NSFileCoordinator` 写入访问区间结束后才执行，而 Finder 会等待该回调完成其协调读取；修复后成功回调在写入访问区间返回前执行，并通过线程安全的一次性包装器保证成功、失败和取消路径最多完成一次。最终常规 XCTest 为 44 项、0 失败，结果位于 `build/Tests-standard-20260911-075648.xcresult`。其中发布测试验证协调区间内的完成回调，委托测试继续验证目标 URL、单次共享解码与回调不重复。用户已实际确认 RAR 拖入打开有效；自动界面工具未能生成可被 NSTableView 识别的持续跨窗口拖拽手势，因此修复后的 Finder 拖出仍需人工复测，不在本报告中宣称通过。

## Build 4：Finder 拖出直接解压修复（2026-09-11）

人工复测 Build 3 仍然卡在该状态，因此移除了拖出专用的二次发布链。现在文件承诺先收齐 Finder 给出的最终目标 URL（包括 Finder 调整后的名称），再将它们转换为与“解压所选”相同的 `ExtractionOptions.outputPaths`，直接调用一次 `ArchiveEngine.extract`；Bridge 内部仍逐文件暂存、校验和安全发布。常规 XCTest 为 44 项、0 失败，结果位于 `build/Tests-standard-20260911-081206.xcresult`。新增回归验证多文件在收齐全部 Finder URL 前不启动、随后只解码一次并分别完成回调。Release Build 4 构建、arm64 架构、本地签名及动态依赖检查通过。真实 Finder 拖出需要用本次新 Release 再次人工复测。

使用方法见 README；安装由用户退出旧版后复制 `build/Release/ArchiveViewer.app` 完成，本次未覆盖 `/Applications`。

## Build 5：macOS 27 / Xcode 27 兼容性更新（2026-09-15）

在 Apple Silicon、macOS 27.0（26A428）、Xcode 27.0（27A266a）、SDK 27.0 和 Swift 6.4 上复核工程。应用保留 macOS 26.5 部署目标及 arm64 架构；未采用只在 macOS 27 可用的新 Document API 或拖拽 API，因此没有缩小原有系统兼容范围。

Xcode 27 揭示的两个应用代码告警已修复：Command+A 事件监视器不再把不可发送的 `NSEvent` 跨 MainActor 隔离边界传递，解压任务也明确使用弱模型引用并在写回状态前核对操作 ID。工程现切换到 Swift 6 语言模式，并为 Release 启用死代码剥离。Xcode 27 的推荐设置也已逐项复核：保留显式 arm64 是产品要求，字符串继续由现有 JSON 资源统一管理。官方 UnRAR 源码的编译告警仅在独立 `UnRARCore` Target 内关闭；静态库工具对两个无全局符号上游对象的提示也在该 Target 内精确关闭。应用及 Bridge 的告警保持启用，第三方源码和解码算法未修改。

最终 Swift 6 常规测试共 44 项、0 失败，结果位于 `build/Tests-standard-20260915-181923.xcresult`。该批次验证了普通及 solid 解压、密码、分卷、取消、安全路径、拖入验证、拖出会话、双语界面和图标声明。真实 Finder 跨窗口拖放仍需人工复测，不以 XCTest 代替。

Xcode 27 Release 静态分析完成。对应用代码新增的有效发现是目录文件描述符在调用 `dup` 前缺少显式负值保护，现已补齐。分析器还报告 `publish` 在 UnRAR 全局互斥区间内执行阻塞式文件读取；这是既定串行引擎设计，用于保证官方库的进程级状态不被并发调用，未为消除告警而放松互斥范围。其余分析告警均位于未修改的官方 UnRAR 源码中，记录但不据此修改第三方解码算法。

## Build 6：ZIP 浏览与解压（2026-09-15）

在现有 RAR 架构中加入官方 minizip-ng 4.2.2 静态源码目标，并将文件类型识别、异步引擎路由、拖入、拖出、列表、选择性解压、全部解压、密码、分卷、进度和取消扩展到 ZIP。RAR 与 ZIP 共用 `ArchiveSafeWriter`，因此路径验证、私有暂存、不跟随符号链接的目录访问、冲突策略及原子发布保持一致。应用仍为单一 arm64 可执行文件，不调用外部解压程序。

| 检查 | Build 6 结果 |
|---|---|
| 常规 XCTest | 53 项通过，0 失败；`build/Tests-standard-20260915-231440.xcresult` |
| AddressSanitizer + UndefinedBehaviorSanitizer | 53 项通过，0 失败；`build/Tests-sanitizers-20260915-231402.xcresult` |
| Release 构建 | Xcode 27.0 / SDK 27.0 构建成功；产物 `build/Release/ArchiveViewer.app` |
| 架构与签名 | Mach-O 64-bit arm64；本地 ad-hoc 签名；`codesign --verify --deep --strict` 通过 |
| 动态依赖 | 仅 macOS 系统框架、系统 Swift 库、libc++、libz 与 libiconv；无第三方动态库 |
| Bundle 内容 | Build 6；同时声明 RAR 与 `public.zip-archive`；包含 UnRAR 与 minizip-ng 许可证 |
| 实际界面 | 用最终 Release App 打开 `storeonly.zip`，成功列出 7 个条目；选择 `As` 解压到临时目录，界面报告完成 1、跳过 0，输出为 65,535 字节，SHA-256 为 `51fecdc444f8748f49729feb8fb3c4fdcb84bd15b31e805c3f2280154a2489aa` |

新增自动化覆盖 Store、Deflate、ZIP64、空包、传统 PKWARE 密码、WinZip AES、错误密码、Info-ZIP 分卷及缺卷、稳定条目 ID 与选择路径映射、覆盖询问/跳过/替换、解码取消、路径穿越、归档链接、目标目录符号链接、大小写等价输出冲突、异步引擎路由及 RAR/ZIP 文档声明。Info-ZIP 分卷样本解压后以独立 SHA-256 校验内容；样本来源、生成方法和哈希记录在 `ArchiveViewerTests/Fixtures/SOURCES.json`。

Sanitizer 首轮发现 minizip-ng 4.2.2 的 extra-field 边界计数存在有符号溢出：`mz_zip_rw.c` 的三个读取调用将 `INT32_MAX` 作为缓冲区长度传入。工程以实际 `extrafield_size` 替换该参数，未改变 ZIP 解码逻辑，补丁记录于 `ThirdParty/minizip-ng/SOURCE_VERSION.txt`。Sanitizer 还发现后台工作线程上的两个 256 KiB 嵌套栈缓冲会导致栈溢出；现改为同尺寸堆缓冲，仍保持流式读写。修复后的完整 Sanitizer 与常规批次均通过。

minizip-ng 的分卷读取约定与 Info-ZIP 生成的最后卷布局不同。Bridge 在私有临时目录中为现有分卷建立只读别名，将最终 `.zip` 映射为所需的下一卷后再读取；不会复制或改写原压缩包，任务结束后删除别名目录。常规分卷与缺卷错误均由测试覆盖。

本轮未重新执行既有 10 GiB RAR 用例，也未以真实超大 ZIP、ZIPX 扩展算法、BZip2/LZMA/PPMd/Zstandard ZIP 条目进行测试；这些格式不在 Build 6 支持范围内。跨窗口 Finder 拖入/拖出仍以自动化拖放会话和解压引擎测试为主，本轮实际验证了 Release App 的 ZIP 文档打开、列表显示及界面选择性解压，不把未完成的 Finder 手工拖放场景宣称为通过。构建脚本未安装或覆盖 `/Applications/ArchiveViewer.app`。

## Build 6：ArchiveViewer 产品身份改名（2026-09-16）

产品、仓库、Xcode 工程、Target、Scheme、Swift 模块、测试 Target、Bundle ID、自定义 RAR UTI、资源及生成产物统一改为 ArchiveViewer。版本保持 1.0（Build 6），图标图像内容不变；归档浏览、解压和拖放实现未调整。改名前提交的 375 个受管理文件经过机械名称替换后与改名工作区逐字节比较，差异为 0；其后仅增加本节和 README 的新系统身份说明。

| 检查 | 结果 |
|---|---|
| 常规 XCTest | 53 项通过，0 失败；`build/Tests-standard-20260916-133016.xcresult` |
| AddressSanitizer + UndefinedBehaviorSanitizer | 53 项通过，0 失败；`build/Tests-sanitizers-20260916-133043.xcresult` |
| Release | `build/Release/ArchiveViewer.app`；Mach-O 64-bit arm64；本地 ad-hoc 签名 deep/strict 验证通过 |
| 系统身份 | ArchiveViewer 使用项目专用的 Bundle ID 和 RAR UTI，ZIP 使用系统 UTI `public.zip-archive` |
| 资源 | Bundle 内仅使用 `ArchiveViewer.icns`；源码与 Bundle 图标 SHA-256 均为 `bb95185fbcceec1bb86d0b6e579c44c7d1c9505a42815caa23e9eee67a02c448` |
| 实际界面 | Release App 成功打开 RAR 和 ZIP；菜单、窗口和关于页显示 ArchiveViewer；状态栏分别显示 UnRAR 7.23 与 minizip-ng 4.2.2 |

本机 Stage Manager 在验收时未启用，因此没有改变系统设置来重复该场景；图标资源内容与此前已通过的版本相同，最终 Bundle、Info.plist 和自动化测试均验证使用新文件名。Finder 默认打开关联也未自动修改，新 Bundle ID 需要用户安装后重新选择 ArchiveViewer。本次未删除或覆盖 `/Applications` 中的任何 App。

## Build 7：7z 浏览与解压（2026-09-30）

加入官方 7-Zip 26.03 的 7z 只读提取模块，连接现有列表、按钮解压、Finder 拖放会话、密码、进度、取消和安全写入层。连续的 `.7z.001` 等分卷通过多个只读文件描述符提供随机读取，不生成拼接的大文件。7z 固实块中的多文件选择由官方提取流程处理，输出逐项校验后发布；RAR、ZIP 的解码实现未调整。版本为 1.0（Build 7）。

| 检查 | 结果 |
|---|---|
| Debug / 常规 XCTest | 66 项通过、0 失败；`build/Tests-standard-20260930-075630.xcresult` |
| AddressSanitizer + UndefinedBehaviorSanitizer | 66 项通过、0 失败；`build/Tests-sanitizers-20260930-075656.xcresult`；7-Zip 静态库源码也以相同 Sanitizer 选项编译 |
| Release | `build/Release/ArchiveViewer.app`；arm64、本地 ad-hoc 签名，deep/strict 验证通过；无第三方动态库 |
| 文档声明 | Bundle 版本 7，Info.plist 声明了项目专用的 7z UTI 和 `ArchiveViewer.icns`。编号分卷由应用打开后识别 |
| 来源 | 官方 7-Zip 26.03 源码包 SHA-256：`74b11efd8559f9b3dc652e89dc8ebdf4acb66e514a745e44cf75582cdf4512fd`；许可证、LGPL 全文和本地补丁说明随源码及 App 保存 |

自动化验证包括空包、普通/Unicode/隐式父目录、空目录、LZMA2/BZip2/Deflate/PPMd/BCJ2、solid 选择性及全部解压、AES 文件头和数据密码、错误密码、从第二卷打开、缺卷、映射路径非法和名称冲突、归档链接、目标符号链接、覆盖/跳过、损坏数据、取消、字典限制、异步服务和两项 Finder 文件承诺共享一次 7z 解压。Zstandard 扩展方法样本可列出，但解压明确返回“不支持编码方式”且不发布未完成文件。分卷中遇到链接时反复打开 32 次后，文件描述符数量未持续增长。测试数据的来源与预期 SHA-256 见 `ArchiveViewerTests/Fixtures/SOURCES.json`；45 个清单条目的本地哈希均已核对。

实际 Release 界面已验证打开 7z、浏览中文嵌套目录、选择单个文件解压、打开第二卷并全部解压、加密文件头弹出密码输入并在输入公开测试密码后列出条目。单文件及两文件输出的 SHA-256 分别为 `d58a75bcf709ff78f6737818bc117f50fb1c449f7524335290b3d7859642e930`、`d2c5233d72afaac1e5df11efd7af6b45584ae8f91c2838e8289ab17a6c40818b` / `2f7ad35a3c993ddb4d4f840a49b003d7e1567376fd561533a8d3eb8702afff0c`，与样本预期一致。最终重建的 Release App 再次打开 Unicode 7z，状态栏显示 `7-Zip 26.03`。

Sanitizer 首轮发现上游读取 7z 文件头时存在未对齐的 UInt64 访问。工程仅在嵌入式构建中选择上游提供的逐字节读取路径；修复后的完整常规与 Sanitizer 测试均通过。字典预检补丁在 LZMA/LZMA2/PPMd 解码器配置前检查 coder 属性，不修改解码算法。Windows reparse 标记按链接处理并禁止解压；当前没有单独的 Windows reparse 样本。

尚未用真实超过 1 GiB 字典、真实超大 7z 文件、只读目标目录或断电/强制终止场景验收。字典门槛通过缩小测试阈值验证；现有加密文件头样本没有需要字典的编码，因此没有单独验证“加密头同时超字典门槛”的组合。分卷样本由已知 7z 按字节切片生成，尚未以 7zz 创建的大体积分卷进行压力测试。Finder 跨窗口真实拖入、单/多项拖出及桌面拖放未由自动化 UI 工具完成现场验收；相应的拖入类型判断、文件承诺回调和 7z 引擎端到端流程已通过 XCTest，不能代替实际 Finder 操作。Finder 文档图标已检查 Bundle 声明与资源，未将新 App 安装为默认打开程序来观察系统实际关联图标。

本轮没有加入 `.tar.gz` 或 `.tgz`，也未安装或覆盖 `/Applications` 中的 App。静态链接 LGPL 源码的对外分发条件仍需在未来分发前单独核对。
