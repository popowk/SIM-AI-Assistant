# SIM AI Assistant 真机验收

验收对象：当前 Mac 和 Companion 发行版本；测试时记录实际版本。GitHub Actions 构建与单元测试不替代真机验收。测试使用本人有权操作的电话，并遵守录音/转发授权要求。记录版本、传输方式、引擎、结果、诊断包；不要在问题报告中附号码、录音、短信或凭据。

## 必测矩阵

| 项目 | USB 本地 | Wi-Fi 本地 | USB GPT | Wi-Fi GPT |
|---|---|---|---|---|
| 自动接听、双向对话、对方挂机 | 待实测 | 待实测 | 待实测 | 待实测 |
| Mac 手动接听、停止接待 | 待实测 | 待实测 | 待实测 | 待实测 |
| 静默 1、3、5 秒及关闭 | 待实测 | 待实测 | 待实测 | 待实测 |
| 同一自动接听通话短暂断线后恢复 | 待实测 | 待实测 | 待实测 | 待实测 |
| 断线中对方挂机，再次来电不得串话 | 待实测 | 待实测 | 待实测 | 待实测 |
| 断线中手动停止、撤销录音授权 | 待实测 | 待实测 | 待实测 | 待实测 |
| 双向录音、文字复核与 Webhook 推送 | 待实测 | 待实测 | 待实测 | 待实测 |

## 操作与预期

1. 安装同批 Mac 和 APK，检查已授权设备、Shizuku 音频服务、ADB 连接；冷启动、手机锁屏、Mac 休眠唤醒各做一次。记录启动耗时，不以绑定超时配置作为实测耗时。
2. 用另一部电话测试来电，先确认接待引擎已就绪。分别说话、停顿、听取回复，确认双方实际听到声音。GPT 验证虚拟输入及隔离输出，不允许无关桌面音频进入电话。
3. 自动接听后短暂中断 USB 或 Wi-Fi，再恢复。要求原 session 和 OFFHOOK 序号保持一致、无重复接听、恢复后继续对话，最多两次重连；GPT 仅隔离输出且原回传已启用的自动接待具备重连资格。恢复失败应停止音频，不切换到另一通电话。
4. 分别在断线时挂断、拨打下一通、停止接待、撤销录音授权。不得恢复已结束或非原会话的音频；停止或撤销后不得继续录音转发。
5. 检查 caller.wav、assistant.wav、mixed.wav、transcript.txt、recording-info.json。原始录音不得凭空补音；混合录音间隔仅为估算。查看协议版本、序号、手机音轨确认、重连次数与混合时长。手机音轨确认不是远端实际听到的证明；最后确认值可能缺少挂机前尾帧。
6. 检查旧 Wi-Fi APK 的 V1/V2 兼容；旧 APK 不支持 USB 原通话校验时不得降级恢复。测试 10 分钟上限、Mac 异常退出的应急录音、录音保留期限（默认永久，启用后只移入废纸篓）。
7. 导出诊断包，核对包含手机匿名日志与 Mac 音频统计，不包含通话内容、号码、短信、Webhook 密钥或凭据。清空日志时不删除录音。
8. 核对所有测试结果，失败项保留诊断包后再修复；未实测不得标记通过。

## 仍需现场验证

- vivo Android 13 的锁屏接听及 USB 重连后 shell Helper 生命周期、回环状态端点和 AudioTrack。
- GPT Voice 重建是否恢复真实双向语音，以及系统声音设备是否在挂机后恢复。
- 网络/USB 中断期间漏录、录音首尾和两路对齐精度；未确认帧不是确定丢失。
- Shizuku 冷启动及长时间运行稳定性。所有测试应以实际设备结果为准。

## 代码收尾审查

- 已检查 Mac 应用 Swift 源文件中的废弃诊断入口、旧启动预热、监听设置和测试音按钮引用；删除确认不可达的 Mac 包装层及其状态变量，不改变 Android Helper 独立诊断命令、常用诊断中心、录音授权、恢复系统音频和现有偏好。
- 编译及单元测试通过后再发布；真实电话的语音质量、Shizuku 启动耗时、USB/Wi-Fi 断线恢复仍需设备实测。

## v0.4.77 音频质量诊断

- Shizuku 绑定、自动接听和 PCM 帧协议保持原样。手机 APK 保持 0.3.43。
- 诊断日志 CALL_RECORDING_QUALITY 仅包含授权录音/转写流程的匿名数字统计；录音 metadata schema 3 加入最后保存帧与本机音频结束的间隔，不能将该值视作实际漏录量。原始 WAV 不补造未采集的语音。
- LOCAL_REPLY_TIMING 记录最后进入 ASR 的明显电平帧到识别端点，以及识别端点到首个可听电平回复帧成功写入 Mac 套接字的时间；不是精确的语义 VAD，也不证明对方听见。LOCAL_TTS_PREPARED 是固定话术预生成耗时。
- AUDIO_END_PHONE_IDLE_CONFIRMED 表示原 OFFHOOK 后确实收到紧邻的 IDLE 事件；AUDIO_END_PHONE_STILL_CONNECTED 表示结束后仍观察到同一 OFFHOOK 状态；无法确认时 AUDIO_END_UNVERIFIED。仅影响日志，不改变挂机策略。
- 新版需要真机复测，尤其是录音首尾和连续通话。所有计时以观测事件为准，不等于硬件实际时刻。

## v0.4.78 应用内增量更新

- 旧版手工安装一次 v0.4.78，后续点击主界面「检查更新」。只允许更高 build；通话或安装 APK、模型下载、诊断导出和录音收尾期间不安装。
- 从固定 GitHub 发行页下载清单和变化的 SHA-256 内容文件，复用本机哈希相同文件，在同一磁盘重组完整 App 并校验原有签名。发布时 CI 也重组验证。保留完整 ZIP 下载作为备用。
- 当前是 ad-hoc 测试签名，不是 Apple Developer ID 或独立签名的更新清单；发布仓库及 HTTPS 是信任基础。App 必须在可写位置且未被 AppTranslocation 隔离。
- 替换前先退出程序；旧 App 保留于旁边隐藏的 .SIMAI-update-* 目录中。移动失败或 open 返回失败时尝试恢复。无法保证识别所有启动后的崩溃，保留旧版供人工恢复。
- 更新不会写入用户应用支持目录、录音、模型、钥匙串或手机 APK。测试更新期间新来电、下载中断、哈希错误、旧版本清单、错误路径和正常重启。真机安装尚需验证。

## v0.4.79 飞书配置无线同步

- 使用现有 Companion /sms/config 接口；保留 APK v0.3.43，官方 Shizuku 不变。选 Wi-Fi 时通过证书 pin + token TLS POST JSON，仅同步用户已保存的配置，不自动切换到 ADB，不上传日志中的密钥。
- 仅当 HTTP 200、ok/configured=true、enabled 与请求一致且短信权限字段有效时报告成功；不代表实际飞书消息已送达。无权限显示提示，不自动授予权限。
- 覆盖安装后若仍是原信任手机，最多等待 120 秒内的下一次空闲 Wi-Fi 状态快照，执行一次恢复。重新配对或清除数据后需用户确认再同步。测试启用、关闭、修改地址与密钥、无短信权限、未授权、断网和恢复；确保日志没有凭证。
- 真机验证待完成；不改变短信转发内容或录音授权规则。

- Also log adjacent OFFHOOK → IDLE phone event duration and its difference from final PCM stream frame durations, only when the original session and both sequence-stamped phone events are available. This is a timing comparison, not a measured missing-audio count. Deferred Feishu restore expiry is enforced even if the phone stays disconnected.

## v0.4.80 更新检查稳定性

- 用户已确认 v0.4.79 增量安装成功，首次检查未发现、第二次发现。现有 rolling manifest/CDN 路径可能返回旧内容，具体原因未有当次 HTTP 日志可证实。
- 更新检查使用 ephemeral 会话、随机查询参数与 no-cache 请求；优先通过官方 release API 发现按 build 命名的已上传清单，三次有界重查，禁止降级。旧发行仍可通过 rolling manifest 检查。
- 发行仍保留旧客户端使用的固定清单，新增按 build 命名的清单，在 payload 验证后发布。更新前继续校验完整 App 和每个文件哈希。
- 同时存在多通电话的存档收尾任务时，任何未结束的任务都阻止 App 更新；状态未同步但音频仍运行时保留停止接待入口。
- 需要实测 v0.4.80 至后续版本的首次发现、无更新、发布中断，以及连续来电时的更新保护。

- 手动恢复上一轮进程留下的本机应急录音：通话记录中仅在发现旧检查点时显示恢复菜单，明确确认必要授权后才合并每路连续且严格校验的 PCM WAV 片段。禁止跨路猜测对齐、不生成混合轨、不自动识别/转发，原始应急目录保留。已完成档案不覆盖，当前进程产生的检查点不恢复；需要真机强制退出后验证。

## v0.4.81 GPT 与断线恢复边界

- 当前通话人工停止接待：取消本次自动恢复、自动挂机和待启动 Voice，不关闭后续自动接听偏好，不发送手机挂断请求。迟到的 PCM ready/恢复与 Voice 捕获回调不得重启接待；下一次真实来电或 IDLE 重置。已提交至手机的挂机请求无法撤回。
- GPT 切换本地备用引擎后，已确认的自动接听归属与会话/序号校验不变，可在相同受保护连接上尝试剩余断线恢复次数。手动接听不扩大恢复资格。回传开启遇到连接竞态必须报告失败，关闭在断线期间仍有效。
- Mac 唤醒时不拆除活跃/启动中的 PCM 所需状态桥接；结束后继续原状态轮询。USB 恢复耗时包含旧连接释放时间。保持官方 Shizuku、Android APK、PCM 协议与自动挂机秒数不变。
- 真机验证仍需检查：GPT 双向输出、Voice 恢复、切换本地后断线、恢复途中人工停止、Mac 睡眠唤醒、锁屏连续来电。代码审查不能证明硬件稳定性。

## v0.4.82 长时间值守维护

- 飞书通话文字 outbox 在发送前持久化发送标记；已确认和结果未知的消息不自动重复提交，清除其正文，仅保留短期状态。明确失败采用有上限退避，每轮最多四次网络请求，队列上限 256 条，旧记录 24 小时过期。无法保证服务器端 exactly-once；超时或异常退出期间可能已送达，需人工核对飞书，不能盲目重试。仅影响既有授权通话文字队列，不改变短信或录音授权。
- 后台队列处理与更新替换互斥。更新备份新增 owner.json 标记，只处理属于当前安装路径、版本匹配、已完成的标记备份；保留最近两份及七天内备份，较旧移入废纸篓。旧版本未标记备份和异常中断目录不自动清理。
- 需真机验证发送超时、重复入队、机器人拒绝、离线恢复、应用退出及多轮升级后的备份保留。无硬件长时间资源数据，不宣称已完成耐久性测试。

## v0.4.83 WebKit 长期值守收尾

- 麦克风/输出验证继续按原周期检查，但相同结果不重复更新状态或写诊断日志。请求标识防止过期异步回调重新认证音频；单次检查卡住超过 8 秒时撤销对应就绪状态并重试，原回调不得覆盖新结果。导航/释放/进程终止使旧检查失效。
- 自动接待结束后保留健康预加载页。若空闲 8 秒后原自动接待网页仍在使用麦克风（包括 muted），且没有手动打开网页或新来电，则释放页面并按原设置预加载；保持登录数据。不主动清理手动页面，不影响通话中音频。
- 退出时移除唤醒观察者，已排队的状态定时任务在关闭后不再启动。测试网页挂起、导航、退出、连续来电和挂机后采集停止；尚无真机内存/CPU长期数据，不声称已证实资源泄漏解决。

## v0.4.84 发布与界面精简

- 发行端仅上传缺失或 SHA-256/长度/状态不一致的资源；相同内容保留原有 GitHub asset ID。上传后最多三次确认所有文件摘要，再发布按 build 命名与兼容旧版的清单。缺失摘要不得仅依据长度复用。旧客户端仍使用原始文件，不改变更新协议，不保证每次更新下载字节进一步下降。
- 接待设置合并待审核提示；测试 Voice 移入更多菜单，通话时仅保留通话区的停止接待入口；诊断帧计数仅在诊断展开时显示；精简飞书和高级维护的重复说明。保留授权、手动维护和恢复入口；通话中禁止修改本地话术。
- 官方 Shizuku 和 APK 不变。CI 构建及发布后需确认摘要复用、首次检查更新、界面可达性；真实长时间值守资源测试仍需现场数据。

## v0.4.85 / Companion v0.3.44 双平台 Webhook

- Mac 与 Companion 使用单一地址输入，识别官方飞书/Lark、企业微信机器人 HTTPS 地址。仅飞书显示可选签名密钥；保存企微时清除旧签名。保留既有私有存储键和授权控制。
- Mac 通话文字队列仍按原目标地址隔离，切换机器人不得将待发旧消息重定向。企微按 errcode=0 确认，单条文本 UTF-8 上限 2048 字节，过长内容截断并标识，不改变本机原始录音或文字。短信转发沿用设备授权与开关。
- ADB 同步企微要求 Android build 49；Shizuku TLS 同步沿用已认证配置接口，旧 APK 拒绝新地址时提示更新。测试两平台保存、旧配置迁移、签名、拒绝非官方 URL、Unicode 字节上限、切换地址、USB 与 Wi-Fi 同步，以及旧 APK 拒绝新地址。真机和机器人实际投递尚待验证。

## v0.4.87 遗留代码清理

- 删除无调用的手动重连包装、旧启动时音频设备快照及恢复包装、已无调用的旧版 guarded hangup 包装；保留活跃通话状态恢复、路由器恢复入口、手动挂断、旧配置兼容与权限控制。
- 移除仅对历史提交生效的一次性发布恢复 CI 任务和已不存在的两个旧分支例外。保留构建、增量发布、校验和合并分支安全清理。
- 回归验收：USB/Wi-Fi 自动重连、手动挂断、恢复系统声音、两平台机器人测试、检查更新；未取得设备数据不标记通过。

## v0.4.91 内部命名及控制器拆分

- 将 Webhook 设置模型移入 SIMAICore，供桌面 UI、Keychain、USB ADB 和 Shizuku Wi-Fi 共用；将 225 行 Webhook 队列与配置编排从 AssistantModel 拆到 AssistantModel+Webhook.swift。
- 将旧 Feishu 专属类型替换为通用 WebhookSettings、WebhookStore、WebhookWiFiConfiguration、WebhookWiFiSyncOutcome 和 ADBWebhookConfigResult。旧 Swift 类型别名保留以便源码兼容。
- 不迁移 Keychain：仍读取 `com.simai.assistant.feishu-sms` / `desktop-webhook-settings`；不修改 Codable 字段 `webhook`、`signingSecret`、`enabled`；不修改无线 `/sms/config` 字段 `webhook`、`secret`、`enabled`；不修改手机私有暂存文件名 `simai-feishu-sync.json` 或历史 `FEISHU_*` 诊断代码。
- 验收：旧 Keychain JSON 可被新模型解码；新模型编码字段与旧版一致；旧 Wi-Fi 类型别名与新类型编码字节一致；USB ADB 与 Shizuku Wi-Fi 两种同步均可确认；通话队列和短信授权不变。

## v0.4.92 诊断控制器拆分

- 将手机诊断读取、Mac 日志预览与清理、诊断 ZIP 导出从 AssistantModel 拆到 AssistantModel+Diagnostics.swift。保持诊断读取的传输选择规则：选择 Shizuku Wi-Fi 时不回退 USB；ZIP 仍在 utility 任务执行，busy 状态保持到导出结束。
- 仅调整同一模块内的访问级别，使扩展访问共享的日志存储、诊断状态和桥接快照；不改变诊断格式、脱敏规则、清理保留期、文件路径、录音或电话流程。
- 验收：Mac/手机诊断预览、Wi-Fi 与 ADB 采集、全量/按天日志清理、诊断 ZIP 导出、活动通话时阻止诊断、更新期间互斥。

## v0.4.93 录音维护拆分

- 将应急录音恢复、录音保留天数设置、到期录音移入废纸篓及本地录音目录入口拆到 AssistantModel+RecordingMaintenance.swift。
- 继续保持原有空闲状态检查、通话/录音 finalization 互斥、应急恢复截止时间、目录权限 0700、异步文件操作和日志事件；未更改录音授权、录音内容、转写或 Webhook 发送行为。
- 验收：保留天数归一化、到期文件移动、失败计数、应急录音恢复、活动通话阻止维护、目录访问权限。

## v0.4.94 Android Companion 管理拆分

- 将 ADB 手动选择/重置、自检、APK 元数据与签名状态读取、伴侣版本查询、权限页打开、APK 覆盖安装及显式确认后的重装拆到 AssistantModel+AndroidCompanion.swift。
- 保留 ADB 扫描代次保护、断开/重连桥接顺序、用户选择路径的本地持久化、APK 签名警告、安装互斥、Webhook 重装后恢复策略和手机端数据保护。
- 底层 ADB 命令实现仍留在 AndroidADB.swift；本次只拆桌面端协调，不修改 Android Companion、ADB 协议、自动接听或音频链路。
- 验收：自动/手动 ADB 路径、设备扫描、已安装版本读取、签名提示、权限页打开、覆盖安装、显式确认重装、安装后桥接恢复。

## v0.4.95 ADB 连接管理拆分

- 将 ADB 自动扫描调度、自动同步开关、桥接关闭/重试重置、连接健康诊断、手机监视唤醒调度和桥接失败退避策略拆到 AssistantModel+ADBConnection.swift。
- 事件快照解码、电话状态机和实时桥接轮询仍留在 AssistantModel，避免将通话事件顺序和音频会话状态跨模块拆散。
- 保留扫描代次保护、启动宽限期、离线重连、失败退避、日志限频及桥接 generation 取消机制；不改变 Android 端协议、接听/挂机和音频数据通道。
- 验收：ADB 自动扫描、USB/无线桥接切换、健康诊断、离线重连、失败退避、手机监视唤醒及活动通话互斥。

## v0.4.96 应用更新协调拆分

- 将应用更新的空闲互斥判定、更新触发/失败提示、增量包准备后的二次空闲校验、安装进程交接和旧版本备份清理调度拆到 AssistantModel+AppUpdates.swift。
- 增量下载、SHA-256 校验、签名校验、应用包替换/失败回滚仍由 IncrementalAppUpdater 负责；备份识别、保留期限和移入废纸篓仍由 UpdateBackupMaintenance 负责。
- 保留来电/通话/Voice/录音收尾/诊断/Webhook/ADB 安装等互斥条件；备份只在 IDLE 且无活动 Voice 时检查，仍按每日调度并只清理明确标记且满足保留策略的备份。
- 修复 Webhook 兼容性测试对 JSON 原始字节顺序的错误假设，改为比较解码后的字段和值，不改变线上协议或生产逻辑。
- 验收：最新版本/无更新提示、下载与签名失败提示、下载期间出现来电时阻止安装、安装助手交接、更新失败回滚、备份保留策略、Webhook 新旧别名字段等价。

## v0.4.97 GPT Voice 音频路由拆分

- 将 GPT Voice 独立输出开关、自动路由开关、BlackHole 2ch 输入准备、BlackHole 16ch 输出准备、物理输出安全检查、路由恢复、电话下行到 GPT 输入路由及 GPT 回复监听控制拆到 AssistantModel+VoiceRouting.swift。
- 保留 AutoVoiceInputRouter / AutoVoiceOutputRouter 原实现、当前设备选择保护、用户手动切换检测、独立输出隔离、真实物理扬声器检查、通话中切换限制及失败时保持电话回传关闭。
- 只移动桌面端协调代码并调整同模块访问级别；不改变 PhoneAudioStream PCM 格式、ADB/Shizuku 传输、自动接听/挂机状态机或录音授权。
- 验收：BlackHole 2ch 输入准备、16ch 输出准备、独立输出模式不改系统扬声器、传统模式安全提示、GPT 回复监听开关、用户手动改设备后的恢复保护、通话中禁止切换。

## 电话状态机回归测试

- 新增 AutoCallStateMachineTests，覆盖未启用自动接待时不得接听/启动音频、同一来电只请求一次接听、OFFHOOK 只启动一次音频、IDLE 仅在音频确已启动时停止、未进入 OFFHOOK 的来电结束不误发 stop、外部受保护接听命令与后续 OFFHOOK 衔接、reset 清理状态及未知状态不触发动作。
- 本次只增加 SIMAICore 单元测试，不修改自动接听、人工接听、挂机或 PCM 传输实现；若测试发现状态机行为不符预期，再单独评估产品逻辑变更。

## v0.4.98 自动挂机安全策略

- 将自动挂机的资格判定提取为 SIMAICore 的 AutomaticHangupPolicy，并由桌面端 requestAutomaticHangup 在发出任何终止请求前统一调用。
- 仅当自动接听已获 Android 确认、当前仍为 OFFHOOK、当前桥接会话与自动接听会话一致、OFFHOOK 序号有效、用户未停止接待且没有正在执行/已执行的挂机请求时才允许触发。
- 人工接听、未确认自动接听、用户主动停止、非 OFFHOOK、无效序号、会话缺失/变化、重复请求均拒绝自动挂机；Android 端原有 session/sequence 二次校验保持不变。
- 新增 AutomaticHangupPolicyTests 覆盖全部准入与拒绝条件；不改变 Android API、ADB/Shizuku 挂机请求载荷或手动挂断行为。

## v0.4.99 人工接听识别策略

- 为 ManualPickupPolicy 增加回归测试：只有启用接待、该来电已启动对应 Voice、尚未确认自动接听、同一 ring session 紧随其后的 OFFHOOK 事件才允许识别为人工接听。
- 补上 ringSequence < Int.max 溢出保护，避免异常/损坏序号在计算 ringSequence + 1 时触发整数溢出。
- 不授予人工接听自动挂机权限；自动挂机仍须通过 AutomaticHangupPolicy 的自动接听确认、OFFHOOK、会话匹配和一次性请求检查。

## v0.3.45 / Mac v0.5.0 — Shizuku Wi-Fi APK 更新

- Mac 选择 Shizuku Wi-Fi 且已通过证书 pin + 私有 token 验证后，现有“安装 / 更新 APK”入口直接走 TLS `/app/version` 与 `/app/update`；USB ADB 模式继续使用原安装流程，Wi-Fi 失败不静默切换到 ADB。
- 首次启用需要先通过 USB ADB 安装一次 v0.3.45（Build 50）；此前版本没有 APK 更新端点。之后可在已启动且已授权的官方 Shizuku Wi-Fi 通道上更新，无需电脑端 `adb pair`。
- 手机仅接受已认证 TLS 请求；上传上限 80 MiB，流式写入临时文件并核验 SHA-256、APK 包名、versionCode、版本必须严格高于已安装版本、签名证书必须与已安装包完全一致。
- 安装前再次确认电话状态为 IDLE 且没有并发安装；通过 Shizuku shell `pm install -r --user current` 覆盖更新，随后重新启动 Companion 并核对 PackageManager 实际版本。
- 不卸载旧包、不清除应用数据、不自动授予新权限；签名不一致、降级、包名不符、哈希错误、空间不足均失败关闭。临时 APK 放在 `/data/local/tmp`，结束后删除；应用缓存中的上传文件也在 finally 清理。
- 若安装导致 TLS 连接中断，Mac 端会重连并轮询 `/app/version`，只有读到目标 versionCode 才报告更新成功；无法确认时明确提示，不盲目重复安装。
- 新增 `CompanionApkUpdatePolicyTest` 覆盖 TLS/Shizuku 授权、通话忙碌、并发安装、文件大小/Content-Type/SHA-256、降级与当前版本判定。需要真机验证 vivo Android 13 的 Shizuku shell 安装、重启恢复和签名兼容。
