# 接口契约

每实现一个接口，在这里新建 `<接口名>.md`，内容包括：

- 来源：`https://image.novelai.net/docs/doc.json` 中对应的 path 与 schema，注明查阅日期
- 请求：方法、路径、请求体字段（只列实际用到的）
- 响应：成功时的格式（JSON / ZIP / 流），以及已知的错误状态码
- 第三方服务的差异（如有）

对应的 Swift 模型放在 `Packages/NovelCore/Sources/NovelCore/<功能>/`，样例放在 `Packages/NovelCore/Tests/NovelCoreTests/Fixtures/`。
