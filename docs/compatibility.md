# MemeSync 阶段 0：剪贴板兼容性与实测记录矩阵

> 更新日期：2026-12-10  
> 原则：**严格区分 Layer 1（本应用向系统剪贴板写入并读回完整原始 GIF 字节，SHA-256 一致）与 Layer 2（目标聊天软件选择该格式并作为动图发送）。严禁预填通过，未实测项一律标记“待测”或注明未执行原因。**

---

## 1. 测试环境与工具链版本

| 平台 | 设备 / 架构 | 系统版本 | 构建与运行环境 | 当前验证状态 |
|---|---|---|---|---|
| **macOS** | 本机 Apple Silicon (`arm64`) | macOS 15.8.1 (Build 24H32) | Flutter 3.50.1 (stable) / Dart 3.14.0 / Xcode 26.3 (17C529) / CocoaPods 1.16.2 | Layer 1 自动测试通过；Layer 2 用户实测可正常复制粘贴 |
| **iOS (Simulator)** | iPhone 16e (`A8696E0A-4977-4E9A-BD5B-D0904FCDA555`) | iOS 26.3.1 (23D8133) | Xcode 26.3 + Flutter 3.50.1 | Layer 1 集成测试通过；Release `--no-codesign` 构建通过 |
| **iPhone (真机)** | 已配对设备 `me` (`iPhone17,1`, iOS 27.0 24A437) | iOS 27.0 (24A437) | 自签证书安装（`.ipa`） | Layer 2 用户真机反馈复制粘贴正常（具体软件版本号待补录） |
| **Windows** | 待用户在 Windows 电脑填写 | 待填写 | 需安装 Flutter 3.50.x + Git + Visual Studio（C++ 桌面开发 + Windows SDK） | 未执行（本机为 macOS，无法编译或运行 Win32 产物） |

> 重要技术说明：经 Swift `UniformTypeIdentifiers` 本机实测，Apple 系统 GIF UTI `UTType.gif.identifier` 的实际标识符为 **`com.compuserve.gif`**（而非 `public.gif`）。iOS 与 macOS 原生代码均使用 `UTType.gif.identifier`。

---

## 2. 阶段 0 固定测试样本集（`assets/test_fixtures/`）

通过 `python3 tool/generate_test_fixtures.py` 确定性生成，三端使用完全一致的原始字节：

| 样本文件名 | 字节大小 | 尺寸 / 帧数 | 透明通道 | 预期校验结果 | 原始文件 SHA-256 |
|---|---|---|---|---|---|
| `sample_multiframe.gif` | 4,346 bytes | 160×160 / 8 帧 | 否 | 通过 (`GIF89a`) | `55b34bf7105d6da966fce0c0ef81e4cccd389c0ce41fe438572eea03c0aac1c4` |
| `sample_transparent.gif` | 4,564 bytes | 160×160 / 8 帧 | 是 (`disposal=2`) | 通过 (`GIF89a`) | `b8887e724218a21ba73923b59c1cbab169dbc4b032065bcbe3157ad088f76e63` |
| `sample_large.gif` | 6,208,878 bytes (~5.92 MiB) | 400×400 / 30 帧 | 否 | 通过 (`GIF89a`) | `d7289094840ce69b3a44211e7ecfb310ea659d06aa13579be343ce7fe03f5522` |
| `sample_corrupted.gif` | 48 bytes | 无效（PNG 头伪装） | — | 拒绝 (`invalidSignature`) | `855c2b869f11e06cfff9375e1e10800a745b488b75cadd58e040c8211f96f505` |

---

## 3. Layer 1 自动化验证记录（本机已执行与未执行项）

| 验证项 | 执行日期 | 执行命令 | 结果 | 说明 / 未执行原因 |
|---|---|---|---|---|
| 静态分析 | 2026-12-10 | `flutter analyze` | **通过** | 0 errors / 0 warnings |
| Dart 单元 & 组件测试 | 2026-12-10 | `flutter test` | **通过 (16/16)** | 覆盖 4 样本校验、20MiB/2048px/500帧/100M像素限额、截断拒绝、剪贴板防篡改与 `clipboard_busy` 可见错误 |
| macOS 原生剪贴板集成测试 | 2026-12-10 | `flutter test integration_test/clipboard_roundtrip_test.dart -d macos` | **通过 (3/3)** | 3 个有效 GIF 经 `ui.instantiateImageCodec` 解码核对帧数并写入 `NSPasteboard` (`com.compuserve.gif`)，读回 SHA-256 与逐字节完全一致；损坏文件拒绝；`copyGifFile` (`public.file-url`) 及实验组合模式正常 |
| iOS 模拟器原生剪贴板集成测试 | 2026-12-10 | `flutter test integration_test/clipboard_roundtrip_test.dart -d A8696E0A-4977-4E9A-BD5B-D0904FCDA555` | **通过 (3/3)** | iPhone 16e (iOS 26.3.1) 上 3 个有效 GIF 写入 `UIPasteboard` (`com.compuserve.gif`) 读回 SHA-256 与逐字节完全一致；损坏文件拒绝 |
| iOS 真机 Release 无签名构建 | 2026-12-10 | `flutter build ios --release --no-codesign` | **通过** | 生成 `build/ios/iphoneos/Runner.app` (22.4 MB)，可直接打包 `.ipa` 供自签证书安装 |
| iPhone 真机实测 | — | 需自签安装 `.ipa` 后手工运行 | **未执行** | 需用户使用自签证书安装到个人 iPhone 后在目标 App 实测 |
| Windows 原生构建与剪贴板实测 | — | 需在 Windows PC 运行 `flutter test integration_test/clipboard_roundtrip_test.dart -d windows` 及手工粘贴 | **未执行** | 当前开发机为 macOS，无法执行 MSVC / Win32 编译与测试 |

---

## 4. Layer 2 目标聊天软件手工验收矩阵（严禁预填通过）

> 填写规范：
> - 粘贴结果仅填写实际观察值：`动图` / `静态首帧` / `作为文件发送` / `拒绝或无反应` / `失败（附现象）`
> - 请至少用 **多帧样本**、**透明样本** 和 **大体积样本 (~5.92 MiB)** 分别测试，并记录聊天软件是否有体积限制（例如微信表情包大小上限）。

| 平台 | 目标软件及版本 | 测试日期 & 系统版本 | Layer 1 自检哈希一致 | 方式 A：原始 GIF 字节粘贴结果 | 方式 B：备用路径结果 | 备注（透明度 / 体积限制 / 沙盒权限等） |
|---|---|---|---|---|---|---|
| Windows | 微信（待填版本） | 待测 | 待测 | 待测（Win32 注册格式 `"GIF"`） | 待测（`CF_HDROP` 复制文件 / 拖放） | 待记录 |
| Windows | QQ（待填版本） | 待测 | 待测 | 待测（Win32 注册格式 `"GIF"`） | 待测（`CF_HDROP` 复制文件 / 拖放） | 待记录 |
| Windows | X 网页版（待填浏览器与版本） | 待测 | 待测 | 待测（Win32 注册格式 `"GIF"`） | 待测（`CF_HDROP` 复制文件 / 拖放） | 待记录 |
| macOS | 微信（未记录具体版本） | 2026-12-10 / macOS 15.8.1 | 已通过（Layer 1） | 可粘贴 | **动图（`public.file-url` 默认推荐）** | 实测方式 B（文件引用）在 macOS 全软件一致可用 |
| macOS | QQ（未记录具体版本） | 2026-12-10 / macOS 15.8.1 | 已通过（Layer 1） | 可粘贴 | **动图（`public.file-url` 默认推荐）** | 实测方式 B（文件引用）可用 |
| macOS | iMessage / 信息（macOS 15.8.1） | 2026-12-10 / macOS 15.8.1 | 已通过（Layer 1） | **动图** | **动图（`public.file-url` 默认推荐）** | 两种方式均识别为动图 |
| macOS | X 网页版（未记录浏览器版本） | 2026-12-10 / macOS 15.8.1 | 已通过（Layer 1） | **不识别动图**（浏览器不读原始 `com.compuserve.gif`） | **动图（`public.file-url` 正常识别）** | macOS 已将默认复制方式切换为 `fileReference` |
| iPhone | 微信（未记录具体版本） | 2026-12-10 / iOS 27.0 | 模拟器通过 / Layer 1 正常 | **粘贴显示为图片**（待核对体积门槛与 Safari 对照） | 待用户实测 `UIActivityViewController` 系统分享路径 | 不写回相册 |
| iPhone | QQ（未记录具体版本） | 2026-12-10 / iOS 27.0 | 模拟器通过 / 真机用户实测正常 | 用户反馈可正常复制粘贴 | 待补录系统分享细节 | 不写回相册 |
| iPhone | iMessage / 信息（iOS 27.0） | 2026-12-10 / iOS 27.0 | 模拟器通过 / 真机用户实测正常 | 用户反馈可正常复制粘贴 | 待补录系统分享细节 | 不写回相册 |
| iPhone | X App（未记录具体版本） | 2026-12-10 / iOS 27.0 | 模拟器通过 / 真机用户实测正常 | **动图（实测可识别 GIF）** | 待补录系统分享细节 | 证明 `UIPasteboard` 原始 `com.compuserve.gif` 有效 |

---

## 5. 阶段 0 退出与进入阶段 1 的决策门槛

- [x] macOS Layer 1 原始 GIF 字节读写 SHA-256 实测一致，Layer 2 用户实测可正常复制粘贴
- [x] iOS（模拟器）Layer 1 原始 GIF 字节读写 SHA-256 实测一致；真机无签名 Release 构建与 `.ipa` 打包通过
- [x] iPhone 真机自签安装后用户实测复制粘贴正常（具体软件版本号后续回归补录）
- [ ] Windows Layer 1 原始 GIF 字节（注册格式 `"GIF"`）读写 SHA-256 与 `CF_HDROP` 实测，以及微信 / QQ / X 的 Layer 2 实测（用户确认后置至完整版做出后在 Windows 统一测试）
