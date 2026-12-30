# 数据与隐私

[项目首页](../README.md) · [使用指南](USAGE.md) · [开发与构建](DEVELOPMENT.md)

同频在两台设备之间直接传输消息，不需要注册账号。连接使用 TLS，聊天记录在本机加密保存。**普通附件和续传文件保留原始格式。** 解锁设备后，用户仍能从应用或接收目录读取内容。

## 配对与网络

Windows 通过[系统网络连接状态接口](https://learn.microsoft.com/en-us/windows/win32/api/netioapi/nf-netioapi-getnetworkconnectivityhintforinterface)读取每张网卡的联网状态。应用不为选网额外访问外部站点，也不修改系统路由。系统状态可能有延迟，缺少状态时仍会参考本地地址和路由。

Android 首次进入只读取授权状态。点击相应按钮后才会请求[局域网访问](https://developer.android.com/privacy-and-security/local-network-permission)、相机或通知权限。查询相机列表不会开启相机。添加图片或文件使用系统选择器，应用不申请全盘读取权限。

iOS 引导只读取相机和通知状态。点「请求」后，同频按照 [Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy) 尝试触发本地网络授权。首次跳过时，可点「查找」开启附近发现。iOS 可能在实际发现或连接时才显示系统提示。同频在本机保存引导完成状态和查找偏好，不将其视为系统已授权的依据。

| 阶段 | 处理方式 | 使用时注意 |
| --- | --- | --- |
| 局域网发现 | Windows 和 Android 使用 UDP 47871 广播。三端通过系统 DNS-SD 发布 `_airsub._tcp` 服务，iOS 通过 Bonjour 解析地址后单播交换发现信息 | 服务实例使用随机名。同网设备可能看到主机名、地址、设备类型、待配对名称和证书指纹。已配对端使用通用名称，发现数据不含聊天、配对票据和密钥 |
| 扫码 | 二维码包含临时配对信息和出示方的证书指纹。扫码端核对指纹后提交一次性请求，出示方确认后配对 | 只扫自己设备显示的二维码，不转发截图 |
| 手动或列表配对 | 首次连接没有预存的证书指纹，双方分别核对六个表情。每一位数字固定对应一个表情，保留前导零和重复项，旧版可切回数字核对 | 表情或顺序不一致时拒绝。设备名称不能证明身份 |
| 重连 | 首次发起方核对保存的证书指纹，首次接收方验证随机挑战和配对凭据，认证后再同步资料 | 重装或重置设备后重新核对身份。只有选中对应设备才会继续其发送队列 |

会话通过 TCP 47871 建立，最低协议版本为 TLS 1.2。具体实现见[发现与配对](../lib/src/network/discovery.dart)、[连接](../lib/src/network/lan_link.dart)和[会话状态](../lib/src/network/session.dart)。

## 哪些内容保存在本机

| 数据 | 保存方式 |
| --- | --- |
| 聊天正文、文件路径、草稿、收藏、个人资料、回执 | Sembast 记录用 AES-256-GCM 加密。文件头和记录长度等格式信息仍可见 |
| 设备身份和配对信息 | 分开加密，按用途验证，保存在应用数据目录 |
| 普通附件 | Windows 收件目录在系统「下载」下的 `AirSub` 文件夹。Android 和 iOS 使用应用内目录。普通附件及断点不经过聊天库的记录加密 |
| 续传进度 | 有效期最多 24 小时，过期后在启动或重试时清理。主动取消会丢弃进度 |
| 阅后附件 | 待发与已接收的私密副本在应用内加密保存。播放视频时会创建临时播放文件，结束后清理，异常退出后下次启动检查遗留内容 |
| 系统通知 | 普通消息默认隐藏正文和文件名，打开预览后可能显示在通知中心。阅后消息始终隐藏正文 |
| 系统日志 | 在应用数据目录的 `diagnostics/` 中以 UTF-8 明文 `.log` 文件保存。按 UTC 保留最近 3 个自然日，每日最多 256 KiB。超出上限优先移除较早的记录 |
| Windows 运行缓存 | 单文件启动器将运行依赖解到 `%LOCALAPPDATA%\AirSub\runtime\` 下独立的构建目录。缓存标记仅包含构建标识、包内相对文件名和摘要，修改时间用于选择最近使用的构建 |
| 系统剪贴板 | 同频的「剪贴板」页面来自会话中的普通文字。用户主动复制到系统剪贴板后，由系统管理那份内容 |

实现可查阅[本机密钥](../lib/src/data/local_vault.dart)、[历史库](../lib/src/data/protected_database.dart)、[私密载荷](../lib/src/data/private_payload.dart)和[回执管理](../lib/src/session/ephemeral.dart)。每条加密记录使用随机生成的 96 位 nonce 和 128 位认证标签。阅后大文件按 128 KiB 分块，认证信息包含消息编号、总长度和块位置。

## 密钥与恢复

每次安装在本机生成随机数据密钥。`vault.key` 保存封装后的密钥，应用启动时自动解锁。解锁失败时保留原文件，不会用新密钥覆盖旧数据。

| 平台 | 系统保护方式 | 本机实现 |
| --- | --- | --- |
| Windows | 当前用户范围的 [DPAPI](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata) | [key_protection.cpp](../windows/runner/key_protection.cpp) |
| Android | 使用应用私有的 [Android Keystore](https://developer.android.com/privacy-and-security/keystore)，关闭应用备份并配置迁移排除 | [DeviceKey.kt](../android/app/src/main/kotlin/dev/airsub/airsub/DeviceKey.kt) · [备份规则](../android/app/src/main/res/xml/airsub_data_extraction.xml) |
| iOS | [Keychain](https://developer.apple.com/documentation/security/ksecattraccessibleafterfirstunlockthisdeviceonly) 保存首次解锁后可用、不可同步的设备专属密钥。应用数据目录排除备份 | [DeviceKey.swift](../ios/Runner/DeviceKey.swift) · [AirSubStore.swift](../ios/Runner/AirSubStore.swift) |

只复制数据库无法保证恢复。系统重置、卸载、清除应用数据或更换签名身份可能使原密钥不可用。需要保留的附件请提前另存。常规构建会在验证迁移成功后移除旧库。仅供旧版试用迁移的 `AIRSUB_TRIAL_RESET_BEFORE_MS` 不应出现在常规发布参数中。

## 删除的范围

- **Windows 旧运行缓存**在单文件 EXE 成功启动后自动清理，保留当前及最近另一个构建。占用中或不能确认归属的内容会保留。启动器不对上级应用数据目录执行清理。详见[运行缓存](USAGE.md#windows-运行缓存)。
- **清空系统日志**仅删除本机运行记录。定期清空本机数据也会清理系统日志。用户另存的 ZIP 由用户自行管理。
- **单条或批量删除**默认只影响本机。勾选「同时为对方删除」才会通知另一端，离线时等待重连。删除普通消息不会一并删除已下载的普通文件。
- **清空剪贴板**会删除当前会话本机的普通文字记录，包含其中已收藏的文字。不会清空系统剪贴板、对方记录或确认期间新到的消息。
- **定期清空**默认关闭。启用后按设定周期清空本机全部会话、待发项、草稿、收藏、回执、阅后副本、续传进度和移动端应用内普通附件。保留配对、昵称、头像和偏好。执行时有传输或编辑操作会延后，关机期间到期则下次启动补清。详见[清理逻辑](../lib/src/session/retention.dart)。
- **阅后即焚**从接收人打开时开始计时，双方移除整条消息。用户已复制的内容、源文件、公共下载目录、手动导出和外部备份不会被追溯删除。文件删除与数据库压缩无法保证存储介质上的内容不可恢复。

## 后台与屏幕可见性

- Windows 窗口与轻量托盘使用同一个历史库，交接前关闭原监听和数据库。后台收信不发已读回执。应用通过当前用户下的 `AirSub.TongPin` 标识发送系统通知，不修改其他应用的通知设置，也不自动添加开机启动项。
- Android 后台保持连接由用户选择，开启后会显示常驻通知。大文件传输期间有单独的进度通知和限时 CPU 唤醒锁。系统[休眠与后台限制](https://developer.android.com/training/monitoring-device-state/doze-standby)仍可能中断连接。
- iOS 只在应用实际收到消息时发本地通知。系统挂起期间不保证收信。应用离开前台时遮挡窗口快照，检测到录屏或镜像后拒绝展开阅后消息并收起已显示的私密内容。iOS 无法阻止普通截图或外部拍摄，详见 [Apple 屏幕捕获说明](https://developer.apple.com/library/archive/qa/qa1970/_index.html)。
- 手机端的动态高光默认关闭，仅在用户启用且满足显示条件后采样，不保存运动数据。扫码只处理同频的配对信息，不会打开其他二维码中的网址。

## 提交问题时

系统日志记录时间、事件、结果、级别、应用或托盘进程，以及必要的系统错误码、数量和耗时。Windows 版在导出日志前会查询本程序的防火墙规则状态。日志不写入消息正文、附件内容、文件名或路径、设备名、网络地址、配对码、密钥、异常原文或调用栈。

[导出日志](USAGE.md#导出系统日志)会向 ZIP 加入应用版本、系统平台、处理器架构和统计清单。应用不会自动上传或发给对端。保存完成、取消或失败时会清理临时压缩包，异常中断后会在下次启动时尝试清理。ZIP 没有密码保护，事件时间和操作类型可能反映使用习惯，请只发给可信的接收方。

请使用示例消息和测试文件复现问题。分享日志和截图前遮住真实设备名、IP、消息正文、文件路径和配对二维码。不要上传历史库、密钥、签名材料或完整的应用数据目录。
