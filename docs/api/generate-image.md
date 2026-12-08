# 图像生成接口（Image Generation & Streaming）

- **来源**：`https://image.novelai.net/docs/doc.json`（path: `/ai/generate-image`、`/ai/generate-image-stream`；schema: `image.ImageGenerationRequest`、`image.RequestParameters`、`image.V4ConditionInput`、`image.ImageGenerationJsonResponse`），查阅日期：2026-12-01
- **兼容参考**：`Nya-Foundation/NekoAI-JS` 与 `caru-ini/novelai-sdk` 对 V3 / V4 / V4.5 / V5 的请求差异实践
- **V4+ 模型 ID 的来源**：官方 `doc.json` 只列到 V3；`nai-diffusion-4-*`、`-5-*` 以官网文档（docs.novelai.net/en/image/models、/image/effort）与社区 SDK 为准。
- **Furry 模式**：V4 及以上模型，在基础提示词（`input` 与 `v4_prompt.caption.base_caption`）最前拼 `fur dataset, `；不是独立模型 ID，由 `ImageGenerationParams.furryMode` 控制，仅请求构建时拼接。
- **Effort（Medium / High）**：仅 V5 Full；Medium 即 `nai-diffusion-5-full-medium`（含 `-inpainting`），固定 14 步、Euler Ancestral、Heavy UC，不接受自定义负面词与 Rescale。界面用开关表达，内部仍是两个模型 ID。

## 1. 同步生成（`POST /ai/generate-image`）

- **方法**：`POST /ai/generate-image`
- **鉴权**：`Authorization: Bearer <token>`
- **请求体（`ImageGenerationRequest`）**：
  - `input`（string）：正向提示词（拼接质量标签后的完整文本）
  - `model`（string）：模型 API ID，例如 `nai-diffusion-4-5-full`、`nai-diffusion-4-5-curated`、`nai-diffusion-5-full`、`nai-diffusion-5-full-medium`、`nai-diffusion-3`、`nai-diffusion-furry-3`（及其 `-inpainting` 变体）
  - `action`（string）：`"generate"` | `"img2img"` | `"infill"`
  - `parameters`（`RequestParameters`）：
    - 基础尺寸与采样：`width`、`height`、`n_samples`、`steps`、`scale`、`cfg_rescale`、`sampler`（如 `k_euler_ancestral`）、`noise_schedule`（`karras` / `exponential` / `polyexponential` / `native`）、`seed`、`params_version`（V3/V4/V4.5 为 `3`，V5 为 `4`）、`image_format`（`"png"` | `"webp"`）
    - 提示词与预设：`negative_prompt`、`qualityToggle`、`ucPreset`、`dynamic_thresholding`、`skip_cfg_above_sigma`（Variety+）、`sm` / `sm_dyn`（仅 V3）
    - Euler Ancestral 兼容：`deliberate_euler_ancestral_bug`（`false`）、`prefer_brownian`（`true`）
    - V4+ 结构化提示词：`v4_prompt`、`v4_negative_prompt`（类型均为 `V4ConditionInput`：`caption: { base_caption, char_captions: [{ char_caption, centers: [{ x, y }] }] }`, `use_coords`, `use_order`, `legacy_uc`）
    - 图生图 / 重绘：`image`（Base64）、`mask`（Base64）、`strength`、`noise`、`extra_noise_seed`、`add_original_image`、`img2img: { strength, color_correct }`
    - Vibe Transfer：`reference_image_multiple`、`reference_information_extracted_multiple`、`reference_strength_multiple`、`normalize_reference_strength_multiple`
    - 角色参考（Director/Precise Reference，与 Vibe 互斥）：`director_reference_images`、`director_reference_descriptions`、`director_reference_information_extracted`、`director_reference_strength_values`、`director_reference_secondary_strength_values`
- **响应格式**：
  - 默认 `Accept: application/zip`（或 `*/*`）：返回 `application/zip` 二进制压缩包，内含 `image_0.png` 等图片文件（`200` / `201`）
  - 若请求头传 `Accept: application/json`：返回 `ImageGenerationJsonResponse`：`{"images": [{"image": "<base64>", "index": 0, "seed": 123}]}`

## 2. 流式生成（`POST /ai/generate-image-stream`）

- **方法**：`POST /ai/generate-image-stream`
- **请求体**：同 `ImageGenerationRequest`，并在 `parameters.stream` 中设置 `"sse"`（或 `"msgpack"`）
- **响应（`200 OK`，`text/event-stream`）**：
  - 每帧为 SSE `data: <JSON>`：
    - `event_type`：`"intermediate"` | `"final"` | `"error"`
    - `samp_ix`（integer）：样本索引
    - `step_ix`（integer）：当前采样步数
    - `gen_id`（integer/string）：生成批次 ID
    - `sigma`（number，可选）：当前噪声 sigma
    - `image`（string，Base64）：中间预览图或最终成图
    - 错误帧携带 `message`（与可选 `statusCode`）

## 已知错误状态码

- `400`：请求参数非法
- `401`：Token 无效或已过期
- `402`：Anlas 额度不足（`Not enough Anlas`）
- `403`：订阅或权限受限
- `429`：请求过于频繁
- `500` / `504`：服务端错误或超时

## 第三方服务差异

- 不同兼容第三方服务在 `/ai/generate-image` 上可能返回 ZIP、`ImageGenerationJsonResponse` JSON 或单张裸 PNG/WebP 字节流；客户端解码入口通过 `ImagePayloadDecoder` 自动识别三种形态，不为特定第三方写分支。
