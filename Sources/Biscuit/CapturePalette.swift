import AppKit
import Carbon

enum CaptureChoice: Int, CaseIterable {
    case area, window, fullScreen, scrolling, edit

    var label: String {
        switch self {
        case .area: return BiscuitLocalization.string("Area")
        case .window: return BiscuitLocalization.string("Window")
        case .fullScreen: return BiscuitLocalization.string("Full Screen")
        case .scrolling: return BiscuitLocalization.string("Scrolling")
        case .edit: return BiscuitLocalization.string("Edit Image")
        }
    }

    var symbol: String {
        switch self {
        case .area: return "rectangle.dashed"
        case .window: return "macwindow"
        case .fullScreen: return "display"
        case .scrolling: return "rectangle.and.arrow.up.right.and.arrow.down.left"
        case .edit: return "square.and.pencil"
        }
    }
}

@MainActor
private final class CaptureTile: NSButton {
    var onHover: (() -> Void)?
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { onHover?() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
}

@MainActor
final class CapturePalette: NSPanel {
    private let choose: (CaptureChoice) -> Void
    private var tiles: [CaptureTile] = []
    private var selection = CaptureChoice.area
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(choose: @escaping (CaptureChoice) -> Void) {
        self.choose = choose
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = BiscuitLocalization.string("Capture Menu")
        setAccessibilityLabel(title)
        isReleasedWhenClosed = false; isFloatingPanel = true; hidesOnDeactivate = false
        backgroundColor = .clear; isOpaque = false; hasShadow = true
        level = .popUpMenu; collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let material = NSVisualEffectView(); material.material = .hudWindow; material.state = .active
        material.appearance = NSAppearance(named: .darkAqua); material.wantsLayer = true
        material.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.84).cgColor
        material.layer?.cornerRadius = 14; material.layer?.masksToBounds = true
        contentView = material
        let row = NSStackView(); row.orientation = .horizontal; row.spacing = 2; row.translatesAutoresizingMaskIntoConstraints = false
        material.addSubview(row)
        for action in CaptureChoice.allCases {
            let button = CaptureTile(); button.title = ""; button.isBordered = false; button.focusRingType = .none
            button.setButtonType(.momentaryChange); button.target = self; button.action = #selector(pressTile(_:)); button.tag = action.rawValue
            button.identifier = NSUserInterfaceItemIdentifier("capture.tile.\(action.rawValue + 1)")
            button.setAccessibilityLabel(action.label); button.toolTip = "\(action.rawValue + 1) · \(action.label)"
            button.wantsLayer = true; button.layer?.cornerRadius = 9
            let number = NSTextField(labelWithString: "\(action.rawValue + 1)")
            number.font = .monospacedDigitSystemFont(ofSize: 9, weight: .medium); number.textColor = .white
            number.alignment = .center; number.wantsLayer = true; number.layer?.cornerRadius = 3
            number.layer?.backgroundColor = NSColor(white: 1, alpha: 0.13).cgColor
            number.widthAnchor.constraint(equalToConstant: 13).isActive = true
            let icon = NSImageView(); icon.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil) ?? NSImage(systemSymbolName: "arrow.up.and.down", accessibilityDescription: nil)
            icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular); icon.contentTintColor = .labelColor
            let label = NSTextField(labelWithString: action.label); label.font = .systemFont(ofSize: 11, weight: .medium)
            for v in [number, icon, label] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; button.addSubview(v) }
            NSLayoutConstraint.activate([button.widthAnchor.constraint(greaterThanOrEqualToConstant: 66), button.heightAnchor.constraint(equalToConstant: 56), number.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 5), number.topAnchor.constraint(equalTo: button.topAnchor, constant: 3), icon.centerXAnchor.constraint(equalTo: button.centerXAnchor), icon.centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: -8), label.centerXAnchor.constraint(equalTo: button.centerXAnchor), label.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 3), label.leadingAnchor.constraint(greaterThanOrEqualTo: button.leadingAnchor, constant: 5), label.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: -5)])
            button.onHover = { [weak self] in self?.select(action) }
            tiles.append(button); row.addArrangedSubview(button)
        }
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 6), row.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -6), row.topAnchor.constraint(equalTo: material.topAnchor, constant: 6), row.bottomAnchor.constraint(equalTo: material.bottomAnchor, constant: -6)])
        setContentSize(material.fittingSize)
    }

    func toggle() {
        if isVisible { orderOut(nil); return }
#if BISCUIT_SMOKE
        guard let screen = BiscuitPresentation.qaScreen() else { return }
#else
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
#endif
        let bounds = screen.visibleFrame
        setFrameOrigin(NSPoint(x: round(bounds.midX - frame.width / 2), y: bounds.minY + 20))
        select(.area)
        _ = BiscuitPresentation.show(self)
    }

    private func select(_ choice: CaptureChoice) {
        selection = choice
        for tile in tiles {
            let chosen = tile.tag == choice.rawValue
            tile.layer?.backgroundColor = chosen ? NSColor.white.withAlphaComponent(0.17).cgColor : NSColor.clear.cgColor
            tile.setAccessibilityValue(chosen ? 1 : 0)
        }
    }
    @objc private func pressTile(_ sender: NSButton) { if let item = CaptureChoice(rawValue: sender.tag) { finish(item) } }
    private func finish(_ choice: CaptureChoice) { orderOut(nil); choose(choice) }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    override func resignKey() { super.resignKey(); if isVisible { orderOut(nil) } }
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.isEmpty else { super.keyDown(with: event); return }
        if let key = event.charactersIgnoringModifiers, let n = Int(key), let choice = CaptureChoice(rawValue: n - 1) { finish(choice); return }
        switch Int(event.keyCode) {
        case kVK_Escape: orderOut(nil)
        case kVK_Return, kVK_ANSI_KeypadEnter: finish(selection)
        case kVK_LeftArrow, kVK_RightArrow:
            let count = tiles.count, delta = Int(event.keyCode) == kVK_LeftArrow ? -1 : 1
            if let next = CaptureChoice(rawValue: (selection.rawValue + delta + count) % count) { select(next) }
        default: super.keyDown(with: event)
        }
    }
}

/// Read-only Carbon inventory. System screenshot shortcuts are changed only by the user in Keyboard Settings.
enum SystemShortcutInventory {
    struct Chord: Hashable { let code: UInt32; let modifiers: UInt32 }
    static func enabled() -> Set<Chord>? {
        var result: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&result) == noErr, let cf = result?.takeRetainedValue(), let entries = cf as? [[String: Any]] else { return nil }
        return Set(entries.compactMap { entry in
            guard (entry[kHISymbolicHotKeyEnabled as String] as? NSNumber)?.boolValue == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? NSNumber,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? NSNumber else { return nil }
            return Chord(code: code.uint32Value, modifiers: modifiers.uint32Value)
        })
    }
    static func conflicts(code: UInt32, modifiers: UInt32, enabled: Set<Chord>?) -> Bool {
        enabled?.contains(Chord(code: code, modifiers: modifiers)) ?? false
    }
}
