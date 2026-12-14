import Accelerate
import AVFoundation
import CoreAudio

/// Un uso del micrófono (un dictado o una reunión). Todos comparten el mismo micrófono preparado.
/// Encender y apagar ocurre en segundo plano y en orden, así la interfaz responde al instante.
final class MicCapture {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onLevel: ((Float) -> Void)?
    /// Se llama en el hilo principal si el micrófono no pudo encenderse.
    var onError: ((Error) -> Void)?
    private let queue = DispatchQueue(label: "susurro.mic", qos: .userInteractive)
    private var token: UUID?

    func start() {
        queue.async {
            do {
                self.token = try Microphone.shared.subscribe { [weak self] buffer in
                    guard let self else { return }
                    self.onBuffer?(buffer)
                    if let onLevel = self.onLevel { onLevel(Self.level(buffer)) }
                }
            } catch {
                let report = self.onError
                DispatchQueue.main.async { report?(error) }
            }
        }
    }

    func stop() {
        queue.async {
            if let token = self.token { Microphone.shared.unsubscribe(token) }
            self.token = nil
        }
    }

    static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var rms: Float = 0
        vDSP_rmsqv(data, 1, &rms, vDSP_Length(buffer.frameLength))
        let db = 20 * log10(max(rms, 1e-7))
        return max(0, min(1, (db + 55) / 45))
    }
}

/// Pasa el nivel del audio al hilo principal unas 15 veces por segundo (el pico de cada intervalo),
/// para la onda de la píldora sin gastar de más. Se usa desde una sola cola de audio.
final class LevelRelay {
    private var last = Date.distantPast
    private var peak: Float = 0
    private let send: @MainActor (Float) -> Void

    init(_ send: @escaping @MainActor (Float) -> Void) { self.send = send }

    func feed(_ level: Float) {
        peak = max(peak, level)
        let now = Date()
        guard now.timeIntervalSince(last) >= 1.0 / 15 else { return }
        last = now
        let value = peak
        peak = 0
        let send = self.send
        DispatchQueue.main.async { MainActor.assumeIsolated { send(value) } }
    }
}

/// Audio de las otras personas en la llamada (Zoom, Meet, Teams…), capturado del sistema
/// con un "process tap" de Core Audio. No necesita el permiso de grabación de pantalla, pero sí el de
/// audio del sistema; si se niega, macOS no da ningún error: entrega silencio perfecto (ver `looksBlocked`).
final class SystemAudioTap {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var format: AVAudioFormat?
    private let queue = DispatchQueue(label: "susurro.system-audio", qos: .userInitiated)
    /// Cuánto se ha escuchado y si llegó algo distinto de cero. Lo escribe la cola de audio.
    private let statsLock = NSLock()
    private var seconds = 0.0
    private var heard = false
    private var othersPlaying = false

    /// ¿Parece que macOS no deja escuchar la llamada? Más de 10 s de ceros exactos mientras otra app
    /// suena. Una vez visto, queda así hasta que llegue algo de audio (por si la llamada ya colgó).
    var looksBlocked: Bool {
        guard statsLock.withLock({ seconds > 10 && !heard }) else { return false }
        if Self.otherAppPlayingAudio() { statsLock.withLock { othersPlaying = true } }
        return statsLock.withLock { othersPlaying && !heard }
    }

    func start() throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.ownProcessObject().map { [$0] } ?? [])
        description.uuid = UUID()
        description.name = "Susurro"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tap), "crear el tap de audio")
        tapID = tap

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd), "leer el formato")
        guard let format = AVAudioFormat(streamDescription: &asbd) else { throw tapError("formato no soportado") }
        self.format = format

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Susurro Audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[String: Any]](),
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        var aggregateDevice = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateDevice), "crear el dispositivo")
        aggregateID = aggregateDevice

        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            guard let self, let format = self.format,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else { return }
            self.measure(input, format: format, frames: buffer.frameLength)
            self.onBuffer?(buffer)
        }, "preparar la lectura")
        try check(AudioDeviceStart(aggregateID, procID), "iniciar la captura")
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }

    /// Sin el permiso de audio del sistema llegan ceros exactos; con permiso, aun en silencio casi
    /// nunca. Solo se mira si alguna muestra no es cero.
    private func measure(_ list: UnsafePointer<AudioBufferList>, format: AVAudioFormat, frames: AVAudioFrameCount) {
        var loud = statsLock.withLock { heard }
        if !loud {
            if format.commonFormat != .pcmFormatFloat32 {
                loud = true   // no se sabe medir: mejor no avisar de más
            } else {
                for b in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list)) {
                    guard let data = b.mData?.assumingMemoryBound(to: Float.self), b.mDataByteSize >= 4 else { continue }
                    var peak: Float = 0
                    vDSP_maxmgv(data, 1, &peak, vDSP_Length(b.mDataByteSize / 4))
                    if peak > 0 { loud = true; break }
                }
            }
        }
        let added = Double(frames) / format.sampleRate
        statsLock.withLock {
            if loud { heard = true }
            seconds += added
        }
    }

    /// ¿Alguna otra app tiene la salida de audio encendida (una llamada, un video)?
    static func otherAppPlayingAudio() -> Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return false }
        let own = ownProcessObject()
        return processes.contains { process in
            guard process != own else { return false }
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) == noErr && running != 0
        }
    }

    private static func ownProcessObject() -> AudioObjectID? {
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private func check(_ status: OSStatus, _ what: String) throws {
        if status != noErr { throw tapError("no pude \(what) (código \(status))") }
    }

    private func tapError(_ message: String) -> NSError {
        NSError(domain: "Susurro", code: 3, userInfo: [NSLocalizedDescriptionKey: "Audio del sistema: \(message)"])
    }
}
