import AppKit
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case home, meetings, dictionary, claude, settings
    var id: Self { self }

    var title: String {
        switch self {
        case .home: return "Inicio"
        case .meetings: return "Reuniones"
        case .dictionary: return "Diccionario"
        case .claude: return "Claude"
        case .settings: return "Ajustes"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .meetings: return "person.2.wave.2"
        case .dictionary: return "character.book.closed"
        case .claude: return "sparkles"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
final class Navigation: ObservableObject {
    static let shared = Navigation()
    @Published var pane: Pane = .home
    @Published var openMeetingID: String?
}

struct RootView: View {
    @ObservedObject var nav = Navigation.shared
    @AppStorage(PrefKey.onboarded) private var onboarded = false

    var body: some View {
        Group {
            if onboarded { main } else { OnboardingView() }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 880, minHeight: 600)
        .tint(Theme.accent)
    }

    private var main: some View {
        HStack(spacing: 0) {
            Sidebar(nav: nav)
                .frame(width: 212)
                .background(Theme.sidebar)
            Rectangle().fill(Theme.line).frame(width: 1)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.bg)
        }
    }

    @ViewBuilder private var detail: some View {
        switch nav.pane {
        case .home: HomeView()
        case .meetings: MeetingsView()
        case .dictionary: DictionaryView()
        case .claude: ClaudeView()
        case .settings: SettingsView()
        }
    }
}

private struct Sidebar: View {
    @ObservedObject var nav: Navigation
    @ObservedObject var app = AppModel.shared
    @ObservedObject var dictation = AppModel.shared.dictation
    @ObservedObject var meeting = AppModel.shared.meeting

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                LogoMark(size: 24)
                Text("Susurro").font(Theme.serif(20, .medium)).foregroundStyle(Theme.ink)
            }
            .padding(.leading, 20).padding(.top, 54).padding(.bottom, 26)

            VStack(spacing: 2) {
                ForEach(Pane.allCases) { pane in
                    SidebarItem(pane: pane, selected: nav.pane == pane,
                                recording: pane == .meetings && meeting.isRecording) {
                        nav.pane = pane
                        if pane == .meetings { nav.openMeetingID = nil }
                    }
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            HStack(spacing: 8) {
                StatusDot(color: statusColor)
                Text(statusText).font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .padding(.horizontal, 20).padding(.bottom, 18)
        }
    }

    private var statusColor: Color {
        if (!app.micOK || !app.axOK) && !Paths.isDemo { return Theme.amber }
        if meeting.isRecording || dictation.state != .idle { return Theme.red }
        return Theme.green
    }

    private var statusText: String {
        if (!app.micOK || !app.axOK) && !Paths.isDemo { return "Falta un permiso" }
        if meeting.isRecording { return "Grabando reunión" }
        switch dictation.state {
        case .idle: return "Listo · mantén fn"
        case .listening: return "Escuchando…"
        case .processing: return "Puliendo…"
        }
    }
}

private struct SidebarItem: View {
    let pane: Pane
    let selected: Bool
    let recording: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: pane.icon).font(.system(size: 13, weight: .medium)).frame(width: 18)
                Text(pane.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer()
                if recording { PulsingDot() }
            }
            .foregroundStyle(selected ? Theme.ink : Theme.muted)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Theme.hover : (hovering ? Theme.hover.opacity(0.5) : Color.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Barra de menú

struct MenuBarContent: View {
    @ObservedObject var dictation = AppModel.shared.dictation
    @ObservedObject var meeting = AppModel.shared.meeting
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(dictation.statusText)
        Divider()
        Button("Abrir Susurro") { show(.home) }
        Button("Ver reuniones") { show(.meetings) }
        if meeting.isRecording {
            Button("Terminar reunión y resumir") { Task { await meeting.stop() } }
        } else {
            Button("Escuchar reunión") { meeting.start(); show(.meetings) }.disabled(meeting.isFinishing)
        }
        Divider()
        Button("Salir y liberar memoria") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func show(_ pane: Pane) {
        Navigation.shared.pane = pane
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct MenuBarLabel: View {
    @ObservedObject var dictation = AppModel.shared.dictation
    @ObservedObject var meeting = AppModel.shared.meeting

    var body: some View {
        if meeting.isRecording {
            Image(systemName: "record.circle")
        } else if dictation.state != .idle {
            Image(systemName: "mic.fill")
        } else {
            Image(systemName: "waveform")
        }
    }
}
