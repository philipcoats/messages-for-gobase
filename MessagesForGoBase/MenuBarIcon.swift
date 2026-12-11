import AppKit

/// The menu bar icon: GoBase's tilted house with the Messages bubble cut out of it, from the app icon
/// (docs/icon/messages-for-gobase-icon.svg). A template image, so macOS colors it for the menu bar.
enum MenuBarIcon {
    enum State { case clear, unanswered, attention }

    private static var cache: [State: NSImage] = [:]

    static func image(_ state: State) -> NSImage {
        if let image = cache[state] { return image }
        let image = NSImage(size: NSSize(width: 19, height: 18), flipped: true) { _ in
            draw(state)
            return true
        }
        image.isTemplate = true
        cache[state] = image
        return image
    }

    /// The app icon's 1024-point drawing, scaled so the house fills the 18-point height.
    private static func draw(_ state: State) {
        guard let context = NSGraphicsContext.current else { return }
        let scale: CGFloat = 16.6 / 590
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: (x - 202) * scale + 0.4, y: (y - 206) * scale + 0.7) }

        // The house: the icon's pentagon, corners rounded like its stroke.
        let house = NSBezierPath()
        house.move(to: p(465, 212))
        for (x, y) in [(785, 375), (733, 733), (372, 790), (208, 465)] as [(CGFloat, CGFloat)] { house.line(to: p(x, y)) }
        house.close()
        house.lineJoinStyle = .round
        house.lineWidth = 30 * scale
        NSColor.black.setFill()
        NSColor.black.setStroke()
        house.fill()
        house.stroke()

        // The bubble, cut out (a bit larger than in the app icon, so it reads at this size).
        context.compositingOperation = .destinationOut
        let grow: CGFloat = 1.18
        func q(_ x: CGFloat, _ y: CGFloat) -> NSPoint { p(518 + (x - 518) * grow, 518 + (y - 518) * grow) }
        let topLeft = q(368, 414), bottomRight = q(668, 622)
        let bubble = NSBezierPath(roundedRect: NSRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x,
                                                      height: bottomRight.y - topLeft.y),
                                  xRadius: 74 * grow * scale, yRadius: 74 * grow * scale)
        bubble.fill()
        let tail = NSBezierPath()
        tail.move(to: q(418, 592)); tail.line(to: q(382, 672)); tail.line(to: q(486, 612)); tail.close()
        tail.fill()

        // Inside the bubble: three dots, or "!" when setup isn't finished or something needs attention.
        context.compositingOperation = .sourceOver
        let r = 25 * grow * scale
        switch state {
        case .attention:
            let top = q(518, 452), bottom = q(518, 584)
            NSBezierPath(roundedRect: NSRect(x: top.x - r * 0.8, y: top.y - r * 0.6, width: r * 1.6, height: (bottom.y - top.y) * 0.62),
                         xRadius: r * 0.8, yRadius: r * 0.8).fill()
            NSBezierPath(ovalIn: NSRect(x: bottom.x - r * 0.85, y: bottom.y - r * 1.4, width: r * 1.7, height: r * 1.7)).fill()
        case .clear, .unanswered:
            for x in [452, 518, 584] as [CGFloat] {
                let c = q(x, 518)
                NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).fill()
            }
        }

        // Unanswered conversations: a dot at the top right, with a clear ring around it.
        if state == .unanswered {
            let dot = NSRect(x: 13.4, y: 0.3, width: 5.2, height: 5.2)
            context.compositingOperation = .destinationOut
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.3, dy: -1.3)).fill()
            context.compositingOperation = .sourceOver
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}
