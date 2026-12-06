import CryptoKit
import Foundation

/// Descarga del modelo de IA en un clic: progreso, reanudación si se corta, verificación sha256
/// y espacio en disco. Se guarda en ~/Library/Application Support/Susurro/Modelos.
@MainActor
final class ModelStore: ObservableObject {
    struct Model {
        let name: String
        let file: String
        let url: URL
        let bytes: Int64
        let sha256: String
    }

    enum State: Equatable {
        case missing
        case downloading(received: Int64, total: Int64)
        case verifying
        case ready
        case failed(String)
    }

    /// Gemma 3 4B (Q4_K_M): ganó la comparación para corregir dictados en español (calidad, velocidad, memoria).
    static let gemma = Model(
        name: "Gemma 3 4B",
        file: "gemma-3-4b-it-Q4_K_M.gguf",
        url: URL(string: "https://huggingface.co/ggml-org/gemma-3-4b-it-GGUF/resolve/main/gemma-3-4b-it-Q4_K_M.gguf")!,
        bytes: 2_489_757_856,
        sha256: "882e8d2db44dc554fb0ea5077cb7e4bc49e7342a1f0da57901c0802ea21a0863")

    let model = ModelStore.gemma
    @Published private(set) var state: State = .missing
    var onReady: (() -> Void)?

    private var task: URLSessionDownloadTask?
    private var resumeData: Data?
    private var poll: Timer?

    static var folder: URL {
        let dir = Paths.support.appending(path: "Modelos")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var path: URL { Self.folder.appending(path: model.file) }
    var isReady: Bool { state == .ready }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file) }

    var progress: Double {
        if case .downloading(let received, let total) = state, total > 0 { return Double(received) / Double(total) }
        return state == .ready ? 1 : 0
    }

    func refresh() {
        guard task == nil else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: path.path)[.size] as? Int64) ?? 0
        state = size == model.bytes ? .ready : .missing
    }

    func download() {
        guard task == nil, state != .ready else { return }
        let free = (try? Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage) ?? Int64.max
        guard free > model.bytes + 500_000_000 else {
            state = .failed("Necesitas al menos \(ByteCountFormatter.string(fromByteCount: model.bytes + 500_000_000, countStyle: .file)) libres en el disco.")
            return
        }
        state = .downloading(received: 0, total: model.bytes)
        let destination = path
        let completion: @Sendable (URL?, URLResponse?, Error?) -> Void = { [weak self] tempURL, response, error in
            // El archivo temporal se borra al salir de este bloque: se mueve aquí mismo.
            var moved: URL?
            if let tempURL, error == nil, (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 {
                let partial = destination.appendingPathExtension("descargando")
                try? FileManager.default.removeItem(at: partial)
                if (try? FileManager.default.moveItem(at: tempURL, to: partial)) != nil { moved = partial }
            }
            let resume = (error as NSError?)?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            Task { @MainActor in self?.finish(moved: moved, error: error, resume: resume) }
        }
        let session = URLSession(configuration: .default)
        let task = resumeData.map { session.downloadTask(withResumeData: $0, completionHandler: completion) }
            ?? session.downloadTask(with: model.url, completionHandler: completion)
        resumeData = nil
        self.task = task
        task.resume()
        poll = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateProgress() }
        }
    }

    func cancel() {
        task?.cancel { [weak self] data in
            Task { @MainActor in self?.resumeData = data }
        }
    }

    func delete() {
        try? FileManager.default.removeItem(at: path)
        refresh()
    }

    private func updateProgress() {
        guard let task, case .downloading = state else { return }
        let total = task.countOfBytesExpectedToReceive > 0 ? task.countOfBytesExpectedToReceive : model.bytes
        state = .downloading(received: task.countOfBytesReceived, total: total)
    }

    private func finish(moved: URL?, error: Error?, resume: Data?) {
        poll?.invalidate()
        poll = nil
        task = nil
        guard let moved else {
            if let resume { resumeData = resume }
            if (error as NSError?)?.code == NSURLErrorCancelled {
                state = .missing
            } else {
                state = .failed("La descarga se cortó. Puedes reintentar y seguirá donde quedó.")
            }
            return
        }
        state = .verifying
        let expected = model.sha256, final = path
        Task.detached(priority: .userInitiated) {
            let ok = Self.sha256(of: moved) == expected
            if ok {
                try? FileManager.default.removeItem(at: final)
                try? FileManager.default.moveItem(at: moved, to: final)
            } else {
                try? FileManager.default.removeItem(at: moved)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if ok {
                    self.state = .ready
                    self.onReady?()
                } else {
                    self.state = .failed("El archivo llegó dañado. Vuelve a intentarlo.")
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
}
