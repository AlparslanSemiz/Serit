// `Serit --selftest`: exercises every action the Touch Bar buttons trigger and checks
// the result, restoring whatever it changed. Touches themselves can't be simulated,
// but each button only calls one of these functions.
import AppKit
import ApplicationServices

enum SelfTest {
    private static var failures = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("\(ok ? "✅" : "❌") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        if !ok { failures += 1 }
    }

    private static func spin(_ seconds: Double, until: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end && !until() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    // swiftlint:disable:next function_body_length
    static func run() -> Int32 {
        print("Şerit öz-test\n")

        // Touch Bar plumbing
        let tbMethods = ["presentSystemModalTouchBar:placement:systemTrayItemIdentifier:", "dismissSystemModalTouchBar:", "minimizeSystemModalTouchBar:"]
            .allSatisfy { class_getClassMethod(NSTouchBar.self, NSSelectorFromString($0)) != nil }
        check("Touch Bar gizli API'leri", tbMethods)
        check("Touch Bar yerleşimi", true, TouchBarHost.useFullWidth ? "tam genişlik (macOS Control Strip modunda)" : "Control Strip'in yanında")

        // Volume: nudge, read back, restore
        let v0 = SystemVolume.level, m0 = SystemVolume.muted
        let target: Float = v0 > 0.5 ? v0 - 0.1 : v0 + 0.1
        SystemVolume.level = target
        let v1 = SystemVolume.level
        SystemVolume.level = v0; SystemVolume.muted = m0
        check("Ses ayarı", abs(v1 - target) < 0.02, String(format: "%.0f%% → %.0f%% → geri %.0f%%", v0 * 100, v1 * 100, SystemVolume.level * 100))

        // Brightness: same
        let b0 = DisplayBrightness.level
        let bt: Float = b0 > 0.5 ? b0 - 0.15 : b0 + 0.15
        DisplayBrightness.level = bt
        spin(0.4)
        let b1 = DisplayBrightness.level
        DisplayBrightness.level = b0
        spin(0.4)
        check("Parlaklık ayarı", abs(b1 - bt) < 0.03, String(format: "%.0f%% → %.0f%% → geri %.0f%%", b0 * 100, b1 * 100, DisplayBrightness.level * 100))

        // Keyboard backlight: nudge, read back, restore
        if KeyboardBacklight.available {
            let k0 = KeyboardBacklight.level
            let kt: Float = k0 > 0.5 ? k0 - 0.2 : k0 + 0.2
            KeyboardBacklight.level = kt; spin(0.4)
            let k1 = KeyboardBacklight.level
            KeyboardBacklight.level = k0
            check("Klavye ışığı", abs(k1 - kt) < 0.05, String(format: "%.0f%% → %.0f%% → geri", k0 * 100, k1 * 100))
        } else { check("Klavye ışığı", false, "CoreBrightness bulunamadı") }

        // Battery
        if let b = Battery.read() {
            check("Pil", (0...100).contains(b.percent), "\(b.percent)%\(b.charging ? ", şarj oluyor" : "")\(b.onAC ? ", adaptör takılı" : "")")
        }
        else { check("Pil", false, "okunamadı") }

        // Weather
        var gotWeather = false
        Weather.shared.onChange = { gotWeather = true }
        Weather.shared.refreshIfNeeded(force: true)
        spin(8) { gotWeather }
        check("Hava durumu (\(Settings.shared.weatherCity))", gotWeather && Weather.shared.temp != nil,
              Weather.shared.temp.map { "\($0)° \(Weather.shared.symbol)" } ?? "cevap yok")

        // Dock
        let dock = DockWidget()
        _ = dock.makeItem()
        let (count, pinned) = dock.debugCounts()
        check("Dock", count > 0, "\(count) uygulama (\(pinned) sabitlenmiş)")
        check("Erişilebilirlik izni (rozetler, medya tuşları)", AXIsProcessTrusted())
        let badges = dock.debugBadges()
        check("Dock rozetleri okunabiliyor", AXIsProcessTrusted(),
              badges.isEmpty ? "şu an rozet yok" : badges.map { "\($0.key.split(separator: ".").last ?? ""): \($0.value)" }.joined(separator: ", "))

        // Dock tap action (open + bring forward) on a harmless app
        let calc = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.calculator").isEmpty
        dock.debugTap(bundleID: "com.apple.calculator", url: calc)
        spin(4) { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.calculator" }
        check("Dock'a dokununca uygulama açılıyor", NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.calculator")
        dock.debugTap(bundleID: "com.apple.calculator", url: calc)   // frontmost → hide
        spin(2) { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.calculator").first?.isHidden == true }
        check("Öndeki uygulamaya dokununca gizleniyor",
              NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.calculator").first?.isHidden == true)
        if !wasRunning { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.calculator").first?.terminate() }

        // Now playing: the perl helper first (it knows the exact tab), AppleScript only as fallback.
        func describe(_ np: NowPlaying?) -> String {
            np.map { "\($0.playing ? "▶" : "⏸") \($0.title)\($0.artist.isEmpty ? "" : " · \($0.artist)") [\($0.appBundleID ?? "sistem")]" }
                ?? "şu an çalan bir şey yok"
        }
        var helperAnswered = false
        NowPlayingHelper.shared.onChange = { _ in helperAnswered = true }
        NowPlayingHelper.shared.start()
        spin(5) { helperAnswered }
        NowPlayingHelper.shared.stop()
        if helperAnswered {
            check("Şu an çalan (MediaRemote yardımcısı)", true, describe(NowPlayingHelper.shared.latest))
        } else {
            var np: NowPlaying?; var done = false
            NowPlayingSource.fetch { np = $0; done = true }
            spin(6) { done }
            check("Şu an çalan (yardımcı çalışmadı, AppleScript)", done, describe(np))
        }

        // Claude Code: the transcript reader on made-up records, then on the real ones
        let rec = { (j: String) in j + "\n" }
        let base = rec(#"{"type":"user","cwd":"/x/Serit","message":{"role":"user","content":"selam"}}"#)
        let toolUse = rec(#"{"type":"assistant","cwd":"/x/Serit","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","name":"Bash"}]}}"#)
        let done = rec(#"{"type":"assistant","cwd":"/x/Serit","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"tamam"}]}}"#)
        let stop = rec(#"{"type":"user","cwd":"/x/Serit","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#)
        let cases: [(String, ClaudeState)] = [(base, .thinking), (base + toolUse, .tool("Bash")), (base + done, .waiting),
                                              (base + toolUse + stop, .waiting), ("{\"cut li" + "\n" + base + done + rec(#"{"type":"mode"}"#), .waiting)]
        let parsed = cases.map { ClaudeTranscripts.parse($0.0) }
        check("Claude Code kayıt okuyucu", zip(parsed, cases).allSatisfy { $0.0?.state == $0.1.1 && $0.0?.project == "Serit" },
              parsed.map { "\($0?.state ?? .waiting)" }.joined(separator: ", "))
        let titled = ClaudeTranscripts.parse(rec(#"{"type":"ai-title","aiTitle":"Deneme"}"#) + base + toolUse + rec(#"{"type":"ai-title","aiTitle":"Yengeç"}"#))
        check("Claude Code konuşma başlığı", titled?.title == "Yengeç" && titled?.state == .tool("Bash"), titled?.title ?? "yok")
        check("Claude Code şu an", true, ClaudeWidget.debugSnapshot())

        print(failures == 0 ? "\nHepsi geçti." : "\n\(failures) kontrol başarısız.")
        return failures == 0 ? 0 : 1
    }
}
