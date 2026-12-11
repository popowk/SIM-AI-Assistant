# SIM AI Assistant

SIM AI Assistant 是一套运行于 Apple Silicon Mac 与 Android 手机的 AI 电话接待软件，配合实体 SIM 卡使用，支持 GPT 在线接待和本地离线接待。

<p align="center">
  <img src="Docs/dashboard.webp" width="600" alt="SIM AI Assistant macOS 主界面" />
</p>

## 功能介绍

| 功能 | 描述 |
| --- | --- |
| 双连接模式 | 支持 USB ADB 有线连接及 Shizuku + Wi-Fi 局域网连接，两种模式独立选择；Shizuku 模式自动发现、自动检测手机授权；支持手机直接无线配对，旧版可手动通过 ADB 导入信任。 |
| 电话自动接待 | 实时监听来电、接通及挂机状态；语音和音频通道就绪后自动接听，支持手动接听与挂断。黑名单、仅白名单和定时接待统一设置，不自动拒接。 |
| 来电记录 | 可选本机记录已观察到的来电、号码、接通结果和备注，与录音共用入口，不依赖录音。 |
| GPT 语音接待 | 通过内置 ChatGPT 官方 Voice 网页建立双向电话语音，支持接待提示词保存与复制。 |
| 本地离线接待 | 使用本地中文语音识别和 macOS 系统语音完成常见来意识别及接待，可独立运行，也可作为 GPT 的备用接待。 |
| 可编辑话术 | 支持编辑并保存八条本地普通接待话术及 GPT 接待提示词；保存本地话术时明确授权播报，敏感信息提醒保持固定。 |
| 音频路由与恢复 | 双向 16 kHz PCM 语音传输、BlackHole 虚拟声卡路由、音频健康检测及异常恢复。 |
| 静默自动挂机 | 本地接待可配置 1–5 秒；GPT 首次有效回复后至少连续静默 15 秒才允许挂机，音频异常及回复期间不计时。 |
| 发送短信 | Mac 手动确认号码与内容后通过已授权 USB ADB 或 Shizuku Wi-Fi 提交短信，使用手机默认短信 SIM 卡。 |
| 通话录音与转写 | 独立授权后保存双向音频和本地识别文字；不会自动插播录音告知。GPT 模式目前仅转写来电者文字。 |
| Webhook | 同一地址输入自动识别飞书/Lark 或企业微信，支持已授权的通话文字推送（含可获取的来电号码）及新短信通知；可通过 USB ADB、已信任的 Shizuku Wi-Fi 或手机端配置。内部设置、存储及同步模型使用通用 Webhook 命名，并保留旧配置兼容。 |
| 独立模型下载 | 本地识别模型按需手动下载、校验与缓存，不将模型权重重复打包进安装包。 |
| 连接与后台维护 | 支持连接检测、USB ADB 自动重连、Shizuku 服务状态检测、Android 监听与后台运行管理。菜单栏显示状态，可选 Webhook 运行异常通知。 |
| 应用更新 | 默认自动检查正式版，可选测试版、国内代理及空闲自动安装；手动 Mac 更新不要求手机在线；SHA-256 校验和增量安装，保留完整 ZIP 下载备用。 |
| 安装及诊断 | 支持内置 Companion APK 的安装与升级、音频自检、Mac 日志及经 ADB 或已信任 Wi-Fi 获取手机诊断、默认自动清理 7 天前的 Mac 应用日志及诊断包导出。 |
| 安全连接 | Shizuku Wi-Fi 使用证书指纹验证与 TLS 加密，配对信息保存于 Mac 钥匙串，支持撤销配对。 |

## 下载与维护

- 正式版：[官方下载](https://github.com/popowk/SIM-AI-Assistant/releases/tag/stable-latest) · [国内代理](https://git.wksite.cn/popowk/SIM-AI-Assistant/releases/tag/stable-latest)
- 测试版：[官方下载](https://github.com/popowk/SIM-AI-Assistant/releases/tag/dev-latest) · [国内代理](https://git.wksite.cn/popowk/SIM-AI-Assistant/releases/tag/dev-latest)
- [维护与验收](Docs/MAINTENANCE.md)
- [第三方声明](THIRD_PARTY_NOTICES.md)

## 目录结构

| 目录 | 用途 |
| --- | --- |
| Sources/SIMAIAssistant | macOS 应用、连接及接待控制 |
| Sources/SIMAICore | 可独立测试的协议与业务规则 |
| AndroidCompanion | Android 伴侣及共享应用 Logo |
| AudioProbe | Android 电话音频 Helper |
| LocalReception | 本地识别程序 |
| Resources | macOS 应用元数据 |
| Scripts | 构建、签名、发行和维护 |
| Tests | 核心自动化测试 |
| Docs | 维护与真机验收文档 |

## 运行环境

- Mac：Apple Silicon，macOS 13 或以上；GPT 模式需要 BlackHole 2ch / 16ch 和可用的 ChatGPT Voice 会话。
- Android：电话音频功能面向 Android 13 或以上，需安装 SIM AI Companion 并授予相应权限。
- Shizuku Wi-Fi：手机端启动并授权 Shizuku，Mac 与手机位于同一局域网；手机重启后可能需要重新启动 Shizuku。
- Mac 发行包尚未经过 Apple Developer ID 签名与公证；Shizuku 双向通话音频、系统后台行为及官方 Voice 兼容性需按实际设备验证；Mac 单次 PCM 会话上限为 600 秒，Android 音频助手及 TLS 中继分别保留 10、15 秒保护余量。Wi-Fi 长通话需同时更新手机 APK。
