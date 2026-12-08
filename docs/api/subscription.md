# 用户订阅与 Anlas 余额接口（Subscription）

- **来源**：`https://image.novelai.net/docs/doc.json`（path: `/user/subscription`，schema: `user.SubscriptionResponse`、`user.SubscriptionPerks`、`user.TrainingStepsLeft`、`usagelimit.Status`），查阅日期：2026-12-01
- **连通性实测**：2026-12-01 对 `https://image.novelai.net/user/subscription` 发无鉴权 GET 请求返回 `401`，确认与图像生成同域可用

## 请求

- **方法**：`GET`
- **路径**：`/user/subscription`
- **鉴权**：`Authorization: Bearer <token>`

## 响应（`200 OK`，`application/json`）

实际用到的关键字段：

- `tier`（integer）：订阅等级（`0` Free / `1` Tablet / `2` Scroll / `3` Opus）
- `active`（boolean）：订阅是否生效中
- `expiresAt`（integer）：到期时间戳（Unix 秒）
- `isGracePeriod`（boolean）
- `perks`（`SubscriptionPerks`）：
  - `maxPriorityActions`、`startPriority`、`contextTokens`、`unlimitedMaxPriority`、`moduleTrainingSteps`
- `trainingStepsLeft`（`TrainingStepsLeft`）：
  - `fixedTrainingStepsLeft`（integer）：周期赠送的 Anlas
  - `purchasedTrainingSteps`（integer）：额外购买的 Anlas
  - 两者之和即用户当前总可用 Anlas 余额
- `usage`（`usagelimit.Status`，可选）：
  - `isNegative`、`percent`（0–100+）、`purchasedPercent`（0–400）、`timeUntilNextPercent`（秒）

## 已知错误状态码

- `401`：Unauthorized
- `500`：Internal Server Error（`utils.JsonError`）

## 第三方服务差异

- `/user/subscription` 属于 NovelAI 官方账户体系能力，第三方兼容服务通常不提供该接口或返回 `404`/`501`。按照规范，调用失败时界面隐藏订阅/Anlas 卡片，不作为错误弹窗打断用户。
