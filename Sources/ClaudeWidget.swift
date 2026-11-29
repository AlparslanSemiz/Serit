// Claude Code on the Touch Bar: what the agent in the terminal is doing right now.
//
// No hooks, no settings changes: Claude Code already writes every session to
// ~/.claude/projects/<project>/<session>.jsonl. We look at the newest ones once a second
// and read the last few records of each to tell "thinking", "running a tool" and
// "your turn" apart.
import AppKit

enum ClaudeState: Equatable {
    case thinking
    case tool(String)
    case waiting
}

struct ClaudeSession: Equatable {
    var project: String
    var state: ClaudeState
    var since: Date        // when the file last changed
    var path: String
}

enum ClaudeTranscripts {
    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    /// A session nobody touched for this long is not shown, whatever its last state.
    static let staleAfter: TimeInterval = 20 * 60

    /// Every session file changed within `staleAfter`, newest first.
    static func recent(now: Date = Date()) -> [ClaudeSession] {
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [ClaudeSession] = []
        for dir in projects {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for f in files where f.pathExtension == "jsonl" {
                guard let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      now.timeIntervalSince(m) < staleAfter,
                      let tail = readTail(f), let parsed = parse(tail) else { continue }
                out.append(ClaudeSession(project: parsed.project, state: parsed.state, since: m, path: f.path))
            }
        }
        return out.sorted { $0.since > $1.since }
    }

    private static func readTail(_ url: URL, bytes: UInt64 = 256 * 1024) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > bytes ? size - bytes : 0)
        guard var data = try? h.readToEnd() else { return nil }
        // Started mid-file: skip the cut first line so a split UTF-8 character can't spoil the rest.
        if size > bytes, let nl = data.firstIndex(of: 10) { data = data[(nl + 1)...] }
        return String(bytes: data, encoding: .utf8)
    }

    /// Reads a transcript tail backwards to the last conversation record.
    /// Pure, so the self-test can feed it made-up lines.
    static func parse(_ text: String) -> (state: ClaudeState, project: String)? {
        var project = ""
        for line in text.split(separator: "\n").reversed() {
            guard let d = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = d["type"] as? String else { continue }   // the first line of a tail is usually cut
            if project.isEmpty, let cwd = d["cwd"] as? String { project = (cwd as NSString).lastPathComponent }
            if type == "system", let sub = d["subtype"] as? String, ["turn_duration", "stop_hook_summary"].contains(sub) {
                return (.waiting, project)
            }
            guard type == "assistant" || type == "user", d["isSidechain"] as? Bool != true, d["isMeta"] as? Bool != true,
                  let msg = d["message"] as? [String: Any] else { continue }
            if project.isEmpty, let cwd = d["cwd"] as? String { project = (cwd as NSString).lastPathComponent }
            let blocks = msg["content"] as? [[String: Any]] ?? []
            let plain = msg["content"] as? String ?? ""
            let texts = blocks.compactMap { $0["text"] as? String } + blocks.compactMap { $0["content"] as? String } + [plain]
            if texts.contains(where: { $0.hasPrefix("[Request interrupted") }) { return (.waiting, project) }

            if type == "user" { return (.thinking, project) }   // a prompt or a tool result: the model is up
            if let tool = blocks.last(where: { $0["type"] as? String == "tool_use" }) {
                return (.tool(tool["name"] as? String ?? "araç"), project)
            }
            let stop = msg["stop_reason"] as? String
            if stop == "end_turn" || stop == "stop_sequence" || stop == "max_tokens" { return (.waiting, project) }
            return (.thinking, project)
        }
        return nil
    }
}

/// Our own little mark: an eight-ray spark in Claude's clay colour.
/// Spins while Claude works, sits still when it's your turn.
final class SparkView: NSView {
    static let clay = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
    var spinning = false { didSet { if spinning != oldValue { updateSpin() } } }
    var color = SparkView.clay { didSet { needsDisplay = true } }
    private var angle: CGFloat = 0
    private var timer: Timer?

    override var intrinsicContentSize: NSSize { NSSize(width: 18, height: 18) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        ctx.translateBy(x: c.x, y: c.y)
        ctx.rotate(by: angle)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineCap(.round)
        let r = min(bounds.width, bounds.height) / 2 - 1.5
        for i in 0..<8 {
            let a = CGFloat(i) * .pi / 4
            let long = i % 2 == 0
            ctx.setLineWidth(long ? 2.6 : 2.0)
            ctx.move(to: CGPoint(x: cos(a) * 2.2, y: sin(a) * 2.2))
            ctx.addLine(to: CGPoint(x: cos(a) * (long ? r : r * 0.72), y: sin(a) * (long ? r : r * 0.72)))
            ctx.strokePath()
        }
    }

    private func updateSpin() {
        timer?.invalidate(); timer = nil
        guard spinning else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.angle -= .pi / 40
            self.needsDisplay = true
        }
    }
    deinit { timer?.invalidate() }
}

final class ClaudeWidget: NSObject {
    static let id = NSTouchBarItem.Identifier("local.serit.claude")
    static let terminals = ["com.mitchellh.ghostty", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
                            "com.github.wez.wezterm", "org.alacritty", "com.apple.Terminal", "com.anthropic.claudefordesktop"]

    private let row = NSStackView()
    private let spark = SparkView()
    private let button = NSButton()
    private var timer: Timer?
    private var previous: [String: ClaudeState] = [:]   // per session file, from the last look
    private var flashPath: String?
    private var lastKey = ""
    private var flashUntil = Date.distantPast
    private let queue = DispatchQueue(label: "local.serit.claude", qos: .utility)

    func makeItem() -> NSTouchBarItem {
        let item = NSCustomTouchBarItem(identifier: Self.id)
        button.isBordered = false
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.contentTintColor = .white
        button.lineBreakMode = .byTruncatingTail
        button.cell?.truncatesLastVisibleLine = true
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
        button.target = self; button.action = #selector(openTerminal)
        let tap = NSClickGestureRecognizer(target: self, action: #selector(openTerminal))
        spark.addGestureRecognizer(tap)
        row.setViews([spark, button], in: .leading)
        row.spacing = 5
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        row.wantsLayer = true
        row.layer?.cornerRadius = 6
        row.isHidden = true
        item.view = row
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
        return item
    }
    deinit { timer?.invalidate() }

    private func poll() {
        queue.async { [weak self] in
            let sessions = ClaudeTranscripts.recent()
            DispatchQueue.main.async { self?.render(sessions) }
        }
    }

    private func render(_ sessions: [ClaudeSession]) {
        // A session that finished its turn since the last look lights up for a few seconds and
        // comes to the front, even when another one is busier, so "your turn" is never missed.
        for x in sessions where x.state == .waiting {
            if let before = previous[x.path], before != .waiting { flashPath = x.path; flashUntil = Date().addingTimeInterval(6) }
        }
        previous = Dictionary(sessions.map { ($0.path, $0.state) }) { a, _ in a }
        let flashing = Date() < flashUntil
        guard let s = (flashing ? sessions.first { $0.path == flashPath } : nil) ?? sessions.first else {
            if !row.isHidden { row.isHidden = true; log("claude: no recent session, hidden") }
            spark.spinning = false
            return
        }
        let text = Self.label(s, busyOthers: sessions.filter { $0.path != s.path && $0.state != .waiting }.count)
        spark.spinning = s.state != .waiting
        spark.color = flashing ? .white : SparkView.clay
        row.layer?.backgroundColor = (flashing ? SparkView.clay : NSColor(white: 1, alpha: 0.08)).cgColor
        button.contentTintColor = s.state == .waiting && !flashing ? NSColor(white: 1, alpha: 0.75) : .white
        if button.title != text { button.title = text }
        row.isHidden = false

        let key = "\(s.project) \(s.state)"
        if key != lastKey { lastKey = key; log("claude: \(key)") }
    }

    static func label(_ s: ClaudeSession, busyOthers: Int) -> String {
        let age = Int(Date().timeIntervalSince(s.since))
        var text: String
        switch s.state {
        case .thinking: text = "Düşünüyor…"
        case .tool(let name): text = age >= 5 ? "\(name) · \(age) sn" : name
        case .waiting: text = "Sıra sende"
        }
        if !s.project.isEmpty { text = "\(s.project) · \(text)" }
        if busyOthers > 0 { text += "  +\(busyOthers)" }
        return text
    }

    /// Brings the terminal forward (the first one running, in order of how likely it hosts Claude).
    @objc private func openTerminal() {
        for bid in Self.terminals {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first {
                app.activate()
                return
            }
        }
    }

    /// For the self-test: the state Şerit would show right now.
    static func debugSnapshot() -> String {
        guard let s = ClaudeTranscripts.recent().first else { return "son 20 dakikada oturum yok" }
        return "\(s.project): \(s.state)"
    }
}
