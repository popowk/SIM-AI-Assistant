#if os(macOS)
import Foundation
import SIMAICore

extension ADBInspector {
    static func install(at selected: String?, apk: URL, expectedSerial: String? = nil, expectedVersionCode: Int? = nil) -> ADBInstallOutcome {
        guard let executable = executable(at: selected) else {
            return .init(succeeded: false, status: "请先手动选择有效的 adb 可执行文件")
        }
        guard apk.pathExtension.lowercased() == "apk",
              FileManager.default.fileExists(atPath: apk.path) else {
            return .init(succeeded: false, status: "安装包不存在或扩展名不是 APK；请使用内置伴侣 APK")
        }
        var devices: [(serial: String, state: String)]
        switch run(executable, args: ["devices"], timeout: 15) {
        case .completed(0, let output):
            devices = parseDevices(output)
        case .completed:
            return .init(succeeded: false, status: "查询手机列表失败；请检查 USB 或已配对的无线 ADB")
        case .timedOut:
            return .init(succeeded: false, status: "查询手机超时")
        case .launchFailed:
            return .init(succeeded: false, status: "ADB 启动失败")
        }
        // Recover a previously authorized offline transport; preserve ADB keys.
        if !devices.contains(where: { $0.state == "device" }),
           devices.contains(where: { $0.state == "offline" }) {
            _ = run(executable, args: ["reconnect", "offline"], timeout: 6)
            if case .completed(0, let output) = run(executable, args: ["devices"], timeout: 8) {
                devices = parseDevices(output)
            }
        }
        let authorized = devices.filter { $0.state == "device" }
        guard authorized.count == 1 else {
            return .init(succeeded: false, status: authorized.isEmpty
                ? "未发现已授权 ADB：请开启手机无线调试并使用 adb pair 配对，或连接已授权 USB。Shizuku Wi-Fi 通话连接本身不是 ADB 安装通道。"
                : "检测到多台已授权 ADB 设备；请仅保留目标手机的一种连接后更新。")
        }
        // Serial remains in memory only. Never write it to logs, UI or diagnostics.
        let serial = authorized[0].serial
        guard expectedSerial == nil || expectedSerial == serial else {
            return .init(succeeded: false, status: "目标手机已变化，取消安装")
        }
        if let expectedVersionCode {
            let version = inspectVersion(executable: executable, serial: serial)
            let action = CompanionVersionStatus.action(installed: CompanionVersionStatus.parseLabel(version),
                absent: version == "未安装", bundledCode: expectedVersionCode)
            switch action {
            case .current:
                return .init(succeeded: true, status: "已是内置版本，无需安装", installedVersion: version)
            case .newer:
                return .init(succeeded: false, status: "手机版本高于内置 APK，禁止降级", installedVersion: version)
            case .unknown:
                return .init(succeeded: false, status: "当前 APK 版本无法确认，已取消安装；请刷新后重试")
            case .install, .update:
                break
            }
        }
        guard confirmedIdleForInstall(executable: executable, serial: serial) else {
            return .init(succeeded: false, status: "手机通话状态未确认空闲，已取消安装")
        }
        let wireless = serial.contains(":") || serial.contains("._adb-tls-connect._tcp")
        // Wake without unlocking; keep the same authorized serial and recheck idle.
        _ = run(executable, args: ["-s", serial, "shell", "input", "keyevent", "KEYCODE_WAKEUP"], timeout: 5)
        guard confirmedIdleForInstall(executable: executable, serial: serial) else {
            return .init(succeeded: false, status: "唤醒后手机不再确认空闲，已取消安装")
        }
        let confirmation = CompanionInstallConfirmation()
        confirmation.start(adb: executable, serial: serial) {
            confirmedIdleForInstall(executable: executable, serial: serial)
        }
        let installation = run(executable, args: ["-s", serial, "install", "-r", "-g", apk.path], timeout: 150)
        confirmation.stop()
        switch installation {
        case .completed(0, let output) where output.contains("Success"):
            let packageName = "com.popowk.simai.companion"
            let permissions = [
                "android.permission.READ_PHONE_STATE",
                "android.permission.READ_CALL_LOG",
                "android.permission.ANSWER_PHONE_CALLS",
                "android.permission.RECEIVE_SMS",
                "android.permission.SEND_SMS",
                "android.permission.POST_NOTIFICATIONS",
                "moe.shizuku.manager.permission.API_V23"
            ]
            for permission in permissions {
                switch run(executable, args: ["-s", serial, "shell", "pm",
                                              "grant", packageName, permission],
                           timeout: 6) {
                case .completed(0, _): break
                default: break
                }
            }
            // Whitelist from battery optimization so companion won't be killed in background
            _ = run(executable, args: ["-s", serial, "shell", "dumpsys", "deviceidle", "whitelist", "+\(packageName)"], timeout: 4)

            // A call that arrived during package replacement must not be
            // interrupted by foreground activity changes.
            var launched = false
            if confirmedIdleForInstall(executable: executable, serial: serial) {
                _ = run(executable, args: ["-s", serial, "shell", "input", "keyevent", "KEYCODE_WAKEUP"], timeout: 5)
                if confirmedIdleForInstall(executable: executable, serial: serial) {
                    _ = launchShizuku(at: selected, serial: serial)
                }
                if confirmedIdleForInstall(executable: executable, serial: serial) {
                    let launch = run(executable, args: ["-s", serial, "shell", "am", "start",
                        "-n", "com.popowk.simai.companion/.MainActivity"], timeout: 12)
                    if case .completed(0, let output) = launch,
                       !output.contains("Error"), !output.contains("Exception") { launched = true }
                }
            }
            let version = Self.installedVersionForSerial(
                executable: executable, serial: serial) ?? "版本查询未完成"
            let observed = CompanionVersionStatus.parseLabel(version)
            let versionStatus: String
            if let observed, let expectedVersionCode {
                versionStatus = observed.code == expectedVersionCode ? "版本已核验" : "版本与目标不符"
            } else {
                versionStatus = "版本未确认"
            }
            let checkedPermissions = permissionSnapshot(executable: executable, serial: serial)
            let permissionStatus = checkedPermissions.summary(wifi: false)
            return .init(succeeded: observed != nil && (expectedVersionCode == nil || observed?.code == expectedVersionCode),
                status: "\(wireless ? "无线 ADB" : "ADB") 安装命令成功 · \(version)；\(versionStatus)；\(permissionStatus)；" +
                    (launched
                        ? "已请求自动启动伴侣端，正在恢复监听。"
                        : "已安装；前台启动未确认，后台监听将按原设置恢复。"),
                installedVersion: observed?.label, permissions: checkedPermissions, didInstall: true)
        case .completed(_, let output) where output.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE"):
            return .init(succeeded: false,
                status: "覆盖失败：新旧 APK 的签名不一致。没有卸载旧版本，也没有清除数据；请配置固定签名后重新构建。")
        case .completed(_, let output) where output.contains("INSTALL_FAILED_VERSION_DOWNGRADE"):
            return .init(succeeded: false,
                status: "覆盖失败：目标 APK 版本低于已安装版本，未执行降级或卸载。")
        case .completed(_, let output) where output.contains("INSTALL_FAILED_USER_RESTRICTED"):
            return .init(succeeded: false,
                status: "安卓系统拒绝 ADB 安装；已安全停止，保留旧版及数据。")
        case .completed(let code, _):
            return .init(succeeded: false,
                status: "ADB 安装失败（退出码 \(code)）。系统未确认安装，已停止，旧 App 未被主动卸载。")
        case .timedOut:
            return .init(succeeded: false,
                status: "安装等待超过 150 秒。请在手机上检查是否已显示安装结果；程序不会重试或卸载。")
        case .launchFailed:
            return .init(succeeded: false, status: "ADB 安装命令无法启动")
        }
    }


    /// Read only fixed package-version metadata; never expose phone serials.
    private static func installedVersionForSerial(executable: URL,
                                                   serial: String) -> String? {
        switch run(executable, args: ["-s", serial, "shell",
              "dumpsys package com.popowk.simai.companion | grep -E '^[[:space:]]*(versionName|versionCode)=' | head -n 8"], timeout: 5) {
        case .completed(0, let raw):
            // Android's versionName and versionCode come from the APK manifest.
            guard let versionMatch = raw.range(
                of: #"versionName=([A-Za-z0-9._-]+)"#,
                options: .regularExpression) else { return nil }
            let name = String(raw[versionMatch].dropFirst("versionName=".count))
            let code = raw.range(of: #"versionCode=([0-9]+)"#,
                                 options: .regularExpression).map {
                String(raw[$0].dropFirst("versionCode=".count))
            } ?? "?"
            return "v\(name) (Build \(code))"
        default: return nil
        }
    }

    /// Query the unique current device, never infer package absence from a failed command.
    static func inspectCompanion(at selected: String?, expectedSerial: String?) -> (String, CompanionPermissions) {
        guard let adb = executable(at: selected),
              case .completed(0, let raw) = run(adb, args: ["devices"], timeout: 8) else {
            return ("版本未确认", .init())
        }
        let phones = parseDevices(raw).filter { $0.state == "device" }
        guard phones.count == 1, expectedSerial == nil || expectedSerial == phones[0].serial else {
            return ("设备未确认", .init())
        }
        let serial = phones[0].serial
        let version = inspectVersion(executable: adb, serial: serial)
        guard CompanionVersionStatus.parseLabel(version) != nil else { return (version, .init()) }
        return (version, permissionSnapshot(executable: adb, serial: serial))
    }

    private static func inspectVersion(executable adb: URL, serial: String) -> String {
        guard case .completed(0, let userText) = run(adb, args: ["-s", serial, "shell", "am", "get-current-user"], timeout: 4),
              let user = Int(userText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return "版本未确认"
        }
        let package = "com.popowk.simai.companion"
        guard case .completed(0, let listing) = run(adb, args: ["-s", serial, "shell", "pm", "list", "packages", "--user", String(user), package], timeout: 5) else {
            return "版本未确认"
        }
        switch CompanionInspectionPolicy.presence(packageList: listing, commandSucceeded: true) {
        case .absent: return "未安装"
        case .unknown: return "版本未确认"
        case .installed: return installedVersionForSerial(executable: adb, serial: serial) ?? "版本未确认"
        }
    }

    private static func permissionSnapshot(executable adb: URL, serial: String) -> CompanionPermissions {
        let prefix = ["-s", serial, "shell"]
        guard case .completed(0, let userText) = run(adb, args: prefix + ["am", "get-current-user"], timeout: 4),
              let user = Int(userText.trimmingCharacters(in: .whitespacesAndNewlines)),
              case .completed(0, let dump) = run(adb, args: prefix + [
                  #"dumpsys package com.popowk.simai.companion | grep -E '^[[:space:]]*(User [0-9]+:|android\.permission\.(READ_PHONE_STATE|ANSWER_PHONE_CALLS|RECEIVE_SMS|POST_NOTIFICATIONS): granted=)'"#
              ], timeout: 5) else { return .init() }
        var exempt: Bool?
        if case .completed(0, let whitelist) = run(adb, args: prefix + ["dumpsys deviceidle whitelist"], timeout: 5) {
            let lines = whitelist.split(whereSeparator: \.isNewline)
            // A recognized whitelist format is required to confirm absence.
            if !lines.isEmpty && lines.allSatisfy({ $0.split(separator: ",").count == 3 }) {
                exempt = lines.contains { $0.split(separator: ",")[1] == "com.popowk.simai.companion" }
            }
        }
        return CompanionPermissions.fromADBDump(dump, user: user, batteryExempt: exempt)
    }

    private static func confirmedIdleForInstall(executable adb: URL, serial: String) -> Bool {
        guard case .completed(0, let text) = run(adb, args: ["-s", serial, "shell",
              "dumpsys telephony.registry | grep -E '^[[:space:]]*mCallState=[0-9]+[[:space:]]*$'"], timeout: 4) else { return false }
        return ReceptionMaintenancePolicy.confirmedIdleRegistry(text)
    }

    /// Explicit one-time recovery for Android debug signing changes.
    /// This NEVER runs as a fallback from normal install, only after separate UI confirmation.
    static func reinstallAfterSignatureChange(at selected: String?, apk: URL, expectedSerial: String? = nil, expectedVersionCode: Int? = nil) -> ADBInstallOutcome {
        guard let adb = executable(at: selected) else {
            return .init(succeeded: false, status: "ADB 不可用")
        }
        guard FileManager.default.fileExists(atPath: apk.path),
              apk.pathExtension.lowercased() == "apk" else {
            return .init(succeeded: false, status: "内置 APK 不存在")
        }
        let devices: [(serial: String, state: String)]
        switch run(adb, args: ["devices"], timeout: 12) {
        case .completed(0, let output): devices = parseDevices(output)
        default: return .init(succeeded: false, status: "无法读取 ADB 设备列表")
        }
        let authorized = devices.filter { $0.state == "device" }
        guard authorized.count == 1 else {
            return .init(succeeded: false, status: "重装要求恰好 1 台已授权手机")
        }
        let serial = authorized[0].serial
        guard expectedSerial == nil || expectedSerial == serial else { return .init(succeeded: false, status: "目标手机已变化，取消重装") }
        guard confirmedIdleForInstall(executable: adb, serial: serial) else { return .init(succeeded: false, status: "手机通话状态未确认空闲，取消重装") }
        switch run(adb, args: ["-s", serial, "uninstall",
                               "com.popowk.simai.companion"], timeout: 30) {
        case .completed(0, let output) where output.contains("Success"):
            return install(at: selected, apk: apk, expectedSerial: serial, expectedVersionCode: expectedVersionCode)
        default:
            return .init(succeeded: false, status: "卸载旧测试版失败；未继续安装。请检查手机提示。")
        }
    }
}
#endif
