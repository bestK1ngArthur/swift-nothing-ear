@preconcurrency import CoreBluetooth
import Combine
import Foundation
import os.log

public enum ConnectionStatus: Sendable {
    case disconnected
    case scanning
    case connecting
    case connected
    case foundConnected
}

public enum ConnectionError: Error, LocalizedError, Sendable {

    public enum Bluetooth: Sendable {
        case poweredOff
        case unauthorized
        case unavailable
    }

    case bluetooth(Bluetooth)
    case connectionFailed
    case deviceNotFound
    case invalidResponse
    case timeout
    case unsupportedOperation
}

public struct Callback {

    let onDiscover: (CBPeripheral) -> Void

    let onConnect: (Result<DeviceInfo, Error>) -> Void
    let onDisconnect: (Result<Void, Error>) -> Void

    let onUpdateBattery: (Battery?) -> Void
    let onUpdateNoiseCancellation: (NoiseCancellationMode?) -> Void
    let onUpdateSpatialAudio: (SpatialAudioMode?) -> Void
    let onUpdateEnhancedBass: (EnhancedBass?) -> Void
    let onUpdateEQPreset: (EQPreset?) -> Void
    let onUpdateEQPresetCustom: (EQPresetCustom?) -> Void
    let onUpdateDeviceSettings: (DeviceSettings) -> Void
    let onUpdateRingBuds: (RingBuds) -> Void
    let onUpdateSpeakerSoundMode: (SpeakerSoundMode?) -> Void

    let onError: (ConnectionError) -> Void

    public init(
        onDiscover: @escaping (CBPeripheral) -> Void,
        onConnect: @escaping (Result<DeviceInfo, Error>) -> Void,
        onDisconnect: @escaping (Result<Void, Error>) -> Void,
        onUpdateBattery: @escaping (Battery?) -> Void,
        onUpdateANCMode: @escaping (NoiseCancellationMode?) -> Void,
        onUpdateSpatialAudio: @escaping (SpatialAudioMode?) -> Void,
        onUpdateEnhancedBass: @escaping (EnhancedBass?) -> Void,
        onUpdateEQPreset: @escaping (EQPreset?) -> Void,
        onUpdateEQPresetCustom: @escaping (EQPresetCustom?) -> Void = { _ in },
        onUpdateDeviceSettings: @escaping (DeviceSettings) -> Void,
        onUpdateRingBuds: @escaping (RingBuds) -> Void,
        onUpdateSpeakerSoundMode: @escaping (SpeakerSoundMode?) -> Void = { _ in },
        onError: @escaping (ConnectionError) -> Void
    ) {
        self.onDiscover = onDiscover
        self.onConnect = onConnect
        self.onDisconnect = onDisconnect
        self.onUpdateBattery = onUpdateBattery
        self.onUpdateNoiseCancellation = onUpdateANCMode
        self.onUpdateSpatialAudio = onUpdateSpatialAudio
        self.onUpdateEnhancedBass = onUpdateEnhancedBass
        self.onUpdateEQPreset = onUpdateEQPreset
        self.onUpdateEQPresetCustom = onUpdateEQPresetCustom
        self.onUpdateDeviceSettings = onUpdateDeviceSettings
        self.onUpdateRingBuds = onUpdateRingBuds
        self.onUpdateSpeakerSoundMode = onUpdateSpeakerSoundMode
        self.onError = onError
    }
}

@MainActor
public final class Device: NSObject {

    public internal(set) var connectionStatus: ConnectionStatus = .disconnected

    public private(set) var deviceInfo: DeviceInfo?
    public private(set) var deviceSettings: DeviceSettings?

    public private(set) var battery: Battery?
    private var batterySessionGeneration: UInt64?
    public private(set) var ancMode: NoiseCancellationMode?
    public private(set) var enhancedBass: EnhancedBass?
    public private(set) var eqPreset: EQPreset?
    public private(set) var eqPresetCustom: EQPresetCustom?
    public private(set) var spatialAudio: SpatialAudioMode?
    public private(set) var ringBuds: RingBuds?
    public private(set) var speakerSoundMode: SpeakerSoundMode?

    private var lastEQModePreset: EQPreset?
    private var isAdvancedEQEnabled = false

    private let callback: Callback

    // Fast Pair service UUID for discovering Nothing devices
    private let fastPairUUID = CBUUID(string: "FE2C")
    private let controlServiceUUID = CBUUID(string: "FD90")
    private let earNoteNotifyUUID = CBUUID(string: "CA235943-1810-45E6-8326-FC8CA3BC45CE")

    // Standard BLE services to filter out when looking for proprietary service
    private let standardServices: Set<String> = [
        "1800", // Generic Access
        "1801", // Generic Attribute
        "180A", // Device Information
        "180F", // Battery Service
        "1844", // LE Audio - Volume Control
        "1846", // LE Audio - Audio Stream Control
        "184D", // LE Audio - Published Audio Capabilities
        "184E", // LE Audio - Common Audio Service
        "184F", // LE Audio - Hearing Access Service
        "1850", // LE Audio - Telephony and Media Audio
        "1853", // LE Audio - Microphone Control
        "1855", // LE Audio - Coordinated Set Identification
        "FE2C"  // Fast Pair (used for discovery, not for communication)
    ]

    // The manager delivers delegate callbacks on the main queue; they run synchronously on MainActor.
    private var centralManager: CBCentralManager!
    private var connectedPeripheral: CBPeripheral?
    // Advanced whenever a session starts or ends so delayed tasks cannot act on a newer session.
    private var sessionGeneration: UInt64 = 0
    // Set once teardown was requested; the session ends when Core Bluetooth reports the link closed.
    private var sessionIsEnding = false
    private var sessionPeripheralIdentifier: UUID?
    private var sessionPeripheralName: String?
    private var pendingSetupError: ConnectionError?

    private var sessionModelByName: DeviceModel? {
        DeviceModel.getModel(for: sessionPeripheralName ?? connectedPeripheral?.name ?? "", serialNumber: "")
    }

    // Dynamically discovered characteristics
    private var proprietaryService: CBService?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var queuedWritesWithoutResponse: [Data] = []

    // Service discovery state
    private var candidateServices: [CBService] = []
    private var servicesToCheck = 0
    private var servicesChecked = 0

    private var operationID: UInt8 = 1
    private var pendingOperations: [UInt8: (Data) -> Void] = [:]

    // Track initial device info loading state
    private var hasReceivedDeviceIdentity = false
    private var hasReceivedFirmware = false
    private var isInitialConnectionComplete = false
    private var connectionTimeoutTask: Task<Void, Never>?
    private var firmwareRequestTask: Task<Void, Never>?
    private var initializationTask: Task<Void, Never>?
    private var pendingHandshake: (() -> Void)?
    private var subscriptionConfirmed = false
    // Bounds the entire setup from connect.
    private let setupTimeoutNanoseconds: UInt64
    // Bounds the wait for Core Bluetooth to confirm a requested teardown.
    private let teardownTimeoutNanoseconds: UInt64

    public convenience init(_ callback: Callback) {
        self.init(callback, initializesBluetooth: true)
    }

    /// Allows response tests to run without creating a Bluetooth manager.
    init(
        _ callback: Callback,
        initializesBluetooth: Bool,
        setupTimeoutNanoseconds: UInt64 = 20_000_000_000,
        teardownTimeoutNanoseconds: UInt64 = 5_000_000_000
    ) {
        self.callback = callback
        self.setupTimeoutNanoseconds = setupTimeoutNanoseconds
        self.teardownTimeoutNanoseconds = teardownTimeoutNanoseconds
        super.init()
        if initializesBluetooth {
            self.centralManager = CBCentralManager(delegate: self, queue: nil)
        }
    }
}

// MARK: Public Interface

extension Device {

    public var isConnected: Bool {
        connectionStatus == .connected && !sessionIsEnding && connectedPeripheral?.state == .connected
    }

    public func startScanning() {
        if let error = error(from: centralManager.state) {
            callback.onError(error)
            return
        }

        // First check if we already have a connected Nothing Ear device
        guard !checkAndConnectToExistingDevices() else {
            return
        }

        connectionStatus = .scanning
        #if os(iOS)
        // Paired devices can expose GATT over BR/EDR without an LE advertisement.
        centralManager.registerForConnectionEvents(options: [.serviceUUIDs: [controlServiceUUID]])
        #endif
        centralManager.scanForPeripherals(withServices: [fastPairUUID, controlServiceUUID])
    }

    public func stopScanning() {
        centralManager.stopScan()

        if connectionStatus == .scanning {
            connectionStatus = .disconnected
        }
    }

    @discardableResult
    public func checkAndConnectToExistingDevices() -> Bool {
        // Recognized dual-mode models may expose FD90 on a system connection.
        let connectedControlDevice = centralManager.retrieveConnectedPeripherals(withServices: [controlServiceUUID])
            .compactMap { peripheral in
                Self.connectedControlServicePriority(name: peripheral.name).map { (peripheral, $0) }
            }
            .min { $0.1 < $1.1 }?.0
        let fastPairPeripheral = centralManager.retrieveConnectedPeripherals(withServices: [fastPairUUID]).first

        guard let peripheral = fastPairPeripheral ?? connectedControlDevice else {
            return false
        }

        guard !Self.shouldIgnoreConnectionRequest(
            currentPeripheralIdentifier: connectedPeripheral?.identifier,
            requestedPeripheralIdentifier: peripheral.identifier,
            connectionStatus: connectionStatus,
            peripheralState: peripheral.state
        ) else {
            return true
        }

        connectionStatus = .foundConnected
        connect(to: peripheral)

        return true
    }

    static func connectedControlServicePriority(name: String?) -> Int? {
        guard let name, let model = DeviceModel.getModel(for: name, serialNumber: "") else { return nil }
        if model.isSpeaker { return 0 }
        if model == .earNote { return 1 }
        return nil
    }

    public func connect(to peripheral: CBPeripheral) {
        if Self.shouldIgnoreConnectionRequest(
            currentPeripheralIdentifier: connectedPeripheral?.identifier,
            requestedPeripheralIdentifier: peripheral.identifier,
            connectionStatus: connectionStatus,
            peripheralState: peripheral.state
        ) {
            Logger.bluetooth.info("⏭️ Ignoring duplicate connection request for peripheral: \(peripheral.name ?? "unknown", privacy: .public)")
            return
        }

        stopScanning()
        beginConnectionSession(for: peripheral.identifier, name: peripheral.name)
        connectedPeripheral = peripheral
        centralManager.connect(peripheral, options: nil)
    }

    func beginConnectionSession(for peripheralIdentifier: UUID, name: String?) {
        resetSessionState()
        sessionPeripheralIdentifier = peripheralIdentifier
        sessionPeripheralName = name
        connectionStatus = .connecting
        startSessionDeadline(setupTimeoutNanoseconds) { device in
            Logger.bluetooth.warning("⏱️ Initial setup timed out")
            device.failInitialSetup(.timeout)
        }
    }

    public func disconnect() {
        endSession(setupError: nil)
    }

    /// Sets the effective model for this `Device` instance only.
    ///
    /// The override is not persisted by SwiftNothingEar. Clients that let users
    /// correct device detection should store that selection themselves and
    /// reapply it after reconnecting.
    public func setEffectiveModelOverride(_ model: DeviceModel) {
        updateDeviceInfo { deviceInfo in
            deviceInfo.model = model
        }
    }

    public func setNoiseCancellationMode(_ mode: NoiseCancellationMode) {
        guard isConnected else {
            callback.onError(.connectionFailed)
            return
        }

        guard
            let deviceInfo,
            deviceInfo.model.supportsNoiseCancellation
        else {
            callback.onError(.unsupportedOperation)
            return
        }

        sendRequest(
            .setANCMode(
                mode,
                operationID: nextOperationID()
            )
        )
    }

    public func setEnhancedBass(_ settings: EnhancedBass) {
        guard isConnected else {
            callback.onError(.connectionFailed)
            return
        }

        guard
            let deviceInfo,
            deviceInfo.model.supportsEnhancedBass
        else {
            callback.onError(.unsupportedOperation)
            return
        }

        sendRequest(
            .setEnhancedBass(
                settings,
                operationID: nextOperationID()
            )
        )
    }

    public func setEQPreset(_ preset: EQPreset) {
        guard isConnected else {
            callback.onError(.connectionFailed)
            return
        }

        guard
            let deviceInfo,
            deviceInfo.model.supportsEQ
        else {
            callback.onError(.unsupportedOperation)
            return
        }

        let supportsAdvancedEQ = EQPreset.allSupported(by: deviceInfo.model).contains(.advanced)

        if preset == .advanced {
            guard supportsAdvancedEQ else {
                callback.onError(.unsupportedOperation)
                return
            }

            isAdvancedEQEnabled = true
            sendRequest(.setAdvancedEQ(true, for: deviceInfo.model, operationID: nextOperationID()))
            return
        }

        guard let request = BluetoothRequest.setEQPreset(preset, for: deviceInfo.model, operationID: nextOperationID()) else {
            callback.onError(.unsupportedOperation)
            return
        }

        if supportsAdvancedEQ {
            // Leave advanced EQ before applying a preset.
            isAdvancedEQEnabled = false
            sendRequest(.setAdvancedEQ(false, for: deviceInfo.model, operationID: nextOperationID()))
        }

        sendRequest(request)
    }

    public func setCustomEQPreset(_ preset: EQPresetCustom) {
        guard isConnected else {
            callback.onError(.connectionFailed)
            return
        }

        guard
            let deviceInfo,
            deviceInfo.model.supportsCustomEQ
        else {
            callback.onError(.unsupportedOperation)
            return
        }

        let request = BluetoothRequest.setCustomEQPreset(
            preset,
            specs: deviceInfo.model.eqPresetCustomSpecs,
            for: deviceInfo.model,
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    public func setInEarDetection(_ isEnabled: Bool) {
        guard isConnected else {
            callback.onError(.connectionFailed)
            return
        }

        guard
            let deviceInfo,
            deviceInfo.model.supportsInEarDetection
        else {
            callback.onError(.unsupportedOperation)
            return
        }

        sendRequest(
            .setInEarDetection(
                isEnabled,
                operationID: nextOperationID()
            )
        )
    }

    public func setLowLatency(_ isEnabled: Bool) {
        guard isConnected else {
            callback.onError(.connectionFailed)
            return
        }

        guard let deviceInfo, deviceInfo.model.supportsLowLatency else {
            callback.onError(.unsupportedOperation)
            return
        }

        sendRequest(
            .setLowLatency(
                isEnabled,
                for: deviceInfo.model,
                operationID: nextOperationID()
            )
        )
    }

    public func setSpatialAudioMode(_ mode: SpatialAudioMode) {
        guard isConnected else {
            callback.onError(.connectionFailed)
            return
        }

        guard
            let deviceInfo,
            deviceInfo.model.supportsSpatialAudio
        else {
            callback.onError(.unsupportedOperation)
            return
        }

        guard SpatialAudioMode.allSupported(by: deviceInfo.model).contains(mode) else {
            callback.onError(.unsupportedOperation)
            return
        }

        sendRequest(
            .setSpatialAudioMode(
                mode,
                for: deviceInfo.model,
                operationID: nextOperationID()
            )
        )
    }

    public func setGesture(
        type: GestureType,
        action: GestureAction,
        device: GestureDevice? = nil
    ) {
        guard isConnected else {
            callback.onError(.connectionFailed)
            return
        }

        let gesture = Gesture(type: type, action: action, device: device)
        guard let deviceInfo, gesture.isWritable(for: deviceInfo.model) else {
            callback.onError(.unsupportedOperation)
            return
        }

        sendRequest(
            .setGesture(
                gesture,
                for: deviceInfo.model,
                operationID: nextOperationID()
            )
        )
    }

    public func setSpeakerSoundMode(_ mode: SpeakerSoundMode) {
        guard isConnected else {
            callback.onError(.connectionFailed)
            return
        }
        guard deviceInfo?.model.supportsSpeakerSoundMode == true else {
            callback.onError(.unsupportedOperation)
            return
        }
        sendRequest(.setSpeakerSoundMode(mode, operationID: nextOperationID()))
        sendReadSpeakerSoundModeRequest()
    }

    public func setRingBuds(_ ringBuds: RingBuds) {
        guard isConnected else {
            callback.onError(.connectionFailed)
            return
        }

        guard
            let deviceInfo,
            deviceInfo.model.supportsRingBuds
        else {
            callback.onError(.unsupportedOperation)
            return
        }

        let model = deviceInfo.model
        guard (!model.isSpeaker || ringBuds.bud == .unibody),
              (model != .earNote || ringBuds.bud != .unibody) else {
            callback.onError(.unsupportedOperation)
            return
        }

        sendRequest(
            .setRingBuds(
                ringBuds,
                for: deviceInfo.model,
                operationID: nextOperationID()
            )
        )
    }
}

// MARK: Private Methods

extension Device {

    static func shouldIgnoreConnectionRequest(
        currentPeripheralIdentifier: UUID?,
        requestedPeripheralIdentifier: UUID,
        connectionStatus: ConnectionStatus,
        peripheralState: CBPeripheralState
    ) -> Bool {
        guard currentPeripheralIdentifier == requestedPeripheralIdentifier else {
            return false
        }

        return connectionStatus == .connecting
            || connectionStatus == .connected
            || peripheralState == .connecting
            || peripheralState == .connected
    }

    func clearConnectionState() {
        resetSessionState()
        connectedPeripheral = nil
        sessionPeripheralIdentifier = nil
        sessionPeripheralName = nil
        connectionStatus = .disconnected
    }

    /// Resets everything owned by one session and fences its delayed tasks.
    private func resetSessionState() {
        sessionGeneration &+= 1
        cancelSessionTasks()
        sessionIsEnding = false
        pendingSetupError = nil
        pendingHandshake = nil
        subscriptionConfirmed = false
        resetInitialConnectionProgress()
        proprietaryService = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        queuedWritesWithoutResponse.removeAll()
        candidateServices.removeAll()
        servicesToCheck = 0
        servicesChecked = 0
    }

    private func cancelSessionTasks() {
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        firmwareRequestTask?.cancel()
        firmwareRequestTask = nil
        initializationTask?.cancel()
        initializationTask = nil
    }

    private func resetInitialConnectionProgress() {
        hasReceivedDeviceIdentity = false
        hasReceivedFirmware = false
        isInitialConnectionComplete = false
    }

    /// Runs `onExpire` unless the current session changes or ends first.
    private func startSessionDeadline(
        _ nanoseconds: UInt64,
        onExpire: @escaping @Sendable @MainActor (Device) -> Void
    ) {
        connectionTimeoutTask?.cancel()
        let generation = sessionGeneration
        connectionTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            guard let self, generation == sessionGeneration else { return }
            onExpire(self)
        }
    }

    /// Requests teardown once. The session ends when Core Bluetooth reports the link closed,
    /// so a same-peripheral reconnect cannot be hit by this teardown's late callback.
    private func endSession(setupError: ConnectionError?) {
        guard sessionPeripheralIdentifier != nil, !sessionIsEnding else { return }
        sessionGeneration &+= 1
        cancelSessionTasks()
        sessionIsEnding = true
        pendingSetupError = setupError
        pendingHandshake = nil

        // Core Bluetooth documents a terminal callback after cancellation; don't wait forever.
        startSessionDeadline(teardownTimeoutNanoseconds) { device in
            device.finishSession(error: nil)
        }

        if let connectedPeripheral, centralManager?.state == .poweredOn {
            centralManager.cancelPeripheralConnection(connectedPeripheral)
        }
    }

    /// Ends the current session with exactly one terminal callback.
    ///
    /// A session that never finished setup resolves its attempt with `onConnect(.failure)`;
    /// an established session reports `onDisconnect`. State is cleared before any callback,
    /// so a callback may start a replacement session.
    func finishSession(error: Error?, bluetoothError: ConnectionError? = nil) {
        guard sessionPeripheralIdentifier != nil else { return }
        let wasEstablished = isInitialConnectionComplete
        let setupError = pendingSetupError
        let name = connectedPeripheral?.name ?? sessionPeripheralName ?? "unknown"
        clearConnectionState()

        if let bluetoothError {
            callback.onError(bluetoothError)
        }

        let terminalError = bluetoothError ?? error
        if wasEstablished {
            Logger.bluetooth.info("❌ Disconnected from peripheral: \(name, privacy: .public)")
            callback.onDisconnect(terminalError.map { .failure($0) } ?? .success(()))
        } else {
            Logger.bluetooth.error("❌ Failed to connect to peripheral: \(name, privacy: .public)")
            callback.onConnect(.failure(setupError ?? terminalError ?? ConnectionError.connectionFailed))
        }
    }

    /// Reports a setup failure and tears the link down; `onConnect(.failure)` follows on teardown.
    func failInitialSetup(_ error: ConnectionError) {
        guard sessionPeripheralIdentifier != nil,
              !sessionIsEnding,
              !isInitialConnectionComplete else { return }
        endSession(setupError: error)
        callback.onError(error)
    }

    /// Applies a manager state change. Core Bluetooth sends no per-peripheral callbacks
    /// once the manager leaves `.poweredOn`, so the session ends here.
    func handleManagerState(_ state: CBManagerState) {
        if state == .poweredOn {
            checkAndConnectToExistingDevices()
            return
        }
        guard let error = error(from: state) else { return }

        if sessionPeripheralIdentifier != nil {
            finishSession(error: nil, bluetoothError: error)
        } else {
            connectionStatus = .disconnected
            callback.onError(error)
        }
    }

    private func refreshDeviceStatus() {
        guard isConnected else { return }

        firmwareRequestTask?.cancel()
        initializationTask?.cancel()
        let generation = sessionGeneration

        resetInitialConnectionProgress()
        lastEQModePreset = nil
        isAdvancedEQEnabled = false
        speakerSoundMode = nil

        Logger.bluetooth.info("📋 Starting initial device info request")

        // First, request critical device info (serial number and firmware)
        // We'll request other info only after receiving these
        sendReadSerialNumberRequest()

        // Send firmware request with a slight delay to avoid overwhelming the device
        firmwareRequestTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 100_000_000) // 0.1s
            } catch {
                return
            }
            guard generation == sessionGeneration,
                  !sessionIsEnding,
                  isConnected else { return }
            sendReadFirmwareRequest()
        }
    }

    private func completeInitialConnection() {
        guard !isInitialConnectionComplete else { return }
        guard hasReceivedDeviceIdentity && hasReceivedFirmware else { return }

        isInitialConnectionComplete = true

        // Cancel timeout task since we successfully received initial info
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil

        Logger.bluetooth.info("✅ Initial device info received, notifying connection success")

        // Notify that connection is complete
        let generation = sessionGeneration
        if let deviceInfo {
            callback.onConnect(.success(deviceInfo))
        }
        guard generation == sessionGeneration, !sessionIsEnding else { return }

        // Now request all other device information
        Logger.bluetooth.info("📋 Requesting additional device information")

        let tasks: [() -> Void] = [
            // Request device settings
            sendReadInEarRequest,
            sendReadLowLatencyRequest,

            // Request other info
            sendEnhancedBassRequest,
            sendReadANCRequest,
            sendReadEQRequest,
            sendReadAdvancedEQRequest,
            sendReadBatteryRequest,
            sendReadGestureRequest,
            sendReadSpatialAudioRequest,
            sendReadRingBudsRequest,
            sendReadCustomEQRequest,
            sendReadSpeakerSoundModeRequest
        ]

        runTasks(tasks, delay: 0.1)
    }

    func runTasks(_ tasks: [() -> Void], delay: TimeInterval) {
        initializationTask?.cancel()
        let generation = sessionGeneration
        let interval = UInt64(max(0, delay) * 1_000_000_000)
        initializationTask = Task { @MainActor in
            for (index, action) in tasks.enumerated() {
                if index > 0 {
                    do {
                        try await Task.sleep(nanoseconds: interval)
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled,
                      generation == sessionGeneration,
                      !sessionIsEnding else { return }
                action()
            }
        }
    }

    private func nextOperationID() -> UInt8 {
        operationID = operationID >= 250 ? 1 : operationID + 1
        return operationID
    }

    private func sendReadBatteryRequest() {
        Logger.bluetooth.debug("🔋 Sending read battery request")

        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.battery,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadANCRequest() {
        guard
            let deviceInfo = deviceInfo,
            deviceInfo.model.supportsNoiseCancellation
        else {
            return
        }

        Logger.bluetooth.debug("🔇 Sending read ANC request")

        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.anc,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadEQRequest() {
        Logger.bluetooth.debug("🎵 Sending read EQ request")

        let supportsListeningMode = deviceInfo?.model.supportsListeningMode ?? false
        let command = supportsListeningMode
            ? BluetoothCommand.RequestRead.listeningMode
            : BluetoothCommand.RequestRead.eq
        let request = BluetoothRequest(
            command: command,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadAdvancedEQRequest() {
        guard
            let deviceInfo,
            EQPreset.allSupported(by: deviceInfo.model).contains(.advanced)
        else {
            return
        }

        Logger.bluetooth.debug("🎚️ Sending read advanced EQ request")

        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.advancedEQ,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadCustomEQRequest() {
        guard
            let deviceInfo,
            deviceInfo.model.supportsCustomEQ
        else {
            return
        }

        Logger.bluetooth.debug("🎛️ Sending read custom EQ request")

        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.customEQ,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadFirmwareRequest() {
        Logger.bluetooth.debug("💾 Sending read firmware request")

        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.firmware,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadInEarRequest() {
        guard
            let deviceInfo,
            deviceInfo.model.supportsInEarDetection
        else {
            return
        }

        Logger.bluetooth.debug("👂 Sending in-ear detection request")

        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.inEarDetection,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadLowLatencyRequest() {
        guard deviceInfo?.model.supportsLowLatency == true else { return }

        Logger.bluetooth.debug("⚡ Sending read latency request")

        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.lowLatency,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendEnhancedBassRequest() {
        guard deviceInfo?.model.supportsEnhancedBass == true else { return }

        Logger.bluetooth.debug("🎶 Sending read enhanced bass request")

        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.enhancedBass,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadGestureRequest() {
        Logger.bluetooth.debug("👆 Sending read gesture request")

        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.gesture,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadSerialNumberRequest() {
        Logger.bluetooth.debug("🏷️ Sending read serial number request")

        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.serialNumber,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadSpatialAudioRequest() {
        guard
            let deviceInfo = deviceInfo,
            deviceInfo.model.supportsSpatialAudio
        else {
            return
        }

        Logger.bluetooth.debug("🎧 Sending read spatial audio request")

        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.spatialAudio,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadRingBudsRequest() {
        guard
            let deviceInfo,
            deviceInfo.model.supportsRingBuds
        else {
            return
        }

        Logger.bluetooth.debug("🔔 Sending read ring buds request")
        let request = BluetoothRequest(
            command: BluetoothCommand.RequestRead.ringBuds,
            payload: [],
            operationID: nextOperationID()
        )
        sendRequest(request)
    }

    private func sendReadSpeakerSoundModeRequest() {
        guard deviceInfo?.model.supportsSpeakerSoundMode == true else { return }
        sendRequest(BluetoothRequest(
            command: BluetoothCommand.RequestRead.speakerSoundMode,
            payload: [],
            operationID: nextOperationID()
        ))
    }

    func requestBytes(_ request: BluetoothRequest, deviceName: String) -> [UInt8] {
        // Do not reuse the previous connection's model for the initial handshake.
        let model = hasReceivedDeviceIdentity ? deviceInfo?.model : DeviceModel.getModel(
            for: deviceName,
            serialNumber: ""
        )
        return request.toBytes(for: model)
    }

    private func sendRequest(_ request: BluetoothRequest) {
        guard
            let connectedPeripheral,
            let writeCharacteristic
        else {
            callback.onError(.connectionFailed)
            return
        }

        let writeType = Self.writeType(for: writeCharacteristic.properties, model: sessionModelByName)
        let data = Data(requestBytes(request, deviceName: connectedPeripheral.name ?? ""))
        if writeType == .withResponse {
            write(data, to: connectedPeripheral, characteristic: writeCharacteristic, type: writeType)
        } else if data.count <= connectedPeripheral.maximumWriteValueLength(for: .withoutResponse) {
            enqueueWriteWithoutResponse(
                data,
                canSend: { connectedPeripheral.canSendWriteWithoutResponse },
                send: { write($0, to: connectedPeripheral, characteristic: writeCharacteristic, type: .withoutResponse) }
            )
        } else {
            Logger.bluetooth.error("Request exceeds the maximum write size without response")
            handleWriteFailure()
        }
    }

    static func writeType(for properties: CBCharacteristicProperties, model: DeviceModel?) -> CBCharacteristicWriteType {
        if model == .earNote, properties.contains(.writeWithoutResponse), !properties.contains(.write) {
            return .withoutResponse
        }
        return .withResponse
    }

    func enqueueWriteWithoutResponse(_ data: Data, canSend: () -> Bool, send: (Data) -> Void) {
        queuedWritesWithoutResponse.append(data)
        flushWritesWithoutResponse(canSend: canSend, send: send)
    }

    func flushWritesWithoutResponse(canSend: () -> Bool, send: (Data) -> Void) {
        while !queuedWritesWithoutResponse.isEmpty, canSend() {
            send(queuedWritesWithoutResponse.removeFirst())
        }
    }

    private func write(_ data: Data, to peripheral: CBPeripheral, characteristic: CBCharacteristic, type: CBCharacteristicWriteType) {
        Logger.logBluetoothData(Array(data), direction: .outgoing)
        peripheral.writeValue(data, for: characteristic, type: type)
    }

    private func handleWriteFailure() {
        if isInitialConnectionComplete {
            callback.onError(.connectionFailed)
        } else {
            failInitialSetup(.connectionFailed)
        }
    }

    func processResponse(_ data: Data) {
        Logger.logBluetoothData(Array(data), direction: .incoming)

        guard let response = BluetoothResponse(data: Array(data)) else {
            callback.onError(.invalidResponse)
            return
        }

        switch response.command {
            case BluetoothCommand.Response.serialNumber:
                let deviceName = connectedPeripheral?.name ?? sessionPeripheralName ?? "Unknown"

                if let identity = response.parseDeviceIdentity(deviceName: deviceName) {
                    updateDeviceInfo { deviceInfo in
                        deviceInfo.model = identity.model
                        deviceInfo.serialNumber = identity.serialNumber
                        deviceInfo.bluetoothAddress = identity.bluetoothAddress
                    }
                    hasReceivedDeviceIdentity = true

                    if !identity.serialNumber.isEmpty, let bluetoothAddress = identity.bluetoothAddress {
                        Logger.parsing.info("🏷️ Parsed device info: model=\(identity.model.code, privacy: .public), serial=\(identity.serialNumber, privacy: .public), bt=\(bluetoothAddress, privacy: .public)")
                    } else if !identity.serialNumber.isEmpty {
                        Logger.parsing.info("🏷️ Parsed device info: model=\(identity.model.code, privacy: .public), serial=\(identity.serialNumber, privacy: .public)")
                    } else if let bluetoothAddress = identity.bluetoothAddress {
                        Logger.parsing.info("🏷️ Parsed device info without serial: model=\(identity.model.code, privacy: .public), bt=\(bluetoothAddress, privacy: .public)")
                    }

                    // Check if we can complete the initial connection
                    completeInitialConnection()
                } else {
                    Logger.parsing.warning("🏷️ Failed to detect model for device identity")
                }

            case BluetoothCommand.Response.firmware:
                let firmwareVersion = response.parseFirmwareVersion()
                if !firmwareVersion.isEmpty {
                    updateDeviceInfo { deviceInfo in
                        deviceInfo.firmwareVersion = firmwareVersion
                    }
                    hasReceivedFirmware = true
                    Logger.parsing.info("💾 Parsed firmware version: \(firmwareVersion, privacy: .public)")

                    // Check if we can complete the initial connection
                    completeInitialConnection()
                } else {
                    Logger.parsing.warning("💾 Failed to parse firmware version")
                }

            case BluetoothCommand.Response.batteryA,
                BluetoothCommand.Response.batteryB:
                let previous = batterySessionGeneration == sessionGeneration ? battery : nil
                if let deviceInfo, let battery = response.parseBattery(model: deviceInfo.model, previous: previous) {
                    self.battery = battery
                    batterySessionGeneration = sessionGeneration
                    callback.onUpdateBattery(battery)

                    let batteryDescription: String
                    switch battery {
                    case .single(let level):
                        batteryDescription = "level=\(level.level)%, charging=\(level.isCharging)"
                    case .budsWithCase(let caseLevel, let leftBud, let rightBud):
                        batteryDescription = "case=\(caseLevel.level)%, left=\(leftBud.level)%, right=\(rightBud.level)%"
                    }
                    Logger.parsing.info("🔋 Parsed battery: \(batteryDescription, privacy: .public)")
                } else {
                    Logger.parsing.warning("🔋 Failed to parse battery data")
                }

            case BluetoothCommand.Response.ancA,
                BluetoothCommand.Response.ancB,
                BluetoothCommand.Response.ancC:
                if let ancMode = response.parseANCMode(for: deviceInfo?.model) {
                    self.ancMode = ancMode
                    callback.onUpdateNoiseCancellation(ancMode)
                    Logger.parsing.info("🔇 Parsed ANC mode: \(String(describing: ancMode), privacy: .public)")
                } else {
                    Logger.parsing.warning("🔇 Failed to parse ANC mode")
                }

            case BluetoothCommand.Response.spatialAudio:
                if let spatialAudioMode = response.parseSpatialAudioMode() {
                    self.spatialAudio = spatialAudioMode
                    callback.onUpdateSpatialAudio(spatialAudioMode)
                    Logger.parsing.info("🎧 Parsed spatial audio mode: \(spatialAudioMode.displayName, privacy: .public)")
                } else {
                    Logger.parsing.warning("🎧 Failed to parse spatial audio mode")
                }

            case BluetoothCommand.Response.eqA,
                BluetoothCommand.Response.eqB:
                if let deviceInfo, let eqPreset = response.parseEQPreset(for: deviceInfo.model) {
                    lastEQModePreset = eqPreset
                    Logger.parsing.info("🎵 Parsed EQ preset: \(String(describing: eqPreset), privacy: .public)")
                    updateEQPreset()
                } else {
                    Logger.parsing.warning("🎵 Failed to parse EQ preset")
                }

            case BluetoothCommand.Response.advancedEQ:
                if let isEnabled = response.parseAdvancedEQ() {
                    isAdvancedEQEnabled = isEnabled
                    Logger.parsing.info("🎚️ Parsed advanced EQ: \(isEnabled ? "enabled" : "disabled", privacy: .public)")
                    updateEQPreset()
                } else {
                    Logger.parsing.warning("🎚️ Failed to parse advanced EQ")
                }

            case BluetoothCommand.Response.customEQ:
                if let customEQ = response.parseCustomEQPreset() {
                    self.eqPresetCustom = customEQ
                    callback.onUpdateEQPresetCustom(customEQ)
                    Logger.parsing.info("🎛️ Parsed custom EQ: bass=\(customEQ.bass, privacy: .public), mid=\(customEQ.mid, privacy: .public), treble=\(customEQ.treble, privacy: .public)")
                } else {
                    Logger.parsing.warning("🎛️ Failed to parse custom EQ")
                }

            case BluetoothCommand.Response.inEarDetection:
                if let inEarDetection = response.parseInEarDetection() {
                    updateDeviceSettings { settings in
                        settings.inEarDetection = inEarDetection
                    }
                    Logger.parsing.info("👂 Parsed in-ear detection: \(inEarDetection ? "enabled" : "disabled", privacy: .public)")
                } else {
                    Logger.parsing.warning("👂 Failed to parse in-ear detection or unsupported by device")
                }

            case BluetoothCommand.Response.lowLatency:
                if let lowLatency = response.parseLowLatency() {
                    updateDeviceSettings { settings in
                        settings.lowLatency = lowLatency
                    }
                    Logger.parsing.info("⚡ Parsed low latency: \(lowLatency ? "enabled" : "disabled", privacy: .public)")
                } else {
                    Logger.parsing.warning("⚡ Failed to parse low latency setting")
                }

            case BluetoothCommand.Response.enhancedBass:
                if let enhancedBass = response.parseEnhancedBassSettings() {
                    self.enhancedBass = enhancedBass
                    callback.onUpdateEnhancedBass(enhancedBass)
                    Logger.parsing.info("🎶 Parsed enhanced bass: \(enhancedBass.isEnabled ? "enabled" : "disabled", privacy: .public)")
                } else {
                    Logger.parsing.warning("🎶 Failed to parse enhanced bass settings")
                }

            case BluetoothCommand.Response.gesture:
                let gestures = response.parseGestures(for: deviceInfo?.model)
                if !gestures.isEmpty {
                    Logger.parsing.info("👆 Parsed gestures: \(gestures.count, privacy: .public) gesture(s)")
                } else {
                    Logger.parsing.warning("👆 No gestures parsed from response")
                }

            case BluetoothCommand.Response.speakerSoundMode:
                if deviceInfo?.model.supportsSpeakerSoundMode == true,
                   let mode = response.parseSpeakerSoundMode() {
                    speakerSoundMode = mode
                    callback.onUpdateSpeakerSoundMode(mode)
                }

            case BluetoothCommand.Response.ringBuds:
                // Essential logs Ear (note)'s Find My reply without decoding a state.
                guard deviceInfo?.model != .earNote else { return }
                if let ringBuds = response.parseRingBuds() {
                    self.ringBuds = ringBuds
                    callback.onUpdateRingBuds(ringBuds)
                    Logger.parsing.info("🔔 Parsed ring buds: \(ringBuds.isOn ? "ringing" : "not ringing", privacy: .public)")
                } else {
                    Logger.parsing.info("🔔 ⚡ Failed to parse ring bugs")
                }

            default:
                Logger.parsing.warning("❓ Unknown response: command = \(response.command, privacy: .public), payload = \(response.payload.map { String(format: "%02X", $0) } .joined(separator: " "), privacy: .public)")
        }
    }

    /// Delivers notification data only while a session is established and not ending.
    func processNotification(_ data: Data) {
        guard sessionPeripheralIdentifier != nil,
              !sessionIsEnding,
              connectionStatus == .connected else { return }
        processResponse(data)
    }

    /// Advanced EQ is a separate mode, so it takes precedence over the preset the device reports.
    private func updateEQPreset() {
        guard let eqPreset = isAdvancedEQEnabled ? .advanced : lastEQModePreset else {
            return
        }

        self.eqPreset = eqPreset
        callback.onUpdateEQPreset(eqPreset)
    }

    private func updateDeviceInfo(_ update: (inout DeviceInfo) -> Void) {
        if deviceInfo == nil {
            self.deviceInfo = .empty
        }

        update(&deviceInfo!)
    }

    private func updateDeviceSettings(_ update: (inout DeviceSettings) -> Void) {
        if deviceSettings == nil {
            self.deviceSettings = .default
        }

        update(&deviceSettings!)

        if let deviceSettings {
            callback.onUpdateDeviceSettings(deviceSettings)
        }
    }

    private func error(from state: CBManagerState) -> ConnectionError? {
        switch state {
            case .poweredOn:
                nil
            case .poweredOff:
                .bluetooth(.poweredOff)
            case .unauthorized:
                .bluetooth(.unauthorized)
            case .unsupported, .resetting, .unknown:
                .bluetooth(.unavailable)
            @unknown default:
                nil
        }
    }
}

// MARK: CBCentralManagerDelegate

extension Device: CBCentralManagerDelegate {

    // The manager is created with the main queue, so each callback is handled synchronously
    // on MainActor in delivery order; no queued work can outlive the session it belongs to.

    #if os(iOS)
    nonisolated public func centralManager(
        _ central: CBCentralManager,
        connectionEventDidOccur event: CBConnectionEvent,
        for peripheral: CBPeripheral
    ) {
        MainActor.assumeIsolated {
            guard event == .peerConnected,
                  connectionStatus == .scanning,
                  Self.connectedControlServicePriority(name: peripheral.name) != nil
            else { return }
            callback.onDiscover(peripheral)
        }
    }
    #endif

    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            handleManagerState(central.state)
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        MainActor.assumeIsolated {
            Logger.bluetooth.debug("🔍 Discovered peripheral: \(peripheral.name ?? "unknown", privacy: .public) (RSSI: \(RSSI.intValue))")
            callback.onDiscover(peripheral)
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didConnect peripheral: CBPeripheral
    ) {
        MainActor.assumeIsolated {
            guard connectedPeripheral === peripheral,
                  !sessionIsEnding,
                  connectionStatus == .connecting else { return }
            connectionStatus = .connected

            Logger.bluetooth.info("✅ Connected to peripheral: \(peripheral.name ?? "unknown", privacy: .public)")

            peripheral.delegate = self
            peripheral.discoverServices(nil)
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            guard connectedPeripheral === peripheral else { return }
            finishSession(error: error ?? ConnectionError.connectionFailed)
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            guard connectedPeripheral === peripheral else { return }
            finishSession(error: error)
        }
    }
}

// MARK: CBPeripheralDelegate

extension Device: CBPeripheralDelegate {

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverServices error: Error?
    ) {
        MainActor.assumeIsolated {
            guard isActiveSession(peripheral) else { return }
            guard error == nil, let services = peripheral.services else {
                failInitialSetup(.connectionFailed)
                return
            }

            Logger.bluetooth.debug("🔍 Discovered \(services.count) service(s)")
            for uuid in services.map({ $0.uuid.uuidString.uppercased() }) {
                Logger.bluetooth.debug("  📦 Service: \(uuid, privacy: .public)")
            }

            let proprietaryCandidates = services.filter { service in
                let serviceUUID = service.uuid.uuidString.uppercased()
                return !standardServices.contains(serviceUUID)
            }

            candidateServices = proprietaryCandidates
            servicesToCheck = proprietaryCandidates.count
            servicesChecked = 0

            Logger.bluetooth.info("🎯 Found \(proprietaryCandidates.count) proprietary service candidate(s) after filtering")

            if proprietaryCandidates.isEmpty {
                Logger.bluetooth.error("❌ No proprietary services found")
                failInitialSetup(.connectionFailed)
                return
            }

            // Discover characteristics for each candidate service
            for service in proprietaryCandidates {
                Logger.bluetooth.debug("🔍 Checking service: \(service.uuid.uuidString, privacy: .public)")
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            guard isActiveSession(peripheral),
                  candidateServices.contains(where: { $0 === service }) else { return }
            // On error, another candidate can still provide the control channel.
            guard error == nil, let characteristics = service.characteristics, !characteristics.isEmpty else {
                handleServiceChecked()
                return
            }

            Logger.bluetooth.debug("🔍 Discovered \(characteristics.count) characteristic(s) for service \(service.uuid.uuidString, privacy: .public)")

            for characteristic in characteristics {
                let propsDesc = describeProperties(characteristic.properties)
                Logger.bluetooth.debug("  🔧 Characteristic: \(characteristic.uuid.uuidString, privacy: .public) - \(propsDesc, privacy: .public)")
            }

            // Analyze this service as a candidate
            analyzeServiceCandidate(service: service, characteristics: characteristics, peripheral: peripheral)
        }
    }

    private func analyzeServiceCandidate(service: CBService, characteristics: [CBCharacteristic], peripheral: CBPeripheral) {
        // Look for write and notify characteristics
        var foundWrite: CBCharacteristic?
        var foundNotify: CBCharacteristic?

        for characteristic in characteristics {
            let properties = characteristic.properties

            // Look for a characteristic with write properties
            if properties.contains(.write) || properties.contains(.writeWithoutResponse) {
                foundWrite = characteristic
            }

            // Look for a characteristic with notify property
            if properties.contains(.notify) || properties.contains(.indicate) {
                foundNotify = characteristic
            }
        }

        if sessionModelByName == .earNote,
           Self.preferredServiceBonus(for: service.uuid.uuidString, model: .earNote) > 0,
           let preferredNotify = characteristics.first(where: {
               $0.uuid == earNoteNotifyUUID && !$0.properties.intersection([.notify, .indicate]).isEmpty
           }) {
            foundNotify = preferredNotify
        }

        // Calculate score for this service (higher is better)
        let score = calculateServiceScore(
            service: service,
            hasWrite: foundWrite != nil,
            hasNotify: foundNotify != nil,
            writeChar: foundWrite,
            notifyChar: foundNotify
        )

        Logger.bluetooth.debug("📊 Service \(service.uuid.uuidString, privacy: .public) score: \(score)")

        // If this service has both write and notify, consider it
        if let write = foundWrite, let notify = foundNotify {
            // If we don't have a service yet, or this one has an equal/better score
            let shouldUseThisService = proprietaryService == nil || score >= getCurrentServiceScore()

            if shouldUseThisService {
                Logger.bluetooth.info("✅ Selected service: \(service.uuid.uuidString, privacy: .public)")

                proprietaryService = service
                writeCharacteristic = write
                notifyCharacteristic = notify

                Logger.bluetooth.info("✍️ Write characteristic: \(write.uuid.uuidString, privacy: .public)")
                Logger.bluetooth.info("🔔 Notify characteristic: \(notify.uuid.uuidString, privacy: .public)")
            }
        }

        handleServiceChecked()
    }

    private func calculateServiceScore(
        service: CBService,
        hasWrite: Bool,
        hasNotify: Bool,
        writeChar: CBCharacteristic?,
        notifyChar: CBCharacteristic?
    ) -> Int {
        var score = 0

        // Must have both write and notify
        guard hasWrite && hasNotify else { return -1 }

        score += 100 // Base score for having both

        let serviceUUID = service.uuid.uuidString.uppercased()

        // Prefer 0xFDxx services (common for proprietary)
        if serviceUUID.hasPrefix("FD") && serviceUUID.count == 4 {
            score += 50
        }

        // Prefer 128-bit UUIDs (very likely proprietary)
        if serviceUUID.count > 8 {
            score += 30
        }

        // Strongly prefer known Nothing/CMF proprietary services
        score += Self.preferredServiceBonus(for: serviceUUID, model: sessionModelByName)

        // Prefer .write over .writeWithoutResponse
        if let write = writeChar, write.properties.contains(.write) {
            score += 10
        }

        // Prefer .notify over .indicate
        if let notify = notifyChar, notify.properties.contains(.notify) {
            score += 10
        }

        return score
    }

    static func preferredServiceBonus(for uuid: String, model: DeviceModel?) -> Int {
        switch uuid.uppercased() {
            case "0000FD90-0000-1000-8000-00805F9B34FB": 300
            case "FD90" where model == .earNote: 300
            default: 0
        }
    }

    private func getCurrentServiceScore() -> Int {
        guard let service = proprietaryService,
              let write = writeCharacteristic,
              let notify = notifyCharacteristic else {
            return -1
        }

        return calculateServiceScore(
            service: service,
            hasWrite: true,
            hasNotify: true,
            writeChar: write,
            notifyChar: notify
        )
    }

    private func handleServiceChecked() {
        servicesChecked += 1

        // Check if we've analyzed all candidate services
        if servicesChecked >= servicesToCheck {
            if let service = proprietaryService,
               writeCharacteristic != nil,
               let notify = notifyCharacteristic,
               let peripheral = connectedPeripheral {

                Logger.bluetooth.info("🚀 Communication channels established with service \(service.uuid.uuidString, privacy: .public)")

                completeCommunicationSetup(
                    enableNotifications: { peripheral.setNotifyValue(true, for: notify) },
                    beginHandshake: { [weak self] in self?.refreshDeviceStatus() }
                )
            } else {
                Logger.bluetooth.error("❌ Failed to find suitable proprietary service with write+notify characteristics")
                failInitialSetup(.connectionFailed)
            }
        }
    }

    /// Requests notifications before starting the initial handshake.
    func completeCommunicationSetup(
        enableNotifications: () -> Void,
        beginHandshake: @escaping () -> Void
    ) {
        guard !sessionIsEnding,
              pendingHandshake == nil,
              !subscriptionConfirmed else { return }
        pendingHandshake = beginHandshake
        enableNotifications()
    }

    func completeNotificationSubscription(isNotifying: Bool, hadError: Bool = false) {
        // Every session reset clears the pending handshake, so it always belongs to this session.
        guard let pendingHandshake, !sessionIsEnding else { return }
        self.pendingHandshake = nil

        guard !hadError, isNotifying else {
            failInitialSetup(.connectionFailed)
            return
        }

        subscriptionConfirmed = true
        pendingHandshake()
    }

    /// Whether a peripheral callback belongs to the established, non-ending session.
    private func isActiveSession(_ peripheral: CBPeripheral) -> Bool {
        connectedPeripheral === peripheral && !sessionIsEnding && connectionStatus == .connected
    }

    // Helper function to describe characteristic properties
    private func describeProperties(_ properties: CBCharacteristicProperties) -> String {
        var props: [String] = []
        if properties.contains(.read) { props.append("read") }
        if properties.contains(.write) { props.append("write") }
        if properties.contains(.writeWithoutResponse) { props.append("writeWithoutResponse") }
        if properties.contains(.notify) { props.append("notify") }
        if properties.contains(.indicate) { props.append("indicate") }
        return props.joined(separator: ", ")
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            guard isActiveSession(peripheral),
                  characteristic === notifyCharacteristic else { return }
            completeNotificationSubscription(isNotifying: characteristic.isNotifying, hadError: error != nil)
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, let data = characteristic.value else {
            return
        }

        MainActor.assumeIsolated {
            guard connectedPeripheral === peripheral,
                  characteristic === notifyCharacteristic else { return }
            processNotification(data)
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let error else { return }

        MainActor.assumeIsolated {
            guard isActiveSession(peripheral),
                  characteristic === writeCharacteristic else { return }
            let failure = error as NSError
            Logger.bluetooth.error("Bluetooth write failed: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
            handleWriteFailure()
        }
    }

    nonisolated public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard isActiveSession(peripheral), let writeCharacteristic else { return }
            flushWritesWithoutResponse(
                canSend: { peripheral.canSendWriteWithoutResponse },
                send: { write($0, to: peripheral, characteristic: writeCharacteristic, type: .withoutResponse) }
            )
        }
    }
}

// MARK: Connection Error

extension ConnectionError {

    public var errorDescription: String? {
        switch self {
            case .bluetooth(.poweredOff):
                return "Bluetooth is powered off"
            case .bluetooth(.unauthorized):
                return "Bluetooth is not authorized"
            case .bluetooth(.unavailable):
                return "Bluetooth is not available on this device"
            case .deviceNotFound:
                return "Nothing device is not found"
            case .connectionFailed:
                return "Failed to connect to device"
            case .invalidResponse:
                return "Received invalid response from device"
            case .unsupportedOperation:
                return "Operation not supported by this device model"
            case .timeout:
                return "Operation timed out"
        }
    }
}
