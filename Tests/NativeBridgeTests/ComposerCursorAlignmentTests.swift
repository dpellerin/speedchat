import AppKit
import ChatCore
import SwiftUI
import Testing
@testable import SpeedChat

@MainActor
private func findSubview<T: NSView>(of type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    for child in view.subviews {
        if let found = findSubview(of: type, in: child) { return found }
    }
    return nil
}

/// Finds the ink bounding box (in top-down points relative to `rect` in `view`)
/// of pixels that differ from the uniform background color, inset from the edges
/// to exclude the surrounding rounded border stroke.
@MainActor
private func measureInkBounds(in view: NSView, rect: NSRect) -> NSRect? {
    guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
    view.cacheDisplay(in: rect, to: rep)

    let width = rep.pixelsWide
    let height = rep.pixelsHigh
    guard width > 4, height > 4 else { return nil }
    let scaleX = CGFloat(width) / rect.width
    let scaleY = CGFloat(height) / rect.height

    let insetX = Int(ceil(2.0 * scaleX))
    let insetY = Int(ceil(3.0 * scaleY))
    guard let bg = rep.colorAt(x: width - insetX - 2, y: height / 2)?.usingColorSpace(.sRGB) else { return nil }

    var minX = width
    var maxX = -1
    var minY = height
    var maxY = -1

    for y in insetY..<(height - insetY) {
        for x in insetX..<(width - insetX) {
            guard let px = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            let diff = abs(px.redComponent - bg.redComponent)
                + abs(px.greenComponent - bg.greenComponent)
                + abs(px.blueComponent - bg.blueComponent)
            if diff > 0.03 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
    }

    guard maxX >= minX, maxY >= minY else { return nil }
    return NSRect(
        x: CGFloat(minX) / scaleX,
        y: CGFloat(minY) / scaleY,
        width: CGFloat(maxX - minX + 1) / scaleX,
        height: CGFloat(maxY - minY + 1) / scaleY
    )
}

@MainActor
@Test func composerCursorAndPlaceholderAlignWithTypedText() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    let store = ChatStore()
    store.session.receive(BridgeEvent(type: "ready", model: "example/router"))
    #expect(store.session.phase == .ready)

    let suite = "speedchat-cursor-test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let tempConfig = FileManager.default.temporaryDirectory
        .appendingPathComponent("speedchat-cursor-test-\(UUID().uuidString).json")
    let preferences = Preferences(defaults: defaults, configURL: tempConfig)
    let scroll = TranscriptScroll()

    let panelView = PanelView(
        store: store,
        preferences: preferences,
        scroll: scroll,
        settings: {},
        dismiss: {}
    )
    let hostingView = NSHostingView(rootView: panelView)
    let window = NSWindow(
        contentRect: NSRect(x: 100, y: 100, width: 520, height: 640),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: false
    )
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = hostingView
    hostingView.frame = window.contentView!.bounds
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    window.displayIfNeeded()
    hostingView.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    window.displayIfNeeded()
    hostingView.layoutSubtreeIfNeeded()

    let textView = try #require(findSubview(of: ComposerTextView.self, in: hostingView))
    let scrollView = try #require(textView.enclosingScrollView)
    let scrollRectInHost = scrollView.convert(scrollView.bounds, to: hostingView)

    textView.layoutManager?.ensureLayout(for: textView.textContainer!)
    let cursorScreenRect = textView.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
    let scrollScreenRect = window.convertToScreen(scrollView.convert(scrollView.bounds, to: nil))
    let cursorInScroll = NSRect(
        x: cursorScreenRect.minX - scrollScreenRect.minX,
        y: scrollScreenRect.maxY - cursorScreenRect.maxY,
        width: cursorScreenRect.width,
        height: cursorScreenRect.height
    )

    let placeholderInk = try #require(measureInkBounds(in: hostingView, rect: scrollRectInHost))

    store.draft = "Message SpeedChat"
    hostingView.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    window.displayIfNeeded()
    hostingView.layoutSubtreeIfNeeded()

    let typedInk = try #require(measureInkBounds(in: hostingView, rect: scrollRectInHost))

    // Placeholder text should match typed text in position and size.
    #expect(
        abs(placeholderInk.minX - typedInk.minX) <= 1.0,
        "Placeholder X differs from typed text: placeholder=\(placeholderInk), typed=\(typedInk)"
    )
    #expect(
        abs(placeholderInk.minY - typedInk.minY) <= 1.0,
        "Placeholder Y differs from typed text: placeholder=\(placeholderInk), typed=\(typedInk)"
    )
    #expect(
        abs(placeholderInk.height - typedInk.height) <= 1.0,
        "Placeholder height differs from typed text: placeholder=\(placeholderInk), typed=\(typedInk)"
    )

    // Cursor should sit immediately to the left of the placeholder ink (never overlapping it)
    // and vertically align with the placeholder text.
    #expect(
        cursorInScroll.minX <= placeholderInk.minX + 0.5 && placeholderInk.minX - cursorInScroll.minX <= 2.0,
        "Cursor X misaligned with placeholder ink: cursor=\(cursorInScroll), placeholder=\(placeholderInk)"
    )
    #expect(
        abs(cursorInScroll.midY - placeholderInk.midY) <= 2.0,
        "Cursor Y misaligned with placeholder ink: cursor=\(cursorInScroll), placeholder=\(placeholderInk)"
    )
}
