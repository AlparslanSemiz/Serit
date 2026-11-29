import AppKit
import IOKit.ps

enum Battery {
    static func read() -> (percent: Int, charging: Bool, onAC: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            return (Int((Double(cur) / Double(Swift.max(max, 1)) * 100).rounded()),
                    d[kIOPSIsChargingKey] as? Bool ?? false,
                    (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue)
        }
        return nil
    }

    /// iOS-style battery: a soft rounded body, the level as a fill, the percentage inside,
    /// and a small bolt inside the body while it's on power.
    static func image(percent: Int, charging: Bool, onAC: Bool) -> NSImage {
        let powered = charging || onAC
        let p = CGFloat(min(100, max(0, percent))) / 100
        return NSImage(size: NSSize(width: 42, height: 20), flipped: false) { _ in
            let body = NSRect(x: 1, y: 2.5, width: 35, height: 15)
            let low = percent <= 20 && !powered
            // body
            NSColor(white: 1, alpha: 0.18).setFill()
            NSBezierPath(roundedRect: body, xRadius: 5, yRadius: 5).fill()
            // level
            let top: NSColor = powered ? NSColor(srgbRed: 0.33, green: 0.86, blue: 0.47, alpha: 1)
                : low ? NSColor(srgbRed: 1.0, green: 0.36, blue: 0.33, alpha: 1) : NSColor(white: 1, alpha: 0.58)
            let bottom: NSColor = powered ? NSColor(srgbRed: 0.20, green: 0.72, blue: 0.35, alpha: 1)
                : low ? NSColor(srgbRed: 0.88, green: 0.22, blue: 0.22, alpha: 1) : NSColor(white: 1, alpha: 0.42)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: body, xRadius: 5, yRadius: 5).addClip()
            NSGradient(colors: [top, bottom])!.draw(in: NSRect(x: body.minX, y: body.minY, width: body.width * max(p, 0.06), height: body.height), angle: -90)
            NSGraphicsContext.restoreGraphicsState()
            // nub
            NSColor(white: 1, alpha: 0.45).setFill()
            let nub = NSBezierPath()
            nub.move(to: NSPoint(x: 37.2, y: 7)); nub.line(to: NSPoint(x: 37.2, y: 13))
            nub.curve(to: NSPoint(x: 37.2, y: 7), controlPoint1: NSPoint(x: 40.3, y: 12.5), controlPoint2: NSPoint(x: 40.3, y: 7.5))
            nub.fill()
            // Percentage: white over the empty part, dark over the fill, split exactly at the
            // fill edge so it reads at any level.
            let fillRect = NSRect(x: body.minX, y: body.minY, width: body.width * max(p, 0.06), height: body.height)
            let font = NSFont.systemFont(ofSize: 11, weight: .bold)
            let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 11) } ?? font
            let text = "\(percent)" as NSString
            let ts = text.size(withAttributes: [.font: rounded])
            let boltW: CGFloat = powered ? 7 : 0
            let x = body.midX - (ts.width + boltW) / 2
            let textPoint = NSPoint(x: x + boltW, y: body.midY - ts.height / 2 + 0.5)
            // White digits over a translucent fill read at every level; a faint shadow lifts them.
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow(); shadow.shadowColor = NSColor(white: 0, alpha: 0.55); shadow.shadowBlurRadius = 1.2; shadow.shadowOffset = .zero
            shadow.set()
            text.draw(at: textPoint, withAttributes: [.font: rounded, .foregroundColor: NSColor.white])
            NSGraphicsContext.restoreGraphicsState()
            if powered {
                let bx = x - 1, by = body.minY + 2.5
                let bolt = NSBezierPath()
                bolt.move(to: NSPoint(x: bx + 5, y: by + 10)); bolt.line(to: NSPoint(x: bx + 1, y: by + 4.5)); bolt.line(to: NSPoint(x: bx + 3.6, y: by + 4.5))
                bolt.line(to: NSPoint(x: bx + 2.6, y: by)); bolt.line(to: NSPoint(x: bx + 6.4, y: by + 5.6)); bolt.line(to: NSPoint(x: bx + 3.8, y: by + 5.6))
                bolt.close()
                NSColor.white.setFill(); bolt.fill()
            }
            return true
        }
    }
}
