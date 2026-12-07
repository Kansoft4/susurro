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
        var memoryGB: Double?     // memoria de Susurro con el modelo cargado
        var license: String?
        /// Archivo del usuario fuera de la carpeta de Susurro: no se borra, solo se olvida.
        var localPath: String?
    }

    enum State: Equatable {
        case missing
        case downloading(received: Int64, total: Int64)
        case verifying
        case ready
        case failed(String)
    }

    static let customID = "propio"
    static let defaultID = "medio"

    /// Medidos con `Susurro --cleantest scripts/pruebas-correccion.tsv --model …` en un MacBook Pro M5 (24 GB):
    /// aciertos en 24 dictados en español, tiempo medio por dictado que usa IA y memoria de Susurro.
    static let catalog: [Model] = [
        Model(id: "ligero", tier: "Ligero", name: "Gemma 4 E2B",
              file: "gemma-4-E2B-it-Q4_0.gguf",
              url: URL(string: "https://huggingface.co/ggml-org/gemma-4-E2B-it-GGUF/resolve/main/gemma-4-E2B-it-Q4_0.gguf"),
              bytes: 2_841_481_184,
              sha256: "8e30dff3ac4c8434c49a7036fa15564bdbb6044e42bf04550bf1a096ad7e6a52",
              summary: "El más rápido y el que menos memoria usa. Para Macs de 8 GB.", minRAMGB: 8,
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
              summary: "El modelo de Susurro 1.4. Medio corrige mejor y usa menos memoria.", minRAMGB: 8,
              accuracy: 18.0 / 24, seconds: 0.57, memoryGB: 0.69, license: "Gemma Terms of Use"),
    ]
    static let legacyID = "clasico"

    /// `--cleantest … --model ruta.gguf`: prueba cualquier modelo sin tocar tus ajustes.
    static var overridePath: URL?

    @Published private(set) var states: [String: State] = [:]
    @Published private(set) var selectedID: String
    @Published private(set) var custom: Model?
    /// Se llama cuando termina de descargarse un modelo (con su id).
    var onReady: ((String) -> Void)?
    /// "Descargar y usar": al terminar la descarga, ese modelo pasa a ser el elegido.
    var useAfterDownload: String?

    private var task: URLSessionDownloadTask?
    private var taskModel: Model?
    private var resumeData: [String: Data] = [:]
    private var poll: Timer?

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

    static var folder: URL {
        let dir = Paths.support.appending(path: "Modelos")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - El modelo elegido (lo que usa la IA)

    var model: Model { model(for: selectedID) ?? Self.catalog.first { $0.id == Self.defaultID }! }
    var state: State { state(for: selectedID) }
    var path: URL { path(for: model) }
    var isReady: Bool { state == .ready }
    var sizeText: String { sizeText(for: model) }
    var progress: Double { progress(for: selectedID) }
    /// Hay una descarga en curso (de cualquier modelo).
    var downloadingID: String? { taskModel?.id }

    func model(for id: String) -> Model? {
        id == Self.customID ? custom : Self.catalog.first { $0.id == id }
    }

    func state(for id: String) -> State { states[id] ?? .missing }

    func path(for m: Model) -> URL {
        if let p = m.localPath { return URL(fileURLWithPath: p) }
        return Self.folder.appending(path: m.file)
    }

    func sizeText(for m: Model) -> String {
        if m.bytes > 0 { return ByteCountFormatter.string(fromByteCount: m.bytes, countStyle: .file) }
        let size = (try? FileManager.default.attributesOfItem(atPath: path(for: m).path)[.size] as? Int64) ?? 0
        return size > 0 ? ByteCountFormatter.string(fromByteCount: size, countStyle: .file) : "tamaño desconocido"
    }

    func progress(for id: String) -> Double {
        if case .downloading(let received, let total) = state(for: id), total > 0 { return Double(received) / Double(total) }
        return state(for: id) == .ready ? 1 : 0
    }

    /// Memoria del Mac en GB, para recomendar un modo.
    static var macRAMGB: Int { Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded()) }

    /// Elige el modelo que usará la IA (no lo carga: eso lo hace LLMService).
    func select(_ id: String) {
        guard model(for: id) != nil else { return }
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
            let size = (try? FileManager.default.attributesOfItem(atPath: path(for: m).path)[.size] as? Int64) ?? 0
            next[m.id] = (m.bytes > 0 ? size == m.bytes : size > 0) ? .ready : .missing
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
        guard task == nil, state(for: m.id) != .ready, let url = m.url else { return }
        let free = (try? Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage) ?? Int64.max
        guard free > m.bytes + 500_000_000 else {
            states[m.id] = .failed("Necesitas al menos \(ByteCountFormatter.string(fromByteCount: m.bytes + 500_000_000, countStyle: .file)) libres en el disco.")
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
            Task { @MainActor in self?.finish(m, moved: moved, error: error, resume: resume) }
        }
        let session = URLSession(configuration: .default)
        let task = resumeData.removeValue(forKey: m.id).map { session.downloadTask(withResumeData: $0, completionHandler: completion) }
            ?? session.downloadTask(with: url, completionHandler: completion)
        self.task = task
        taskModel = m
        task.resume()
        poll = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateProgress() }
        }
    }

    func cancel() {
        guard let id = taskModel?.id else { return }
        task?.cancel { [weak self] data in
            Task { @MainActor in self?.resumeData[id] = data }
        }
    }

    /// Borra un modelo descargado. Un archivo tuyo fuera de Susurro no se borra: solo se deja de usar.
    func delete(_ id: String? = nil) {
        guard let m = model(for: id ?? selectedID) else { return }
        if m.localPath == nil { try? FileManager.default.removeItem(at: path(for: m)) }
        if m.id == Self.customID {
            custom = nil
            UserDefaults.standard.removeObject(forKey: PrefKey.customModel)
            if selectedID == Self.customID { select(Self.defaultID) }
        }
        states[m.id] = nil
        refresh()
    }

    private func updateProgress() {
        guard let task, let m = taskModel, case .downloading = state(for: m.id) else { return }
        let total = task.countOfBytesExpectedToReceive > 0 ? task.countOfBytesExpectedToReceive : m.bytes
        states[m.id] = .downloading(received: task.countOfBytesReceived, total: total)
    }

    private func finish(_ m: Model, moved: URL?, error: Error?, resume: Data?) {
        poll?.invalidate()
        poll = nil
        task = nil
        taskModel = nil
        guard let moved else {
            if let resume { resumeData[m.id] = resume }
            if (error as NSError?)?.code == NSURLErrorCancelled {
                states[m.id] = .missing
            } else {
                states[m.id] = .failed("La descarga se cortó. Puedes reintentar y seguirá donde quedó.")
            }
            return
        }
        states[m.id] = .verifying
        let expected = m.sha256, final = path(for: m)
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
                if ok {
                    self.states[m.id] = .ready
                    if self.useAfterDownload == m.id {
                        self.useAfterDownload = nil
                        self.select(m.id)
                    }
                    self.onReady?(m.id)
                } else {
                    self.states[m.id] = .failed("El archivo llegó dañado. Vuelve a intentarlo.")
                }
            }
        }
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

    private func saveCustom(_ m: Model) {
        if let old = custom, old.localPath == nil, old.file != m.file { try? FileManager.default.removeItem(at: path(for: old)) }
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
        case invalid, noGGUF, network(String)
        var errorDescription: String? {
            switch self {
            case .invalid: return "Pega un enlace de Hugging Face, por ejemplo huggingface.co/unsloth/Qwen3.5-2B-GGUF"
            case .noGGUF: return "Ese repositorio no tiene archivos .gguf"
            case .network(let m): return "No pude leer el enlace: \(m)"
            }
        }
    }

    /// Descarga un modelo desde un enlace de Hugging Face: un archivo (…/blob/main/x.gguf) o un
    /// repositorio entero (elige la versión Q4_K_M). Tamaño y sha256 salen de la API de Hugging Face.
    func downloadLink(_ link: String) async throws {
        let m = try await Self.resolve(link)
        saveCustom(m)
        select(Self.customID)
        start(m)
    }

    /// Lee en Hugging Face qué archivo bajar, su tamaño y su sha256 (sin descargar el modelo).
    static func resolve(_ link: String) async throws -> Model {
        let (repo, revision, file) = try Self.parse(link)
        var api = URLRequest(url: URL(string: "https://huggingface.co/api/models/\(repo)/tree/\(revision)?recursive=true")!)
        api.timeoutInterval = 15
        let entries: [[String: Any]]
        do {
            let (data, response) = try await URLSession.shared.data(for: api)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LinkError.network("el repositorio no existe o es privado") }
            entries = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        } catch let e as LinkError { throw e } catch { throw LinkError.network(error.localizedDescription) }
        let ggufs = entries.filter { ($0["path"] as? String)?.lowercased().hasSuffix(".gguf") == true
            && ($0["path"] as? String)?.lowercased().contains("mmproj") == false }
        let chosen = file.flatMap { f in ggufs.first { ($0["path"] as? String) == f } }
            ?? ggufs.first { ($0["path"] as? String)?.contains("Q4_K_M") == true }
            ?? ggufs.first
        guard let entry = chosen, let path = entry["path"] as? String else { throw LinkError.noGGUF }
        let bytes = (entry["lfs"] as? [String: Any])?["size"] as? Int64 ?? (entry["size"] as? Int64) ?? 0
        let sha = (entry["lfs"] as? [String: Any])?["oid"] as? String
        let name = (path as NSString).lastPathComponent
        let url = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(path)")!
        return Model(id: Self.customID, tier: "Tu modelo", name: (name as NSString).deletingPathExtension,
                     file: name, url: url, bytes: bytes, sha256: sha, summary: "De huggingface.co/\(repo)")
    }

    /// "huggingface.co/dueño/repo[/blob|resolve/rev/ruta.gguf]" → (dueño/repo, rev, ruta)
    static func parse(_ link: String) throws -> (repo: String, revision: String, file: String?) {
        var s = link.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "www.", "huggingface.co/", "hf.co/"] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
        }
        if let q = s.firstIndex(where: { $0 == "?" || $0 == "#" }) { s = String(s[..<q]) }
        let parts = s.split(separator: "/").map(String.init)
        guard parts.count >= 2, !parts[0].contains("."), !parts[0].contains(" ") else { throw LinkError.invalid }
        let repo = parts[0] + "/" + parts[1]
        if parts.count >= 5, ["blob", "resolve"].contains(parts[2]) {
            return (repo, parts[3], parts[4...].joined(separator: "/"))
        }
        return (repo, "main", nil)
    }
}
