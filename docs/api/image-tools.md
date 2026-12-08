# 图像工具接口（Director / Vibe Encode / Upscale）

- **来源**：`https://image.novelai.net/docs/doc.json`，查阅日期：2026-12-01
  - `/ai/augment-image`（`image.AugmentImageRequest`）
  - `/ai/encode-vibe`（`image.EncodeVibeRequest`）
  - `/ai/upscale`（`image.UpscaleRequest`、`image.ImageGenerationJsonResponse`）

## 1. Director Tools（`/ai/augment-image`）

- **方法**：`POST /ai/augment-image`
- **请求体（JSON）**：
  - `req_type`（string）：`lineart`、`sketch`、`bg-removal`、`emotion`、`declutter`、`colorize`
  - `width` / `height`（integer）：输入图片宽高
  - `image`（string）：Base64 编码的源图像
  - `prompt`（string，可选）：用于 `colorize`（附加风格提示词）和 `emotion`（格式如 `<emotion>;;`，例如 `happy;;`）
  - `defry`（integer，可选）：`0...5`，用于 `colorize` 与 `emotion` 的引导强弱（0 最强，5 最弱）
- **响应**：
  - `201 Created`（或部分兼容端 `200 OK`）：`application/zip`（单张结果图；第三方也可能直接返回裸图片字节）
  - `401`、`500`（`utils.JsonError`）

## 2. Vibe 编码（`/ai/encode-vibe`）

- **方法**：`POST /ai/encode-vibe`
- **请求体（JSON）**：
  - `image`（string）：Base64 编码的参考图
  - `model`（string）：目标生成模型 API 名称
  - `information_extracted`（number，`0...1`）：信息提取强度
  - `mask`（string，可选）：Base64 编码的局部遮罩
  - `crop_to_mask`（boolean，可选）：是否按遮罩边界裁剪
  - `focus_seed` / `info_extract_seed`（integer，可选）：不传时由服务端按图内容确定性生成（官方推荐）
- **响应**：
  - `201 Created`（或 `200 OK`）：`application/binary`，原始编码二进制数据（上传至 `/ai/generate-image` 时将其转为 Base64 放入 `reference_image_multiple`）
  - `401`、`500`

## 3. 图像放大（`/ai/upscale`）

- **方法**：`POST /ai/upscale`
- **请求体（JSON）**：
  - `image`（string）：Base64 编码的源图
  - `model`（string）：目标图像模型 API 名称
  - `declared_blur_sigma`（number，可选）：官方建议取 `[0.0, 0.30, 0.35, 0.40, 0.45, 0.50]`
- **响应**：
  - `200 OK`（或 `201`）：默认 `application/zip`；若请求带 `Accept: application/json` 则返回 `image.ImageGenerationJsonResponse`
  - 已知错误码：`400`、`401`、`402`（Not enough Anlas）、`403`、`500`、`504`

## 第三方服务差异

- 兼容第三方服务可能缺少上述部分工具接口，或直接返回单张 PNG/WebP 裸字节而非 ZIP；`ImagePayloadDecoder` 统一支持 ZIP、JSON 与裸图解码。
