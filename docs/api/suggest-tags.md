# 标签补全接口（Tag Suggestions）

- **来源**：`https://image.novelai.net/docs/doc.json`（path: `/ai/generate-image/suggest-tags`，schema: `image.TagSuggestionResponse` / `image.TagSuggestion`），查阅日期：2026-12-01
- **参考实测**：`caru-ini/novelai-sdk`（`src/novelai/types/api/tags.py`）对 `lang=en` 与 `lang=jp` 的实测解码逻辑

## 请求

- **方法**：`GET`
- **路径**：`/ai/generate-image/suggest-tags`
- **鉴权**：`Authorization: Bearer <token>`
- **Query 参数**：
  - `model`（必填）：图像模型 API 名称，例如 `nai-diffusion-4-5-full`、`nai-diffusion-3`
  - `prompt`（必填）：未完成的用户输入标签片段
  - `lang`（可选）：`"en"`（默认）或 `"jp"`

## 响应（`200 OK`，`application/json`）

### 英文模式（`lang=en`）
返回 JSON 对象，字段 `tags` 为数组（注：官方 `doc.json` schema 中漏写 `array` 包装，实际返回数组）：

```json
{
  "tags": [
    {
      "tag": "1girl",
      "count": 10000,
      "confidence": 0.99
    }
  ]
}
```

### 日文模式（`lang=jp`）
直接返回**顶层裸 JSON 数组**，字段名不同：

```json
[
  {
    "jp_tag": "猫耳",
    "en_tag": "cat ears",
    "power": 9850
  }
]
```

## 已知错误状态码

- `401`：Unauthorized
- `500`：Internal Server Error（`utils.JsonError`）

## 第三方服务差异

- 部分兼容第三方服务可能不实现 `/ai/generate-image/suggest-tags` 或返回 404/501；App 层调用失败时应降级为不展示联想条，不中断生成流程。
