# MemeSync 云端部署与配置指引（Supabase）

> 适用阶段：阶段 2 云同步与 Muse 命令行直连导入  
> 安全原则：客户端仅配置 **Project URL** 和 **Publishable / Anon Key**；**`service_role` / secret key 绝不可写入客户端或提交到 Git 仓库**。

---

## 1. 在 Supabase 控制台创建项目与账号

1. 登录 [Supabase Dashboard](https://supabase.com/dashboard) 创建一个新项目（建议选择离你网络延迟较低的区域，先实测访问速度）。
2. 进入 **Authentication → Sign In / Providers → Email**：
   - 保持邮箱密码登录开启；
   - **关闭公开注册**（在 **Authentication → Settings → User Signups** 中关闭 `Allow new users to sign up`），防止陌生人注册你的私人实例；
   - 检查密码重置邮件设置（注意免费计划托管邮件速率限制）。
3. 进入 **Authentication → Users → Add User → Create new user**：
   - 创建你的 **个人主账号**（勾选 `Auto Confirm User`）；
   - （可选，用于验证隔离）再创建两个测试账号 `Account A` 和 `Account B`。

---

## 2. 执行数据库迁移（表、RLS、受控 RPC、Private Storage）

将仓库中 [202612100001_initial_schema.sql](../supabase/migrations/202612100001_initial_schema.sql) 的完整 SQL 粘贴到 Supabase 控制台的 **SQL Editor** 并执行一次（幂等安全）；或者使用 Supabase CLI：

```bash
supabase link --project-ref <你的项目ref>
supabase db push
```

执行完成后核对：
- **Table Editor**：已创建 `memes`、`operation_log`、`ingest_tokens`、`ingest_rate_limits` 且全部开启 RLS；
- **Storage**：已创建私有 Bucket `memes`（Public = OFF，单文件限制 20 MiB）。

---

## 3. 部署 Muse 直连 Edge Function（`ingest-item`）

该接口使用独立的只写个人 Token（`X-MemeSync-Token`）鉴权，不要求 Supabase JWT，因此必须带 `--no-verify-jwt` 部署：

```bash
supabase functions deploy ingest-item --no-verify-jwt
```

部署成功后接口地址为：
`https://<你的项目ref>.supabase.co/functions/v1/ingest-item`

---

## 4. 在三端 App 中连接并登录

打开 Mac / Windows / iPhone 上的 MemeSync → **设置 → Supabase 云同步**：
1. 填入 **Project URL**（`https://<ref>.supabase.co`）与 **Publishable / Anon Key**（App 内置安全拦截，误填 `service_role` key 会直接拒绝保存）。
2. 输入第 1 步创建的个人邮箱和密码登录。
3. 首次登录若之前有离线本地表情，点击 **“导入离线本地库”** 即可一键并入当前账号并上传同步。
4. 在 **Muse 命令行直连接口** 区域点 **“生成新 Token”**，再点 **“一键复制给 Muse 的对接指令”** 发给 Muse 即可。

---

## 5. 验证跨账号隔离（推荐执行一次）

使用你创建的两个测试账号 `Account A` / `Account B` 运行自动化安全验证脚本：

```bash
SUPABASE_URL=https://<ref>.supabase.co \
SUPABASE_ANON_KEY=<anon_key> \
TEST_EMAIL_A=<a@example.com> TEST_PASS_A=<passA> \
TEST_EMAIL_B=<b@example.com> TEST_PASS_B=<passB> \
dart run tool/test_supabase_isolation.dart
```

全部显示 `PASS` 即证明未登录态、跨账号读写、绕过 RPC 直写表以及跨账号 Storage 读写删均已被服务端彻底拦截。

---

## 6. 孤儿对象与 30 天过期清理（管理员手动维护）

免费计划不依赖常驻定时任务；需要回收空间时，在受信任电脑上先以 `DRY_RUN=true` 预览再执行：

```bash
# 1. 仅预览（不会删除任何文件）
DRY_RUN=true SUPABASE_URL=https://<ref>.supabase.co SUPABASE_SERVICE_ROLE_KEY=<仅本地临时输入> \
  deno run --allow-env --allow-net supabase/maintenance/run_cleanup.ts

# 2. 核对输出无误后再实际清理（仅删 >24h 无引用孤儿与 >30天过期墓碑的原文件，保留墓碑与去重记录）
DRY_RUN=false SUPABASE_URL=https://<ref>.supabase.co SUPABASE_SERVICE_ROLE_KEY=<仅本地临时输入> \
  deno run --allow-env --allow-net supabase/maintenance/run_cleanup.ts
```
