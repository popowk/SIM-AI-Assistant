# Android Audio Helper

Android 13+ 电话音频兼容性检测与双向 PCM 服务，共用于 USB ADB 和 Shizuku 音频方案。

- info：检测电话音频 API、系统模式及设备能力。
- downlink：已接通且授权的电话下行声音电平检测。
- uplink：已接通且授权的电话上行测试音。
- serve：通过 ADB 回环端口建立 16 kHz 单声道 PCM16 全双工通道。
- serveConnected：供已授权的 Shizuku UserService 使用的共享音频实现。

实际采集和注入受 Android 系统及厂商限制。单次音频服务保护上限 610 秒（Mac 正常会话上限 600 秒），不在 Helper 内保存录音或通话内容。

第三方参考与授权信息见 [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)。

### PCM 协议兼容性

USB 随 Mac 包更新的 Helper 支持 `SIMAI_AUDIO_2`；Wi-Fi 通过已认证的 HTTP 请求头 `X-SIMAI-Audio-Protocol: 2` 请求新版协议。只有明确返回 `OK2` 才按 648 字节下行帧读取：4 字节大端序号、4 字节大端手机单调时钟相对毫秒数、640 字节 PCM。上行仍为原始 640 字节 PCM。旧版 Wi-Fi APK 忽略请求头并返回 `OK`，新 Mac 继续使用旧协议；旧 Mac 不请求 V2，新 APK 仍使用旧协议。USB 使用 Mac 自带匹配版本的 Helper。序号仅验证 Android 已读出完整帧后的协议连续性，不能证明音频硬件未丢样，也不自动填补缺失音频。

### V3 手机音轨接收确认

USB 使用随 Mac 更新的 `SIMAI_AUDIO_3` Helper；Wi-Fi 继续发送 V2 请求头，并附加 `X-SIMAI-Audio-Uplink-Ack: 1`。只有明确返回 `OK3` 时才使用 652 字节下行帧，V2 的 8 字节头之后增加 4 字节大端累计上行完整帧接收计数，再接 640 字节 PCM。旧 APK 忽略附加请求头并使用原协议。上行格式不变。计数只在 Android AudioTrack.write 完整接收一帧后增加。每个连接段独立计数；最后收到的确认值是下限，可能不包含挂断前最后一批写入，未确认不等于丢失。该指标不证明远端实际听到声音。

### USB 同通话恢复

仅对已跟踪的自动接听、原设备有 ADB 回环凭证且使用 V3 的通话尝试恢复。重连固定原 serial，重新建立独立 ADB 音频转发，使用 `SIMAI_AUDIO_3_GUARDED` 握手。凭据在已授权的本机转发套接字中发送，不进入命令行；手机通过认证的回环 `GET /audio/guard` 校验原 session、OFFHOOK seq 和服务状态，握手前及恢复中持续核验。仅收到 `OK3G` 后才恢复，仍使用 652 字节 V3 帧。旧 APK 不支持该端点时安全停止；不降级、不重接电话、不选择其他设备。硬件与网络时序仍需真机测试。
