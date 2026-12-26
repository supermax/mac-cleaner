import AppKit
import DevSpaceCore

/// The app icon's drive, drawn as a one-colour template image so it matches the menu bar in light and dark mode.
/// When storage is short, a badge (! for a warning, a filled dot when urgent) is added to it.
enum MenuBarIcon {
    static func image(for level: StoragePressure.Level?) -> NSImage {
        let size = NSSize(width: 20, height: 16)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            // Drive body: the rounded rectangle of the app icon.
            let body = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 2, width: 15, height: 12), xRadius: 3, yRadius: 3)
            body.lineWidth = 1.5
            body.stroke()
            // The top band with its two status lights, as on the app icon.
            let band = NSBezierPath()
            band.move(to: NSPoint(x: 1.5, y: 9.5)); band.line(to: NSPoint(x: 16.5, y: 9.5))
            band.lineWidth = 1.3
            band.stroke()
            for x in [4.0, 6.6] { NSBezierPath(ovalIn: NSRect(x: x, y: 10.9, width: 1.6, height: 1.6)).fill() }
            // The lower panel with its round disc.
            let panel = NSBezierPath(roundedRect: NSRect(x: 4, y: 4, width: 10, height: 3.6), xRadius: 1.8, yRadius: 1.8)
            panel.fill()
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: NSRect(x: 8.1, y: 4.9, width: 1.8, height: 1.8)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            switch level {
            case .warning?, .urgent?:
                // Clear a gap, then draw the badge at the top right.
                let badge = NSRect(x: 12.5, y: 8.5, width: 7, height: 7)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: badge.insetBy(dx: -1.2, dy: -1.2)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                if level == .urgent {
                    NSBezierPath(ovalIn: badge).fill()
                } else {
                    let ring = NSBezierPath(ovalIn: badge.insetBy(dx: 0.6, dy: 0.6))
                    ring.lineWidth = 1.2
                    ring.stroke()
                    NSBezierPath(rect: NSRect(x: badge.midX - 0.6, y: badge.minY + 3, width: 1.2, height: 2.6)).fill()
                    NSBezierPath(rect: NSRect(x: badge.midX - 0.6, y: badge.minY + 1.4, width: 1.2, height: 1.1)).fill()
                }
            default:
                break
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = switch level {
        case .urgent?: "DevSpace — storage almost full"
        case .warning?: "DevSpace — running short of storage"
        default: "DevSpace"
        }
        return image
    }
}
