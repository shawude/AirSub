# 同频应用规范

Windows、Android、iOS 的应用内 Emoji 统一使用 Apple 风格。iPhone 和 iPad 使用系统自带的 Apple Emoji 和正文回退链，不打包或注册桌面位图字体。Windows 和 Android 使用项目固定版本的图稿。聊天、输入框、引用、搜索和收藏继承 `makeTheme` 的字体栈。Windows 自绘混排使用 `AppEmoji.fallback`，独立表情使用 `AppEmoji.family`。配对核对页保留同源高清图片和原有数字映射。

保持普通消息中的 Unicode 原文、肤色、变体选择符和连接序列完整。修改表情或文本渲染时，一并检查普通数字、组合表情、选字和复制。构建方法和 Apple 使用限制见 [Emoji 规范](docs/DEVELOPMENT.md#emoji-规范)。
