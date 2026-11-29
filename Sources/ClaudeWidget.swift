// Claude Code on the Touch Bar: what the agents in the terminal are doing right now.
//
// No hooks, no settings changes: Claude Code already writes every session to
// ~/.claude/projects/<project>/<session>.jsonl and keeps one small file per running
// session in ~/.claude/sessions/<pid>.json. We look at both once a second and read the
// last few records of each transcript to tell "thinking", "running a tool" and
// "your turn" apart.
import AppKit
import Darwin

enum ClaudeState: Equatable {
    case thinking
    case tool(String)
    case waiting
}

struct ClaudeSession: Equatable {
    var id: String         // the session id, which is also the transcript's file name
    var project: String
    var title: String      // the title Claude Code gives the conversation, when it has one
    var state: ClaudeState
    var since: Date        // when the file last changed
    var started: Date
    var path: String
    var pid: pid_t?        // set while the session's process is running

    var name: String { title.isEmpty ? project : title }
}

enum ClaudeTranscripts {
    static let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    static let root = home.appendingPathComponent("projects")
    /// A session whose process is gone and that nobody touched for this long is not shown.
    static let staleAfter: TimeInterval = 20 * 60

    typealias Parsed = (state: ClaudeState, project: String, title: String)
    private static var cache: [String: (stamp: String, parsed: Parsed?)] = [:]
    private static let lock = NSLock()

    /// Session id → pid for every Claude Code process that is running right now.
    static func running() -> [String: pid_t] {
        let dir = home.appendingPathComponent("sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [:] }
        var out: [String: pid_t] = [:]
        for f in files where f.pathExtension == "json" {
            guard let data = try? Data(contentsOf: f), let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = d["pid"] as? Int, let id = d["sessionId"] as? String, kill(pid_t(pid), 0) == 0 else { continue }
            out[id] = pid_t(pid)
        }
        return out
    }

    /// Every session that is running or changed within `staleAfter`, oldest first.
    /// The order never reshuffles, so swiping through them always goes the same way.
    static func recent(now: Date = Date()) -> [ClaudeSession] {
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        let live = running()
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey, .fileSizeKey]
        var out: [ClaudeSession] = []
        var seen = Set<String>()
        lock.lock(); defer { lock.unlock() }
        for dir in projects {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)) else { continue }
            for f in files where f.pathExtension == "jsonl" {
                let id = f.deletingPathExtension().lastPathComponent
                guard let v = try? f.resourceValues(forKeys: keys), let m = v.contentModificationDate,
                      live[id] != nil || now.timeIntervalSince(m) < staleAfter else { continue }
                // Reading and parsing the tail is the expensive part; only redo it when the file changed.
                let stamp = "\(m.timeIntervalSince1970) \(v.fileSize ?? 0)"
                seen.insert(f.path)
                if cache[f.path]?.stamp != stamp {
                    // A tail of nothing but bookkeeping records says nothing: look further back, and
                    // failing that keep what was known, so a session never drops out for a moment.
                    let parsed = readTail(f).flatMap(parse) ?? readTail(f, bytes: 4 * 1024 * 1024).flatMap(parse)
                    cache[f.path] = (stamp, parsed ?? cache[f.path]?.parsed)
                }
                guard let parsed = cache[f.path]?.parsed else { continue }
                out.append(ClaudeSession(id: id, project: parsed.project, title: parsed.title, state: parsed.state, since: m,
                                         started: v.creationDate ?? m, path: f.path, pid: live[id]))
            }
        }
        cache = cache.filter { seen.contains($0.key) }
        return out.sorted { ($0.started, $0.id) < ($1.started, $1.id) }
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

    /// Reads a transcript tail backwards to the last conversation record (and the title, if
    /// one is in sight). Pure, so the self-test can feed it made-up lines.
    static func parse(_ text: String) -> Parsed? {
        var project = "", title = ""
        var state: ClaudeState?
        for line in text.split(separator: "\n").reversed() {
            if state != nil && !title.isEmpty { break }
            // Once the state is known only the title is still wanted; don't decode big records for it.
            if state != nil && !line.contains("\"ai-title\"") && !line.contains("\"custom-title\"") { continue }
            guard let d = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = d["type"] as? String else { continue }   // the first line of a tail is usually cut
            if title.isEmpty, type == "ai-title" || type == "custom-title" {
                title = d["customTitle"] as? String ?? d["aiTitle"] as? String ?? ""
            }
            if state != nil { continue }
            if project.isEmpty, let cwd = d["cwd"] as? String { project = (cwd as NSString).lastPathComponent }
            state = Self.state(type, d)
        }
        return state.map { ($0, project, title) }
    }

    /// What one record says about the session, or nil when it says nothing.
    private static func state(_ type: String, _ d: [String: Any]) -> ClaudeState? {
        if type == "system", let sub = d["subtype"] as? String, ["turn_duration", "stop_hook_summary"].contains(sub) { return .waiting }
        guard type == "assistant" || type == "user", d["isSidechain"] as? Bool != true, d["isMeta"] as? Bool != true,
              let msg = d["message"] as? [String: Any] else { return nil }
        let blocks = msg["content"] as? [[String: Any]] ?? []
        let plain = msg["content"] as? String ?? ""
        let texts = blocks.compactMap { $0["text"] as? String } + blocks.compactMap { $0["content"] as? String } + [plain]
        if texts.contains(where: { $0.hasPrefix("[Request interrupted") }) { return .waiting }

        if type == "user" { return .thinking }   // a prompt or a tool result: the model is up
        if let tool = blocks.last(where: { $0["type"] as? String == "tool_use" }) {
            return .tool(tool["name"] as? String ?? "araç")
        }
        let stop = msg["stop_reason"] as? String
        if stop == "end_turn" || stop == "stop_sequence" || stop == "max_tokens" { return .waiting }
        return .thinking
    }
}

/// Finds the terminal window a session lives in and brings exactly that one forward.
enum ClaudeTerminal {
    static let terminals = ["com.mitchellh.ghostty", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
                            "com.github.wez.wezterm", "org.alacritty", "com.apple.Terminal", "com.anthropic.claudefordesktop"]

    /// Parent and terminal of a process. sysctl answers for root's processes too (`login` sits
    /// between the shell and the terminal app), which proc_pidinfo does not.
    private static func info(_ pid: pid_t) -> (parent: pid_t, tty: String?)? {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return nil }
        let tty = devname(kp.kp_eproc.e_tdev, S_IFCHR).map { "/dev/" + String(cString: $0) }
        return (kp.kp_eproc.e_ppid, tty)
    }

    /// The app a process runs inside: the first regular app up its chain of parents.
    private static func owner(of pid: pid_t) -> NSRunningApplication? {
        var p = pid
        for _ in 0..<12 {
            if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular { return app }
            guard let parent = info(p)?.parent, parent > 1 else { return nil }
            p = parent
        }
        return nil
    }

    /// Returns a short note for the log.
    static func focus(_ s: ClaudeSession) -> String {
        guard let pid = s.pid, let app = owner(of: pid) else {
            // Not running any more, or inside tmux and the like: the likeliest terminal will have to do.
            let app = terminals.lazy.compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }.first
            app?.activate()
            return "no window known, \(app?.bundleIdentifier ?? "no terminal running")"
        }
        let bid = app.bundleIdentifier ?? ""
        if let tty = info(pid)?.tty, let script = script(bid, tty: tty) {
            var err: NSDictionary?
            let found = NSAppleScript(source: script)?.executeAndReturnError(&err).booleanValue ?? false
            if found { return "\(bid) \(tty)" }
            app.activate()
            return "\(bid) \(tty) not selected (\(err?[NSAppleScript.errorMessage] ?? "no such tab")), app only"
        }
        app.activate()
        return "\(bid), app only"
    }

    /// Terminal and iTerm can be asked for the tab that owns a tty; the others only come forward.
    private static func script(_ bundleID: String, tty: String) -> String? {
        switch bundleID {
        case "com.apple.Terminal": return """
            tell application id "com.apple.Terminal"
              repeat with w in windows
                try -- a settings window has no tabs to ask for
                  repeat with t in tabs of w
                    if tty of t is "\(tty)" then
                      if miniaturized of w then set miniaturized of w to false
                      set selected of t to true
                      set index of w to 1
                      activate
                      return true
                    end if
                  end repeat
                end try
              end repeat
            end tell
            return false
            """
        case "com.googlecode.iterm2": return """
            tell application id "com.googlecode.iterm2"
              repeat with w in windows
                try
                  repeat with t in tabs of w
                    repeat with s in sessions of t
                      if tty of s is "\(tty)" then
                        select w
                        select t
                        select s
                        activate
                        return true
                      end if
                    end repeat
                  end repeat
                end try
              end repeat
            end tell
            return false
            """
        default: return nil
        }
    }
}

final class ClaudeWidget: NSObject {
    static let id = NSTouchBarItem.Identifier("local.serit.claude")

    private let pill = ClaudePill()
    private var timer: Timer?
    private var sessions: [ClaudeSession] = []
    private var previous: [String: ClaudeState] = [:]   // per session, from the last look
    private var currentID: String?
    private var litUntil = Date.distantPast
    private var holdUntil = Date.distantPast             // after a swipe the choice is the user's for a while
    private var turnAt = Date.distantFuture             // when the box moves on to the next session by itself
    /// How long each session stays up when there are several. Slow enough to read both lines.
    static let turnEvery: TimeInterval = 8
    private var lastKey = ""
    private let queue = DispatchQueue(label: "local.serit.claude", qos: .utility)

    func makeItem() -> NSTouchBarItem {
        let item = NSCustomTouchBarItem(identifier: Self.id)
        pill.onTap = { [weak self] in self?.openTerminal() }
        pill.onSwipe = { [weak self] in self?.step($0) }
        pill.isHidden = true
        item.view = pill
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

    private func render(_ list: [ClaudeSession], slide: Int = 0) {
        // With several sessions the box walks through them by itself, one every `turnEvery`
        // seconds. A session that just finished its turn jumps the queue (and brightens the box
        // for a few seconds), so "your turn" is never missed. After a swipe the choice is the
        // user's for a while: nothing moves on its own.
        var slide = slide
        var unhurried = false
        let finished = list.first { $0.state == .waiting && previous[$0.id] != nil && previous[$0.id] != .waiting }
        previous = Dictionary(list.map { ($0.id, $0.state) }) { a, _ in a }
        sessions = list
        guard !list.isEmpty else {
            if !pill.isHidden { pill.isHidden = true; log("claude: no session, hidden") }
            pill.crab.working = false
            currentID = nil
            return
        }
        let now = Date()
        if let f = finished, now > holdUntil || f.id == currentID {
            currentID = f.id
            litUntil = now.addingTimeInterval(6)
            turnAt = now.addingTimeInterval(Self.turnEvery)
        } else if slide == 0, list.count > 1, now > turnAt, now > holdUntil, !pill.touching,
                  let i = list.firstIndex(where: { $0.id == currentID }) {
            currentID = list[(i + 1) % list.count].id
            turnAt = now.addingTimeInterval(Self.turnEvery)
            slide = 1; unhurried = true
        }
        if !list.contains(where: { $0.id == currentID }) {
            let busy = list.filter { $0.state != .waiting }
            currentID = (busy.isEmpty ? list : busy).max { $0.since < $1.since }?.id
            turnAt = now.addingTimeInterval(Self.turnEvery)
        }
        // Alone there is nothing to walk to; a second session that turns up waits its full turn.
        if list.count < 2 { turnAt = now.addingTimeInterval(Self.turnEvery) }
        guard let index = list.firstIndex(where: { $0.id == currentID }) else { return }
        let s = list[index]
        pill.crab.working = s.state != .waiting
        pill.lit = Date() < litUntil
        pill.setDots(count: list.count, current: index)
        pill.show(title: s.name, state: Self.label(s), dim: s.state == .waiting && !pill.lit, slide: slide, unhurried: unhurried)
        pill.isHidden = false

        // Every tool call would drown the log; the number of sessions and whose turn it is will do.
        let key = "\(list.count) session(s), \(list.filter { $0.state == .waiting }.count) waiting for you"
        if key != lastKey { lastKey = key; log("claude: \(key)") }
    }

    /// A swipe: on to the next session, or back, round and round.
    private func step(_ by: Int) {
        guard sessions.count > 1, let index = sessions.firstIndex(where: { $0.id == currentID }) else { return }
        currentID = sessions[(index + by + sessions.count) % sessions.count].id
        holdUntil = Date().addingTimeInterval(20)
        turnAt = holdUntil
        litUntil = .distantPast
        render(sessions, slide: by)
    }

    static func label(_ s: ClaudeSession) -> String {
        let age = Int(Date().timeIntervalSince(s.since))
        switch s.state {
        case .thinking: return "Düşünüyor…"
        case .tool(let name):
            // "mcp__server__do_thing" is only worth its last part on a bar this small.
            let short = name.components(separatedBy: "__").last ?? name
            return age >= 5 ? "\(short) · \(age < 60 ? "\(age) sn" : "\(age / 60) dk")" : short
        case .waiting: return "Sıra sende"
        }
    }

    /// Brings forward the terminal tab the shown session runs in.
    private func openTerminal() {
        guard let s = sessions.first(where: { $0.id == currentID }) else { return }
        // Stay on the one just opened for a while; walking on right away would look like a mistake.
        holdUntil = Date().addingTimeInterval(20)
        turnAt = holdUntil
        // Not on the polling queue: the first time, macOS asks for permission and the script waits for the answer.
        DispatchQueue.global(qos: .userInitiated).async {
            let note = ClaudeTerminal.focus(s)
            log("claude: tap → \(note)")
        }
    }

    /// For scripts and the self-test, which can't touch the bar: "claude-next", "claude-previous", "claude-tap".
    func debug(_ what: String) {
        switch what {
        case "claude-next": step(1)
        case "claude-previous": step(-1)
        case "claude-tap": openTerminal()
        default: break
        }
    }

    /// For the self-test: the sessions Şerit would show right now.
    static func debugSnapshot() -> String {
        let all = ClaudeTranscripts.recent()
        guard !all.isEmpty else { return "açık ya da son 20 dakikada değişmiş oturum yok" }
        return all.map { "\($0.name): \(label($0))\($0.pid == nil ? "" : " [pid \($0.pid!)]")" }.joined(separator: "; ")
    }
}
