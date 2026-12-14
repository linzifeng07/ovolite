# ovolite AI 自动分类：方案 A（Muse 受控整理接口）部署与调用文档

> 本接口为 **Muse 外部受控分类通道（方案 A）**，与 App 内置视觉 API（方案 B）独立开关、可自由调整优先级。  
> **安全边界**：独立令牌 `ms_org_...` 仅允许读取待分类元数据（附 5 分钟短时签名预览图）与写回 `title / category / tags`（带 `base_revision` 乐观锁），**严禁删除、严禁改图**；在 App 设置页关闭「方案 A 开关」后服务端立即拒绝所有调用（`403`）。

---

## 1. 在 Supabase 执行增量迁移 SQL

在 Supabase 控制台 → **SQL Editor** 运行：[202612140001_ai_organize_bridge.sql](../supabase/migrations/202612140001_ai_organize_bridge.sql)（完全向后兼容原有 `ingest` 令牌与所有历史数据）。

## 2. 部署 `organize-items` Edge Function（关闭 JWT 校验）

- **方式一（Supabase 网页后台）**：
  1. Edge Functions → **Deploy a new function** → **Via Editor**；
  2. 函数名填：**`organize-items`**；
  3. 粘贴 [index.ts](../supabase/functions/organize-items/index.ts) 并点击 Deploy；
  4. 进入 `organize-items → Settings` **关闭 Enforce JWT Verification** 并保存。
- **方式二（命令行）**：
  ```bash
  npx supabase functions deploy organize-items --no-verify-jwt
  ```

---

## 3. 接口规范（发给 Muse）

- **URL**：`https://<你的项目ref>.supabase.co/functions/v1/organize-items`
- **请求头**：`X-MemeSync-Organize-Token: ms_org_<在 App 设置页生成>`

### 3.1 拉取待分类条目（`GET`）

```bash
curl -G "https://<ref>.supabase.co/functions/v1/organize-items" \
  -H "X-MemeSync-Organize-Token: ms_org_YOUR_TOKEN" \
  --data-urlencode "filter=unclassified" \
  --data-urlencode "limit=15"
```

返回包含：`existing_categories`、`allow_new_categories`、以及每条的 `id`、`revision`、`thumb_signed_url`、`gif_signed_url`（5 分钟有效）。

### 3.2 批量写回分类结果（`POST`）

```bash
curl -X POST "https://<ref>.supabase.co/functions/v1/organize-items" \
  -H "X-MemeSync-Organize-Token: ms_org_YOUR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "items": [
      {
        "id": "550e8400-e29b-41d4-a716-446655440000",
        "base_revision": 1,
        "title": "委屈歪头小猫",
        "category": "猫猫",
        "tags": ["猫猫", "委屈", "可爱"],
        "only_if_empty": true
      }
    ]
  }'
```
