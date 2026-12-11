import AudioToolbox
import AVFoundation
import CoreAudio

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

    /// Nombre del micrófono que se usará ahora, para mostrarlo en Ajustes.
    var currentName: String { AudioDevices.name(Self.desiredDevice()) }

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
        if !running {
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
        if let input, input.device == device, input.sampleRate == AudioDevices.sampleRate(device) { return }
        input = nil
        let unit = try InputUnit(device: device)
        unit.onBuffer = { [weak self] buffer in self?.dispatch(buffer) }
        input = unit
    }

    private func dispatch(_ buffer: AVAudioPCMBuffer) {
        let handlers = consumersLock.withLock { Array(consumers.values) }
        for handler in handlers { handler(buffer) }
    }

    /// El micrófono a usar según el ajuste: en automático, el del Mac si el del sistema es Bluetooth.
    static func desiredDevice() -> AudioDeviceID {
        let current = AudioDevices.defaultInput()
        guard UserDefaults.standard.string(forKey: PrefKey.micMode) != "system",
              AudioDevices.isBluetooth(current), let builtIn = AudioDevices.builtInInput() else { return current }
        return builtIn
    }
}

/// Unidad de entrada (AUHAL) de Core Audio: solo entrada, mono, float32, a la frecuencia del micrófono.
private final class InputUnit {
    let device: AudioDeviceID
    let sampleRate: Double
    let format: AVAudioFormat
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private var unit: AudioUnit?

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
        if status == noErr { onBuffer?(buffer) }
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
