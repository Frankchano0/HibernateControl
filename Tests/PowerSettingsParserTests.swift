import Foundation

// 纯解析层回归测试：覆盖真实 pmset/defaults 输出形态，
// 防止「分档误读」「立即锁屏被放宽」「键缺失误判」三类缺陷回归。
// 编译运行方式见 README 测试一节。

@main
struct PowerSettingsParserTests {

    /// 取自真实机器 macOS 27.3 的 `pmset -g custom` 输出（键值有删节，结构未变）
    static let realCustomOutput = """
    Battery Power:
     Sleep On Power Button 1
     powermode            0
     standby              0
     hibernatemode        3
     displaysleep         2
     womp                 0
     sleep                10
     disksleep            0
    AC Power:
     Sleep On Power Button 1
     powermode            0
     standby              0
     hibernatemode        3
     displaysleep         30
     womp                 0
     sleep                15
     disksleep            0
    """

    static func main() {
        var failures = 0

        func check(_ condition: Bool, _ name: String) {
            if condition {
                print("PASS: \(name)")
            } else {
                print("FAIL: \(name)")
                failures += 1
            }
        }

        // ── perProfileMinutes：分电源档解析 ─────────────────────
        let sleep = PowerSettingsParser.perProfileMinutes(customOutput: realCustomOutput, key: "sleep")
        check(sleep.battery == 10 && sleep.ac == 15,
              "sleep 分档解析 battery=10 ac=15（实际 \(String(describing: sleep))）")

        let disp = PowerSettingsParser.perProfileMinutes(customOutput: realCustomOutput, key: "displaysleep")
        check(disp.battery == 2 && disp.ac == 30,
              "displaysleep 分档解析 battery=2 ac=30（实际 \(String(describing: disp))）")

        check(disp.battery != disp.ac,
              "分档值不被错误地填成同一值")

        // 不存在的键 → 两侧 nil
        let missing = PowerSettingsParser.perProfileMinutes(customOutput: realCustomOutput, key: "nonexistent")
        check(missing.battery == nil && missing.ac == nil, "不存在的键返回 nil")

        // UPS 段不应污染电池/充电档
        let withUPS = realCustomOutput + "\nUPS Power:\n sleep                99\n"
        let upsTest = PowerSettingsParser.perProfileMinutes(customOutput: withUPS, key: "sleep")
        check(upsTest.battery == 10 && upsTest.ac == 15, "UPS 段不污染电池/充电档")

        // 行尾携带阻止注释的输出变体不能导致解析失败（否则静默退化单档误填）
        let withAnnotation = realCustomOutput.replacingOccurrences(
            of: " sleep                10",
            with: " sleep                10 (sleep prevented by powerd)"
        )
        let annotated = PowerSettingsParser.perProfileMinutes(customOutput: withAnnotation, key: "sleep")
        check(annotated.battery == 10 && annotated.ac == 15,
              "行尾注释变体仍正确解析（实际 \(String(describing: annotated))）")

        // ── parseLockState：锁屏偏好解析 ────────────────────────
        // 键缺失 = 出厂默认开启 + 300 秒（5 分钟）
        let missingKey = PowerSettingsParser.parseLockState(passwordRaw: "", delayRaw: "")
        check(missingKey.enabled == true && missingKey.minutes == 5,
              "键缺失按出厂默认：开启 + 5 分钟（实际 \(missingKey)）")

        // 立即锁屏（0 秒）必须保持 0，不得归一为 1 分钟
        let immediate = PowerSettingsParser.parseLockState(passwordRaw: "1", delayRaw: "0")
        check(immediate.enabled == true && immediate.minutes == 0,
              "0 秒保持为立即锁屏，不被放宽（实际 \(immediate)）")

        // 常规 5 分钟
        let fiveMin = PowerSettingsParser.parseLockState(passwordRaw: "1", delayRaw: "300")
        check(fiveMin.enabled == true && fiveMin.minutes == 5, "300 秒 → 5 分钟")

        // 浮点形态输出兼容
        let floatForm = PowerSettingsParser.parseLockState(passwordRaw: "1", delayRaw: "300.0")
        check(floatForm.enabled == true && floatForm.minutes == 5, "浮点形态 300.0 正确解析")

        // 明确关闭
        let disabled = PowerSettingsParser.parseLockState(passwordRaw: "0", delayRaw: "300")
        check(disabled.enabled == false, "显式 0 = 不要求密码")

        // true 字符串形态
        let trueForm = PowerSettingsParser.parseLockState(passwordRaw: "true", delayRaw: "60")
        check(trueForm.enabled == true && trueForm.minutes == 1, "true 形态识别为开启")

        if failures > 0 {
            print("FAILED: \(failures) test(s)")
            exit(1)
        }
        print("ALL PASS")
    }
}
