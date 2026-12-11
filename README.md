<p align="center">
  <img src="docs/images/promo-hero.jpg" alt="ovolite — 无损 GIF & 颜文字跨端表情包管理器" width="100%" />
</p>

<h1 align="center">ovolite</h1>

<p align="center">
  <strong>极简奶油白 / 高级黑 · Apple iOS 26 原生液态玻璃 · 无损 GIF & 颜文字跨端表情包管理器</strong>
</p>

<p align="center">
  面向 <strong>macOS</strong>、<strong>iPhone（自签证书 / iOS 26 Liquid Glass）</strong>、<strong>Windows</strong> 与 <strong>Android</strong> 的私人表情包库。<br />
  坚持原始 GIF 字节永不重编码、支持多端无损导入、Supabase 私有云同步与 Muse 命令行直连接口。
</p>

<p align="center">
  <a href="https://github.com/linzifeng07/ovolite/releases/latest"><strong>下载最新 Release（macOS / iPhone / Windows / Android）</strong></a>
  ·
  <a href="docs/supabase-setup.md">云同步部署指南</a>
  ·
  <a href="docs/muse-ingest-api.md">Muse 命令行导入接口</a>
  ·
  <a href="docs/compatibility.md">三端剪贴板兼容矩阵</a>
</p>

---

## 视觉预览：极简奶油白 & 高级黑 · Apple 液态玻璃

<p align="center">
  <img src="docs/images/promo-themes.jpg" alt="ovolite 极简奶油白与高级黑 Apple iOS 26 液态玻璃双主题展示" width="100%" />
</p>

---

## 下载与安装（Releases）

前往 **[Releases 页面](https://github.com/linzifeng07/ovolite/releases/latest)** 直接获取已构建产物：

| 平台 | 安装包 | 说明 |
|---|---|---|
| **macOS (Apple Silicon)** | `ovolite-macos-arm64.zip` | 解压得到 `ovolite.app`，拖入「应用程序」即可；若首次打开提示未签名，在「系统设置 → 隐私与安全性」中允许打开，或执行 `xattr -dr com.apple.quarantine /Applications/ovolite.app` |
| **iPhone (自签证书)** | `ovolite-unsigned.ipa` | 未签名包，零 App Groups / 付费门户依赖，直接导入个人自签工具签名安装。**升级时直接覆盖安装即可保留全部本地 GIF 与云同步登录凭证** |
| **Windows (x64)** | `ovolite-windows-x64.zip` | 免安装便携包，解压后双击 `ovolite\ovolite.exe` 即可运行（已内置 VC++ 运行时 DLL，已通过 Windows 11 原生 Win32 剪贴板 SHA-256 集成测试；若 SmartScreen 首次提示未签名，点击「更多信息 → 仍要运行」即可） |
| **Android (通用 APK)** | `ovolite-android.apk` | 支持 `arm64-v8a` / `armeabi-v7a` / `x86_64`（Android 7.0+，API 24–36），下载直接安装；内置原生 `FileProvider` GIF 剪贴板、`ACTION_SEND` 系统分享与 SAF 无损原图导出 |

---

## 核心特性

- **Apple iOS 26 原生液态玻璃（Liquid Glass）与轻按滑屏连看预览**
  - iPhone 端直接接入 iOS 26 原生 UIKit `UIGlassEffect`、`UIGlassContainerEffect`、`UICornerConfiguration.capsule()`、`UIButton.Configuration.glass()` 与原生 `UISegmentedControl`：悬浮品牌胶囊、圆形玻璃搜索按钮、分段滑动放大透镜、底部悬浮液态玻璃导航坞（支持手指滑动切换与触感反馈）+ 伴随 `+` 玻璃球（旧版 iOS 自动回退为原生 `UIBlurEffect`）。
  - **iPhone 轻按预览与滑屏连看**：单击保持零延迟直接复制；轻按卡片约 0.2 秒即弹出悬浮液态玻璃动图预览（自动避开手指遮挡、按原比例完整播放动图），手指不松开滑动到相邻卡片可实时连看并带触感反馈，松手即恢复；拖到底部液态玻璃胶囊松手可展开系统分享 / 收藏 / 编辑 / 删除菜单。
  - macOS 端采用一体化透明标题栏 + 悬浮磨砂侧边栏与顶栏，默认提供 **极简奶油白** 与 **高级黑** 双主题及可爱小猫咪封面图标。
- **GIF 原始字节 100% 无损管理**
  - 导入时后台流式校验 `GIF87a`/`GIF89a`、20 MiB / 2048px / 500 帧 / 100M 总像素预算，按 SHA-256 同账户去重，原子写入应用私有目录，**绝不重编码原图**。
  - **iPhone 相册无损导入**：原生封装 `PHPickerViewController`（`preferredAssetRepresentationMode = .current` + `UTType.gif.identifier`），无需完整相册权限、支持多选、跳过非 GIF 项、**不写回相册**。
- **三端原生拖拽自动导入**
  - **macOS**：支持从 Finder、照片 App（`NSFilePromiseReceiver`）、浏览器或聊天窗口直接拖入窗口自动校验入库。
  - **iOS**：原生 `UIDropInteraction` 支持分屏/跨应用拖入，直接拷贝原始 `com.compuserve.gif` 字节。
  - **Windows**：支持原生 `WM_DROPFILES` 文件拖入自动导入。
- **跨端剪贴板显式语义 & 浏览器兼容**
  - 每次复制前校验本地文件存在与 SHA-256；macOS 默认使用 **GIF 文件引用**（`public.file-url`，实测 X 网页版 / iMessage / 微信 / QQ 均可识别动图），亦可一键切换原始 GIF 字节（`com.compuserve.gif`）；iOS 支持原生 `UIPasteboard` 原始字节写入与系统分享面板；Android 支持原生 `FileProvider` `image/gif` `ClipData` URI 剪贴板、`ACTION_SEND` 系统分享与 SAF 无损导出；颜文字走独立纯文本通道全平台 100% 兼容。
- **Supabase 安全云同步 + 覆盖更新免重登**
  - 账户级本地与云端隔离、私有 Storage 桶 + RLS、冲突可视化对比解决；保留内部 Bundle ID（`com.memesync.memesync`）与 Keychain + 沙盒双层凭证持久化，升级免重登。
  - 内置 **Muse 命令行只写导入接口**（`POST /functions/v1/ingest-item`），只存 Token 哈希、限流 30 次/分钟、不可读/删已有库，随时可吊销。
- **回收站与全量备份恢复**
  - 软删除保留 30 天并支持撤销恢复；支持单图导出及全量备份导出（所有原始 GIF + 带 SHA-256 清单的 `manifest.json`）与校验恢复。

---

## 目录结构

```text
lib/
  app/                 # 极简奶油白 / 高级黑主题、Riverpod 状态与入口
  core/
    clipboard/         # 跨平台剪贴板抽象层
    database/          # Drift + SQLite 本地模型（memes_cache / outbox / sync_state / app_preferences）
    gif/               # 无解压流式 GIF 校验器、静态首帧缩略图生成器
    models/            # MemeRecord 领域模型与规范化规则
    storage/           # 账户隔离私有目录、原子写盘、全量备份恢复、iOS 相册与拖拽桥接
  features/
    auth/              # Supabase 登录、凭证持久化与 Muse 只写 Token 管理
    library/           # 桌面 + iOS 26 液态玻璃自适应主界面、网格卡片、弹窗
    settings/          # 外观主题、默认复制方式、存储统计、备份恢复、自检入口
    sync/              # 增量云同步引擎与冲突解决对话窗
    clipboard_poc/     # 剪贴板 SHA-256 诊断自检台
android/ ios/ macos/ windows/  # 四端原生剪贴板、系统分享、iOS 26 UIGlassEffect、相册与拖拽桥接
supabase/              # 数据库迁移 SQL、ingest-item Edge Function、维护清理脚本
docs/                  # 部署文档、Muse 接口文档、剪贴板兼容矩阵与宣传素材
tool/                  # 样本生成脚本与 iOS 无签名 .ipa 打包脚本
```

---

## 本地运行与构建命令

### 1. 静态分析与单元测试

```bash
flutter analyze
flutter test
```

### 2. macOS 构建与运行

```bash
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8

# macOS 原生剪贴板环回集成测试
flutter test integration_test/clipboard_roundtrip_test.dart -d macos

# 构建并启动独立 Release 版 macOS 应用
flutter build macos --release
open build/macos/Build/Products/Release/ovolite.app
```

### 3. iPhone（自签证书）打包未签名 `.ipa`

```bash
./tool/build_ios_unsigned_ipa.sh
```

输出产物：`build/ios/ovolite-unsigned.ipa`。

### 4. Windows 构建与验证（在 Windows 电脑执行）

需先开启 **Windows 开发人员模式**，并安装 Flutter `3.50.x` (`stable`)、Git 与 Visual Studio 2022 / 2026（勾选“使用 C++ 的桌面开发” + Windows SDK + **C++ ATL** 组件）：

```powershell
flutter pub get
flutter analyze
flutter test
flutter test integration_test/clipboard_roundtrip_test.dart -d windows
flutter build windows --release
# 输出目录：build\windows\x64\runner\Release\ovolite.exe
```

### 5. Android 构建 Release APK

需先安装 OpenJDK 17/21 与 Android SDK（API 35/36、build-tools 36.0.0、NDK 28.2）：

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
# 输出产物：build/app/outputs/flutter-apk/app-release.apk
```
