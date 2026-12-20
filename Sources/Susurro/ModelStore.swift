import CryptoKit
import Foundation

/// Los modelos de IA locales: tres modos medidos (Ligero, Medio, Pesado) y "tu propio modelo"
/// (un archivo .gguf o un enlace de Hugging Face). Descarga en un clic con progreso, reanudación,
/// verificación sha256 y espacio en disco. Se guardan en ~/Library/Application Support/Susurro/Modelos.
@MainActor
final class ModelStore: ObservableObject {
    struct Model: Identifiable, Equatable, Codable {
        let id: String
        let tier: String
        let name: String
        let file: String
        let url: URL?
        let bytes: Int64          // 0 = tamaño desconocido
        let sha256: String?       // nil = no se verifica
        var summary: String = ""
        var minRAMGB: Int = 8
        var accuracy: Double?     // 0…1: dictados bien corregidos en scripts/pruebas-correccion.tsv
        var seconds: Double?      // tiempo medio por dictado que usa IA
        var memoryGB: Double?     // memoria de Susurro con el modelo cargado, sin los pesos del .gguf (ModelFacts.ramGB los suma)
        var license: String?
        /// Archivo del usuario fuera de la carpeta de Susurro: no se borra, solo se olvida.
        var localPath: String?

        func with(id: String) -> Model {
            Model(id: id, tier: tier, name: name, file: file, url: url, bytes: bytes, sha256: sha256, summary: summary,
                  minRAMGB: minRAMGB, accuracy: accuracy, seconds: seconds, memoryGB: memoryGB, license: license,
                  localPath: localPath)
        }
    }

    enum State: Equatable {
        case missing
        case downloading(received: Int64, total: Int64)
        case verifying
        case ready
        case failed(String)
    }

    static let customID = "propio"
    /// Un enlace de Hugging Face mientras se descarga: tu modelo propio de ahora sigue en uso hasta que llegue.
    static let pendingCustomID = "propio-nuevo"
    static let defaultID = "medio"
    /// La que se recomienda en la guía y en Ajustes: con 8 GB de memoria o menos, Ligero; si no, Medio.
    static var recommendedID: String { macRAMGB <= 8 ? "ligero" : defaultID }

    /// Medidos con `Susurro --cleantest scripts/pruebas-correccion.tsv --model …` en un MacBook Pro M5 (24 GB):
    /// aciertos en 24 dictados en español, tiempo medio por dictado que usa IA y memoria de Susurro (phys_footprint:
    /// no cuenta los pesos del .gguf, que igual ocupan RAM mientras el modelo está cargado).
    static let catalog: [Model] = [
        Model(id: "ligero", tier: "Ligero", name: "Gemma 4 E2B",
              file: "gemma-4-E2B-it-Q4_0.gguf",
              url: URL(string: "https://huggingface.co/ggml-org/gemma-4-E2B-it-GGUF/resolve/main/gemma-4-E2B-it-Q4_0.gguf"),
              bytes: 2_841_481_184,
              sha256: "8e30dff3ac4c8434c49a7036fa15564bdbb6044e42bf04550bf1a096ad7e6a52",
              summary: "El más rápido y el que menos memoria usa. Para Macs de 8 GB; corrige solo lo mínimo.", minRAMGB: 8,
              accuracy: 18.0 / 24, seconds: 0.34, memoryGB: 0.33, license: "Apache 2.0"),
        Model(id: "medio", tier: "Medio", name: "Gemma 4 E4B",
              file: "gemma-4-E4B-it-Q4_K_M.gguf",
              url: URL(string: "https://huggingface.co/unsloth/gemma-4-E4B-it-GGUF/resolve/main/gemma-4-E4B-it-Q4_K_M.gguf"),
              bytes: 4_977_171_584,
              sha256: "85a896a047553e842f25297ee5b031d64ff30147d9c4af17b1e4b394cd1fab87",
              summary: "El mejor equilibrio: casi siempre acierta y responde al instante.", minRAMGB: 8,
              accuracy: 22.0 / 24, seconds: 0.64, memoryGB: 0.49, license: "Apache 2.0"),
        Model(id: "pesado", tier: "Pesado", name: "Gemma 4 12B",
              file: "gemma-4-12b-it-Q4_K_M.gguf",
              url: URL(string: "https://huggingface.co/unsloth/gemma-4-12b-it-GGUF/resolve/main/gemma-4-12b-it-Q4_K_M.gguf"),
              bytes: 7_121_861_440,
              sha256: "0a270ec9fe6b34f4a0d33992b6135117b484ebc4766ab76b51d4ae8c457e4c42",
              summary: "Acertó todos los dictados de prueba, pero tarda más. Para Macs de 16 GB o más.", minRAMGB: 16,
              accuracy: 24.0 / 24, seconds: 1.72, memoryGB: 1.53, license: "Apache 2.0"),
        // El modelo de Susurro 1.4. Solo aparece si ya lo tienes descargado: sigue funcionando sin descargar nada.
        Model(id: "clasico", tier: "Clásico", name: "Gemma 3 4B",
              file: "gemma-3-4b-it-Q4_K_M.gguf",
              url: URL(string: "https://huggingface.co/ggml-org/gemma-3-4b-it-GGUF/resolve/main/gemma-3-4b-it-Q4_K_M.gguf"),
              bytes: 2_489_757_856,
              sha256: "882e8d2db44dc554fb0ea5077cb7e4bc49e7342a1f0da57901c0802ea21a0863",
              summary: "El modelo de Susurro 1.4. Medio corrige mejor.", minRAMGB: 8,
              accuracy: 18.0 / 24, seconds: 0.57, memoryGB: 0.69, license: "Gemma Terms of Use"),
    ]
    static let legacyID = "clasico"

    /// `--cleantest … --model ruta.gguf`: prueba cualquier modelo sin tocar tus ajustes.
    static var overridePath: URL?

    @Published private(set) var states: [String: State] = [:]
    @Published private(set) var selectedID: String
    @Published private(set) var custom: Model?
    /// El enlace que se está descargando para reemplazar a `custom` (se usa apenas llegue bien).
    @Published private(set) var pendingCustom: Model?
    /// Se llama cuando termina de descargarse un modelo (con su id), salvo si era para "Descargar y usar".
    var onReady: ((String) -> Void)?
    /// "Descargar y usar": al terminar la descarga, ese modelo pasa a ser el elegido.
    var useAfterDownload: String?
    /// Se llama cuando termina la descarga de un modelo pedido con "Descargar y usar": ahí se cambia de motor.
    var onUse: ((String) -> Void)?

    private var task: URLSessionDownloadTask?
    private var taskModel: Model?
    /// Lo que quedó a medias, por enlace (no por id: un enlace nuevo de tu modelo no sigue la descarga de otro).
    private var resumeData: [String: Data] = [:]
    private var poll: Timer?
    /// La descarga en curso siguió con datos de reanudación (su enlace firmado del CDN puede haber vencido).
    private var taskResumed = false
    /// Se canceló porque Hugging Face sirve otro archivo: finish muestra eso y no «cancelada».
    private var upstreamChanged = false
    /// Las URL del catálogo apuntan a «main»: si el dueño vuelve a subir el archivo, el sha256 ya no coincide.
    static let changedText = "Hugging Face cambió este archivo. Busca una actualización de Susurro en Ajustes."

    init() {
        if let override = Self.overridePath {
            custom = Self.localModel(at: override)
            selectedID = Self.customID
        } else {
            let d = UserDefaults.standard
            let saved = d.data(forKey: PrefKey.customModel).flatMap { try? JSONDecoder().decode(Model.self, from: $0) }
            var id = d.string(forKey: PrefKey.localModel) ?? Self.defaultID
            // Quien venía de Susurro 1.4 sigue con su Gemma 3 4B hasta que elija otro modo.
            let chose = d.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[PrefKey.localModel] != nil
            if !chose, let legacy = Self.catalog.first(where: { $0.id == Self.legacyID }),
               let medio = Self.catalog.first(where: { $0.id == Self.defaultID }),
               Self.fileSize(Self.folder.appending(path: legacy.file)) == legacy.bytes,
               Self.fileSize(Self.folder.appending(path: medio.file)) != medio.bytes {
                id = Self.legacyID
            }
            custom = saved
            selectedID = Self.catalog.contains { $0.id == id } || (id == Self.customID && saved != nil) ? id : Self.defaultID
        }
    }

    static var folder: URL { Paths.models }

    // MARK: - El modelo elegido (lo que usa la IA)

    var model: Model { model(for: selectedID) ?? Self.catalog.first { $0.id == Self.defaultID }! }
    var state: State { state(for: selectedID) }
    var path: URL { path(for: model) }
    var isReady: Bool { state == .ready }
    var sizeText: String { sizeText(for: model) }
    var progress: Double { progress(for: selectedID) }
    /// Hay una descarga en curso (de cualquier modelo), incluida la verificación que la sigue.
    var downloadingID: String? { taskModel?.id ?? states.first(where: { $0.value == .verifying })?.key }
    /// La descarga en curso de otro modelo: mientras sigue, la del elegido no puede empezar (solo hay una a la vez).
    var otherDownload: Model? { downloadingID.flatMap { $0 == selectedID ? nil : model(for: $0) } }

    /// «Pesado» para los modos; el nombre del archivo para tu modelo («Tu modelo» no dice cuál).
    static func shortName(_ m: Model) -> String { catalog.contains { $0.id == m.id } ? m.tier : m.name }

    func model(for id: String) -> Model? {
        switch id {
        case Self.customID: return custom
        case Self.pendingCustomID: return pendingCustom
        default: return Self.catalog.first { $0.id == id }
        }
    }

    private static func resumeKey(_ m: Model) -> String { m.url?.absoluteString ?? m.id }

    /// Tu modelo propio puede ser el mismo archivo que un modo (pegaste el enlace de Medio): ese no se borra.
    private func isCatalogFile(_ m: Model) -> Bool { Self.catalog.contains { path(for: $0) == path(for: m) } }

    /// ¿Algún modelo que sigue en la app usa este archivo? Lo que llegó para un modelo que ya no está se borra.
    private func fileInUse(_ file: URL) -> Bool {
        (Self.catalog + [custom, pendingCustom].compactMap { $0 }).contains { path(for: $0) == file }
    }

    func state(for id: String) -> State { states[id] ?? .missing }

    func path(for m: Model) -> URL {
        if let p = m.localPath { return URL(fileURLWithPath: p) }
        return Self.folder.appending(path: m.file)
    }

    func sizeText(for m: Model) -> String {
        if m.bytes > 0 { return Self.bytesText(m.bytes) }
        let size = (try? FileManager.default.attributesOfItem(atPath: path(for: m).path)[.size] as? Int64) ?? 0
        return size > 0 ? Self.bytesText(size) : "tamaño desconocido"
    }

    /// «4,98 GB» y no «4.98 GB»: la app es en español aunque el Mac esté en inglés.
    nonisolated static func bytesText(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "es")))
    }

    func progress(for id: String) -> Double {
        if case .downloading(let received, let total) = state(for: id), total > 0 { return Double(received) / Double(total) }
        return [.ready, .verifying].contains(state(for: id)) ? 1 : 0   // verificando: ya bajó todo
    }

    /// Memoria del Mac en GB, para recomendar un modo.
    static var macRAMGB: Int { Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded()) }

    /// Elige el modelo que usará la IA (no lo carga: eso lo hace LLMService).
    func select(_ id: String) {
        guard id != Self.pendingCustomID, model(for: id) != nil else { return }
        selectedID = id
        if Self.overridePath == nil { UserDefaults.standard.set(id, forKey: PrefKey.localModel) }
    }

    nonisolated static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    /// Los modos que se muestran: el clásico solo si ya está descargado.
    var visibleCatalog: [Model] {
        Self.catalog.filter { $0.id != Self.legacyID || state(for: $0.id) != .missing || selectedID == Self.legacyID }
    }

    func refresh() {
        var next = states
        for m in Self.catalog + [custom].compactMap({ $0 }) where m.id != taskModel?.id {
            if case .failed = states[m.id] { continue }
            // Verificando: el archivo aún no está en su lugar y no por eso falta (dejaba empezar otra descarga).
            if states[m.id] == .verifying { continue }
            let size = (try? FileManager.default.attributesOfItem(atPath: path(for: m).path)[.size] as? Int64) ?? 0
            // Tu .gguf de otra carpeta puede cambiar de tamaño (LM Studio lo actualiza): basta con que exista.
            let ok = m.localPath != nil ? size > 0 : (m.bytes > 0 ? size == m.bytes : size > 0)
            next[m.id] = ok ? .ready : .missing
        }
        if custom == nil { next[Self.customID] = nil }
        states = next
    }

    // MARK: - Descarga

    func download(_ id: String? = nil) {
        guard let m = model(for: id ?? selectedID) else { return }
        start(m)
    }

    private func start(_ m: Model) {
        guard task == nil, downloadingID == nil, state(for: m.id) != .ready, let url = m.url else { return }
        let free = (try? Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage) ?? Int64.max
        guard free > m.bytes + 500_000_000 else {
            states[m.id] = .failed("Necesitas al menos \(Self.bytesText(m.bytes + 500_000_000)) libres en el disco.")
            return
        }
        states[m.id] = .downloading(received: 0, total: m.bytes)
        let destination = path(for: m)
        let completion: @Sendable (URL?, URLResponse?, Error?) -> Void = { [weak self] tempURL, response, error in
            // El archivo temporal se borra al salir de este bloque: se mueve aquí mismo.
            var moved: URL?
            if let tempURL, error == nil, (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 {
                let partial = destination.appendingPathExtension("descargando")
                try? FileManager.default.removeItem(at: partial)
                if (try? FileManager.default.moveItem(at: tempURL, to: partial)) != nil { moved = partial }
            }
            let resume = (error as NSError?)?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            // Con un código ≥ 400 URLSession no da error: solo el código dice qué pasó (403, 404…).
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            Task { @MainActor in self?.finish(m, moved: moved, error: error, resume: resume, status: status) }
        }
        let session = URLSession(configuration: .default)
        let saved = resumeData.removeValue(forKey: Self.resumeKey(m))
        taskResumed = saved != nil
        upstreamChanged = false
        let task = saved.map { session.downloadTask(withResumeData: $0, completionHandler: completion) }
            ?? session.downloadTask(with: url, completionHandler: completion)
        self.task = task
        taskModel = m
        task.resume()
        // En .common sigue avanzando mientras desplazas Ajustes o hay un menú abierto.
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateProgress() }
        }
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    func cancel() {
        guard let m = taskModel else { return }
        let key = Self.resumeKey(m)
        task?.cancel { [weak self] data in
            Task { @MainActor in self?.resumeData[key] = data }
        }
    }

    /// Olvida el enlace nuevo de tu modelo (si se está descargando, la detiene): sigues con el de antes.
    func discardPending() {
        if taskModel?.id == Self.pendingCustomID { cancel() }
        if useAfterDownload == Self.pendingCustomID { useAfterDownload = nil }
        pendingCustom = nil
        states[Self.pendingCustomID] = nil
    }

    /// Borra un modelo descargado. Un archivo tuyo fuera de Susurro no se borra: solo se deja de usar.
    func delete(_ id: String? = nil) {
        guard let m = model(for: id ?? selectedID) else { return }
        // Si se está bajando, se detiene sin guardar lo bajado: si no, al terminar cambiaba de IA y dejaba GB sueltos.
        if taskModel?.id == m.id { task?.cancel() }
        if useAfterDownload == m.id { useAfterDownload = nil }
        resumeData[Self.resumeKey(m)] = nil
        if m.localPath == nil, m.id != Self.customID || !isCatalogFile(m) {
            try? FileManager.default.removeItem(at: path(for: m))
            try? FileManager.default.removeItem(at: path(for: m).appendingPathExtension("descargando"))
        }
        if m.id == Self.customID {
            custom = nil
            UserDefaults.standard.removeObject(forKey: PrefKey.customModel)
            if selectedID == Self.customID { select(Self.defaultID) }
        }
        states[m.id] = nil
        refresh()
    }

    private func updateProgress() {
        guard let task, let m = taskModel, case .downloading(let shown, let shownTotal) = state(for: m.id) else { return }
        let expected = task.countOfBytesExpectedToReceive
        // Un archivo del catálogo con otro tamaño ya no es el que se probó: mejor no bajar 5 GB para nada.
        // Solo en una descarga nueva: al reanudar, el tamaño esperado puede ser solo lo que falta.
        if !taskResumed, !upstreamChanged, m.sha256 != nil, Self.catalog.contains(where: { $0.id == m.id }),
           expected > 0, expected != m.bytes {
            upstreamChanged = true
            task.cancel()
            return
        }
        let total = expected > 0 ? expected : m.bytes
        let received = task.countOfBytesReceived
        // Sin un cambio que se note no se publica: Inicio observa todo ModelStore y se redibujaba entero.
        if total == shownTotal, abs(received - shown) < 8_000_000 { return }
        states[m.id] = .downloading(received: received, total: total)
    }

    private func finish(_ m: Model, moved: URL?, error: Error?, resume: Data?, status: Int) {
        poll?.invalidate()
        poll = nil
        task = nil
        taskModel = nil
        let changed = upstreamChanged
        upstreamChanged = false
        // Se borró o se reemplazó mientras bajaba: lo que llegó ya no es de nadie (antes cambiaba de IA y dejaba GB sueltos).
        guard model(for: m.id) == m else {
            if let moved { try? FileManager.default.removeItem(at: moved) }
            states[m.id] = nil
            refresh()
            return
        }
        guard let moved else {
            if changed {
                states[m.id] = .failed(Self.changedText)
                return
            }
            if let resume { resumeData[Self.resumeKey(m)] = resume }
            let code = (error as NSError?)?.code
            if code == NSURLErrorCancelled {
                states[m.id] = m.id == Self.pendingCustomID ? nil : .missing
                if m.id == Self.pendingCustomID { pendingCustom = nil }
                if useAfterDownload == m.id { useAfterDownload = nil }   // no se usa en una descarga futura
            } else if status >= 400, taskResumed {
                // El enlace firmado que guardaba la reanudación venció: se empieza de cero, una sola vez.
                start(m)
            } else {
                states[m.id] = .failed(Self.failureText(status: status, code: code, resumable: resume != nil))
            }
            return
        }
        states[m.id] = .verifying
        let expected = m.sha256, final = path(for: m)
        let fromCatalog = Self.catalog.contains { $0.id == m.id }
        Task.detached(priority: .userInitiated) {
            let ok = expected == nil || Self.sha256(of: moved) == expected
            if ok {
                try? FileManager.default.removeItem(at: final)
                try? FileManager.default.moveItem(at: moved, to: final)
            } else {
                try? FileManager.default.removeItem(at: moved)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                // Se borró o se reemplazó mientras se verificaba (p. ej. otro enlace): este ya no se usa.
                guard self.model(for: m.id) == m else {
                    if ok, !self.fileInUse(final) { try? FileManager.default.removeItem(at: final) }
                    self.states[m.id] = nil
                    self.refresh()
                    return
                }
                if ok, m.id == Self.pendingCustomID {
                    // El enlace nuevo llegó: ahora sí reemplaza a tu modelo propio. Se usa salvo que, mientras
                    // bajaba, hayas elegido otra IA (eso limpia useAfterDownload).
                    let use = self.useAfterDownload == m.id
                    if use { self.useAfterDownload = nil }
                    self.pendingCustom = nil
                    self.states[m.id] = nil
                    self.saveCustom(m.with(id: Self.customID))
                    if use {
                        self.select(Self.customID)
                        self.onUse?(Self.customID)
                    } else {
                        self.onReady?(Self.customID)   // si lo tenías elegido, se recarga con el archivo nuevo
                    }
                } else if ok {
                    self.states[m.id] = .ready
                    // Uno u otro: con los dos, el modelo se cargaba dos veces seguidas.
                    if self.useAfterDownload == m.id {
                        self.useAfterDownload = nil
                        self.select(m.id)
                        self.onUse?(m.id)
                    } else {
                        self.onReady?(m.id)
                    }
                } else {
                    self.states[m.id] = .failed(fromCatalog ? Self.changedText : "El archivo llegó dañado. Vuelve a intentarlo.")
                }
            }
        }
    }

    /// Qué pasó cuando una descarga no llegó, en palabras que dicen qué hacer.
    private static func failureText(status: Int, code: Int?, resumable: Bool) -> String {
        switch status {
        case 401, 403: return "Hugging Face no deja bajar este archivo sin iniciar sesión o aceptar su licencia. Prueba otro repositorio."
        case 404: return "Ese archivo ya no está en Hugging Face."
        case 400...: return "Hugging Face respondió con un error (código \(status)). Vuelve a intentarlo más tarde."
        default: break
        }
        if code == NSURLErrorNotConnectedToInternet { return "Sin conexión a internet. Conéctate y vuelve a intentarlo." }
        return resumable ? "La descarga se cortó. Puedes reintentar y seguirá donde quedó." : "La descarga se cortó. Vuelve a intentarlo."
    }

    nonisolated private static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 8 * 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Tu propio modelo

    private static func localModel(at url: URL) -> Model {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return Model(id: customID, tier: "Tu modelo", name: url.deletingPathExtension().lastPathComponent,
                     file: url.lastPathComponent, url: nil, bytes: size, sha256: nil,
                     summary: "Archivo .gguf de tu Mac", localPath: url.path)
    }

    /// Reemplaza tu modelo propio por uno que ya está en el disco. El archivo del anterior, si lo bajó
    /// Susurro, se borra (no queda ocupando GB sin que nada lo use).
    private func saveCustom(_ m: Model) {
        if let old = custom, old.localPath == nil, path(for: old) != path(for: m), !isCatalogFile(old) {
            try? FileManager.default.removeItem(at: path(for: old))
        }
        custom = m
        if let data = try? JSONEncoder().encode(m) { UserDefaults.standard.set(data, forKey: PrefKey.customModel) }
        states[Self.customID] = nil
        refresh()
    }

    /// Usa un archivo .gguf que ya está en tu Mac (no se copia).
    func useFile(_ url: URL) {
        saveCustom(Self.localModel(at: url))
        select(Self.customID)
    }

    enum LinkError: LocalizedError {
        case invalid, noGGUF, network(String), busy, split
        var errorDescription: String? {
            switch self {
            case .invalid: return "Pega un enlace de Hugging Face, por ejemplo huggingface.co/unsloth/Qwen3.5-2B-GGUF"
            case .noGGUF: return "Ese repositorio no tiene archivos .gguf"
            case .network(let m): return "No pude leer el enlace: \(m)"
            case .busy: return "Espera a que termine la otra descarga."
            case .split: return "Este modelo viene en partes y Susurro aún no lo soporta. Prueba una versión más pequeña."
            }
        }
    }

    /// Descarga un modelo desde un enlace de Hugging Face: un archivo (…/blob/main/x.gguf) o un
    /// repositorio entero (elige la versión Q4_K_M). Tamaño y sha256 salen de la API de Hugging Face.
    /// Mientras baja, tu modelo propio de ahora se sigue usando; si falla o la cancelas, no pierdes nada.
    func downloadLink(_ link: String) async throws {
        let m = try await Self.resolve(link)
        // Leer el enlace tarda: en ese rato pudo empezar otra descarga (y solo hay una a la vez).
        guard task == nil, downloadingID == nil else { throw LinkError.busy }
        let size = Self.fileSize(path(for: m))
        if m.bytes > 0 ? size == m.bytes : size > 0 {
            // Ya está en el disco (el mismo enlace otra vez): se usa sin descargar.
            saveCustom(m)
            select(Self.customID)
            onUse?(Self.customID)
            return
        }
        let pending = m.with(id: Self.pendingCustomID)
        pendingCustom = pending
        states[Self.pendingCustomID] = nil
        useAfterDownload = Self.pendingCustomID   // si eliges otra IA mientras baja, ya no se activa sola
        start(pending)
    }

    /// Lee en Hugging Face qué archivo bajar, su tamaño y su sha256 (sin descargar el modelo).
    static func resolve(_ link: String) async throws -> Model {
        let (repo, revision, file, quant) = try Self.parse(link)
        var api = URLRequest(url: URL(string: "https://huggingface.co/api/models/\(repo)/tree/\(revision)?recursive=true")!)
        api.timeoutInterval = 15
        let entries: [[String: Any]]
        do {
            let (data, response) = try await URLSession.shared.data(for: api)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200: break
            case 401, 403, 404: throw LinkError.network("el repositorio no existe o es privado")
            default: throw LinkError.network("Hugging Face no respondió (código \(code)). Intenta más tarde.")
            }
            entries = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        } catch let e as LinkError { throw e } catch {
            // El texto del sistema (a veces en inglés) va al registro; en pantalla, qué revisar.
            Metrics.log("link_error", ["error": error.localizedDescription])
            throw LinkError.network("revisa tu conexión y que el repositorio sea público.")
        }
        let pathOf: ([String: Any]) -> String = { ($0["path"] as? String) ?? "" }
        let sizeOf: ([String: Any]) -> Int64 = { (($0["lfs"] as? [String: Any])?["size"] as? Int64) ?? ($0["size"] as? Int64) ?? 0 }
        let ggufs = entries.filter { pathOf($0).lowercased().hasSuffix(".gguf") && !pathOf($0).lowercased().contains("mmproj") }
        // «…-00001-of-00002.gguf»: una parte sola no carga.
        let isPart: ([String: Any]) -> Bool = {
            pathOf($0).range(of: #"-\d+-of-\d+\.gguf$"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let whole = ggufs.filter { !isPart($0) }
        if let f = file, ggufs.contains(where: { pathOf($0) == f && isPart($0) }) { throw LinkError.split }
        if whole.isEmpty, !ggufs.isEmpty { throw LinkError.split }
        // El archivo pedido; si no, la cuantización pedida o una de 4 bits (sin distinguir mayúsculas);
        // si nada coincide, el más pequeño (no el primero en orden alfabético, que podía ser el F16).
        var chosen = file.flatMap { f in whole.first { pathOf($0) == f } }
        for q in [quant?.lowercased(), "q4_k_m", "q4_k_s", "q4_0", "iq4_xs"].compactMap({ $0 }) where chosen == nil {
            chosen = whole.first { pathOf($0).lowercased().contains(q) }
        }
        if chosen == nil { chosen = whole.min { (sizeOf($0) > 0 ? sizeOf($0) : .max) < (sizeOf($1) > 0 ? sizeOf($1) : .max) } }
        guard let entry = chosen else { throw LinkError.noGGUF }
        let path = pathOf(entry)
        let bytes = sizeOf(entry)
        let sha = (entry["lfs"] as? [String: Any])?["oid"] as? String
        let name = (path as NSString).lastPathComponent
        let url = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(path)")!
        // Los modos y tu modelo comparten carpeta. Otro repositorio con el mismo nombre de archivo que un modo
        // (el Q4_K_M de Medio subido por otro dueño) pisaba ese archivo al llegar: va con el dueño delante.
        // El mismo enlace del modo sí comparte su archivo (ya está en el disco y no se baja otra vez).
        let stored = catalog.contains { $0.file == name && $0.url != url }
            ? repo.replacingOccurrences(of: "/", with: "--") + "--" + name : name
        return Model(id: Self.customID, tier: "Tu modelo", name: (name as NSString).deletingPathExtension,
                     file: stored, url: url, bytes: bytes, sha256: sha, summary: "De huggingface.co/\(repo)")
    }

    /// "huggingface.co/dueño/repo[/blob|resolve/rev/ruta.gguf]" → (dueño/repo, rev, ruta).
    /// También "hf.co/dueño/repo:Q4_K_M" (lo que copia «Use this model»): la cuantización va aparte.
    static func parse(_ link: String) throws -> (repo: String, revision: String, file: String?, quant: String?) {
        var s = link.trimmingCharacters(in: .whitespacesAndNewlines)
        // «ollama run hf.co/dueño/repo:Q4_K_M»: se queda con el enlace.
        if let token = s.split(separator: " ").last(where: { $0.contains("hf.co/") || $0.contains("huggingface.co/") }) {
            s = String(token)
        }
        for prefix in ["https://", "http://", "www.", "huggingface.co/", "hf.co/"] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
        }
        if let q = s.firstIndex(where: { $0 == "?" || $0 == "#" }) { s = String(s[..<q]) }
        let parts = s.split(separator: "/").map(String.init)
        guard parts.count >= 2, !parts[0].contains("."), !parts[0].contains(" ") else { throw LinkError.invalid }
        var name = parts[1], quant: String?
        if let colon = name.firstIndex(of: ":") {
            let q = String(name[name.index(after: colon)...])
            quant = q.isEmpty ? nil : q
            name = String(name[..<colon])
        }
        guard !name.isEmpty else { throw LinkError.invalid }
        let repo = parts[0] + "/" + name
        if parts.count >= 5, ["blob", "resolve"].contains(parts[2]) {
            return (repo, parts[3], parts[4...].joined(separator: "/"), quant)
        }
        return (repo, "main", nil, quant)
    }
}
