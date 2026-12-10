# ovolite（极简奶油白 / 高级黑 + Apple 液态玻璃 + 云同步 + 拖拽导入）

面向 **Windows、macOS、iPhone（自签证书）** 的私人 **GIF + 颜文字** 表情包管理器；**明确不开发 Android**。

已完成 **阶段 0（三端剪贴板 PoC）**、**阶段 1（离线完整 MVP）** 与 **阶段 2（Supabase 安全云同步 + Muse 后端命令行 `HTTPS POST` 导入接口）**，采用 **Apple 液态玻璃（Liquid Glass）** 磨砂层次与 **极简奶油白 / 高级黑** 双主题、可爱小猫咪封面图标，支持 **macOS / iOS / Windows 原生拖拽自动导入 GIF**；升级沿用原 Bundle ID（`com.memesync.memesync`）与安全凭证存储，覆盖更新无需重新登录。

## 云端部署与 Muse 对接文档

- **Supabase 建项目、迁移、RLS/Storage 配置、A/B 账号隔离测试与清理脚本**：[docs/supabase-setup.md](docs/supabase-setup.md)
- **Muse 后端命令行直连接口规范与 `curl` 示例**：[docs/muse-ingest-api.md](docs/muse-ingest-api.md)
- **三端剪贴板兼容矩阵**：[docs/compatibility.md](docs/compatibility.md)

---

## 核心特性（阶段 1 已落地）

- **GIF 原始字节无损管理**：导入时后台流式校验 `GIF87a`/`GIF89a`、20 MiB / 2048px / 500 帧 / 100M 总像素预算，按 SHA-256 同账户去重，原子写入应用私有目录，**绝不重编码原图**。
- **iPhone 相册无损导入**：原生封装 `PHPickerViewController`（`preferredAssetRepresentationMode = .current` + `UTType.gif.identifier`），无需完整相册权限、支持多选、跳过非 GIF 项、**不写回相册**。
- **颜文字（Kaomoji）原生支持**：独立纯文本通道，统一去重、分类、标签、收藏、搜索与备份，全平台聊天软件 100% 兼容。
- **三端原生拖拽自动导入**：macOS（Finder / 照片 / 浏览器文件与原始 GIF 数据）、iOS（分屏/跨 App 拖入 GIF）、Windows（`WM_DROPFILES`）均支持直接拖入窗口自动无损校验并入库。
- **覆盖更新免重登**：保留内部 Bundle ID（`com.memesync.memesync`）与 Keychain/沙盒双层凭证持久化，覆盖更新后本地表情库与云同步登录态自动沿用。
- **高性能网格与 Apple 液态玻璃深浅双主题**：
  - 桌面端（macOS / Windows）：统一透明标题栏 + 悬浮液态玻璃侧边栏与顶栏 + 4/6 列方卡（静态 PNG 首帧缩略图保证 100+ GIF 流畅滚动，鼠标悬停播放原动图）。
  - iPhone 端：悬浮液态玻璃胶囊导航栏 + 伴随 `+` 玻璃球导入按钮 + 3 列高密度方卡。
- **单击即复制 & 显式语义**：每次复制前校验本地文件存在与 SHA-256，清晰区分“原始 GIF 字节”、“文件引用（`CF_HDROP` / `fileURL`）”、“iOS 系统分享”与“颜文字纯文本”。
- **撤销删除与备份恢复**：软删除进入回收站（保留 30 天，支持撤销与恢复）；支持单图导出与全量备份导出（原图 + 带 SHA-256 清单的 `manifest.json`）及干净环境校验恢复。
- **内置阶段 0 剪贴板自检入口**：设置页可随时打开剪贴板读写 SHA-256 诊断工具。

---

## 目录结构

```text
lib/
  app/                 # 主题（深/浅）、Riverpod 状态与入口
  core/
    clipboard/         # 跨平台剪贴板抽象层
    database/          # Drift + SQLite 本地模型（memes_cache / outbox / sync_state / app_preferences）
    gif/               # 无解压流式 GIF 校验器、静态首帧缩略图生成器
    models/            # MemeRecord 领域模型与标题/分类/标签/颜文字规范化
    storage/           # 账户隔离私有目录、原子写盘、全量备份恢复、iOS 相册选图桥接
  features/
    library/           # 桌面+移动端自适应主界面、网格卡片、详情与导入弹窗
    settings/          # 外观主题、默认复制方式、存储统计、备份恢复、诊断入口
    clipboard_poc/     # 阶段 0 剪贴板 SHA-256 自检台
ios/ macos/ windows/   # 原生剪贴板与 iOS 相册桥接（无 android/）
test/ integration_test/
docs/compatibility.md  # 平台实测记录矩阵
tool/                  # 样本生成脚本与 iOS 无签名 .ipa 打包脚本
```

---

## 运行、测试与打包命令

### 1. 静态分析与单元测试

```bash
flutter analyze
flutter test
```

### 2. macOS 构建与运行

```bash
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8

# 回归 macOS 原生剪贴板环回测试
flutter test integration_test/clipboard_roundtrip_test.dart -d macos

# 构建并启动独立 Release 版 macOS 应用
flutter build macos --release
open build/macos/Build/Products/Release/ovolite.app
```

### 3. iPhone（自签证书）打包未签名 `.ipa`

```bash
./tool/build_ios_unsigned_ipa.sh
```

输出产物：`build/ios/ovolite-unsigned.ipa`（零 App Groups / 付费门户权限依赖，保持 `com.memesync.memesync` 标识，直接覆盖自签安装即可保留原有数据与登录状态）。

### 4. Windows 构建与验证（在 Windows 电脑执行）

需先安装 Flutter `3.50.x` (`stable`)、Git 与 Visual Studio（勾选“使用 C++ 的桌面开发” + Windows SDK）：

```powershell
git pull
flutter pub get
flutter analyze
flutter test
flutter test integration_test/clipboard_roundtrip_test.dart -d windows
flutter run -d windows
# 发布本地可执行包
flutter build windows --release
```
