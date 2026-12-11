#if os(macOS)
import Foundation
import SIMAICore

/// ChatGPT Voice input/output routing and explicit monitor controls.
/// The underlying routers and PCM stream keep their existing implementations.
@MainActor
extension AssistantModel {
    /// This setting only arms an already running official Voice session.
    /// There is no official ChatGPT Plus API for unattended voice creation.
    func setIsolatedChatGPTOutputEnabled(_ enabled: Bool) {
        guard !liveVoiceActive && !liveVoiceStarting &&
              !incomingVoicePending else {
            automaticGPTOutputStatus = "当前通话运行中，请通话结束后切换声音隔离模式"
            return
        }
        isolatedChatGPTOutputEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_ISOLATED_WEB_OUTPUT")
        embeddedVoiceBrowser.setIsolatedAudioOutputEnabled(enabled)
        if enabled {
            // This program owned the legacy default route: restore it now.
            // Video, music and desktop sounds must continue on their own
            // system-selected speaker.
            _ = voiceOutputRouter.restore()
        }
        automaticGPTOutputStatus = enabled
            ? "独立音频模式：仅 ChatGPT 网页输出到 BlackHole 16ch，不改系统扬声器"
            : "传统全局模式：可能连视频声音一起切入 BlackHole，仅供兼容测试"
    }

    func setAutomaticGPTOutputEnabled(_ enabled: Bool) {
        automaticGPTOutputEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_AUTO_GPT_OUTPUT")
        if !enabled {
            // Preserve safe isolation if a call is already active: stop AI
            // uplink BEFORE returning desktop sound to a physical device.
            if aiReplyToPhoneEnabled || aiReplyMonitorEnabled || chatGPTVoiceRouteEnabled {
                stopGPTTwoWayPhoneBridge()
            } else {
                restoreAutomaticGPTOutput()
            }
            restoreAutomaticGPTOutput(forceInput: true)
            automaticGPTOutputStatus = "自动切换已关闭；不再修改系统输入和输出"
        } else {
            automaticGPTOutputStatus = "自动切换待命：GPT 麦克风 BlackHole 2ch、输出 BlackHole 16ch"
        }
    }

    /// Switch only after the user arms an existing official Voice session.
    /// A browser with a pinned per-site microphone may need one manual selection.
    @discardableResult
    func prepareAutomaticGPTInput() -> Bool {
        guard automaticGPTOutputEnabled else { return true }
        let code = voiceInputRouter.activate()
        switch code {
        case "INPUT_ACTIVE", "INPUT_ALREADY_MANAGED", "INPUT_ALREADY_SELECTED":
            automaticGPTOutputStatus = "GPT 默认麦克风已准备为 BlackHole 2ch；网页是否实际使用需在 Voice 中确认"
            if code == "INPUT_ACTIVE" {
                log(.info, .audio, "已将 macOS 默认麦克风切至 BlackHole 2ch",
                    details: ["routeCode": code])
            }
            return true
        default:
            automaticGPTOutputStatus = "GPT 虚拟麦克风配置失败（" + code + "）"
            log(.warn, .audio, "BlackHole 2ch 自动输入路由失败",
                details: ["reason": code])
            return false
        }
    }

    /// Prevent system audio, including video playback, from leaking into the PSTN.
    func isSystemOutputSafeForIsolatedReturn() -> Bool {
        let current = AudioInspector().inspect().devices.first(where: {
            $0.isDefaultOutput
        })
        guard let current else { return false }
        let name = current.displayName
        return !name.localizedCaseInsensitiveContains("BlackHole") &&
               !name.localizedCaseInsensitiveContains("aggregate") &&
               !name.localizedCaseInsensitiveContains("multi-output")
    }

    /// Configure both OS input and output; fail closed if either side is unsafe.
    @discardableResult
    func prepareAutomaticGPTOutput() -> Bool {
        guard automaticGPTOutputEnabled else {
            automaticGPTOutputStatus = "自动切换已关闭；GPT 输入和输出必须手动配置"
            return true
        }
        guard prepareAutomaticGPTInput() else { return false }
        if useEmbeddedVoiceBrowser && isolatedChatGPTOutputEnabled {
            // In isolated mode, never fall through to global output routing.
            // Before Voice starts, only prepare the input and physical output.
            // If a legacy app-owned route remains, restore it rather than
            // feeding unrelated system sound into the PSTN.
            _ = voiceOutputRouter.restore()
            refresh()
            guard isSystemOutputSafeForIsolatedReturn(),
                  AudioInspector.isUsableMonitorOutput(selectedVoiceMonitorOutputID) else {
                automaticGPTOutputStatus = "独立模式需要正常物理扬声器；不会全局切换输出"
                if !voiceSessionPrepared { _ = voiceInputRouter.restore() }
                return false
            }
            automaticGPTOutputStatus = embeddedVoiceBrowser.isolatedOutputReady
                ? "GPT 独立输出已核验；保留系统扬声器"
                : "物理输出已保留，等待 GPT 网页独立输出就绪"
            return true
        }
        let code = voiceOutputRouter.activate(physicalMonitorID: selectedVoiceMonitorOutputID)
        switch code {
        case "ROUTE_ACTIVE", "ROUTE_ALREADY_MANAGED", "ROUTE_ALREADY_VIRTUAL_MANUAL":
            refresh()
            automaticGPTOutputStatus = "默认麦克风 BlackHole 2ch、播放输出 BlackHole 16ch 已准备；音频输出已安全切换"
            log(.info, .audio, "电话 GPT 虚拟麦克风与播放输出已配置",
                details: ["input": "BLACKHOLE_2CH", "outputRouteCode": code])
            return true
        default:
            automaticGPTOutputStatus = "GPT 默认输出切换失败（" + code + "），已阻止自动接听"
            log(.warn, .audio, "GPT 输出路由不可用", details: ["reason": code])
            // Avoid leaving a virtual mic in use unless still armed.
            if !voiceSessionPrepared { _ = voiceInputRouter.restore() }
            return false
        }
    }

    /// Restore only devices owned by this app; preserve user-selected routes.
    func restoreAutomaticGPTOutput(forceInput: Bool = false,
                                   userRequested: Bool = false) {
        let outputCode = voiceOutputRouter.restore()
        let holdMic = autoCallEnabled && automaticGPTOutputEnabled && !userRequested && !localReceptionEnabled && !forceInput
        let inputCode = holdMic ? "INPUT_HELD_FOR_AUTO_STANDBY"
            : (forceInput || !voiceSessionPrepared || userRequested)
                ? voiceInputRouter.restore() : "INPUT_KEPT_FOR_ARMED_VOICE"
        if outputCode == "ROUTE_RESTORED" || inputCode == "INPUT_RESTORED" {
            automaticGPTOutputStatus = "已恢复程序管理的声音设备"
            refresh()
        } else if outputCode == "ROUTE_USER_CHANGED_OUTPUT" || inputCode == "INPUT_USER_CHANGED" {
            automaticGPTOutputStatus = "检测到你已自行修改输入或输出，已保留该选择"
            refresh()
        } else if outputCode != "ROUTE_NOT_OWNED" && outputCode != "ROUTE_ISOLATED_UNTOUCHED" ||
                  !["INPUT_NOT_OWNED", "INPUT_KEPT_FOR_ARMED_VOICE",
                    "INPUT_HELD_FOR_AUTO_STANDBY"].contains(inputCode) {
            automaticGPTOutputStatus = "音频设备恢复状态：" + outputCode + "／" + inputCode
            refresh()
        }
        if !["ROUTE_NOT_OWNED", "ROUTE_ISOLATED_UNTOUCHED"].contains(outputCode) ||
           !["INPUT_NOT_OWNED", "INPUT_KEPT_FOR_ARMED_VOICE",
             "INPUT_HELD_FOR_AUTO_STANDBY"].contains(inputCode) {
            log(.info, .audio, "自动虚拟音频设备结束或回收",
                details: ["inputCode": inputCode, "outputCode": outputCode])
        }
    }

    func setChatGPTVoiceRoute(_ enabled: Bool) {
        guard liveVoiceActive, let voiceStream,
              !enabled || (!voiceStreamStopping && !gptTransportRecovering &&
                           !userStoppedReceptionForCall && voiceStream.isActive) else { return }
        do {
            try voiceStream.setChatGPTInputRouting(enabled)
            chatGPTVoiceRouteEnabled = enabled
            chatGPTVoiceRouteStatus = enabled
                ? "电话下行已输出至 BlackHole 2ch；请在 ChatGPT Voice 中选择此麦克风"
                : "已断开 BlackHole 虚拟麦克风"
            log(.info, .audio, enabled
                ? "用户主动将电话下行送入 ChatGPT 虚拟麦克风"
                : "用户主动断开 ChatGPT 虚拟麦克风",
                details: ["route": enabled ? "PHONE_TO_BLACKHOLE" : "OFF"])
        } catch {
            chatGPTVoiceRouteEnabled = false
            chatGPTVoiceRouteStatus = "路由失败：请检查 BlackHole 2ch 安装及音频设备权限"
            log(.warn, .audio, "ChatGPT 虚拟麦克风路由初始化失败",
                details: ["route": "PHONE_TO_BLACKHOLE", "status": "ROUTE_UNAVAILABLE"])
        }
    }

    func setAIReplyMonitor(_ enabled: Bool) {
        guard liveVoiceActive, let voiceStream,
              !enabled || (!voiceStreamStopping && !gptTransportRecovering &&
                           !userStoppedReceptionForCall && voiceStream.isActive) else { return }
        if enabled {
            guard prepareAutomaticGPTOutput() else {
                aiReplyReturnStatus = "无法自动切换 BlackHole 16ch，未开启监听"
                return
            }
            guard let physicalID = UInt32(selectedVoiceMonitorOutputID) else {
                restoreAutomaticGPTOutput()
                aiReplyReturnStatus = "请先选择真实耳机/扬声器作为监听设备"
                return
            }
            do {
                try voiceStream.setAIReplyMonitoring(true, physicalOutputID: physicalID)
                aiReplyMonitorEnabled = true
                aiReplyToPhoneEnabled = false
                voiceStream.setCallerMonitorEnabled(allowCallerMonitorDuringAI)
                aiReplyReturnStatus = allowCallerMonitorDuringAI
                    ? "正在同时监听电话与 GPT，若听到回音可关闭双路监听"
                    : "本地防回音：只监听 GPT 回复；电话对方仍正常送入 GPT"
                log(.info, .audio, "用户主动开启独立 GPT 回复监听",
                    details: ["route": "BLACKHOLE16_TO_PHYSICAL", "phoneForward": "off",
                              "callerMonitor": allowCallerMonitorDuringAI ? "ON" : "OFF"])
            } catch {
                aiReplyMonitorEnabled = false
                aiReplyToPhoneEnabled = false
                voiceStream.setCallerMonitorEnabled(true)
                restoreAutomaticGPTOutput()
                aiReplyReturnStatus = "监听启动失败，请核对 BlackHole 16ch 和输出设备；失败细节请导出诊断"
                let ns = error as NSError
                // LiveAudioFailure only contains predefined internal reason codes,
                // not device names, paths, secrets, or captured audio.
                let reason = String(describing: error)
                log(.warn, .audio, "GPT 回复监听初始化失败",
                    details: ["category": "AI_RETURN_MONITOR", "errorDomain": ns.domain,
                              "errorCode": "\(ns.code)",
                              "failure": reason.prefix(80).description])
            }
        } else {
            do { try voiceStream.setAIReplyMonitoring(false) } catch {}
            aiReplyMonitorEnabled = false
            aiReplyToPhoneEnabled = false
            voiceStream.setCallerMonitorEnabled(true)
            restoreAutomaticGPTOutput()
            aiReplyReturnStatus = "已关闭 GPT 回复监听及电话回传"
            log(.info, .audio, "用户关闭 GPT 回复监听与电话回传",
                details: ["route": "AI_RETURN_OFF"])
        }
    }
}
#endif
