// From a Claude Code session to the terminal tab it runs in.
import AppKit
import Darwin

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
