# SIM AI Assistant 真机验收

目标版本：Mac 0.4.74 / Companion 0.3.41。GitHub Actions 构建与单元测试不替代真机验收。测试使用本人有权操作的电话，并遵守录音/转发授权要求。记录版本、传输方式、引擎、结果、诊断包；不要在问题报告中附号码、录音、短信或凭据。

## 必测矩阵

| 项目 | USB 本地 | Wi-Fi 本地 | USB GPT | Wi-Fi GPT |
|---|---|---|---|---|
| 自动接听、双向对话、对方挂机 | 待实测 | 待实测 | 待实测 | 待实测 |
| Mac 手动接听、停止接待 | 待实测 | 待实测 | 待实测 | 待实测 |
| 静默 1、3、5 秒及关闭 | 待实测 | 待实测 | 待实测 | 待实测 |
| 同一自动接听通话短暂断线后恢复 | 待实测 | 待实测 | 待实测 | 待实测 |
| 断线中对方挂机，再次来电不得串话 | 待实测 | 待实测 | 待实测 | 待实测 |
| 断线中手动停止、撤销录音授权 | 待实测 | 待实测 | 待实测 | 待实测 |
| 双向录音、文字复核与飞书推送 | 待实测 | 待实测 | 待实测 | 待实测 |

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
