#if os(macOS)
import Foundation
import SIMAICore

extension ADBInspector {
    static func install(at selected: String?, apk: URL) -> ADBInstallOutcome {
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
        let wireless = serial.contains(":") || serial.contains("._adb-tls-connect._tcp")
        switch run(executable, args: ["-s", serial, "install", "-r", "-g", apk.path], timeout: 150) {
        case .completed(0, let output) where output.contains("Success"):
            let packageName = "com.popowk.simai.companion"
            let permissions = [
                "android.permission.READ_PHONE_STATE",
                "android.permission.ANSWER_PHONE_CALLS",
                "android.permission.RECEIVE_SMS",
                "android.permission.POST_NOTIFICATIONS",
                "moe.shizuku.manager.permission.API_V23"
            ]
            var granted = 0
            for permission in permissions {
                switch run(executable, args: ["-s", serial, "shell", "pm",
                                              "grant", packageName, permission],
                           timeout: 6) {
                case .completed(0, _): granted += 1
                default: break
                }
            }
            // Whitelist from battery optimization so companion won't be killed in background
            _ = run(executable, args: ["-s", serial, "shell", "dumpsys", "deviceidle", "whitelist", "+\(packageName)"], timeout: 4)

            // Automatically launch Shizuku if installed on phone
            _ = launchShizuku(at: selected, serial: serial)

            let launch = run(executable, args: ["-s", serial, "shell", "am", "start",
                "-n", "com.popowk.simai.companion/.MainActivity"], timeout: 12)
            let launched: Bool
            if case .completed(0, _) = launch { launched = true } else { launched = false }
            let version = Self.installedVersionForSerial(
                executable: executable, serial: serial) ?? "版本查询未完成"
            let permissionStatus = granted >= 2
                ? "已自动授予全部系统权限（电话监听、接听、短信及后台常驻）"
                : "已配置权限；若系统提示请点击允许"
            return .init(succeeded: true,
                status: "已通过\(wireless ? "无线 ADB" : "ADB")安装 SIM AI Companion \(version)；\(permissionStatus)；" +
                    (launched
                        ? "已启动伴侣端，电话监听自动运行。"
                        : "请打开 Companion 完成初始化。"))
        case .completed(_, let output) where output.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE"):
            return .init(succeeded: false,
                status: "覆盖失败：新旧 APK 的签名不一致。没有卸载旧版本，也没有清除数据；请配置固定签名后重新构建。")
        case .completed(_, let output) where output.contains("INSTALL_FAILED_VERSION_DOWNGRADE"):
            return .init(succeeded: false,
                status: "覆盖失败：目标 APK 版本低于已安装版本，未执行降级或卸载。")
        case .completed(_, let output) where output.contains("INSTALL_FAILED_USER_RESTRICTED"):
            return .init(succeeded: false,
                status: "安卓系统拒绝 ADB 安装。请检查 vivo 的安装确认与开发者选项。")
        case .completed(let code, _):
            return .init(succeeded: false,
                status: "ADB 安装失败（退出码 \(code)）。请查看手机屏幕的安装授权提示，旧 App 未被主动卸载。")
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
        switch run(executable, args: ["-s", serial, "shell", "dumpsys", "package",
                                      "com.popowk.simai.companion"], timeout: 10) {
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

    static func installedCompanionVersion(at selected: String?, expectedSerial: String? = nil) -> String {
        guard let adb = executable(at: selected) else { return "ADB 不可用" }
        let authorized: [(serial: String, state: String)]
        switch run(adb, args: ["devices"], timeout: 8) {
        case .completed(0, let raw): authorized = parseDevices(raw)
        default: return "暂时无法查询手机 APK"
        }
        let phones = authorized.filter { $0.state == "device" }
        guard phones.count == 1, expectedSerial == nil || expectedSerial == phones[0].serial else { return "设备未确认" }
        return installedVersionForSerial(executable: adb, serial: phones[0].serial)
            ?? "版本未确认"
    }

    /// Explicit one-time recovery for Android debug signing changes.
    /// This NEVER runs as a fallback from normal install, only after separate UI confirmation.
    static func reinstallAfterSignatureChange(at selected: String?, apk: URL) -> ADBInstallOutcome {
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
        switch run(adb, args: ["-s", serial, "uninstall",
                               "com.popowk.simai.companion"], timeout: 30) {
        case .completed(0, let output) where output.contains("Success"):
            return install(at: selected, apk: apk)
        default:
            return .init(succeeded: false, status: "卸载旧测试版失败；未继续安装。请检查手机提示。")
        }
    }
}
#endif
