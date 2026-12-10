# Muse 后端命令行对接 MemeSync 导入接口文档

> 本接口为 **只写导入通道（Write-Only Ingest）**：Muse 可通过 `curl` / Python `requests` 直接把刚下载好的 GIF 文件或颜文字推送到你的 MemeSync 云端库，随后 Mac / Windows / iPhone 三端自动同步。  
> **安全边界**：Token 仅允许写入导入、限流 30 次/分钟、不可读取/列举/删除你的已有表情库，且可在 MemeSync 设置页随时吊销。

---

## 接口信息

- **URL**：`POST https://<你的项目ref>.supabase.co/functions/v1/ingest-item`
- **鉴权头**：`X-MemeSync-Token: ms_ingest_<在 App 设置页生成的令牌>`
- **可选幂等头**：`Idempotency-Key: <UUID v4>`（网络超时重试时防重复写入）

---

## 方式 1：直接上传本地 GIF 文件（推荐，Muse 首选）

适用于 Muse 已在自己的电脑上把 GIF 下载到本地路径的场景（完全绕开目标网站防盗链，原始字节不重编码）：

```bash
curl -X POST "https://<你的项目ref>.supabase.co/functions/v1/ingest-item" \
  -H "X-MemeSync-Token: ms_ingest_YOUR_TOKEN" \
  -F "file=@/tmp/cute_cat.gif" \
  -F "title=歪头小猫" \
  -F "category=猫猫" \
  -F "tags=猫猫,可爱,动图" \
  -F "is_favorite=false"
```

服务端校验规则：
- 单文件 ≤ 20 MiB；
- 文件头必须为 `GIF87a` 或 `GIF89a`；
- 最长边 ≤ 2,048 px、帧数 ≤ 500、总解码像素 `width * height * frames <= 100,000,000`；
- 同账户按原始字节 `SHA-256` 自动去重（重复返回 `status: "duplicate"`）。

---

## 方式 2：导入颜文字（JSON）

```bash
curl -X POST "https://<你的项目ref>.supabase.co/functions/v1/ingest-item" \
  -H "X-MemeSync-Token: ms_ingest_YOUR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "type": "kaomoji",
    "text": "(=^･ω･^=)",
    "title": "小猫咪",
    "category": "猫猫",
    "tags": ["猫猫", "颜文字"],
    "is_favorite": false
  }'
```

---

## 方式 3：传公开 HTTPS GIF 链接由服务端代拉取（辅助）

```bash
curl -X POST "https://<你的项目ref>.supabase.co/functions/v1/ingest-item" \
  -H "X-MemeSync-Token: ms_ingest_YOUR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "type": "gif_url",
    "url": "https://example.com/example.gif",
    "title": "示例动图",
    "category": "日常",
    "tags": ["动图"]
  }'
```

> 服务端启用 SSRF 防护：仅允许 `https://` 公网域名，拒绝内网/回环 IP 与超 20 MiB 响应。

---

## 返回格式示例

创建成功（HTTP `201`）：
```json
{
  "ok": true,
  "status": "created",
  "id": "550e8400-e29b-41d4-a716-446655440000",
  "item_type": "gif",
  "sha256": "55b34bf7105d6da966fce0c0ef81e4cccd389c0ce41fe438572eea03c0aac1c4",
  "byte_size": 4346,
  "width": 160,
  "height": 160,
  "frame_count": 8
}
```

重复去重（HTTP `200`）：
```json
{
  "ok": true,
  "status": "duplicate",
  "id": "550e8400-e29b-41d4-a716-446655440000",
  "item_type": "gif",
  "sha256": "55b34bf7105d6da966fce0c0ef81e4cccd389c0ce41fe438572eea03c0aac1c4",
  "in_trash": false
}
```

错误（HTTP `400 / 401 / 413 / 429`）：
```json
{
  "ok": false,
  "error": "Invalid GIF signature (expected GIF87a or GIF89a)."
}
```
