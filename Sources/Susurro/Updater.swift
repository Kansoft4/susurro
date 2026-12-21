import AppKit
import Security
import UserNotifications

/// Actualizaciones en un clic.
/// Cada 3 horas (y al despertar el Mac) pregunta a GitHub cuál es la última versión publicada de Susurro (solo lee esa página pública:
/// no envía nada tuyo). Si hay una nueva, avisa con una notificación: un clic la descarga, revisa que esté firmada
/// con la misma firma que esta (nadie más puede publicar una que pase), la pone en lugar de esta y la vuelve a abrir.
/// Los permisos, el modelo de IA, el historial y las reuniones se quedan como estaban.
@MainActor
final class Updater: NSObject, ObservableObject {
    static let shared = Updater()

    struct Release: Equatable {
        let version: String
        let notes: String
        let dmg: URL
        let page: URL
    }

    enum State: Equatable {
        case idle, checking, upToDate, available, downloading(Double), installing, failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var latest: Release?
    @Published private(set) var lastCheck: Date? = UserDefaults.standard.object(forKey: PrefKey.updateLastCheck) as? Date
    /// Ya pediste actualizar y espera a que termine la reunión o el dictado. Cuenta como ocupado: un segundo
    /// clic no lanza otra instalación que pisaría la misma Susurro.app.
    @Published private(set) var waitingToInstall = false
    /// Es el actualizador el que cierra Susurro (para no preguntar «¿Salir igual?» en ese cierre).
    private(set) var relaunching = false

    private var timer: Timer?
    private let env = ProcessInfo.processInfo.environment

    // MARK: - Dónde buscar y qué reemplazar

    /// La última versión publicada. `SUSURRO_UPDATE_FEED` usa otra (para pruebas, también file://).
    var feedOverride: URL?
    private var feed: URL {
        feedOverride ?? URL(string: env["SUSURRO_UPDATE_FEED"] ?? "https://api.github.com/repos/Kansoft4/susurro/releases/latest")!
    }
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
    /// La app que se reemplaza: esta misma. `SUSURRO_UPDATE_TARGET` instala en otro lugar (pruebas).
    private var target: URL {
        env["SUSURRO_UPDATE_TARGET"].map { URL(fileURLWithPath: $0) } ?? Bundle.main.bundleURL
    }

    var isBusyUpdating: Bool {
        switch state {
        case .downloading, .installing: return true
        default: return waitingToInstall
        }
    }

    // MARK: - Buscar

    /// Cada cuánto se pregunta a GitHub. Antes era una vez al día: una versión nueva tardaba hasta un día en
    /// aparecer en un Mac que ya había revisado. GitHub deja 60 preguntas por hora sin cuenta: sobra.
    static let checkEvery: TimeInterval = 3 * 3600

    /// Al abrir la app: busca a los 20 s; después cada hora se fija si ya toca (cada 3 h), y también al
    /// despertar el Mac (un portátil cerrado toda la noche revisa al abrirlo, no hasta el siguiente turno).
    func start() {
        UNUserNotificationCenter.current().delegate = self
        registerCategory()
        guard timer == nil else { return }
        removeLeftovers()
        announceAutoUpdate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.checkIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in Updater.shared.checkIfDue() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { _ in
            // Tras despertar la red tarda unos segundos en volver.
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { Task { @MainActor in Updater.shared.checkIfDue() } }
        }
    }

    /// Carpetas de actualizaciones que no terminaron (cuando sí terminan, el ayudante borra la suya).
    private func removeLeftovers() {
        let tmp = FileManager.default.temporaryDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        where name.hasPrefix("Susurro-actualizacion-") {
            try? FileManager.default.removeItem(at: tmp.appending(path: name))
        }
    }

    private func checkIfDue() {
        guard UserDefaults.standard.bool(forKey: PrefKey.checkUpdates) else { return }
        // Ya se avisó de una versión más nueva que esta: se busca otra vez aunque no hayan pasado 20 h. Tras
        // reabrir Susurro `latest` ya no está en memoria y «Actualizar» no hacía nada.
        let known = UserDefaults.standard.string(forKey: PrefKey.updateNotified).map { Self.isNewer($0, than: Self.currentVersion) } ?? false
        if !known, let last = lastCheck, Date().timeIntervalSince(last) < Self.checkEvery, latest == nil { return }
        Task { await check(notify: true) }
    }

    /// Pregunta cuál es la última versión. `notify`: si hay una nueva, avisa con una notificación (una vez por versión).
    func check(notify: Bool) async {
        guard !isBusyUpdating, state != .checking else { return }
        state = .checking
        do {
            var request = URLRequest(url: feed, timeoutInterval: 20)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, _) = try await URLSession.shared.data(for: request)
            let release = try Self.parse(data)
            lastCheck = Date()
            UserDefaults.standard.set(lastCheck, forKey: PrefKey.updateLastCheck)
            if Self.isNewer(release.version, than: Self.currentVersion) {
                latest = release
                state = .available
                // Se instala sola en un momento tranquilo: sin notificación que pida un clic.
                if notify { scheduleAutoInstall() }
            } else {
                latest = nil
                state = .upToDate
            }
        } catch {
            state = .failed("No pude revisar si hay una versión nueva (sin internet o GitHub no respondió).")
        }
    }

    /// Lee la respuesta de GitHub: la etiqueta («v1.6»), las notas y el .dmg.
    static func parse(_ data: Data) throws -> Release {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        struct GitHubRelease: Decodable {
            let tag_name: String
            let body: String?
            let html_url: URL
            let assets: [Asset]
            let draft: Bool?
            let prerelease: Bool?
        }
        let r = try JSONDecoder().decode(GitHubRelease.self, from: data)
        let dmgs = r.assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        guard r.draft != true, r.prerelease != true,
              let dmg = dmgs.first(where: { $0.name == "Susurro.dmg" }) ?? dmgs.first
        else { throw URLError(.badServerResponse) }
        let version = r.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
        return Release(version: version, notes: r.body ?? "", dmg: dmg.browser_download_url, page: r.html_url)
    }

    /// «1.10» es más nueva que «1.9»; «1.5.1» que «1.5».
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    // MARK: - Notificación

    nonisolated static let category = "susurro.update"
    nonisolated static let installAction = "install"

    private func registerCategory() {
        let install = UNNotificationAction(identifier: Self.installAction, title: "Actualizar", options: [])
        let category = UNNotificationCategory(identifier: Self.category, actions: [install], intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    private func postNotification(for release: Release) async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = "Susurro \(release.version) está lista"
        content.body = "Haz clic para actualizar. Tarda unos segundos y Susurro se vuelve a abrir."
        content.categoryIdentifier = Self.category
        let request = UNNotificationRequest(identifier: "susurro.update.\(release.version)", content: content, trigger: nil)
        try? await center.add(request)
    }

    private func postProblem(_ text: String) async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = "La versión nueva no se instaló"
        content.body = text
        try? await center.add(UNNotificationRequest(identifier: "susurro.update.problem", content: content, trigger: nil))
    }

    // MARK: - Instalar

    /// El clic: descarga, revisa la firma, reemplaza esta app y la vuelve a abrir.
    /// `relaunch: false` (pruebas) deja la nueva en su lugar sin cerrar esta ni abrir aquella.
    func install(relaunch: Bool = true, automatic: Bool = false) async {
        guard let release = latest, !isBusyUpdating else { return }
        if !automatic { autoTask?.cancel(); autoTask = nil }   // el clic gana: no se instala dos veces
        await waitUntilFree()
        state = .downloading(0)
        let work = FileManager.default.temporaryDirectory.appending(path: "Susurro-actualizacion-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let dmg = try await download(release.dmg, to: work.appending(path: "Susurro.dmg"))
            state = .installing
            let staged = try await Task.detached { try Self.stage(dmg: dmg, in: work) }.value
            try Self.verify(staged, newerThan: Self.currentVersion)
            await waitUntilFree()   // pudo empezar una reunión mientras se descargaba
            try Self.swap(staged, into: target, work: work, relaunch: relaunch)
            if relaunch {
                relaunching = true
                if automatic { UserDefaults.standard.set(Self.currentVersion, forKey: PrefKey.updatedFrom) }
                // El ayudante espera a que Susurro cierre para reemplazarla. Se cierra desde el run loop y no desde
                // esta tarea: aquí NSApp.terminate se quedaba esperando para siempre, porque la respuesta de
                // applicationShouldTerminate necesita el hilo principal que esta tarea tiene ocupado.
                NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
            } else {
                latest = nil
                state = .upToDate
            }
        } catch let error as UpdateError {
            try? FileManager.default.removeItem(at: work)
            automatic ? autoFailed(release) : fail(error.message, release: release, openPage: relaunch)
        } catch {
            try? FileManager.default.removeItem(at: work)
            // No siempre fue la descarga, y el error del sistema puede venir en inglés: al registro, no a la pantalla.
            Metrics.log("update_error", ["error": error.localizedDescription])
            automatic ? autoFailed(release)
                : fail("No pude terminar la actualización. Revisa tu conexión y vuelve a intentarlo.", release: release, openPage: relaunch)
        }
    }

    // MARK: - Sola

    private var autoTask: Task<Void, Never>?

    /// Con una versión nueva, espera un momento tranquilo y la instala; Susurro se vuelve a abrir en segundo
    /// plano en unos segundos. Se revisa cada minuto: nunca corta un dictado, una reunión ni una descarga.
    private func scheduleAutoInstall() {
        guard autoTask == nil, latest != nil, !isBusyUpdating else { return }
        autoTask = Task { @MainActor in
            while !Task.isCancelled, !quietMoment { try? await Task.sleep(for: .seconds(60)) }
            guard !Task.isCancelled, latest != nil else { autoTask = nil; return }
            await install(relaunch: true, automatic: true)
            autoTask = nil
        }
    }

    /// Un momento en el que reabrir Susurro no estorba: no dictas ni hay reunión (ni guardándose), no baja una IA,
    /// la guía no está abierta, no estás usando la ventana de Susurro y llevas 3 minutos sin dictar.
    private var quietMoment: Bool {
        let app = AppModel.shared
        guard !busy, Prefs.onboarded, !Navigation.shared.reviewGuide, !NSApp.isActive,
              app.llm.models.downloadingID == nil else { return false }
        if let last = app.history.first?.date, Date().timeIntervalSince(last) < 180 { return false }
        return true
    }

    /// Si no se pudo sola (sin internet, sin permiso en la carpeta…), queda como antes: un aviso para hacerlo con un clic.
    private func autoFailed(_ release: Release) {
        state = .available
        guard UserDefaults.standard.string(forKey: PrefKey.updateNotified) != release.version else { return }
        UserDefaults.standard.set(release.version, forKey: PrefKey.updateNotified)
        Task { await postNotification(for: release) }
    }

    /// Al abrir después de actualizarse sola: lo cuenta con una notificación (solo si ya las tenías permitidas).
    private func announceAutoUpdate() {
        guard let from = UserDefaults.standard.string(forKey: PrefKey.updatedFrom) else { return }
        UserDefaults.standard.removeObject(forKey: PrefKey.updatedFrom)
        guard from != Self.currentVersion else { return }   // no se llegó a instalar
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = "Susurro se actualizó a la \(Self.currentVersion)"
            content.body = "Se instaló sola mientras no la usabas."
            try? await center.add(UNNotificationRequest(identifier: "susurro.updated.\(Self.currentVersion)", content: content, trigger: nil))
        }
    }

    /// No interrumpe: espera a que termine el dictado o la reunión (y mientras tanto lo dice en la interfaz).
    /// También mientras se guarda o se resume una reunión: el resumen sigue en segundo plano y cerrar la app lo cortaba.
    private func waitUntilFree() async {
        while busy {
            if !waitingToInstall { waitingToInstall = true }
            try? await Task.sleep(for: .seconds(2))
        }
        if waitingToInstall { waitingToInstall = false }
    }

    private var busy: Bool {
        let app = AppModel.shared
        return app.meeting.isRecording || app.meeting.isFinishing || !app.meeting.summarizingIDs.isEmpty
            || app.dictation.state != .idle
    }

    /// Si algo sale mal, Susurro sigue igual que antes: avisa y abre la página para descargarla a mano.
    private func fail(_ message: String, release: Release, openPage: Bool) {
        state = .failed(message)
        guard openPage else { return }
        Task { await postProblem(message + " Puedes descargarla a mano desde GitHub.") }
        NSWorkspace.shared.open(release.page)
    }

    struct UpdateError: Error { let message: String }

    /// Descarga el .dmg (unos 8 MB) y avisa cuánto lleva.
    private func download(_ url: URL, to destination: URL) async throws -> URL {
        let watcher = ProgressWatcher()
        let (file, response) = try await URLSession.shared.download(from: url, delegate: watcher)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw UpdateError(message: "No pude descargar la versión nueva (GitHub respondió \(http.statusCode)).")
        }
        try FileManager.default.moveItem(at: file, to: destination)
        state = .downloading(1)
        return destination
    }

    fileprivate func setProgress(_ value: Double) {
        if case .downloading = state { state = .downloading(value) }
    }

    /// Monta el .dmg (sin abrir ventanas), copia la app que trae y lo desmonta.
    nonisolated static func stage(dmg: URL, in work: URL) throws -> URL {
        let mount = work.appending(path: "volumen")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        guard run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-quiet",
                                       "-mountpoint", mount.path]) == 0
        else { throw UpdateError(message: "El archivo descargado no es un disco válido.") }
        defer { _ = run("/usr/bin/hdiutil", ["detach", mount.path, "-quiet", "-force"]) }
        let apps = (try? FileManager.default.contentsOfDirectory(atPath: mount.path))?.filter { $0.hasSuffix(".app") } ?? []
        guard let name = apps.first(where: { $0 == "Susurro.app" }) ?? apps.first else {
            throw UpdateError(message: "El disco no trae Susurro.")
        }
        let staged = work.appending(path: "Susurro.app")
        guard run("/usr/bin/ditto", [mount.appending(path: name).path, staged.path]) == 0 else {
            throw UpdateError(message: "No pude copiar la versión nueva.")
        }
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path])
        return staged
    }

    /// Que sea Susurro, que sea más nueva y que esté firmada con la misma firma que esta app.
    static func verify(_ app: URL, newerThan current: String) throws {
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        else { throw UpdateError(message: "Lo descargado no es Susurro.") }
        guard isNewer(version, than: current) else { throw UpdateError(message: "Lo descargado no es más nuevo.") }
        guard let requirement = ownRequirement() else {
            throw UpdateError(message: "Esta copia de Susurro no tiene una firma con la cual comparar.")
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw UpdateError(message: "No pude leer la firma de la versión nueva.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw UpdateError(message: "La versión nueva no está firmada como Susurro: no la instalé.")
        }
    }

    /// La firma de esta app («identifier local.susurro.app and certificate leaf = …»). nil si no tiene certificado
    /// (firma ad hoc): así una copia compilada sin el certificado nunca acepta actualizaciones ajenas.
    static func ownRequirement() -> SecRequirement? {
        var me: SecCode?, staticMe: SecStaticCode?, requirement: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &staticMe) == errSecSuccess, let staticMe,
              SecCodeCopyDesignatedRequirement(staticMe, [], &requirement) == errSecSuccess, let requirement
        else { return nil }
        var text: CFString?
        SecRequirementCopyString(requirement, [], &text)
        guard let text = text as String?, text.contains("certificate") else { return nil }
        return requirement
    }

    /// Un ayudante pequeño espera a que esta app cierre, pone la nueva en su lugar (guarda la vieja hasta
    /// que la nueva quede puesta) y la abre. Si algo falla, deja la vieja como estaba.
    static func swap(_ staged: URL, into target: URL, work: URL, relaunch: Bool) throws {
        let folder = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: folder.path),
              !target.path.contains("/AppTranslocation/") else {
            throw UpdateError(message: "No tengo permiso para reemplazar Susurro en \(folder.path).")
        }
        let script = work.appending(path: "actualizar.sh")
        try """
        #!/bin/sh
        # Reemplaza Susurro por la versión nueva cuando la actual termine de cerrarse.
        pid="$1"; new="$2"; target="$3"; relaunch="$4"; work="$5"
        if [ "$pid" != "0" ]; then while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done; fi
        old="$target.anterior"
        rm -rf "$old"
        if mv "$target" "$old" && /usr/bin/ditto "$new" "$target"; then
          rm -rf "$old"
        else
          rm -rf "$target"; mv "$old" "$target"
        fi
        [ "$relaunch" = "1" ] && /usr/bin/open "$target"
        rm -rf "$work"
        """.write(to: script, atomically: true, encoding: .utf8)
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Sin relanzar (pruebas) el ayudante espera a un proceso que ya terminó: reemplaza al instante.
        let waitFor = relaunch ? ProcessInfo.processInfo.processIdentifier : 0
        // `SUSURRO_UPDATE_NO_OPEN` (pruebas): cierra esta y reemplaza la copia, pero no la abre.
        let reopen = relaunch && ProcessInfo.processInfo.environment["SUSURRO_UPDATE_NO_OPEN"] == nil
        helper.arguments = [script.path, String(waitFor), staged.path, target.path, reopen ? "1" : "0", work.path]
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
        if !relaunch { helper.waitUntilExit() }
    }

    @discardableResult
    nonisolated static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}

extension Updater: UNUserNotificationCenterDelegate {
    /// Clic en la notificación (o en su botón «Actualizar»): actualiza.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let isUpdate = response.notification.request.content.categoryIdentifier == Updater.category
        let dismissed = response.actionIdentifier == UNNotificationDismissActionIdentifier
        completionHandler()
        guard isUpdate, !dismissed else { return }
        Task { @MainActor in
            // Si Susurro estaba cerrada, macOS la abre con este clic y `latest` ya no está en memoria: se busca antes.
            let updater = Updater.shared
            while updater.state == .checking { try? await Task.sleep(for: .milliseconds(200)) }
            if updater.latest == nil { await updater.check(notify: false) }
            await updater.install()
        }
    }

    /// Con Susurro al frente la notificación también se muestra.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

/// Pasa el avance de la descarga a Ajustes («Descargando… 40 %»).
private final class ProgressWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private var observation: NSKeyValueObservation?

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { progress, _ in
            let value = progress.fractionCompleted
            Task { @MainActor in Updater.shared.setProgress(value) }
        }
    }
}
