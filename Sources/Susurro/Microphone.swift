import AudioToolbox
import AVFoundation
import CoreAudio
import IOKit

/// Micrófono preparado de antemano para que arranque al instante al presionar fn.
/// Usa una unidad de entrada de Core Audio fijada a un micrófono concreto: se prepara una vez y
/// después solo se enciende (milisegundos) y se apaga. Entre usos queda apagado, sin punto naranja.
///
/// Modo automático: con audífonos Bluetooth usa el micrófono del Mac. Encender el micrófono de
/// unos audífonos los pasa a "modo llamada": tarda casi un segundo y baja la calidad de lo que oyes.
final class Microphone: @unchecked Sendable {
    static let shared = Microphone()

    /// Encender, apagar y preparar el micrófono.
    private let lock = NSRecursiveLock()
    /// Solo la lista de quién recibe el audio. El hilo de audio toma este candado y nunca el de arriba:
    /// apagar el micrófono espera a que termine el ciclo de audio en curso, y si ese ciclo esperara el
    /// mismo candado que tiene quien apaga, los dos se quedarían esperando para siempre (Susurro dejaba
    /// de escucharte hasta reiniciarlo).
    private let consumersLock = NSLock()
    private var input: InputUnit?
    private var running = false
    private var consumers: [UUID: (AVAudioPCMBuffer) -> Void] = [:]
    /// Donde llegan los avisos de micrófonos conectados, desconectados o cambiados.
    private let deviceQueue = DispatchQueue(label: "susurro.mic.devices")

    static let noMicrophone = NSError(domain: "Susurro", code: 4,
                                      userInfo: [NSLocalizedDescriptionKey: "No hay ningún micrófono conectado"])

    /// ¿Falló porque no hay ningún micrófono? (Mac mini o Mac Studio sin nada conectado).
    static func isNoMicrophone(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == noMicrophone.domain && e.code == noMicrophone.code
    }

    /// Nombre del micrófono que se usará ahora, para mostrarlo en Ajustes.
    var currentName: String {
        let device = Self.desiredDevice()
        return device == AudioObjectID(kAudioObjectUnknown) ? "ninguno conectado" : AudioDevices.name(device)
    }

    private init() {
        // La unidad de entrada queda fijada a un micrófono: si lo desconectas o cambias el del sistema
        // (AirPods, monitor, USB) en plena reunión, «Yo» se callaba sin avisar. Aquí se rehace sola.
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, deviceQueue) { [weak self] _, _ in
                self?.reconcile()
            }
        }
    }

    /// Al abrir la app: deja el micrófono preparado (sin encenderlo).
    func warmUp() {
        DispatchQueue.global(qos: .userInitiated).async {
            self.lock.lock(); defer { self.lock.unlock() }
            if !self.running { try? self.prepareIfNeeded() }
        }
    }

    func subscribe(_ handler: @escaping (AVAudioPCMBuffer) -> Void) throws -> UUID {
        lock.lock(); defer { lock.unlock() }
        let id = UUID()
        consumersLock.withLock { consumers[id] = handler }
        // `input == nil` con `running`: se perdió el micrófono a mitad de una reunión y no se pudo rehacer.
        if !running || input == nil {
            do {
                try prepareIfNeeded()
                try input?.start()
            } catch {
                // El micrófono pudo desconectarse: se prepara de nuevo y se intenta una vez más.
                input = nil
                do {
                    try prepareIfNeeded()
                    try input?.start()
                } catch {
                    consumersLock.withLock { _ = consumers.removeValue(forKey: id) }
                    throw error
                }
            }
            running = true
        }
        return id
    }

    func unsubscribe(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        let nobodyLeft = consumersLock.withLock {
            consumers.removeValue(forKey: id)
            return consumers.isEmpty
        }
        if nobodyLeft, running {
            input?.stop()
            running = false
        }
    }

    private func prepareIfNeeded() throws {
        let device = Self.desiredDevice()
        guard device != AudioObjectID(kAudioObjectUnknown) else { throw Self.noMicrophone }
        if let input, input.device == device, input.sampleRate == AudioDevices.sampleRate(device) { return }
        input = nil
        let unit = try InputUnit(device: device)
        unit.onBuffer = { [weak self] buffer in self?.dispatch(buffer) }
        unit.onFailure = { [weak self] in self?.deviceQueue.async { self?.reconcile() } }
        input = unit
    }

    /// Si el micrófono preparado ya no es el que toca (se desconectó, cambió el del sistema o su
    /// frecuencia), se rehace; si estaba encendido, sigue encendido con el nuevo. Así entre dictados
    /// tampoco se pierde lo que preparó `warmUp`. No toca `consumers`: SpeechSession rehace su
    /// convertidor si cambia el formato. Sin deadlock: el hilo de audio solo toma `consumersLock`.
    private func reconcile() {
        lock.lock(); defer { lock.unlock() }
        guard input != nil || running else { return }
        let device = Self.desiredDevice()
        if let current = input, current.device == device, AudioDevices.isAlive(device),
           current.sampleRate == AudioDevices.sampleRate(device) { return }
        input?.stop()
        input = nil
        do {
            try prepareIfNeeded()
            if running { try input?.start() }
        } catch {
            input = nil
            Metrics.log("mic_lost", ["error": error.localizedDescription, "running": running])
        }
    }

    private func dispatch(_ buffer: AVAudioPCMBuffer) {
        let handlers = consumersLock.withLock { Array(consumers.values) }
        for handler in handlers { handler(buffer) }
    }

    /// El micrófono a usar según el ajuste: en automático, el del Mac si el del sistema es Bluetooth.
    static func desiredDevice() -> AudioDeviceID {
        let current = AudioDevices.defaultInput()
        // Con la tapa cerrada el micrófono del Mac está apagado por hardware: grabaría silencio.
        guard UserDefaults.standard.string(forKey: PrefKey.micMode) != "system",
              AudioDevices.isBluetooth(current), !AudioDevices.lidClosed,
              let builtIn = AudioDevices.builtInInput() else { return current }
        return builtIn
    }
}

/// Unidad de entrada (AUHAL) de Core Audio: solo entrada, mono, float32, a la frecuencia del micrófono.
private final class InputUnit {
    let device: AudioDeviceID
    let sampleRate: Double
    let format: AVAudioFormat
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// Se llama (en el hilo de audio) tras muchos fallos seguidos: el micrófono murió o cambió de formato.
    var onFailure: (() -> Void)?
    private var unit: AudioUnit?
    /// Fallos seguidos de AudioUnitRender. Solo lo toca el hilo de audio.
    private var failures = 0

    init(device: AudioDeviceID) throws {
        self.device = device
        var description = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                                    componentSubType: kAudioUnitSubType_HALOutput,
                                                    componentManufacturer: kAudioUnitManufacturer_Apple,
                                                    componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else { throw Self.error("encontrar la unidad de audio") }
        var instance: AudioUnit?
        try Self.check(AudioComponentInstanceNew(component, &instance), "crear la unidad")
        guard let unit = instance else { throw Self.error("crear la unidad") }
        self.unit = unit

        var on: UInt32 = 1, off: UInt32 = 0
        let u32 = UInt32(MemoryLayout<UInt32>.size)
        try Self.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, u32), "activar la entrada")
        try Self.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, u32), "apagar la salida")
        var dev = device
        try Self.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                            &dev, UInt32(MemoryLayout<AudioDeviceID>.size)), "elegir el micrófono")

        var hardware = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try Self.check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware, &size), "leer el formato")
        guard hardware.mSampleRate > 0 else { throw Self.error("leer el formato del micrófono") }
        sampleRate = hardware.mSampleRate

        var client = AudioStreamBasicDescription(
            mSampleRate: hardware.mSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1,
            mBitsPerChannel: 32, mReserved: 0)
        try Self.check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &client, size), "fijar el formato")
        format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hardware.mSampleRate, channels: 1, interleaved: false)!

        var callback = AURenderCallbackStruct(inputProc: { refCon, flags, timeStamp, bus, frames, _ in
            Unmanaged<InputUnit>.fromOpaque(refCon).takeUnretainedValue().render(flags, timeStamp, bus, frames)
        }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        try Self.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                                            &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "conectar la entrada")
        try Self.check(AudioUnitInitialize(unit), "preparar el micrófono")
    }

    deinit {
        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
    }

    func start() throws {
        guard let unit else { throw Self.error("preparar el micrófono") }
        try Self.check(AudioOutputUnitStart(unit), "encender el micrófono")
    }

    func stop() {
        if let unit { AudioOutputUnitStop(unit) }
    }

    private func render(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ timeStamp: UnsafePointer<AudioTimeStamp>,
                        _ bus: UInt32, _ frames: UInt32) -> OSStatus {
        guard let unit, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return noErr }
        buffer.frameLength = frames
        let status = AudioUnitRender(unit, flags, timeStamp, bus, frames, buffer.mutableAudioBufferList)
        if status == noErr {
            failures = 0
            onBuffer?(buffer)
        } else {
            // Antes se ignoraba y el audio dejaba de llegar sin que nadie se enterara.
            failures += 1
            if failures >= 50 {
                failures = 0
                onFailure?()
            }
        }
        return noErr
    }

    private static func check(_ status: OSStatus, _ what: String) throws {
        if status != noErr { throw error("\(what) (código \(status))") }
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "Susurro", code: 2, userInfo: [NSLocalizedDescriptionKey: "Micrófono: no pude \(message)"])
    }
}

enum AudioDevices {
    static func defaultInput() -> AudioDeviceID {
        var id = AudioDeviceID(0)
        _ = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, &id)
        return id
    }

    static func isBluetooth(_ id: AudioDeviceID) -> Bool {
        let t = transport(id)
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    static func builtInInput() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first { transport($0) == kAudioDeviceTransportTypeBuiltIn && hasInput($0) }
    }

    static func name(_ id: AudioDeviceID) -> String {
        var name: Unmanaged<CFString>?
        _ = get(id, kAudioObjectPropertyName, &name)
        return (name?.takeRetainedValue() as String?) ?? "Micrófono"
    }

    static func sampleRate(_ id: AudioDeviceID) -> Double {
        var rate: Float64 = 0
        _ = get(id, kAudioDevicePropertyNominalSampleRate, &rate)
        return rate
    }

    static func isAlive(_ id: AudioDeviceID) -> Bool {
        var alive: UInt32 = 0
        return get(id, kAudioDevicePropertyDeviceIsAlive, &alive) == noErr && alive != 0
    }

    /// ¿MacBook con la tapa cerrada (por ejemplo, con un monitor)? En un Mac sin tapa da false.
    static var lidClosed: Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return (value?.takeRetainedValue() as? Bool) == true
    }

    private static func transport(_ id: AudioDeviceID) -> UInt32 {
        var t: UInt32 = 0
        _ = get(id, kAudioDevicePropertyTransportType, &t)
        return t
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func get<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> OSStatus {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
    }
}
