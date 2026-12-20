import AppKit
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case home, meetings, dictionary, stats, claude, settings
    var id: Self { self }

    var title: String {
        switch self {
        case .home: return "Inicio"
        case .meetings: return "Reuniones"
        case .dictionary: return "Diccionario"
        case .stats: return "Estadísticas"
        case .claude: return "Conecta tu IA"
        case .settings: return "Ajustes"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .meetings: return "person.2.wave.2"
        case .dictionary: return "character.book.closed"
        case .stats: return "chart.bar.xaxis"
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
    /// Capturas: Ajustes mostrando solo las opciones avanzadas de IA.
    @Published var onlyAdvanced = false
    /// Solo para el modo captura: muestra la guía de inicio sin cambiar tus ajustes.
    @Published var forceOnboarding = false
    /// Solo para el modo captura: dibuja las pantallas sin scroll.
    @Published var snapshotMode = false
    /// La guía abierta desde Ajustes: se recorre libre (sin bloqueos) y se cierra sin tocar `onboarded`.
    @Published var reviewGuide = false
    /// Capturas: en qué diapositiva de la guía dibujar.
    @Published var onboardingStep: Int?
}

struct RootView: View {
    @ObservedObject var nav = Navigation.shared
    @AppStorage(PrefKey.onboarded) private var onboarded = false

    var body: some View {
        Group {
            // La guía va en una ventana compacta (820×540); la app, en la de siempre.
            if onboarded && !nav.forceOnboarding && !nav.reviewGuide {
                main.frame(minWidth: 880, minHeight: 600)
            } else {
                // Alto flexible: con un alto fijo, SwiftUI sumaba la barra de título oculta y dejaba una franja
                // negra abajo. El tamaño lo fija la guía al aparecer (820×540).
                OnboardingView().frame(width: Guia.size.width).frame(minHeight: 480, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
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
        case .stats: StatsView()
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
    @ObservedObject var autoDictionary = AutoDictionary.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let star = Brand.starTight, let words = Brand.wordmarkTight {
                // El logo: «susurro» en el serif de la marca y la estrella a la derecha, como en el logo.
                let height: CGFloat = 23, fit = Brand.starInLogo, starHeight = height * fit.height
                HStack(alignment: .center, spacing: height * fit.gap) {
                    Image(nsImage: words).renderingMode(.template).resizable().interpolation(.high)
                        .frame(width: height * words.size.width / words.size.height, height: height)
                        .foregroundStyle(Theme.ink)
                    Image(nsImage: star).resizable().interpolation(.high)
                        .frame(width: starHeight * star.size.width / star.size.height, height: starHeight)
                        .offset(y: -height * fit.lift)
                }
                .padding(.leading, 20).padding(.top, 58).padding(.bottom, 32)
                .accessibilityElement(children: .ignore).accessibilityLabel("Susurro")
            } else if let star = Brand.starTight {
                // El nombre en el serif delgado de los títulos (New York) y la estrella de la marca a la derecha.
                HStack(alignment: .center, spacing: 8) {
                    Text("Susurro").font(Theme.serif(30)).foregroundStyle(Theme.ink)
                    Image(nsImage: star).resizable().interpolation(.high).scaledToFit()
                        .frame(width: 20, height: 20)
                        .offset(y: -1)
                }
                .padding(.leading, 22).padding(.top, 50).padding(.bottom, 28)
                .accessibilityElement(children: .ignore).accessibilityLabel("Susurro")
            } else {
                HStack(spacing: 10) {
                    LogoMark(size: 24)
                    Text("Susurro").font(Theme.serif(20, .medium)).foregroundStyle(Theme.ink)
                }
                .padding(.leading, 20).padding(.top, 54).padding(.bottom, 26)
            }

            VStack(spacing: 1.5) {
                ForEach(Pane.allCases) { pane in
                    SidebarItem(pane: pane, selected: nav.pane == pane,
                                recording: pane == .meetings && meeting.isRecording,
                                badge: pane == .dictionary ? autoDictionary.suggestions.count : 0) {
                        nav.pane = pane
                        if pane == .meetings { nav.openMeetingID = nil }
                    }
                }
            }
            .padding(.horizontal, 6)

            Spacer()

            HStack(spacing: 9) {
                if let star = Brand.starTight {
                    // La estrella de la marca hace de luz de estado: verde lista, roja grabando, ámbar si falta algo.
                    Image(nsImage: star).renderingMode(.template).resizable().interpolation(.high).scaledToFit()
                        .frame(width: 16, height: 16).foregroundStyle(statusColor)
                        .accessibilityHidden(true)   // el texto de al lado ya dice el estado
                } else {
                    StatusDot(color: statusColor)
                }
                Text(statusText).font(.system(size: 13)).foregroundStyle(Theme.ink.opacity(0.78)).lineLimit(1)
            }
            .padding(.leading, 18).padding(.trailing, 12).padding(.bottom, 24)
        }
    }

    /// Lo que falta para dictar aunque los permisos estén: la tecla fn o la voz (descargándose o con error).
    /// Antes decía «Listo · mantén fn» y el dictado terminaba en «No escuché nada».
    private var pendingSetup: String? {
        if Paths.isDemo || meeting.isRecording || dictation.state != .idle { return nil }
        if app.axOK && !app.keysActive { return "La tecla fn no responde" }
        if app.speechFix != nil { return "Revisa la voz en Inicio" }
        if !app.speechReady { return "Preparando la voz…" }
        return nil
    }

    private var statusColor: Color {
        if (!app.micOK || !app.axOK) && !Paths.isDemo { return Theme.amber }
        if pendingSetup != nil { return Theme.amber }
        if meeting.isRecording || dictation.state != .idle { return Theme.red }
        return Brand.starTight == nil ? Theme.green : Theme.accent
    }

    private var statusText: String {
        if (!app.micOK || !app.axOK) && !Paths.isDemo { return "Falta un permiso" }
        if let p = pendingSetup { return p }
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
    var badge = 0
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: pane.icon).font(.system(size: 14, weight: .medium)).frame(width: 20)
                Text(pane.title).font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                Spacer()
                if recording { PulsingDot() }
                if badge > 0 {
                    Text("\(badge)").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.onBrand)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Capsule().fill(Theme.accent))
                }
            }
            .foregroundStyle(selected ? Theme.ink : Theme.ink.opacity(0.78))
            .padding(.leading, 11).padding(.trailing, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Theme.selection : (hovering ? Theme.hover.opacity(0.6) : Color.clear)))
            .overlay(alignment: .leading) {
                if selected {   // la rayita de color de la sección elegida
                    Capsule().fill(Theme.accent).frame(width: 3.5, height: 16).padding(.leading, 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])   // VoiceOver dice qué sección está abierta
        .onHover { hovering = $0 }
    }
}

// MARK: - Barra de menú

struct MenuBarContent: View {
    @ObservedObject var dictation = AppModel.shared.dictation
    @ObservedObject var meeting = AppModel.shared.meeting
    @ObservedObject var updater = Updater.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(status)
        Divider()
        if let release = updater.latest {
            Button(updater.waitingToInstall ? "Susurro \(release.version) se actualiza al terminar la reunión"
                   : updater.isBusyUpdating ? "Actualizando a Susurro \(release.version)…" : "Actualizar a Susurro \(release.version)") {
                Task { await updater.install() }
            }
            .disabled(updater.isBusyUpdating)
            Divider()
        }
        Button("Abrir Susurro") { show(.home) }
        // Como la barra lateral: la lista, no el detalle de la última reunión que abriste.
        Button("Ver reuniones") { Navigation.shared.openMeetingID = nil; show(.meetings) }
        if meeting.isRecording {
            // Sin IA no hay resumen: el botón no lo promete.
            Button(Prefs.engine == .off ? "Terminar reunión" : "Terminar reunión y resumir") { Task { await meeting.stop() } }
        } else {
            Button("Escuchar reunión (⌥M)") { meeting.start(); show(.meetings) }.disabled(meeting.isFinishing)
        }
        Divider()
        Button("Ajustes…") { show(.settings) }
        Divider()
        Button("Salir y liberar memoria") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    /// Con una reunión en curso, eso es lo que importa (antes decía «Listo» mientras grababa).
    private var status: String {
        if meeting.isRecording { return "Grabando reunión…" }
        if meeting.isFinishing { return "Guardando la reunión…" }
        if dictation.state == .idle, !meeting.summarizingIDs.isEmpty { return "Resumiendo la reunión…" }
        return dictation.statusText
    }

    private func show(_ pane: Pane) {
        Navigation.shared.pane = pane
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Abre la ventana en una sección (para el menú de la app, p. ej. ⌘, → Ajustes).
struct OpenPaneButton: View {
    let title: String
    let pane: Pane
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(title) {
            Navigation.shared.pane = pane
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct MenuBarLabel: View {
    @ObservedObject var dictation = AppModel.shared.dictation
    @ObservedObject var meeting = AppModel.shared.meeting

    var body: some View {
        Group {
            if meeting.isRecording {
                Image(systemName: "record.circle")
            } else if dictation.state != .idle {
                Image(systemName: "mic.fill")
            } else if let star = Brand.menuBarStar {
                Image(nsImage: star)
            } else {
                Image(systemName: "waveform")
            }
        }
        // VoiceOver: el ícono solo no decía qué app es ni que está grabando.
        .accessibilityLabel(meeting.isRecording ? "Susurro, grabando reunión" : "Susurro")
    }
}
