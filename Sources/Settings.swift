import Foundation
import Combine

/// Writes to stderr, which the LaunchAgent (or `brew services`) sends to a log file.
/// The file trims itself to its last 512 KB once it passes 2 MB.
func log(_ s: String) {
    FileHandle.standardError.write(Data("\(Date()) \(s)\n".utf8))
    LogTrim.count += 1
    if LogTrim.count % 200 == 0 { LogTrim.trimIfNeeded() }
}

enum LogTrim {
    static var count = 0
    /// Wherever stderr was pointed: ~/Library/Logs/serit.log from the LaunchAgent,
    /// Homebrew's own log folder under `brew services`. Nothing to trim on a terminal.
    static let url: URL = {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        var st = stat()
        if fstat(2, &st) == 0, st.st_mode & S_IFMT == S_IFREG, fcntl(2, F_GETPATH, &buf) == 0 { return URL(fileURLWithPath: String(cString: buf)) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/serit.log")
    }()
    static func trimIfNeeded() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 2_000_000,
              let h = try? FileHandle(forUpdating: url) else { return }
        defer { try? h.close() }
        try? h.seek(toOffset: UInt64(size - 512_000))
        guard let tail = try? h.readToEnd() else { return }
        try? h.truncate(atOffset: 0)
        h.write(tail)   // stderr is opened with O_APPEND, so later writes land after this
    }
}

/// All user-facing settings, persisted in UserDefaults. Changing anything posts
/// `Settings.changed`, and the app rebuilds the Touch Bar.
final class Settings: ObservableObject {
    static let shared = Settings()
    static let changed = Notification.Name("SeritSettingsChanged")
    private let d = UserDefaults.standard
    private var bag = Set<AnyCancellable>()

    // General
    @Published var enabled: Bool
    @Published var fullWidth: Bool
    @Published var showTrayButton: Bool
    // Widgets
    @Published var showDock: Bool
    @Published var showMedia: Bool
    @Published var showVolume: Bool
    @Published var showBrightness: Bool
    @Published var showKeyboardLight: Bool
    @Published var showStatus: Bool
    @Published var showScreenshot: Bool
    @Published var showAppKeys: Bool
    @Published var showClaude: Bool
    // Dock
    @Published var dockPinned: Bool
    @Published var dockBadges: Bool
    @Published var dockHideFinder: Bool
    @Published var dockTapFrontmostHides: Bool
    // Status
    @Published var statusWeather: Bool
    @Published var statusBattery: Bool
    @Published var statusClock: Bool
    @Published var statusEvent: Bool
    @Published var weatherAuto: Bool
    @Published var weatherCity: String
    @Published var weatherLat: Double
    @Published var weatherLon: Double

    // swiftlint:disable:next function_body_length
    private init() {
        let defaults = UserDefaults.standard
        func b(_ k: String, _ def: Bool) -> Bool { defaults.object(forKey: k) as? Bool ?? def }
        enabled = b("enabled", true)
        fullWidth = b("fullWidth", false)
        showTrayButton = b("showTrayButton", true)
        showDock = b("showDock", true)
        showMedia = b("showMedia", true)
        showVolume = b("showVolume", true)
        showBrightness = b("showBrightness", true)
        showKeyboardLight = b("showKeyboardLight", true)
        showStatus = b("showStatus", true)
        showScreenshot = b("showScreenshot", true)
        showAppKeys = b("showAppKeys", false)   // off unless asked for: the Dock needs the room more
        showClaude = b("showClaude", true)
        dockPinned = b("dockPinned", false)
        dockBadges = b("dockBadges", true)
        dockHideFinder = b("dockHideFinder", false)
        dockTapFrontmostHides = b("dockTapFrontmostHides", true)
        statusWeather = b("statusWeather", true)
        statusBattery = b("statusBattery", true)
        statusClock = b("statusClock", true)
        statusEvent = b("statusEvent", true)
        weatherAuto = b("weatherAuto", true)
        weatherCity = defaults.string(forKey: "weatherCity") ?? "Karlsruhe"
        weatherLat = defaults.object(forKey: "weatherLat") as? Double ?? 49.0094
        weatherLon = defaults.object(forKey: "weatherLon") as? Double ?? 8.4044

        // Persist + notify on every change (debounced so a burst of edits rebuilds once).
        let mirror: [(String, AnyPublisher<Any, Never>)] = [
            ("enabled", $enabled.map { $0 as Any }.eraseToAnyPublisher()),
            ("fullWidth", $fullWidth.map { $0 as Any }.eraseToAnyPublisher()),
            ("showTrayButton", $showTrayButton.map { $0 as Any }.eraseToAnyPublisher()),
            ("showDock", $showDock.map { $0 as Any }.eraseToAnyPublisher()),
            ("showMedia", $showMedia.map { $0 as Any }.eraseToAnyPublisher()),
            ("showVolume", $showVolume.map { $0 as Any }.eraseToAnyPublisher()),
            ("showBrightness", $showBrightness.map { $0 as Any }.eraseToAnyPublisher()),
            ("showKeyboardLight", $showKeyboardLight.map { $0 as Any }.eraseToAnyPublisher()),
            ("showStatus", $showStatus.map { $0 as Any }.eraseToAnyPublisher()),
            ("showScreenshot", $showScreenshot.map { $0 as Any }.eraseToAnyPublisher()),
            ("showAppKeys", $showAppKeys.map { $0 as Any }.eraseToAnyPublisher()),
            ("showClaude", $showClaude.map { $0 as Any }.eraseToAnyPublisher()),
            ("dockPinned", $dockPinned.map { $0 as Any }.eraseToAnyPublisher()),
            ("dockBadges", $dockBadges.map { $0 as Any }.eraseToAnyPublisher()),
            ("dockHideFinder", $dockHideFinder.map { $0 as Any }.eraseToAnyPublisher()),
            ("dockTapFrontmostHides", $dockTapFrontmostHides.map { $0 as Any }.eraseToAnyPublisher()),
            ("statusWeather", $statusWeather.map { $0 as Any }.eraseToAnyPublisher()),
            ("statusBattery", $statusBattery.map { $0 as Any }.eraseToAnyPublisher()),
            ("statusClock", $statusClock.map { $0 as Any }.eraseToAnyPublisher()),
            ("statusEvent", $statusEvent.map { $0 as Any }.eraseToAnyPublisher()),
            ("weatherAuto", $weatherAuto.map { $0 as Any }.eraseToAnyPublisher()),
            ("weatherCity", $weatherCity.map { $0 as Any }.eraseToAnyPublisher()),
            ("weatherLat", $weatherLat.map { $0 as Any }.eraseToAnyPublisher()),
            ("weatherLon", $weatherLon.map { $0 as Any }.eraseToAnyPublisher()),
        ]
        for (key, pub) in mirror {
            pub.dropFirst().sink { [d] v in d.set(v, forKey: key) }.store(in: &bag)
        }
        Publishers.MergeMany(mirror.map { $0.1.dropFirst().map { _ in () }.eraseToAnyPublisher() })
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { NotificationCenter.default.post(name: Settings.changed, object: nil) }
            .store(in: &bag)
    }
}
