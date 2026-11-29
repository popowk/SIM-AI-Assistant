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
