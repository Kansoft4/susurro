import AppKit
import SwiftUI

/// La píldora flotante mientras dictas: cápsula negra mínima con una onda de voz.
@MainActor
final class HUD {
    enum Mode: Equatable { case listening, handsFree, processing, message(String) }

    nonisolated static let barCount = 11

    final class Model: ObservableObject {
        @Published var mode: Mode = .listening
        @Published var visible = false
        @Published var level: CGFloat = 0
        @Published var jitter: [CGFloat] = Array(repeating: 1, count: HUD.barCount)
    }

    var onCancel: (() -> Void)?
    var onStop: (() -> Void)?

    private let model = Model()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var smoothed: CGFloat = 0
    private var lastPush = Date.distantPast

    func show(_ mode: Mode) {
        hideWork?.cancel()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !model.visible {
            position(panel)
            smoothed = 0
            model.level = 0
        }
        panel.ignoresMouseEvents = mode != .handsFree
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.74)) {
            model.mode = mode
            model.visible = true
        }
    }

    func push(level: Float) {
        guard model.visible, model.mode == .listening || model.mode == .handsFree else { return }
        // Sube rápido y baja suave, como un vúmetro.
        let target = CGFloat(sqrt(max(0, level)))
        smoothed = target > smoothed ? smoothed + (target - smoothed) * 0.65 : smoothed * 0.8 + target * 0.2
        let now = Date()
        guard now.timeIntervalSince(lastPush) > 0.04 else { return }
        lastPush = now
        model.level = smoothed
        model.jitter = (0..<HUD.barCount).map { _ in CGFloat.random(in: 0.5...1.0) }
    }

    func flash(_ text: String) {
        show(.message(text))
        hide(after: 1.3)
    }

    func hide(after delay: TimeInterval = 0) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.easeIn(duration: 0.15)) { self.model.visible = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, !self.model.visible else { return }
                self.panel?.orderOut(nil)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 70),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = HUDView(model: model,
                           onCancel: { [weak self] in self?.onCancel?() },
                           onStop: { [weak self] in self?.onStop?() })
        let host = ClickThroughHostingView(rootView: view)
        host.frame = panel.contentView!.bounds
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        return panel
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 4))
    }
}

/// Los botones de manos libres responden al primer clic sin activar Susurro.
private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct HUDView: View {
    @ObservedObject var model: HUD.Model
    let onCancel: () -> Void
    let onStop: () -> Void

    var body: some View {
        content
            .padding(.horizontal, model.mode == .handsFree ? 6 : 13)
            .frame(height: 30)
            .background(Capsule().fill(Color(red: 0.05, green: 0.05, blue: 0.06).opacity(0.94)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.32), radius: 12, y: 5)
            .scaleEffect(model.visible ? 1 : 0.55, anchor: .bottom)
            .opacity(model.visible ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 14)
    }

    @ViewBuilder private var content: some View {
        switch model.mode {
        case .listening:
            Waveform(level: model.level, jitter: model.jitter)
        case .handsFree:
            HStack(spacing: 9) {
                RoundButton(symbol: "xmark", fill: Color.white.opacity(0.16), action: onCancel)
                Waveform(level: model.level, jitter: model.jitter)
                RoundButton(symbol: "stop.fill", fill: Color(red: 1, green: 0.27, blue: 0.27), action: onStop)
            }
        case .processing:
            ThinkingWave()
        case .message(let text):
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// Barras más altas al centro; en silencio quedan como una fila de puntos.
private struct Waveform: View {
    let level: CGFloat
    let jitter: [CGFloat]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<HUD.barCount, id: \.self) { i in
                Capsule()
                    .fill(Color.white.opacity(0.94))
                    .frame(width: 3, height: height(i))
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.12), value: level)
    }

    private func height(_ i: Int) -> CGFloat {
        let center = CGFloat(HUD.barCount - 1) / 2
        let d = abs(CGFloat(i) - center) / center
        let envelope = 1 - 0.62 * d * d
        return max(3, 3 + 15 * level * envelope * jitter[i])
    }
}

/// Mientras corrige: los puntos brillan en ola.
private struct ThinkingWave: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<HUD.barCount, id: \.self) { i in
                    let p = (sin(t * 6 - Double(i) * 0.6) + 1) / 2
                    Capsule()
                        .fill(Color.white.opacity(0.35 + 0.6 * p))
                        .frame(width: 3, height: 3 + 4 * CGFloat(p))
                }
            }
            .frame(height: 18)
        }
    }
}

private struct RoundButton: View {
    let symbol: String
    let fill: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 7.5, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: 19, height: 19)
                .background(Circle().fill(fill))
        }
        .buttonStyle(.plain)
    }
}
