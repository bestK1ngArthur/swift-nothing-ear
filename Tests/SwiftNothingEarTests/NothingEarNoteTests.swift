import XCTest
@testable import SwiftNothingEar

final class NothingEarNoteTests: XCTestCase {

    func testModelMetadata() {
        XCTAssertEqual(DeviceModel.earNote.displayName, "Nothing Ear (note)")
        XCTAssertEqual(DeviceModel.earNote.code, "B191")
        XCTAssertFalse(DeviceModel.earNote.isCMF)
        XCTAssertFalse(DeviceModel.earNote.isSpeaker)
        XCTAssertTrue(DeviceModel.isBaseEqual(lhs: .earNote, rhs: .earNote))
        XCTAssertFalse(DeviceModel.isBaseEqual(lhs: .earNote, rhs: .ear3(.black)))
    }

    func testModelDetectionByNameAndSerial() {
        // devices_info_list.json in Nothing X 3.10.6 names B191 "Nothing Ear Note".
        // The parenthesized marketing name is accepted as an alias.
        for name in ["Nothing Ear Note", "Nothing Ear (note)"] {
            for serial in ["", "unknown", "SH002501000000"] {
                XCTAssertEqual(DeviceModel.getModel(for: name, serialNumber: serial), .earNote)
            }
        }
        XCTAssertNil(DeviceModel.getModel(for: "Nothing Ear Notebook", serialNumber: ""))
        XCTAssertEqual(DeviceModel.getModel(for: "Nothing Ear (3)", serialNumber: ""), .ear3(.black))
    }

    func testSerialSKUMappings() throws {
        throw XCTSkip("Nothing X 3.10.6 provides B191 color/Fast Pair IDs, but no serial SKU mappings or captured serials.")
    }

    func testEssentialCapabilitiesAreIndependentOfConnectionSupport() {
        let model = DeviceModel.earNote
        XCTAssertFalse(model.supportsBluetoothControl)
        XCTAssertTrue(model.supportsNoiseCancellation)
        XCTAssertTrue(model.supportsSpatialAudio)
        XCTAssertFalse(model.supportsEnhancedBass)
        XCTAssertTrue(model.supportsEQ)
        XCTAssertTrue(model.supportsCustomEQ)
        XCTAssertTrue(model.supportsRingBuds)
        XCTAssertTrue(model.supportsLowLatency)
        XCTAssertTrue(model.supportsInEarDetection)
        XCTAssertFalse(model.supportsSpeakerSoundMode)
        XCTAssertFalse(model.supportsListeningMode)
        XCTAssertEqual(NoiseCancellationMode.Active.allSupported(by: model), [.low, .mid, .high, .adaptive])
        XCTAssertEqual(SpatialAudioMode.allSupported(by: model), [.off, .fixed])
        XCTAssertEqual(EQPreset.allSupported(by: model), [.balanced, .voice, .moreTreble, .moreBass, .custom, .advanced])
        XCTAssertNil(BluetoothRequest.setEQPreset(.newInstrument, for: model, operationID: 1))
    }

    // Command IDs and payloads come from Essential 1.0.9. These are constructed
    // test frames with the library's framing and CRC, not on-air captures.
    func testEssentialControlRequestEncoding() throws {
        let model = DeviceModel.earNote
        let eq = try XCTUnwrap(BluetoothRequest.setEQPreset(.moreBass, for: model, operationID: 1))
        let cases: [(BluetoothRequest, [UInt8])] = [
            (.init(command: 0xC01E, payload: [], operationID: 1),
             [0x55, 0x60, 0x01, 0x1E, 0xC0, 0x01, 0x00, 0x01, 0x03, 0x9C, 0x89]),
            (.setANCMode(.active(.adaptive), operationID: 1),
             [0x55, 0x60, 0x01, 0x0F, 0xF0, 0x03, 0x00, 0x01, 0x01, 0x04, 0x00, 0xFA, 0x87]),
            (eq, [0x55, 0x60, 0x01, 0x10, 0xF0, 0x01, 0x00, 0x01, 0x03, 0xDD, 0xA3]),
            (.setAdvancedEQ(true, for: model, operationID: 1),
             [0x55, 0x60, 0x01, 0x4F, 0xF0, 0x01, 0x00, 0x01, 0x01, 0x50, 0xCD]),
            (.setInEarDetection(true, operationID: 1),
             [0x55, 0x60, 0x01, 0x04, 0xF0, 0x03, 0x00, 0x01, 0x01, 0x01, 0x01, 0x79, 0xA4]),
            (.setLowLatency(true, for: model, operationID: 1),
             [0x55, 0x60, 0x01, 0x40, 0xF0, 0x01, 0x00, 0x01, 0x01, 0x50, 0x32]),
            (.setLowLatency(false, for: model, operationID: 1),
             [0x55, 0x60, 0x01, 0x40, 0xF0, 0x01, 0x00, 0x01, 0x02, 0x10, 0x33]),
            (.setSpatialAudioMode(.fixed, for: model, operationID: 1),
             [0x55, 0x60, 0x01, 0x52, 0xF0, 0x02, 0x00, 0x01, 0x01, 0x00, 0x44, 0x3D]),
            (.setRingBuds(.init(isOn: true, bud: .left), for: model, operationID: 1),
             [0x55, 0x60, 0x01, 0x02, 0xF0, 0x02, 0x00, 0x01, 0x02, 0x01, 0xD5, 0x08]),
            (.setRingBuds(.init(isOn: false, bud: .right), for: model, operationID: 1),
             [0x55, 0x60, 0x01, 0x02, 0xF0, 0x02, 0x00, 0x01, 0x03, 0x00, 0x15, 0x58])
        ]
        for (request, expectedBytes) in cases {
            XCTAssertEqual(request.toBytes(for: model), expectedBytes, "Command \(request.command)")
        }
    }

    func testEssentialGestureProfile() throws {
        // Payload is B191's defaultControl from Essential's ear_white_list.json.
        let payload: [UInt8] = [
            0x09,
            0x02, 0x01, 0x02, 0x09, 0x03, 0x01, 0x02, 0x09,
            0x02, 0x01, 0x03, 0x08, 0x03, 0x01, 0x03, 0x08,
            0x02, 0x01, 0x07, 0x16, 0x03, 0x01, 0x07, 0x16,
            0x02, 0x01, 0x09, 0x01, 0x03, 0x01, 0x09, 0x01,
            0x04, 0x01, 0x07, 0x0B
        ]
        let response = try XCTUnwrap(BluetoothResponse(data: [
            0x55, 0x60, 0x01, 0x18, 0x40, UInt8(payload.count), 0x00, 0x01
        ] + payload))
        let gestures = response.parseGestures(for: .earNote)
        XCTAssertEqual(gestures.count, 9)
        XCTAssertEqual(gestures.filter { $0.type == .doubleTapAndHold }.map(\.device), [.left, .right])
        let talk = try XCTUnwrap(gestures.last)
        XCTAssertEqual(talk.device, .chargingCase)
        XCTAssertEqual(talk.action, .voiceAssistant)
        XCTAssertTrue(talk.isWritable(for: .earNote))
        XCTAssertFalse(talk.isWritable(for: .ear3A(.black)))
        XCTAssertEqual(BluetoothRequest.setGesture(talk, for: .earNote, operationID: 1).toBytes(for: .earNote),
                       [0x55, 0x60, 0x01, 0x03, 0xF0, 0x05, 0x00, 0x01, 0x01, 0x04, 0x01, 0x07, 0x0B, 0x50, 0xE0])

        let volume = Gesture(type: .doubleTapAndHold, action: .volumeUp, device: .left)
        XCTAssertTrue(volume.isWritable(for: .earNote))
        XCTAssertEqual(BluetoothRequest.setGesture(volume, for: .earNote, operationID: 1).toBytes(for: .earNote),
                       [0x55, 0x60, 0x01, 0x03, 0xF0, 0x05, 0x00, 0x01, 0x01, 0x02, 0x01, 0x09, 0x12, 0x95, 0xC2])
        XCTAssertFalse(Gesture(type: .tap, action: .playPause, device: .right).isWritable(for: .earNote))
        XCTAssertFalse(Gesture(type: .doubleTap, action: .nextTrack, device: .chargingCase).isWritable(for: .earNote))
    }

    func testEssentialCustomEQBands() {
        let specs = DeviceModel.earNote.eqPresetCustomSpecs
        XCTAssertEqual(specs.freqLow, 140)
        XCTAssertEqual(specs.qLow, 0.8)
        XCTAssertEqual(specs.freqPeak, 980)
        XCTAssertEqual(specs.qPeak, 0.7)
        XCTAssertEqual(specs.freqHigh, 3500)
        XCTAssertEqual(specs.qHigh, 1)
        let preset = EQPresetCustom(bass: 6, mid: 0, treble: -3)
        assertCustomEQWrite(for: .earNote, preset: preset)
        assertCustomEQRead(preset: preset)
    }

    func testEssentialANCParserIgnoresRetainedLevel() throws {
        // Synthetic response. The retained low level comes before the current
        // mode, encoded using Essential's alternate transparency value.
        let current = try XCTUnwrap(BluetoothResponse(data: [
            0x55, 0x60, 0x01, 0x1E, 0x40, 0x06, 0x00, 0x01,
            0x02, 0x03, 0x00, 0x01, 0xFE, 0x00
        ]))
        XCTAssertEqual(current.parseANCMode(for: .earNote), .transparent)

        let retainedOnly = try XCTUnwrap(BluetoothResponse(data: [
            0x55, 0x60, 0x01, 0x1E, 0x40, 0x03, 0x00, 0x01, 0x02, 0x03, 0x00
        ]))
        XCTAssertNil(retainedOnly.parseANCMode(for: .earNote))
    }

    @MainActor
    func testConnectionIsRejectedBeforeStartingASession() {
        var failures = 0
        let device = Device(callback(onConnect: { result in
            if case .failure(ConnectionError.unsupportedOperation) = result { failures += 1 }
        }), initializesBluetooth: false)

        XCTAssertFalse(device.beginConnectionSession(for: UUID(), name: "Nothing Ear Note"))

        XCTAssertEqual(failures, 1)
        XCTAssertTrue(device.connectionStatus == .disconnected)
        XCTAssertNil(device.deviceInfo)
    }

    @MainActor
    func testRejectedConnectionPreservesExistingSessionWork() async {
        var failures = 0
        let device = Device(callback(onConnect: { result in
            if case .failure(ConnectionError.unsupportedOperation) = result { failures += 1 }
        }), initializesBluetooth: false)
        XCTAssertTrue(device.beginConnectionSession(for: UUID(), name: "Nothing Ear"))
        let currentAction = expectation(description: "Existing session work still runs")
        device.runTasks([{}, { currentAction.fulfill() }], delay: 0.02)

        XCTAssertFalse(device.beginConnectionSession(for: UUID(), name: "Nothing Ear (note)"))

        XCTAssertEqual(failures, 1)
        XCTAssertTrue(device.connectionStatus == .connecting)
        await fulfillment(of: [currentAction], timeout: 1)
    }

    @MainActor
    func testModelOverrideCannotEnableUnverifiedControl() {
        var errors = 0
        let device = Device(callback(onError: { error in
            if case .unsupportedOperation = error { errors += 1 }
        }), initializesBluetooth: false)

        device.setEffectiveModelOverride(.earNote)

        XCTAssertEqual(errors, 1)
        XCTAssertNil(device.deviceInfo)
    }

    func testEssentialBatteryUpdatesMergeByComponent() throws {
        // Synthetic responses exercising Essential's component IDs and charging bit.
        func response(_ command: UInt16, _ payload: [UInt8]) throws -> BluetoothResponse {
            try XCTUnwrap(BluetoothResponse(data: [
                0x55, 0x60, 0x01, UInt8(truncatingIfNeeded: command), UInt8(command >> 8),
                UInt8(payload.count), 0x00, 0x01
            ] + payload))
        }

        let buds = try response(0x4007, [0x02, 0x02, 0xCC, 0x03, 0x28]).parseBattery(model: .earNote)
        let chargingCase = try response(0xE001, [0x01, 0x04, 0x64])
        let complete = chargingCase.parseBattery(model: .earNote, previous: buds)
        guard case .budsWithCase(let caseLevel, let left, let right) = complete else {
            return XCTFail("Expected battery levels for both buds and the case")
        }
        XCTAssertEqual(caseLevel.level, 100)
        XCTAssertEqual(left.level, 76)
        XCTAssertTrue(left.isCharging)
        XCTAssertEqual(right.level, 40)

        // The first byte need not match the count of pairs delivered.
        let partial = try response(0xE001, [0x03, 0x03, 0xFF, 0x02, 0x00])
        guard case .budsWithCase(let nextCase, let nextLeft, let nextRight) = partial.parseBattery(
            model: .earNote, previous: complete
        ) else {
            return XCTFail("Expected partial updates to preserve omitted levels")
        }
        XCTAssertEqual(nextCase.level, 100)
        XCTAssertTrue(nextLeft.isConnected)
        XCTAssertEqual(nextLeft.level, 0)
        XCTAssertFalse(nextRight.isConnected)
        XCTAssertNil(try response(0x4007, [0x01, 0x02]).parseBattery(model: .earNote))
    }

    // Hardware captures are tracked separately from the APK-based codec tests.
    func testBattery() throws {
        throw XCTSkip("Captured Ear (note) battery requests and responses are not available.")
    }

    func testANC() throws {
        throw XCTSkip("Captured Ear (note) ANC requests and responses are not available.")
    }

    func testEQPreset() throws {
        throw XCTSkip("Captured Ear (note) EQ requests and responses are not available.")
    }

    func testEnhancedBass() throws {
        throw XCTSkip("Compatibility with Ear (note) bass controls has not been verified; no packets have been captured.")
    }

    func testGestures() throws {
        throw XCTSkip("Captured Ear (note) gesture requests and responses are not available.")
    }

    func testInEarDetection() throws {
        throw XCTSkip("Captured Ear (note) in-ear detection requests and responses are not available.")
    }

    func testLowLatency() throws {
        throw XCTSkip("Captured Ear (note) low latency requests and responses are not available.")
    }

    func testRingBuds() throws {
        throw XCTSkip("Captured Ear (note) Find My requests and responses are not available.")
    }

    func testSpatialAudio() throws {
        throw XCTSkip("Captured Ear (note) spatial audio requests and responses are not available.")
    }

    func testCustomEQPreset() throws {
        throw XCTSkip("Essential provides Ear (note) custom EQ band specifications; device requests and responses have not been captured.")
    }

    private func callback(
        onConnect: @escaping (Result<DeviceInfo, Error>) -> Void = { _ in },
        onError: @escaping (ConnectionError) -> Void = { _ in }
    ) -> Callback {
        Callback(
            onDiscover: { _ in }, onConnect: onConnect, onDisconnect: { _ in },
            onUpdateBattery: { _ in }, onUpdateANCMode: { _ in },
            onUpdateSpatialAudio: { _ in }, onUpdateEnhancedBass: { _ in },
            onUpdateEQPreset: { _ in }, onUpdateDeviceSettings: { _ in },
            onUpdateRingBuds: { _ in }, onError: onError
        )
    }
}
