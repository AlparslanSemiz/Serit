import AppKit
import IOKit.ps
import CoreLocation
import EventKit

/// Where the weather is for: the Mac's own location when allowed, otherwise the city from Settings.
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    static let shared = LocationProvider()
    private let manager = CLLocationManager()
    private(set) var coordinate: CLLocationCoordinate2D?
    private(set) var place: String?
    private var lastRequest = Date.distantPast
    var onChange: (() -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func refreshIfNeeded() {
        guard Settings.shared.weatherAuto, Date().timeIntervalSince(lastRequest) > 30 * 60 else { return }
        lastRequest = Date()
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorized: manager.requestLocation()
        default: break
        }
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        if m.authorizationStatus == .authorizedAlways || m.authorizationStatus == .authorized { m.requestLocation() }
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        // City-level is plenty for weather; don't keep more precision than that.
        coordinate = CLLocationCoordinate2D(latitude: (loc.coordinate.latitude * 100).rounded() / 100,
                                            longitude: (loc.coordinate.longitude * 100).rounded() / 100)
        CLGeocoder().reverseGeocodeLocation(loc) { [weak self] marks, _ in
            self?.place = marks?.first?.locality
            DispatchQueue.main.async { self?.onChange?() }
        }
        onChange?()
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        log("location unavailable: \(error.localizedDescription)")
    }
}

/// Current conditions from Open-Meteo (free, no API key). City-level coordinates only.
final class Weather {
    static let shared = Weather()
    private(set) var temp: Int?
    private(set) var symbol = "cloud.fill"
    private var lastFetch = Date.distantPast
    private var lastCoord: (Double, Double)?
    var onChange: (() -> Void)?

    var coordinate: (Double, Double) {
        if Settings.shared.weatherAuto, let c = LocationProvider.shared.coordinate { return (c.latitude, c.longitude) }
        return (Settings.shared.weatherLat, Settings.shared.weatherLon)
    }
    var placeName: String {
        if Settings.shared.weatherAuto, let p = LocationProvider.shared.place { return p }
        return Settings.shared.weatherCity
    }

    func refreshIfNeeded(force: Bool = false) {
        let c = coordinate
        let moved = lastCoord.map { abs($0.0 - c.0) > 0.05 || abs($0.1 - c.1) > 0.05 } ?? true
        guard force || moved || Date().timeIntervalSince(lastFetch) > 20 * 60 else { return }
        lastFetch = Date(); lastCoord = c
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(c.0)&longitude=\(c.1)&current=temperature_2m,weather_code,is_day")!
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cur = j["current"] as? [String: Any] else {
                DispatchQueue.main.async { self.lastFetch = Date().addingTimeInterval(-18 * 60) }   // retry in ~2 min
                return
            }
            let t = (cur["temperature_2m"] as? Double).map { Int($0.rounded()) }
            let code = cur["weather_code"] as? Int ?? 3
            let day = (cur["is_day"] as? Int ?? 1) == 1
            DispatchQueue.main.async {
                self.temp = t
                self.symbol = Self.symbol(code, day: day)
                self.onChange?()
            }
        }.resume()
    }

    struct Hour { let time: String; let temp: Int; let symbol: String; let rain: Int }

    /// The coming hours, for the panel behind the weather key. Empty when the answer doesn't come.
    func hourly(_ done: @escaping ([Hour]) -> Void) {
        let c = coordinate
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(c.0)&longitude=\(c.1)"
                      + "&hourly=temperature_2m,weather_code,precipitation_probability,is_day&forecast_hours=7&timezone=auto")!
        var request = URLRequest(url: url); request.timeoutInterval = 4
        URLSession.shared.dataTask(with: request) { data, _, _ in
            var out: [Hour] = []
            if let data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let h = j["hourly"] as? [String: Any],
               let times = h["time"] as? [String], let temps = h["temperature_2m"] as? [Double], let codes = h["weather_code"] as? [Int] {
                let rain = h["precipitation_probability"] as? [Any] ?? []
                let day = h["is_day"] as? [Int] ?? []
                for i in 0..<min(times.count, temps.count, codes.count) {
                    out.append(Hour(time: String(times[i].suffix(5)), temp: Int(temps[i].rounded()),
                                    symbol: Self.symbol(codes[i], day: i < day.count ? day[i] == 1 : true),
                                    rain: i < rain.count ? rain[i] as? Int ?? 0 : 0))
                }
            }
            DispatchQueue.main.async { done(out) }
        }.resume()
    }

    static func symbol(_ code: Int, day: Bool) -> String {
        switch code {
        case 0: return day ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: return day ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }
}

/// The next calendar event in the coming few hours. It takes the place of the weather and the
/// clock for the ten minutes before it starts, so nothing on the bar has to move for it.
final class NextEvent {
    static let shared = NextEvent()
    static let soon: TimeInterval = 10 * 60
    static let justStarted: TimeInterval = 5 * 60

    /// The event to count down to right now, with the minutes left (0 once it has begun).
    func imminent(now: Date = Date()) -> (title: String, minutes: Int)? {
        guard Settings.shared.statusEvent, let e = event, let start = e.startDate else { return nil }
        let left = start.timeIntervalSince(now)
        guard left < Self.soon, -left < Self.justStarted else { return nil }
        return (e.title ?? "", max(0, Int((left / 60).rounded(.up))))
    }
    private let store = EKEventStore()
    private(set) var event: EKEvent?
    private var asked = false
    private var lastLoad = Date.distantPast
    var onChange: (() -> Void)?

    init() {
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.lastLoad = .distantPast; self?.refresh()
        }
    }

    func refresh() {
        guard Settings.shared.statusEvent else { event = nil; return }
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .notDetermined && !asked {
            asked = true
            store.requestFullAccessToEvents { [weak self] _, _ in DispatchQueue.main.async { self?.lastLoad = .distantPast; self?.refresh() } }
            return
        }
        guard status == .fullAccess, Date().timeIntervalSince(lastLoad) > 60 else { return }
        lastLoad = Date()
        let now = Date()
        let pred = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(8 * 3600), calendars: nil)
        let next = store.events(matching: pred)
            .filter { !$0.isAllDay && $0.startDate > now.addingTimeInterval(-Self.justStarted) }
            .sorted { $0.startDate < $1.startDate }
            .first
        if next?.eventIdentifier != event?.eventIdentifier || next?.startDate != event?.startDate {
            event = next
            onChange?()
        }
    }
}

final class StatusWidget: NSObject {
    static let id = NSTouchBarItem.Identifier("local.serit.status")
    private let weatherButton = NSButton()
    private let batteryView = NSImageView()
    private let clockButton = NSButton()
    private let eventButton = NSButton()
    private var timer: Timer?
    private lazy var weatherWidth: NSLayoutConstraint = {
        let c = weatherButton.widthAnchor.constraint(equalToConstant: 0); c.isActive = true; return c
    }()
    private lazy var clockWidth: NSLayoutConstraint = {
        let c = clockButton.widthAnchor.constraint(equalToConstant: 0); c.isActive = true; return c
    }()
    private lazy var eventWidth: NSLayoutConstraint = {
        let c = eventButton.widthAnchor.constraint(equalToConstant: 0); c.isActive = true; return c
    }()
    private static let spacing: CGFloat = 10
    /// The forecast opens inside the main bar, like the other panels.
    weak var main: MainBarView?
    private let clockFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()

    func makeItem() -> NSTouchBarItem {
        let item = NSCustomTouchBarItem(identifier: Self.id)
        let s = Settings.shared
        for b in [weatherButton, clockButton] {
            b.isBordered = false
            b.imagePosition = .imageLeading
            b.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
            b.contentTintColor = .white
        }
        weatherButton.target = self; weatherButton.action = #selector(openWeather)
        eventButton.isBordered = false
        eventButton.font = .systemFont(ofSize: 13, weight: .medium)
        eventButton.contentTintColor = .white
        eventButton.image = NSImage(systemSymbolName: "calendar", accessibilityDescription: nil)
        eventButton.imagePosition = .imageLeading
        eventButton.target = self; eventButton.action = #selector(openCalendar)
        eventButton.isHidden = true
        // It gets exactly the room of the weather and the clock it stands in for; a long title ends in "…".
        eventButton.lineBreakMode = .byTruncatingTail
        eventButton.cell?.truncatesLastVisibleLine = true
        eventButton.alignment = .left
        for v in [weatherButton, batteryView, clockButton] as [NSView] {
            v.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        NextEvent.shared.onChange = { [weak self] in self?.render() }
        NextEvent.shared.refresh()
        clockButton.target = self; clockButton.action = #selector(openCalendar)
        var views: [NSView] = []
        if s.statusWeather { views.append(weatherButton) }
        if s.statusBattery { views.append(batteryView) }
        if s.statusEvent { views.append(eventButton) }
        if s.statusClock { views.append(clockButton) }
        let row = NSStackView(views: views)
        row.spacing = Self.spacing
        row.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 4)
        item.view = row
        item.visibilityPriority = .high

        Weather.shared.onChange = { [weak self] in self?.render() }
        LocationProvider.shared.onChange = { Weather.shared.refreshIfNeeded() }
        LocationProvider.shared.refreshIfNeeded()
        Weather.shared.refreshIfNeeded()
        render()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            LocationProvider.shared.refreshIfNeeded()
            Weather.shared.refreshIfNeeded()
            NextEvent.shared.refresh()
            self?.render()
        }
        return item
    }
    deinit { timer?.invalidate() }

    private func render() {
        let w = Weather.shared
        weatherButton.image = NSImage(systemSymbolName: w.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.white, .systemYellow]))
        weatherButton.title = w.temp.map { " \($0)°" } ?? " –"
        weatherButton.toolTip = w.placeName
        // "7°" is narrower than "12°": the key only ever grows, so a new reading doesn't nudge the row.
        let fit = weatherButton.intrinsicContentSize.width.rounded(.up)
        if fit > weatherWidth.constant { weatherWidth.constant = fit }

        if let b = Battery.read() {
            batteryView.image = Battery.image(percent: b.percent, charging: b.charging, onAC: b.onAC)
            batteryView.isHidden = false
        } else { batteryView.isHidden = true }

        clockButton.title = clockFmt.string(from: Date())
        let clockFit = clockButton.intrinsicContentSize.width.rounded(.up)
        if clockFit > clockWidth.constant { clockWidth.constant = clockFit }

        // About to start: "5 dk · Toplantı" in the room of the weather and the clock, which step
        // aside until it has begun. The row keeps its width, so nothing beside it moves.
        let s = Settings.shared
        if let e = NextEvent.shared.imminent() {
            var room = (s.statusWeather ? weatherWidth.constant : 0) + (s.statusClock ? clockWidth.constant : 0)
            if s.statusWeather && s.statusClock { room += Self.spacing }
            eventWidth.constant = room > 60 ? room : 130
            eventButton.title = " " + (e.minutes > 0 ? "\(e.minutes) dk" : "Şimdi") + " · " + e.title
            eventButton.isHidden = false; weatherButton.isHidden = true; clockButton.isHidden = true
        } else {
            eventButton.isHidden = true; weatherButton.isHidden = false; clockButton.isHidden = false
        }
    }

    /// For scripts, which can't touch the bar: "weather" opens the forecast.
    func debug(_ what: String) { if what == "weather" { openWeather() } }

    // MARK: forecast panel

    private func forecastPanel(_ hours: [Weather.Hour]) -> NSView {
        func text(_ t: String, dim: Bool = false) -> NSTextField {
            let l = NSTextField(labelWithString: t)
            l.font = .monospacedDigitSystemFont(ofSize: dim ? 11 : 13, weight: dim ? .regular : .medium)
            l.textColor = dim ? NSColor(white: 1, alpha: 0.55) : .white
            return l
        }
        let place = NSButton(title: Weather.shared.placeName, target: self, action: #selector(openWeatherApp))
        place.isBordered = false
        place.font = .systemFont(ofSize: 13, weight: .medium)
        place.contentTintColor = .white
        place.image = NSImage(systemSymbolName: "location.fill", accessibilityDescription: nil)
        place.imagePosition = .imageLeading
        var views: [NSView] = [place]
        for h in hours {
            let icon = NSImageView(image: NSImage(systemSymbolName: h.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.white, .systemYellow])) ?? NSImage())
            var cell: [NSView] = [text(h.time, dim: true), icon, text("\(h.temp)°")]
            // Rain worth knowing about, in the blue the Weather app uses for it.
            if h.rain >= 20 {
                let rain = text("%\(h.rain)", dim: true)
                rain.textColor = .systemTeal
                cell.append(rain)
            }
            let stack = NSStackView(views: cell); stack.spacing = 4
            views.append(stack)
        }
        let row = NSStackView(views: views)
        row.distribution = .equalSpacing
        let close = TB.button("chevron.right", width: 40, bright: false, target: self, action: #selector(closePanel))
        return MainBarView.panelRow([row], close: close)
    }

    @objc private func closePanel() { main?.closePanel() }

    /// The coming hours on the bar; the Weather app is one more tap away (on the place name),
    /// and opens straight away when there is no forecast to show.
    @objc private func openWeather() {
        guard let main else { openWeatherApp(); return }
        Weather.shared.hourly { [weak self] hours in
            guard let self, !hours.isEmpty else { self?.openWeatherApp(); return }
            main.show(self.forecastPanel(hours), autoClose: 8)
        }
    }

    @objc private func openWeatherApp() {
        main?.closePanel()
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.weather") {
            NSWorkspace.shared.openApplication(at: u, configuration: .init())
        }
    }
    @objc private func openCalendar() {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: u, configuration: .init())
        }
    }
}
