import AppKit
import Observation
import RevzenCore
import SwiftUI

/// What the preview panel shows.
@MainActor
@Observable
final class PreviewModel {
    var windows: [PreviewWindow] = []
    var images: [CGWindowID: CGImage] = [:]
    var appIcon = NSImage()
    var layout = PreviewLayout(count: 1, edge: .bottom, available: .greatestFiniteMagnitude)
    var edge = DockEdge.bottom

    @ObservationIgnored var onSelect: (PreviewWindow) -> Void = { _ in }
    @ObservationIgnored var onClose: (PreviewWindow) -> Void = { _ in }

    func image(for window: PreviewWindow) -> CGImage? {
        window.windowID.flatMap { images[$0] }
    }
}

/// A borderless panel that floats above the Dock and never takes focus, so
/// the app under the pointer keeps its active state.
@MainActor
final class PreviewPanel: NSPanel {
    static let cornerRadius: CGFloat = 12
    /// The distance of one mouse wheel line, about half a small tile.
    private static let wheelLineWidth: CGFloat = 60

    private let model: PreviewModel

    init(model: PreviewModel) {
        self.model = model
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        // The popover material follows the system light and dark appearance.
        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = Self.cornerRadius
        background.layer?.masksToBounds = true

        let host = NSHostingView(rootView: PreviewGrid(model: model))
        host.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            host.topAnchor.constraint(equalTo: background.topAnchor),
            host.bottomAnchor.constraint(equalTo: background.bottomAnchor)
        ])
        contentView = background
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// A mouse wheel turns only vertically, so it moves a row of tiles that
    /// does not fit the screen sideways.
    override func sendEvent(_ event: NSEvent) {
        guard event.type == .scrollWheel, model.layout.scrolls, !model.edge.isVertical,
            event.scrollingDeltaX == 0, event.scrollingDeltaY != 0,
            let scrollView = contentView.flatMap(Self.scrollView(in:))
        else { return super.sendEvent(event) }
        let clip = scrollView.contentView
        let step = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : Self.wheelLineWidth)
        let end = max(0, (scrollView.documentView?.frame.width ?? 0) - clip.bounds.width)
        clip.scroll(to: NSPoint(x: min(max(0, clip.bounds.minX - step), end), y: clip.bounds.minY))
        scrollView.reflectScrolledClipView(clip)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let found = view as? NSScrollView { return found }
        return view.subviews.lazy.compactMap(scrollView(in:)).first
    }
}

/// Window tiles in a row for a bottom Dock, in a column for a side Dock.
/// They scroll when they do not fit the screen.
struct PreviewGrid: View {
    let model: PreviewModel

    var body: some View {
        Group {
            if model.layout.scrolls {
                ScrollView(model.edge.isVertical ? .vertical : .horizontal) { tiles }
                    .scrollIndicators(.visible)
                    .scrollIndicatorsFlash(trigger: model.windows)
                    // Another app starts at its first window.
                    .id(model.windows.first?.window.pid)
            } else {
                tiles
            }
        }
        .frame(width: model.layout.panelSize.width, height: model.layout.panelSize.height)
    }

    private var tiles: some View {
        let stack =
            model.edge.isVertical
            ? AnyLayout(VStackLayout(spacing: PreviewLayout.spacing))
            : AnyLayout(HStackLayout(spacing: PreviewLayout.spacing))
        return stack {
            ForEach(model.windows) { window in
                PreviewTile(
                    window: window,
                    image: model.image(for: window),
                    appIcon: model.appIcon,
                    imageSize: model.layout.imageSize,
                    onSelect: { model.onSelect(window) },
                    onClose: { model.onClose(window) }
                )
            }
        }
        .padding(PreviewLayout.padding)
    }
}

private struct PreviewTile: View {
    let window: PreviewWindow
    let image: CGImage?
    let appIcon: NSImage
    let imageSize: CGSize
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 4) {
            thumbnail
                .frame(width: imageSize.width, height: imageSize.height)
                .overlay(alignment: .topTrailing) {
                    if isHovered {
                        CloseButton(action: closeClicked)
                    }
                }
            Text(window.title.isEmpty ? " " : window.title)
                .font(.caption)
                .foregroundStyle(isHovered ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: imageSize.width, height: PreviewLayout.titleHeight - 4)
        }
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovered ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear))
                .padding(-4)
        }
        .contentShape(Rectangle())
        .onHover(perform: hoverChanged)
        .onTapGesture(perform: clicked)
        .overlay { MiddleClickCatcher(action: middleClicked) }
        .help(window.title)
        // One button for VoiceOver, with the close as its second action.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.title.isEmpty ? "Untitled window" : window.title)
        .accessibilityValue(window.window.isMinimized ? "Minimized" : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, clicked)
        .accessibilityAction(named: "Close Window", closeClicked)
    }

    @ViewBuilder private var thumbnail: some View {
        if let image {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .opacity(window.window.isMinimized ? 0.6 : 1)
        } else {
            Image(nsImage: appIcon)
                .resizable()
                .scaledToFit()
                .frame(width: min(64, imageSize.height * 0.6))
                .opacity(0.8)
        }
    }
}

extension PreviewTile {
    private func hoverChanged(_ hovering: Bool) {
        isHovered = hovering
        if hovering {
            DebugLog.event(.preview, "tile hovered: \(window.logName)")
        }
    }

    private func clicked() {
        DebugLog.event(.preview, "tile clicked: \(window.logName)")
        onSelect()
    }

    private func closeClicked() {
        DebugLog.event(.preview, "close button on \(window.logName)")
        onClose()
    }

    private func middleClicked() {
        DebugLog.event(.preview, "middle click on \(window.logName)")
        onClose()
    }
}

/// The "x" in the corner of a hovered tile.
private struct CloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.primary, .regularMaterial)
                .font(.system(size: 18))
        }
        .buttonStyle(.plain)
        .help("Close Window")
        .padding(4)
    }
}

/// Catches middle clicks on a tile. SwiftUI has no gesture for the middle
/// button, so an AppKit view takes the hit test for that button only and
/// lets every other event reach the SwiftUI views below it.
private struct MiddleClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        CatcherView()
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.action = action
    }

    final class CatcherView: NSView {
        var action: () -> Void = {}

        override func hitTest(_ point: NSPoint) -> NSView? {
            NSApp.currentEvent?.type == .otherMouseDown ? super.hitTest(point) : nil
        }

        override func otherMouseDown(with event: NSEvent) {
            // Button 2 is the middle button. Other extra buttons are ignored.
            guard event.buttonNumber == 2 else { return super.otherMouseDown(with: event) }
            action()
        }
    }
}
