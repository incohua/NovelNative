# 路线图

只做 NovelAI 图像生成。先把基础体验做完整，再做进阶功能和打磨。
接口细节一律以官方 OpenAPI 为准。

## M0 仓库初始化 ✅

工程骨架（XcodeGen + NovelCore 包）、分层架构规范与常用命令（`Makefile`）。

## M1 文生图最小闭环

- 服务端：官方 / 自定义第三方（base URL + token），可切换
- 文生图：提示词、负面提示词、模型、尺寸、步数、引导系数、采样器、种子
- 结果：展示、保存到相册、分享
- 错误：token 无效、额度不足、网络失败都有明确提示

## M2 图库与历史

- 本地保存每次生成的图片和参数
- 浏览、删除、收藏
- 从历史一键回填参数重新生成

## M3 进阶生成

- 图生图、局部重绘
- Vibe Transfer、角色参考
- 多角色提示词
- 标签补全（suggest-tags）

## M4 打磨

- Director Tools（augment-image）
- 流式生成预览（generate-image-stream）
- Anlas 余额显示（仅官方服务）
- iPad 布局优化、英文本地化
