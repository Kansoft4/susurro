import AppKit
import SwiftUI

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }

    /// Color que cambia solo entre modo claro y oscuro.
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
    }
}

/// Paleta cálida y minimalista, con el degradado del ícono como único acento.
enum Theme {
    static let bg = Color.adaptive(0xF8F6F2, 0x171615)
    static let sidebar = Color.adaptive(0xF0EDE7, 0x1D1C1A)
    static let card = Color.adaptive(0xFFFFFF, 0x222120)
    static let ink = Color.adaptive(0x1D1B18, 0xF3F1ED)
    static let muted = Color.adaptive(0x75706A, 0xA29D95)
    static let faint = Color.adaptive(0xA8A39B, 0x6E6962)
    static let line = Color.adaptive(0xE7E3DB, 0x302E2B)
    static let hover = Color.adaptive(0xE7E3DB, 0x2A2826)
    static let accent = Color(hex: 0x6D4AE0)
    static let red = Color(hex: 0xE5484D)
    static let green = Color(hex: 0x30A46C)
    static let amber = Color(hex: 0xE5A000)
    static let brand = LinearGradient(colors: [Color(hex: 0x2B2170), Color(hex: 0x6D4AE0), Color(hex: 0xEC7598)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

// MARK: - Piezas reutilizables

struct LogoMark: View {
    var size: CGFloat = 24
    private let bars: [CGFloat] = [0.28, 0.5, 0.74, 0.46, 0.32]

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Theme.brand)
            .frame(width: size, height: size)
            .overlay(
                HStack(spacing: size * 0.075) {
                    ForEach(bars.indices, id: \.self) { i in
                        Capsule().fill(Color.white).frame(width: size * 0.075, height: size * bars[i])
                    }
                }
            )
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1) }
}

struct KeyCap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.06), radius: 0, y: 1)
    }
}

struct PageHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(Theme.serif(32)).foregroundStyle(Theme.ink)
            if let subtitle {
                Text(subtitle).font(.system(size: 13.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Columna centrada con scroll, igual en todas las pantallas.
struct Page<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) { content }
                .padding(.horizontal, 48).padding(.top, 54).padding(.bottom, 40)
                .frame(maxWidth: 780, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }
}

struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .kerning(0.8)
            .foregroundStyle(Theme.faint)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 8.5)
            .background(Capsule().fill(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(Theme.brand)))
            .shadow(color: (tint ?? Theme.accent).opacity(0.25), radius: 8, y: 3)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(configuration.isPressed ? Theme.hover : Theme.card))
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
    }
}

struct StatusDot: View {
    let color: Color
    var body: some View { Circle().fill(color).frame(width: 7, height: 7) }
}

struct PulsingDot: View {
    @State private var dim = false

    var body: some View {
        Circle().fill(Theme.red).frame(width: 8, height: 8)
            .opacity(dim ? 0.3 : 1)
            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            Paster.copy(text)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(copied ? Theme.green : Theme.muted)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copiar")
    }
}

struct SpeakerChip: View {
    let speaker: String

    var body: some View {
        let color = speaker == "Yo" ? Theme.accent : Theme.muted
        Text(speaker)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.12)))
    }
}
