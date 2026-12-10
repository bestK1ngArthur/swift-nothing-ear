import Foundation
@preconcurrency import CoreBluetooth

enum BluetoothCommand {

    enum RequestRead {
        static let advancedEQ: UInt16      = 0xC04C
        static let anc: UInt16             = 0xC01E
        static let battery: UInt16         = 0xC007
        static let customEQ: UInt16        = 0xC044
        static let enhancedBass: UInt16    = 0xC04E
        static let eq: UInt16              = 0xC01F
        static let firmware: UInt16        = 0xC042
        static let gesture: UInt16         = 0xC018
        static let inEarDetection: UInt16  = 0xC00E
        static let lowLatency: UInt16      = 0xC041
        static let ledCaseColor: UInt16    = 0xC017
        static let listeningMode: UInt16   = 0xC050
        static let personalizedANC: UInt16 = 0xC020
        static let serialNumber: UInt16    = 0xC006
        static let spatialAudio: UInt16    = 0xC04F
        static let ringBuds: UInt16        = 0xC002
        static let speakerSoundMode: UInt16 = 0xC072
    }

    enum RequestWrite {
        static let advancedEQ: UInt16      = 0xF04F
        static let anc: UInt16             = 0xF00F
        static let customEQ: UInt16        = 0xF041
        static let earFitTest: UInt16      = 0xF014
        static let enhancedBass: UInt16    = 0xF051
        static let eq: UInt16              = 0xF010
        static let gesture: UInt16         = 0xF003
        static let inEarDetection: UInt16  = 0xF004
        static let lowLatency: UInt16      = 0xF040
        static let ledCaseColor: UInt16    = 0xF00D
        static let listeningMode: UInt16   = 0xF01D
        static let personalizedANC: UInt16 = 0xF011
        static let ringBuds: UInt16        = 0xF002
        static let spatialAudio: UInt16    = 0xF052
        static let speakerSoundMode: UInt16 = 0xF076
    }

    enum Response {
        static let advancedEQ: UInt16      = 0x404C
        static let ancA: UInt16            = 0xE003
        static let ancB: UInt16            = 0x401E
        static let ancC: UInt16            = 0x6003
        static let batteryA: UInt16        = 0xE001
        static let batteryB: UInt16        = 0x4007
        static let customEQ: UInt16        = 0x4044
        static let earFitTest: UInt16      = 0xE00D
        static let enhancedBass: UInt16    = 0x404E
        static let eqA: UInt16             = 0x401F
        static let eqB: UInt16             = 0x4050
        static let firmware: UInt16        = 0x4042
        static let gesture: UInt16         = 0x4018
        static let inEarDetection: UInt16  = 0x400E
        static let lowLatency: UInt16      = 0x4041
        static let ledCaseColor: UInt16    = 0x4017
        static let personalizedANC: UInt16 = 0x4020
        static let serialNumber: UInt16    = 0x4006
        static let spatialAudio: UInt16    = 0x404F
        static let ringBuds: UInt16        = 0x4002
        static let speakerSoundMode: UInt16 = 0x4072
    }
}

struct BluetoothRequest {

    let command: UInt16
    let payload: [UInt8]
    let operationID: UInt8

    static let headerPrefix: [UInt8] = [0x55, 0x60, 0x01]
    static let headerSize = 8
}

struct BluetoothResponse {

    let command: UInt16
    let payload: [UInt8]
    let operationID: UInt8

    /// Nothing format: 55 60 01 [CMD_L] [CMD_H] [LEN] 00 [OP_ID] [PAYLOAD] [CRC_L](optional) [CRC_H](optional)
    init?(data: [UInt8]) {
        guard
            data.count >= 8, // at least header fields without payload
            data[0] == 0x55 // verify first header byte
        else {
            return nil
        }

        let payloadLength = Int(data[5])
        // Determine if CRC bytes are present
        let withCRC = (data.count >= 8 + payloadLength + 2)

        // Total bytes needed for a valid packet
        let requiredLength = 8 + payloadLength + (withCRC ? 2 : 0)
        guard data.count >= requiredLength else {
            return nil
        }

        // Extract command (little-endian)
        let cmdBytes = Data([data[3], data[4]])
        self.command = cmdBytes.withUnsafeBytes { $0.load(as: UInt16.self) }

        // Extract operation ID and payload
        self.operationID = data[7]
        self.payload = Array(data[8..<(8 + payloadLength)])

        // If CRC is present, verify it
        if withCRC {
            let crcIndex = 8 + payloadLength
            // Read CRC low and high bytes (little-endian)
            let receivedCRC = UInt16(data[crcIndex]) | (UInt16(data[crcIndex + 1]) << 8)

            // Calculate CRC over the full packet (header + payload), which is what
            // most Nothing devices use today.
            let headerCRC = CRC16.calculate(data: Array(data[0..<crcIndex]))

            if receivedCRC != headerCRC {
                // Some newer models (e.g. CMF Buds Pro 2) only include the payload
                // when producing the CRC bytes. Try that as a secondary strategy so
                // we can accept both formats.
                let payloadCRC = CRC16.calculate(data: Array(data[8..<crcIndex]))
                guard receivedCRC == payloadCRC else {
                    return nil
                }
            }
        }
    }
}

struct CRC16 {

    static func calculate(data: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF

        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc = crc >> 1
                }
            }
        }

        return crc
    }
}

struct Gesture {
    let type: GestureType
    let action: GestureAction
    let device: GestureDevice?

    func isWritable(for model: DeviceModel) -> Bool {
        guard action != .customAction else { return false }
        if model == .earNote {
            // Essential assigns button 1 to earbud controls and the TALK button.
            // The RECORD button has a separate profile and is not addressed here.
            switch device {
                case .left, .right:
                    switch type {
                        case .doubleTap, .trippleTap:
                            return [.nextTrack, .previousTrack, .voiceAssistant, .none].contains(action)
                        case .longPress, .doubleTapAndHold:
                            return [.ancToggle, .voiceAssistant, .volumeUp, .volumeDown, .none].contains(action)
                        case .tap:
                            return false
                    }
                case .chargingCase:
                    return type == .longPress && (action == .voiceAssistant || action == .none)
                case .speaker, nil:
                    return false
            }
        }
        guard device != .chargingCase, type != .doubleTapAndHold else { return false }
        if model.isSpeaker {
            return type == .longPress
                && (device == nil || device == .speaker)
                && (action == .bassBoostToggle || action == .spatialAudioToggle)
        }
        return device != .speaker && action != .bassBoostToggle && action != .spatialAudioToggle
    }
}

struct DeviceIdentity {
    let model: DeviceModel
    let serialNumber: String
    let bluetoothAddress: String?
}

// MARK: Bluetooth Request

extension BluetoothRequest {

    func toBytes(for model: DeviceModel? = nil) -> [UInt8] {
        let payload: [UInt8] = switch (payload.isEmpty, model, command) {
        // Essential requests both ANC state fields on Ear (note).
        case (true, .earNote, BluetoothCommand.RequestRead.anc): [0x03]
        // Speaker queries use endpoint 7 in the payload while retaining frame type 1.
        // Nonempty payloads already encode their command-specific fields.
        case (true, let model?, _) where model.isSpeaker: [0x07]
        default: self.payload
        }
        var header = Self.headerPrefix

        // Add command bytes (little endian)
        let commandBytes = withUnsafeBytes(of: command.littleEndian) { Array($0) }
        header.append(commandBytes[0])
        header.append(commandBytes[1])

        // Add payload length
        header.append(UInt8(payload.count))

        // Add reserved byte
        header.append(0x00)

        // Add operation ID
        header.append(operationID)

        // Add payload
        header.append(contentsOf: payload)

        // Calculate and add CRC16
        let crc = CRC16.calculate(data: header)
        header.append(UInt8(crc & 0xFF))
        header.append(UInt8(crc >> 8))

        return header
    }
}

// MARK: Bluetooth Request

extension BluetoothRequest {

    static func setANCMode(
        _ mode: NoiseCancellationMode,
        operationID: UInt8
    ) -> Self {
        let payload: [UInt8] = [0x01, mode.rawValue8, 0x00]
        return Self(
            command: BluetoothCommand.RequestWrite.anc,
            payload: payload,
            operationID: operationID
        )
    }

    static func setEnhancedBass(
        _ settings: EnhancedBass,
        operationID: UInt8
    ) -> Self {
        let payload: [UInt8] = [
            settings.isEnabled ? 0x01: 0x00,
            UInt8(settings.level * 2)
        ]
        return Self(
            command: BluetoothCommand.RequestWrite.enhancedBass,
            payload: payload,
            operationID: operationID
        )
    }

    /// Returns `nil` for presets the model has no value for, including `.advanced`,
    /// which is switched with `setAdvancedEQ(_:operationID:)`.
    static func setEQPreset(
        _ preset: EQPreset,
        for model: DeviceModel,
        operationID: UInt8
    ) -> Self? {
        if model == .earNote, !EQPreset.allSupported(by: model).contains(preset) { return nil }
        guard let value = preset.rawValue8(for: model) else {
            return nil
        }

        return Self(
            command: model.supportsListeningMode
                ? BluetoothCommand.RequestWrite.listeningMode
                : BluetoothCommand.RequestWrite.eq,
            payload: model == .earNote ? [value] : [value, 0x00],
            operationID: operationID
        )
    }

    static func setAdvancedEQ(
        _ isEnabled: Bool,
        for model: DeviceModel? = nil,
        operationID: UInt8
    ) -> Self {
        let value: UInt8 = isEnabled ? 0x01 : 0x00
        return Self(
            command: BluetoothCommand.RequestWrite.advancedEQ,
            payload: model == .earNote ? [value] : [value, 0x00],
            operationID: operationID
        )
    }

    static func setCustomEQPreset(
        _ preset: EQPresetCustom,
        specs: EQPresetCustomSpecs,
        for model: DeviceModel? = nil,
        operationID: UInt8
    ) -> Self {
        let payload = Self.encodeCustomEQPayload(preset, spec: specs, padsBands: model != .earNote)
        return Self(
            command: BluetoothCommand.RequestWrite.customEQ,
            payload: payload,
            operationID: operationID
        )
    }

    static func setGesture(
        _ gesture: Gesture,
        for model: DeviceModel? = nil,
        operationID: UInt8
    ) -> Self {
        let deviceValue = model?.isSpeaker == true ? 0x07 : gesture.device?.rawValue8 ?? 0x01
        let payload: [UInt8] = [
            0x01,
            deviceValue,
            0x01,
            gesture.type.rawValue8,
            gesture.action.rawValue8(for: gesture.type)
        ]
        return Self(
            command: BluetoothCommand.RequestWrite.gesture,
            payload: payload,
            operationID: operationID
        )
    }

    // MARK: Device Settings

    static func setInEarDetection(
        _ isEnabled: Bool,
        operationID: UInt8
    ) -> Self {
        let payload: [UInt8] = [0x01, 0x01, isEnabled ? 0x01 : 0x00]
        return Self(
            command: BluetoothCommand.RequestWrite.inEarDetection,
            payload: payload,
            operationID: operationID
        )
    }

    static func setLowLatency(
        _ isEnabled: Bool,
        for model: DeviceModel? = nil,
        operationID: UInt8
    ) -> Self {
        let value: UInt8 = isEnabled ? 0x01 : 0x02
        return Self(
            command: BluetoothCommand.RequestWrite.lowLatency,
            payload: model == .earNote ? [value] : [value, 0x00],
            operationID: operationID
        )
    }

    static func setSpatialAudioMode(
        _ mode: SpatialAudioMode,
        for model: DeviceModel? = nil,
        operationID: UInt8
    ) -> Self {
        let (firstByte, secondByte) = mode.rawValue8
        let payload: [UInt8] = model?.isSpeaker == true ? [firstByte] : [firstByte, secondByte]

        return Self(
            command: BluetoothCommand.RequestWrite.spatialAudio,
            payload: payload,
            operationID: operationID
        )
    }

    static func setSpeakerSoundMode(_ mode: SpeakerSoundMode, operationID: UInt8) -> Self {
        let modeByte: UInt8
        let minutes: UInt16
        switch mode {
            case .normal:
                modeByte = 0
                minutes = 0
            case .night(let autoOffMinutes):
                modeByte = 1
                minutes = autoOffMinutes
        }
        return Self(
            command: BluetoothCommand.RequestWrite.speakerSoundMode,
            payload: [modeByte, UInt8(minutes & 0xFF), UInt8(minutes >> 8)],
            operationID: operationID
        )
    }

    static func setRingBuds(
        _ ringBuds: RingBuds,
        for model: DeviceModel? = nil,
        operationID: UInt8
    ) -> Self {
        let firstByte: UInt8 = switch ringBuds.bud {
            case .left: model == .earNote ? 0x02 : 0x01
            case .right: 0x03
            case .unibody: model?.isSpeaker == true ? 0x07 : 0x06
        }
        let secondByte: UInt8 = ringBuds.isOn ? 0x01 : 0x00
        let payload: [UInt8] = [firstByte, secondByte]

        return Self(
            command: BluetoothCommand.RequestWrite.ringBuds,
            payload: payload,
            operationID: operationID
        )
    }
}

// MARK: Custom EQ Helpers

private extension BluetoothRequest {

    struct EQBand {
        let filterType: UInt8
        let gain: Float
        let frequency: Float
        let quality: Float
    }

    static func encodeCustomEQPayload(
        _ preset: EQPresetCustom,
        spec: EQPresetCustomSpecs,
        padsBands: Bool
    ) -> [UInt8] {
        func clamp(_ value: Int) -> Int {
            Swift.max(-6, Swift.min(6, value))
        }

        func floatBytes(_ value: Float) -> [UInt8] {
            let raw = value.bitPattern.littleEndian
            return [
                UInt8(raw & 0xFF),
                UInt8((raw >> 8) & 0xFF),
                UInt8((raw >> 16) & 0xFF),
                UInt8((raw >> 24) & 0xFF)
            ]
        }

        let midGain = Float(clamp(preset.mid))
        let trebleGain = Float(clamp(preset.treble))
        let bassGain = Float(clamp(preset.bass))

        let eqBands: [EQBand] = [
            EQBand(
                filterType: 0x01, // PEAK
                gain: midGain,
                frequency: spec.freqPeak,
                quality: spec.qPeak
            ),
            EQBand(
                filterType: 0x02, // HIGH_SHELF
                gain: trebleGain,
                frequency: spec.freqHigh,
                quality: spec.qHigh
            ),
            EQBand(
                filterType: 0x00, // LOW_SHELF
                gain: bassGain,
                frequency: spec.freqLow,
                quality: spec.qLow
            )
        ]

        var maxGain: Float = 0.0
        for band in eqBands where band.gain > maxGain {
            maxGain = band.gain
        }
        let totalGain = -maxGain

        // Each band takes 13 bytes. Essential sends just those bytes for Ear (note),
        // while the other models retain the previous length and trailing padding.
        let packetSize = 1 + 4 + eqBands.count * (padsBands ? 16 : 13)
        var packet = [UInt8](repeating: 0, count: packetSize)
        var offset = 0

        packet[offset] = UInt8(eqBands.count)
        offset += 1

        let totalGainBytes = floatBytes(totalGain)
        packet[offset..<(offset + 4)] = totalGainBytes[0..<4]
        offset += 4

        for band in eqBands {
            packet[offset] = band.filterType
            offset += 1

            let gainBytes = floatBytes(band.gain)
            packet[offset..<(offset + 4)] = gainBytes[0..<4]
            offset += 4

            let freqBytes = floatBytes(band.frequency)
            packet[offset..<(offset + 4)] = freqBytes[0..<4]
            offset += 4

            let qBytes = floatBytes(band.quality)
            packet[offset..<(offset + 4)] = qBytes[0..<4]
            offset += 4
        }

        return packet
    }
}

// MARK: Bluetooth Response

extension BluetoothResponse {

    func parseBattery(model: DeviceModel, previous: Battery? = nil) -> Battery? {
        guard payload.count >= 1 else {
            return nil
        }

        switch model {
        case .earNote:
            return parseEarNoteBattery(previous: previous)

        case .cmfSpeakerS, .cmfSpeakerM:
            // Count followed by (component ID, charging bit + percentage) pairs.
            let count = Int(payload[0])
            guard payload.count >= 1 + count * 2 else { return nil }
            var levels: [UInt8: BatteryLevel] = [:]
            for index in 0..<count {
                let offset = 1 + index * 2
                let raw = payload[offset + 1]
                let level = Int(raw & 0x7F)
                levels[payload[offset]] = level <= 100
                    ? .init(level: level, isCharging: raw & 0x80 != 0, isConnected: true)
                    : .disconnected
            }
            // The app's stereo battery accessor prefers ID 6 and falls back to ID 7.
            return .single(levels[0x06] ?? levels[0x07] ?? .disconnected)

        case .headphone1, .headphone1Pro, .headphoneA, .cmfHeadphonePro:
            // Expect exactly 3 bytes: [header, ?, batteryData]
            guard payload.count == 3 else {
                return nil
            }

            let raw = payload[2]
            let level = Int(raw & 0x7F) // lower 7 bits: battery level
            let isCharging = (raw & 0x80) != 0 // MSB: charging flag
            let isConnected = level > 0 // consider connected if level > 0

            return .single(
                .init(
                    level: level,
                    isCharging: isCharging,
                    isConnected: isConnected
                )
            )

        default:
            // payload[0] = number of connected devices
            let connectedDevices = Int(payload[0])
            let expectedCount = 1 + (connectedDevices * 2)

            guard payload.count >= expectedCount else {
                return nil
            }

            var devices: [UInt8: BatteryLevel] = [:]

            for i in 0..<connectedDevices {
                let deviceId = payload[1 + (i * 2)]
                let raw = payload[2 + (i * 2)]
                let level = Int(raw & 0x7F) // lower 7 bits: battery level
                let isCharging = (raw & 0x80) != 0 // MSB: charging flag
                devices[deviceId] = .init(
                    level: level,
                    isCharging: isCharging,
                    isConnected: true
                )
            }

            return .budsWithCase(
                case: devices[0x04] ?? .disconnected,
                leftBud: devices[0x02] ?? .disconnected,
                rightBud: devices[0x03] ?? .disconnected
            )
        }
    }

    private func parseEarNoteBattery(previous: Battery?) -> Battery? {
        // Essential processes each complete (component, level) pair after the
        // first byte. Partial updates can omit the case or either earbud.
        var levels: [UInt8: BatteryLevel] = [:]
        for offset in stride(from: 1, to: payload.count - 1, by: 2) {
            let component = payload[offset]
            guard (0x02...0x04).contains(component) else { continue }
            let raw = payload[offset + 1]
            let level = Int(raw & 0x7F)
            levels[component] = level <= 100
                ? .init(level: level, isCharging: raw & 0x80 != 0, isConnected: true)
                : .disconnected
        }
        guard !levels.isEmpty else { return nil }

        let oldLevels: (chargingCase: BatteryLevel, left: BatteryLevel, right: BatteryLevel)
        if case .budsWithCase(let chargingCase, let left, let right) = previous {
            oldLevels = (chargingCase, left, right)
        } else {
            oldLevels = (.disconnected, .disconnected, .disconnected)
        }
        return .budsWithCase(
            case: levels[0x04] ?? oldLevels.chargingCase,
            leftBud: levels[0x02] ?? oldLevels.left,
            rightBud: levels[0x03] ?? oldLevels.right
        )
    }

    func parseANCMode(for model: DeviceModel? = nil) -> NoiseCancellationMode? {
        if model == .earNote {
            // The 0x03 query returns triplets for current mode (type 1) and the
            // retained active ANC level (type 2). Only type 1 is current state.
            var mode: NoiseCancellationMode?
            for offset in stride(from: 0, to: payload.count - 2, by: 3) where payload[offset] == 0x01 {
                let value = payload[offset + 1]
                let current: NoiseCancellationMode? = switch value {
                    case 0x00: .off
                    case 0xFE: .transparent
                    default: .from8BitValue(value)
                }
                if let current {
                    mode = current
                }
            }
            return mode
        }
        guard payload.count >= 2 else {
            return nil
        }

        return .from8BitValue(payload[1])
    }

    func parseEQPreset(for model: DeviceModel) -> EQPreset? {
        guard let value = payload.count > 1 ? payload[1] : payload.first,
              let preset = EQPreset.from8BitValue(value, for: model) else {
            return nil
        }
        if model == .earNote, !EQPreset.allSupported(by: model).contains(preset) { return nil }
        return preset
    }

    func parseAdvancedEQ() -> Bool? {
        guard let value = payload.first else {
            return nil
        }

        return value == 0x01
    }

    func parseCustomEQPreset() -> EQPresetCustom? {
        // Layout: [count, totalGain(4), (filterType, gain(4), frequency(4), quality(4)) * count].
        // Bands are matched by filter type, not by position.
        let headerSize = 5
        let bandSize = 13

        guard payload.count >= headerSize else {
            return nil
        }

        func readFloat(at offset: Int) -> Float {
            let raw = UInt32(payload[offset])
                | (UInt32(payload[offset + 1]) << 8)
                | (UInt32(payload[offset + 2]) << 16)
                | (UInt32(payload[offset + 3]) << 24)
            return Float(bitPattern: raw)
        }

        let bandCount = min(Int(payload[0]), (payload.count - headerSize) / bandSize)
        var gains: [UInt8: Float] = [:]

        for i in 0..<bandCount {
            let offset = headerSize + (i * bandSize)
            gains[payload[offset]] = readFloat(at: offset + 1)
        }

        guard
            let bassValue = gains[0x00],   // LOW_SHELF
            let midValue = gains[0x01],    // PEAK
            let trebleValue = gains[0x02]  // HIGH_SHELF
        else {
            return nil
        }

        func clamp(_ value: Int, min: Int, max: Int) -> Int {
            Swift.max(min, Swift.min(max, value))
        }

        return EQPresetCustom(
            bass: clamp(Int(bassValue.rounded()), min: -6, max: 6),
            mid: clamp(Int(midValue.rounded()), min: -6, max: 6),
            treble: clamp(Int(trebleValue.rounded()), min: -6, max: 6)
        )
    }

    func parseGestures(for model: DeviceModel? = nil) -> [Gesture] {
        guard payload.count >= 1 else {
            return []
        }

        let gestureCount = Int(payload[0])

        guard payload.count >= 1 + (gestureCount * 4) else {
            return []
        }

        var gestures: [Gesture] = []

        for i in 0..<gestureCount {
            let offset = 1 + (i * 4)
            guard
                let device = GestureDevice.from8BitValue(payload[offset]),
                let type = GestureType.from8BitValue(payload[offset + 2]),
                let action = GestureAction.from8BitValue(payload[offset + 3])
            else {
                continue
            }
            if model == .earNote {
                // Keep settings for button 1, including the TALK button.
                guard payload[offset + 1] == 0x01, device != .speaker else { continue }
            } else {
                guard device != .chargingCase, type != .doubleTapAndHold else { continue }
            }

            gestures.append(.init(type: type, action: action, device: device))
        }

        return gestures
    }

    // MARK: Device Info

    func parseFirmwareVersion() -> String {
        return String(bytes: payload, encoding: .utf8) ?? ""
    }

    private func parseDeviceConfigEntries() -> [(index: Int, type: Int, value: String)] {
        func extractEntries(from bytes: [UInt8]) -> [(index: Int, type: Int, value: String)] {
            guard let configText = String(bytes: bytes, encoding: .utf8) else {
                return []
            }

            let lines = configText.components(separatedBy: .newlines)
            var entries: [(index: Int, type: Int, value: String)] = []

            for line in lines {
                let parts = line.split(
                    separator: ",",
                    maxSplits: 2,
                    omittingEmptySubsequences: false
                )

                guard parts.count == 3 else {
                    continue
                }

                let indexPart = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let typePart = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                let valuePart = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)

                guard
                    !valuePart.isEmpty,
                    let index = Int(indexPart),
                    let type = Int(typePart)
                else {
                    continue
                }

                entries.append((index, type, valuePart))
            }

            return entries
        }

        func sanitizePayload(_ bytes: [UInt8]) -> [UInt8] {
            let trimmedLeading = Array(
                bytes.drop(while: { byte in
                    byte < 0x20 && byte != 0x0A && byte != 0x0D
                })
            )

            guard !trimmedLeading.isEmpty else {
                return []
            }

            return trimmedLeading.filter { byte in
                (byte >= 0x20 && byte < 0x80) || byte == 0x0A || byte == 0x0D
            }
        }

        // Try payload variations to support older and newer formats.
        let baseCandidates: [[UInt8]] = [
            payload,
            payload.count > 7 ? Array(payload[7...]) : []
        ].filter { !$0.isEmpty }

        for base in baseCandidates {
            let variations = [
                sanitizePayload(base),
                base
            ].filter { !$0.isEmpty }

            for candidate in variations {
                let entries = extractEntries(from: candidate)
                if !entries.isEmpty {
                    return entries
                }
            }
        }

        return []
    }

    func parseSerialNumber() -> String? {
        for entry in parseDeviceConfigEntries() where entry.type == 4 {
            return entry.value
        }

        return nil
    }

    func parseBluetoothAddress() -> String? {
        for entry in parseDeviceConfigEntries() where entry.type == 6 {
            let sanitized = entry.value.uppercased()
            guard
                sanitized.count == 12,
                sanitized.allSatisfy(\.isHexDigit)
            else {
                continue
            }

            var bytes: [String] = []
            bytes.reserveCapacity(6)

            var index = sanitized.startIndex
            while index < sanitized.endIndex {
                let nextIndex = sanitized.index(index, offsetBy: 2)
                bytes.append(String(sanitized[index..<nextIndex]))
                index = nextIndex
            }

            return bytes.reversed().joined(separator: ":")
        }

        return nil
    }

    func parseDeviceIdentity(deviceName: String) -> DeviceIdentity? {
        let serialNumber = parseSerialNumber()
        let bluetoothAddress = parseBluetoothAddress()

        guard serialNumber != nil || bluetoothAddress != nil else {
            return nil
        }

        guard let model = DeviceModel.getModel(
            for: deviceName,
            serialNumber: serialNumber ?? ""
        ) else {
            return nil
        }

        return DeviceIdentity(
            model: model,
            serialNumber: serialNumber ?? "",
            bluetoothAddress: bluetoothAddress
        )
    }

    // MARK: Device Settings

    func parseInEarDetection() -> Bool? {
        // Layout: [count, (featureType, isEnabled) * count]; in-ear detection is feature type 0x01.
        guard payload.count >= 3 else {
            return nil
        }

        let featureCount = min(Int(payload[0]), (payload.count - 1) / 2)

        for i in 0..<featureCount {
            let offset = 1 + (i * 2)
            if payload[offset] == 0x01 {
                return payload[offset + 1] != 0
            }
        }

        return nil
    }

    func parseLowLatency() -> Bool? {
        guard payload.count >= 1 else {
            return nil
        }

        return payload[0] == 1
    }

    func parseEnhancedBassSettings() -> EnhancedBass? {
        guard payload.count >= 2 else {
            return nil
        }

        let enabled = payload[0] != 0
        let level = Int(payload[1]) / 2 // Device reports 2, 4, 6, 8, 10 for levels 1-5

        return .init(isEnabled: enabled, level: level)
    }

    func parseSpatialAudioMode() -> SpatialAudioMode? {
        guard !payload.isEmpty else {
            return nil
        }

        if payload.count == 1 {
            // CMF may report spatial audio mode as a single byte
            switch payload[0] {
                case 0x00: return .off
                case 0x01: return .fixed
                case 0x02: return .headTracking
                default: return nil
            }
        }

        let firstByte = payload[0]
        let secondByte = payload[1]

        switch (firstByte, secondByte) {
            case (0x00, 0x00): return .off
            case (0x01, 0x00): return .fixed
            case (0x01, 0x01): return .headTracking
            case (0x02, 0x00): return .concert
            case (0x03, 0x00): return .cinema
            default: return nil
        }
    }

    func parseSpeakerSoundMode() -> SpeakerSoundMode? {
        guard !payload.isEmpty else { return nil }
        let minutes: UInt16 = payload.count >= 3 ? UInt16(payload[1]) | (UInt16(payload[2]) << 8) : 0
        switch payload[0] {
            case 0: return .normal
            case 1: return .night(autoOffMinutes: minutes)
            default: return nil
        }
    }

    func parseRingBuds() -> RingBuds? {
        guard payload.count >= 3 else {
            return nil
        }

        let budByte = payload[1]
        let onByte = payload[2]

        let bud: RingBuds.Bud = switch budByte {
            case 0x01: .left
            case 0x03: .right
            case 0x06, 0x07: .unibody
            default: .left
        }

        return .init(
            isOn: onByte == 0x01,
            bud: bud
        )
    }
}

// MARK: Active Noise Cancellation Mode - Bytes

extension NoiseCancellationMode {

    var rawValue8: UInt8 {
        switch self {
            case .off: return 0x05
            case .transparent: return 0x07
            case .active(.low): return 0x03
            case .active(.mid): return 0x02
            case .active(.high): return 0x01
            case .active(.adaptive): return 0x04
        }
    }

    static func from8BitValue(_ value: UInt8) -> Self? {
        switch value {
            case 0x05: return .off
            case 0x07: return .transparent
            case 0x01: return .active(.high)
            case 0x02: return .active(.mid)
            case 0x03: return .active(.low)
            case 0x04: return .active(.adaptive)
            default: return nil
        }
    }
}

// MARK: Spatial Audio Mode - Bytes

extension SpatialAudioMode {

    var rawValue8: (UInt8, UInt8) {
        switch self {
            case .off: return (0x00, 0x00)
            case .fixed: return (0x01, 0x00)
            case .headTracking: return (0x01, 0x01)
            case .concert: return (0x02, 0x00)
            case .cinema: return (0x03, 0x00)
        }
    }

    static func from8BitValues(_ firstByte: UInt8, _ secondByte: UInt8) -> Self? {
        switch (firstByte, secondByte) {
            case (0x00, 0x00): return .off
            case (0x01, 0x00): return .fixed
            case (0x01, 0x01): return .headTracking
            case (0x02, 0x00): return .concert
            case (0x03, 0x00): return .cinema
            default: return nil
        }
    }
}

// MARK: Equalizer Preset - Bytes

extension EQPreset {

    // Values for EQ modes and for listening modes.
    // Advanced EQ has no value here: it is a separate mode.
    func rawValue8(for model: DeviceModel) -> UInt8? {
        if model.supportsListeningMode {
            guard EQPreset.allSupported(by: model).contains(self) else {
                return nil
            }

            switch self {
                case .balanced:
                    // Buds 2a uses a different value for its default sound.
                    if case .cmfBuds2a = model { return 0x07 }
                    return 0x00
                case .rock: return 0x01
                case .electronic: return 0x02
                case .pop: return 0x03
                case .enhanceVocals: return 0x04
                case .classical: return 0x05
                case .custom: return 0x06
                case .immersionBoost: return 0x08
                default: return nil
            }
        }

        switch self {
            case .balanced: return 0x00
            case .voice: return 0x01
            case .moreTreble: return 0x02
            case .moreBass: return 0x03
            case .custom: return 0x05
            case .newVoice: return 0x06
            case .newInstrument: return 0x07
            default: return nil
        }
    }

    static func from8BitValue(_ value: UInt8, for model: DeviceModel) -> Self? {
        if model.supportsListeningMode {
            switch value {
                case 0x00, 0x07: return .balanced
                case 0x01: return .rock
                case 0x02: return .electronic
                case 0x03: return .pop
                case 0x04: return .enhanceVocals
                case 0x05: return .classical
                case 0x06: return .custom
                case 0x08: return .immersionBoost
                default: return nil
            }
        }

        switch value {
            case 0x00: return .balanced
            case 0x01: return .voice
            case 0x02: return .moreTreble
            case 0x03: return .moreBass
            case 0x05: return .custom
            case 0x06: return .newVoice
            case 0x07: return .newInstrument
            default: return nil
        }
    }
}

// MARK: Gesture Device - Bytes

extension GestureDevice {

    var rawValue8: UInt8 {
        switch self {
            case .left: return 0x02
            case .right: return 0x03
            case .chargingCase: return 0x04
            case .speaker: return 0x07
        }
    }

    static func from8BitValue(_ value: UInt8) -> Self? {
        switch value {
            case 0x02: return .left
            case 0x03: return .right
            case 0x04: return .chargingCase
            case 0x07: return .speaker
            default: return nil
        }
    }
}

// MARK: Gesture Type - Bytes

extension GestureType {

    var rawValue8: UInt8 {
        switch self {
            case .tap: return 0x01
            case .doubleTap: return 0x02
            case .trippleTap: return 0x03
            case .longPress: return 0x07
            case .doubleTapAndHold: return 0x09
        }
    }

    static func from8BitValue(_ value: UInt8) -> Self? {
        switch value {
            case 0x01: return .tap
            case 0x02: return .doubleTap
            case 0x03: return .trippleTap
            case 0x07: return .longPress
            case 0x09: return .doubleTapAndHold
            default: return nil
        }
    }
}

// MARK: Gesture Action - Bytes

extension GestureAction {

    // Gesture operation codes.
    func rawValue8(for type: GestureType) -> UInt8 {
        let isHeld = type == .longPress || type == .doubleTapAndHold
        switch self {
            case .none: return 0x01
            case .playPause: return 0x02
            case .nextTrack: return 0x09
            case .previousTrack: return 0x08
            case .volumeUp: return isHeld ? 0x12 : 0x06
            case .volumeDown: return isHeld ? 0x13 : 0x07
            case .voiceAssistant: return 0x0B
            case .ancToggle: return 0x0A
            case .bassBoostToggle: return 0x1C
            case .spatialAudioToggle: return 0x1B
            case .customAction: return 0x01 // Not writable, see `GestureAction.customAction`
        }
    }

    static func from8BitValue(_ value: UInt8) -> Self? {
        switch value {
            case 0x01: return Self.none
            case 0x02: return .playPause
            case 0x06, 0x12: return .volumeUp
            case 0x07, 0x13: return .volumeDown
            case 0x08: return .previousTrack
            case 0x09: return .nextTrack
            case 0x0A, 0x16: return .ancToggle
            case 0x0B: return .voiceAssistant
            case 0x1C: return .bassBoostToggle
            case 0x1B: return .spatialAudioToggle
            case 0x03...0x05, 0x0C...0x11, 0x14, 0x15, 0x17...0x1A, 0x1D, 0x1F...0x25, 0x27, 0x28:
                return .customAction
            default: return nil
        }
    }
}
