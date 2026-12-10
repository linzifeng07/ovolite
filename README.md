# MemeSync（阶段 0：三端剪贴板技术验证 PoC）

面向 **Windows、macOS、iPhone（自签证书）** 的私人 GIF 与颜文字表情包管理器；**明确不开发 Android**。

当前仓库处于 **阶段 0（PoC）**：验证跨平台原始 GIF 字节剪贴板写入、读回 SHA-256 逐字节比对、平台备用复制/分享路径以及目标聊天软件（微信、QQ、iMessage、X）的兼容性。

---

## 项目目录（阶段 0）

- `lib/core/gif/gif_validator.dart`：无解压流式 GIF 二进制校验（魔数、20 MiB、2048px、500 帧、100M 总像素预算、透明通道检测、SHA-256）
- `lib/core/clipboard/gif_clipboard.dart`：平台无关剪贴板桥接层（严格区分原始 GIF 字节、文件引用与系统分享）
- `lib/features/clipboard_poc/clipboard_poc_page.dart`：阶段 0 交互式验证界面与日志台
- `ios/Runner/ClipboardPlugin.swift`：iOS `UIPasteboard` (`UTType.gif.identifier` = `com.compuserve.gif`) + `UIActivityViewController` 系统分享
- `macos/Runner/ClipboardPlugin.swift`：macOS `NSPasteboard` (`com.compuserve.gif` / `public.file-url` / 实验组合模式)
- `windows/runner/clipboard_plugin.{h,cpp}`：Win32 实验性注册格式 `"GIF"` + `CF_HDROP` 文件引用 + 剪贴板占用重试
- `assets/test_fixtures/` & `tool/generate_test_fixtures.py`：确定性测试样本（多帧、透明、~5.92 MiB 大图、伪造损坏样本）
- `docs/compatibility.md`：Layer 1 自动化日志与 Layer 2 聊天软件人工验收矩阵

---

## 环境与锁定的参考版本

- **Flutter**：`3.50.1` (`stable`)｜**Dart**：`3.14.0`
- **Mac 实测环境**：macOS 15.8.1 (`arm64`)、Xcode 26.3 (`17C529`)、CocoaPods 1.16.2
  - 建议在 Mac 终端配置 UTF-8 以避免 CocoaPods 警告：
    ```bash
    export LANG=en_US.UTF-8
    export LC_ALL=en_US.UTF-8
    ```
- **Windows 环境要求**（需在 Windows 电脑独立安装，不与 Mac 共享构建产物与本地缓存）：
  1. 安装 Flutter SDK `3.50.x` (`stable`) 与 Git
  2. 安装 Visual Studio（勾选 **“使用 C++ 的桌面开发”** 工作负载及 Windows 10/11 SDK）
  3. 运行 `flutter doctor -v` 确认 Windows toolchain 通过（忽略 Android）

---

## 运行与验证命令

### 1. 静态分析与单元测试（全平台通用）

```bash
flutter analyze
flutter test
```

### 2. macOS 运行与 Layer 1 集成测试

```bash
# 运行原生剪贴板环回自动测试
flutter test integration_test/clipboard_roundtrip_test.dart -d macos

# 启动交互式 PoC 窗口（用于向微信/QQ/iMessage/X 人工粘贴实测）
flutter run -d macos
```

### 3. iPhone（自签证书）打包未签名 `.ipa` 与模拟器测试

```bash
# 打包未签名 Release .ipa（输出至 build/ios/MemeSync-stage0-unsigned.ipa）
./tool/build_ios_unsigned_ipa.sh
```

随后将生成的 `build/ios/MemeSync-stage0-unsigned.ipa` 导入你的 iPhone 自签工具签名安装即可真机实测（本工程不包含 App Groups 等苹果付费门户权限，兼容自签证书）。

### 4. Windows 运行与 Layer 1 集成测试（在 Windows 电脑执行）

```powershell
git clone <你的私有仓库地址> memesync
cd memesync
flutter pub get
flutter analyze
flutter test

# Layer 1 自动验证（验证 Win32 注册格式 "GIF" 写读 SHA-256 一致）
flutter test integration_test/clipboard_roundtrip_test.dart -d windows

# 启动交互式 PoC 窗口（分别测试注册格式 "GIF" 与 CF_HDROP 粘贴到微信/QQ/X）
flutter run -d windows
```

---

## 验收与下一步

请在 macOS、iPhone（自签真机）和 Windows 上分别用同一套样本测试微信、QQ、iMessage 和 X，并将实际结果填写到 `docs/compatibility.md` 第 4 节。确认各主力软件可接受的复制/分享路径后，再进入阶段 1（离线完整 MVP，含相册无损导入、颜文字与本地 Drift 存储）。
