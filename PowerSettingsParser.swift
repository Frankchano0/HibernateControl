import Foundation

// MARK: - PowerSettingsParser（纯解析层）
// 从系统命令的文本输出中提取电源设置，与进程调用完全解耦，便于回归测试。
// 拆分的动机：pmset -g 只输出当前活动电源描述档的合并值，
// 分电池/充电档的真值必须解析 `pmset -g custom` 的两节输出，
// 否则启动读回会把非活动档误填为活动档的值，Apply 时静默覆盖用户原有设置。

enum PowerSettingsParser {

    /// 解析 `pmset -g custom` 中某个 key 的分电源档分钟数。
    /// 输出按 "Battery Power:" / "AC Power:" 两节组织，键不存在于某档时该侧返回 nil。
    /// - Parameters:
    ///   - customOutput: `pmset -g custom` 的完整输出文本
    ///   - key: pmset 键名（如 "sleep"、"displaysleep"）
    /// - Returns: (battery: 电池档值, ac: 充电档值)，档位缺失时为 nil
    static func perProfileMinutes(customOutput: String, key: String) -> (battery: Int?, ac: Int?) {
        enum Profile { case none, battery, ac }
        var profile: Profile = .none
        var battery: Int?
        var ac: Int?

        for rawLine in customOutput.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Battery Power") { profile = .battery; continue }
            if trimmed.hasPrefix("AC Power") { profile = .ac; continue }
            // "UPS Power:" 等其他段或空行不属于目标档位
            if trimmed.hasSuffix("Power:") || trimmed.isEmpty { profile = .none; continue }
            guard profile != .none else { continue }

            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            // 只取前两个 token：pmset 输出格式无契约，行尾可能携带注释
            // （如 "sleep 10 (sleep prevented by powerd)"），严格要求两 token
            // 会让该档解析静默失败并退化回单档误填
            guard parts.count >= 2, parts[0] == key, let value = Int(parts[1]) else { continue }
            switch profile {
            case .battery: battery = value
            case .ac: ac = value
            case .none: break
            }
        }
        return (battery, ac)
    }

    /// 解析锁屏偏好读回的两个原始字符串，得出界面模式与分钟数。
    /// 系统事实（取自出厂模板 com.apple.screensaver.plist）：
    /// 键缺失时系统默认 askForPassword=1、askForPasswordDelay=300 秒，
    /// 因此键缺失必须按「开启 + 5 分钟」处理，不能按「永不锁屏」处理。
    /// - Parameters:
    ///   - passwordRaw: `defaults read com.apple.screensaver askForPassword` 输出（"1"/"0"/"true"/缺失为空串）
    ///   - delayRaw: `defaults read com.apple.screensaver askForPasswordDelay` 输出（秒，可能带小数或缺失）
    /// - Returns: (enabled: 是否要求密码, minutes: 宽限分钟数，0 = 关屏立即锁屏)
    static func parseLockState(passwordRaw: String, delayRaw: String) -> (enabled: Bool, minutes: Int) {
        let keyMissing = passwordRaw.isEmpty
        let enabled = keyMissing
            ? true  // 键缺失 = 系统出厂默认开启
            : (passwordRaw == "1" || passwordRaw.lowercased() == "true")
        guard enabled else { return (false, 0) }

        // delay 键缺失同样按出厂默认 300 秒处理
        let delaySec: Int
        if delayRaw.isEmpty {
            delaySec = 300
        } else {
            // 兼容 "300"、"300.0" 两种输出形态
            let intPart = delayRaw.components(separatedBy: ".").first ?? ""
            delaySec = Int(intPart) ?? 300
        }
        // UI 以整分钟表达；写回只发生在用户点应用时，读侧仅展示。
        // 非整分钟值取整显示（0-29 秒归 0，立即锁屏）。
        return (true, max(0, delaySec / 60))
    }
}
