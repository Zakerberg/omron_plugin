import CoreBluetooth
import Flutter
import Foundation
import OMRONLib
import UIKit

public class OmronPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private static let methodChannelName = "omron_plugin/methods"
  private static let eventChannelName = "omron_plugin/events"
  private static let defaultTimeoutSeconds = 30

  private let library = OMRONLib.shareInstance()
  private var eventSink: FlutterEventSink?
  private var devices: [String: NativeDevice] = [:]
  private var activeScanOperation: String?
  private var activeBindingOperation: String?
  private var activeMonitoringOperation: String?
  private var activeSync: SyncSession?
  private var pendingBodyFatIndex: OMRONBFAppendUserIndexDelegate?
  private var bindingTimeoutWorkItem: DispatchWorkItem?

  public override init() {
    super.init()
    library.statusBlock = { [weak self] status in
      self?.emit("sdkStatus", payload: ["status": status.rawValue])
    }
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = OmronPlugin()
    let methodChannel = FlutterMethodChannel(
      name: methodChannelName,
      binaryMessenger: registrar.messenger()
    )
    let eventChannel = FlutterEventChannel(
      name: eventChannelName,
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(instance, channel: methodChannel)
    eventChannel.setStreamHandler(instance)
  }

  public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventSink = events
    return nil
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    DispatchQueue.main.async { [weak self] in
      self?.handleOnMain(call, result: result)
    }
  }

  private func handleOnMain(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    do {
      switch call.method {
      case "register":
        try register(arguments(call), result: result)
      case "getDeviceTypes":
        try requireRegistered()
        let category = try category(arguments(call))
        result(library.getDeviceTypeList(category))
      case "scanDevices":
        try scanDevices(arguments(call), result: result, bindingScan: false)
      case "scanForBinding":
        try scanDevices(arguments(call), result: result, bindingScan: true)
      case "stopScan":
        library.stopScanAllDevices()
        library.stopScanBindDevices()
        activeScanOperation = nil
        result(nil)
      case "bindDevice":
        try bindDevice(arguments(call), result: result)
      case "completeBodyFatBinding":
        try completeBodyFatBinding(arguments(call), result: result)
      case "syncDevices":
        try syncDevices(arguments(call), result: result)
      case "startMonitoring":
        try startMonitoring(arguments(call), result: result)
      case "stopMonitoring":
        library.stopMonitoring()
        if let operationId = activeMonitoringOperation {
          emit("operationCompleted", operationId: operationId)
        }
        activeMonitoringOperation = nil
        result(nil)
      case "stopConnection":
        library.stopConnect { _ in
          result(nil)
        }
      case "clearRegistration":
        library.unRegister()
        result(nil)
      case "getDeviceFingerprint":
        result(library.getDeviceIDInKeychainUUID())
      case "deleteOfflineDevice":
        let identifier = try requiredString(arguments(call), "deviceDigitalId")
        library.deleteDevice(byUnlineNetList: identifier)
        result(nil)
      case "getStatus":
        // Do not call OMRONLib.isSyncing()/isMonitoring() here. The bundled
        // framework exposes these selectors, but this SDK build can crash
        // inside isSyncing() (EXC_BAD_ACCESS) while a BLE operation is active.
        // The plugin already owns the operation state, so report that state
        // instead of querying the unsafe vendor implementation.
        result([
          "registered": library.isRegistered(),
          "bluetoothEnabled": NSNull(),
          "monitoring": activeMonitoringOperation != nil,
          "syncing": activeSync != nil,
        ])
      case "getCapabilities":
        result([
          "deleteOfflineDevice": true,
          "deviceFingerprint": true,
          "synchronizingState": true,
          "bodyFatUserIndex": true,
        ])
      default:
        result(FlutterMethodNotImplemented)
      }
    } catch let error as PluginError {
      result(FlutterError(code: error.code, message: error.message, details: nil))
    } catch {
      result(FlutterError(code: "sdk_error", message: error.localizedDescription, details: nil))
    }
  }

  private func register(_ arguments: [String: Any], result: @escaping FlutterResult) throws {
    let appKey = try requiredString(arguments, "appKey")
    let appSecret = try requiredString(arguments, "appSecret")
    let packageName = Bundle.main.bundleIdentifier ?? ""
    let status = library.registerApp(
      appKey,
      license: optionalString(arguments, "license"),
      packageName: packageName,
      packageSecret: appSecret,
      thirdUserId: optionalString(arguments, "thirdUserId")
    )
    let registered = library.isRegistered()
    result(["registered": registered, "status": status.rawValue])
    if !registered {
      emit("registrationFailed", payload: ["status": status.rawValue])
    }
  }

  private func scanDevices(
    _ arguments: [String: Any],
    result: @escaping FlutterResult,
    bindingScan: Bool
  ) throws {
    try requireRegistered()
    if activeScanOperation != nil || activeSync != nil {
      throw PluginError("busy", "A device scan is already active.")
    }
    let operationId = UUID().uuidString
    let category = try category(arguments)
    activeScanOperation = operationId
    emit("operationStarted", operationId: operationId, category: category.rawValue)

    if bindingScan {
      library.scanBindDevices(category) { [weak self] status, device in
        guard let self else { return }
        guard status.rawValue == 0, let device else {
          self.emit("error", operationId: operationId, category: category.rawValue, payload: self.statusPayload(status))
          return
        }
        self.emit(
          "deviceDiscovered",
          operationId: operationId,
          category: category.rawValue,
          payload: ["device": self.cacheDevice(device, peripheral: nil)]
        )
      }
    } else {
      let requestedType = optionalString(arguments, "deviceType")
      let requestedSerial = optionalString(arguments, "serialNumber")
      library.scanAllDevicescomplete(
        category,
        deviceType: requestedType,
        deviceSerialNum: requestedSerial
      ) { [weak self] status, deviceName, deviceId, serialNumber, peripheral in
        guard let self else { return }
        guard status.rawValue == 0 else {
          self.emit("error", operationId: operationId, category: category.rawValue, payload: self.statusPayload(status))
          return
        }
        let device = self.makeDevice(
          category: category,
          deviceType: requestedType ?? "",
          name: deviceName,
          serialNumber: serialNumber,
          identifier: deviceId,
          userIndex: nil,
          peripheral: peripheral
        )
        self.emit(
          "deviceDiscovered",
          operationId: operationId,
          category: category.rawValue,
          payload: ["device": self.cacheDevice(device)]
        )
      }
    }
    result(operationId)
  }

  private func bindDevice(_ arguments: [String: Any], result: @escaping FlutterResult) throws {
    try requireRegistered()
    if activeBindingOperation != nil || activeSync != nil {
      throw PluginError("busy", "Another device operation is active.")
    }
    let request = try deviceRequest(try requiredMap(arguments, "device"))
    let profile = try bodyProfile(arguments["bodyProfile"])
    let operationId = UUID().uuidString

    // OMRON SDK owns one global BLE scan/connection flow. Always stop discovery
    // before starting a binding connection, especially on iOS blood glucose.
    if activeScanOperation != nil {
      library.stopScanAllDevices()
      library.stopScanBindDevices()
      activeScanOperation = nil
    }

    activeBindingOperation = operationId
    emit("operationStarted", operationId: operationId, category: request.category)

    let timeout = DispatchWorkItem { [weak self] in
      guard let self, self.activeBindingOperation == operationId else { return }
      self.library.stopConnect { _ in }
      self.emit(
        "error",
        operationId: operationId,
        category: request.category,
        payload: ["code": "timeout", "message": "设备绑定超过 60 秒未完成"]
      )
      self.finishBinding(operationId)
    }
    bindingTimeoutWorkItem = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: timeout)

    switch request.category {
    case 1:
      library.bindBpDevice(request.deviceType, deviceSerialNum: request.serialNumber) { [weak self] status, deviceType, serialNumber, deviceId, deviceInfo, data in
        guard let self else { return }
        self.emitBindResult(
          status: status,
          operationId: operationId,
          category: request.category,
          device: self.makeDevice(
            category: .init(rawValue: request.category)!,
            deviceType: deviceType,
            name: deviceId,
            serialNumber: serialNumber,
            identifier: deviceId,
            userIndex: nil,
            peripheral: nil
          ),
          deviceInfo: self.deviceInfoMap(deviceInfo),
          data: self.bpData(data)
        )
      }
    case 2:
      guard let peripheral = nativeDevice(request)?.peripheral else {
        throw PluginError("missing_device_session", "Blood glucose binding requires a device returned by the current scan.")
      }
      library.bindBgDevice(
        request.deviceType,
        deviceSerialNum: request.serialNumber,
        peripheral: peripheral
      ) { [weak self] status, data, deviceInfo in
        guard let self else { return }
        guard status.rawValue == 0 else {
          self.operationFailed(status, operationId: operationId, category: request.category, binding: true)
          return
        }
        self.emit(
          "deviceBound",
          operationId: operationId,
          category: request.category,
          payload: [
            "device": request.map,
            "deviceInfo": self.deviceInfoMap(deviceInfo),
            "data": self.bgData(data ?? []),
          ]
        )
        self.finishBinding(operationId)
      }
    case 4:
      let profile = try requiredBodyProfile(profile)
      library.bindBfDevice(
        request.deviceType,
        status: { [weak self] state in
          self?.emit("bindingProgress", operationId: operationId, category: request.category, payload: ["status": state.rawValue])
        },
        userIndexBlock: { [weak self] _, indexDelegate in
          self?.pendingBodyFatIndex = indexDelegate
          self?.emit("bodyFatUserIndexRequested", operationId: operationId, category: request.category)
        },
        birthday: profile.birthday,
        height: CGFloat(profile.heightCentimeters),
        isMale: profile.isMale
      ) { [weak self] status, deviceType, userIndex, serialNumber, userInfo, deviceInfo, data in
        guard let self else { return }
        guard status.rawValue == 0 else {
          self.operationFailed(status, operationId: operationId, category: request.category, binding: true)
          return
        }
        let device = self.makeDevice(
          category: .init(rawValue: request.category)!,
          deviceType: deviceType,
          name: deviceType,
          serialNumber: serialNumber,
          identifier: serialNumber,
          userIndex: String(userIndex),
          peripheral: nil
        )
        self.emit(
          "deviceBound",
          operationId: operationId,
          category: request.category,
          payload: [
            "device": self.cacheDevice(device),
            "deviceInfo": self.deviceInfoMap(deviceInfo),
            "data": self.bodyFatData((data as NSArray).compactMap { $0 as? OMRONBFObject }),
            "userInfo": userInfo,
          ]
        )
        self.finishBinding(operationId)
      }
    case 5:
      library.bindBoDevice(request.deviceType, deviceSerialNum: request.serialNumber) { [weak self] status, deviceType, serialNumber, deviceId, deviceInfo, data in
        guard let self else { return }
        self.emitBindResult(
          status: status,
          operationId: operationId,
          category: request.category,
          device: self.makeDevice(
            category: .init(rawValue: request.category)!,
            deviceType: deviceType,
            name: deviceId,
            serialNumber: serialNumber,
            identifier: deviceId,
            userIndex: nil,
            peripheral: nil
          ),
          deviceInfo: self.deviceInfoMap(deviceInfo),
          data: self.bloodOxygenData(data)
        )
      }
    default:
      throw PluginError("invalid_category", "Binding requires one concrete device category.")
    }
    result(operationId)
  }

  private func completeBodyFatBinding(_ arguments: [String: Any], result: @escaping FlutterResult) throws {
    guard let indexDelegate = pendingBodyFatIndex else {
      throw PluginError("no_pending_body_fat_binding", "There is no body-fat user index request.")
    }
    indexDelegate.appendUserIndex(try requiredInt(arguments, "userIndex"))
    pendingBodyFatIndex = nil
    result(nil)
  }

  private func syncDevices(_ arguments: [String: Any], result: @escaping FlutterResult) throws {
    try requireRegistered()
    if activeScanOperation != nil || activeBindingOperation != nil || activeSync != nil {
      throw PluginError("busy", "Another device operation is active.")
    }
    let requests = try requiredList(arguments, "devices").map { try deviceRequest(try mapValue($0)) }
    guard !requests.isEmpty else {
      throw PluginError("invalid_arguments", "devices must not be empty.")
    }
    let session = SyncSession(
      operationId: UUID().uuidString,
      devices: requests,
      profile: try bodyProfile(arguments["bodyProfile"]),
      timeoutSeconds: timeout(arguments)
    )
    activeSync = session
    emit("operationStarted", operationId: session.operationId)
    advanceSync()
    result(session.operationId)
  }

  private func advanceSync() {
    guard let session = activeSync else { return }
    guard let request = session.devices.first else {
      emit("operationCompleted", operationId: session.operationId)
      activeSync = nil
      return
    }
    let device = nativeDevice(request) ?? makeDevice(
      category: OMRONDeviceCategory(rawValue: request.category)!,
      deviceType: request.deviceType,
      name: request.name,
      serialNumber: request.serialNumber,
      identifier: request.identifier,
      userIndex: request.userIndex,
      peripheral: nil
    )

    if request.category == 2 {
      library.scanBgDevicescomplete([device.bleDevice]) { [weak self] status, name, type, identifier, serialNumber, peripheral in
        guard let self else { return }
        guard status.rawValue == 0 else {
          self.failSyncItem(status)
          return
        }
        self.readBloodGlucose(
          session: session,
          request: request,
          deviceType: type,
          serialNumber: serialNumber,
          peripheral: peripheral
        )
      }
      return
    }

    library.scanSyncDevices([device.bleDevice]) { [weak self] status, synchronizedDevice in
      guard let self else { return }
      guard status.rawValue == 0 else {
        self.failSyncItem(status)
        return
      }
      let target = synchronizedDevice ?? device.bleDevice
      self.readSyncedDevice(session: session, request: request, device: target)
    }
  }

  private func readSyncedDevice(session: SyncSession, request: DeviceRequest, device: OMRONBleDevice) {
    switch request.category {
    case 1:
      library.getBpDeviceData(device.deviceType, deviceSerialNum: device.serialNum) { [weak self] status, data in
        self?.emitMeasurement(status, operationId: session.operationId, category: request.category, data: self?.bpData(data) ?? [])
      }
    case 4:
      do {
        let profile = try requiredBodyProfile(session.profile)
        library.getBfDeviceData(
          device.deviceType,
          deviceSerialNum: device.serialNum,
          userIndex: Int(device.userIndex) ?? 1,
          birthday: profile.birthday,
          height: CGFloat(profile.heightCentimeters),
          isMale: profile.isMale
        ) { [weak self] status, data, userInfo in
          self?.emitMeasurement(
            status,
            operationId: session.operationId,
            category: request.category,
            data: self?.bodyFatData(data) ?? [],
            extra: ["userInfo": userInfo]
          )
        }
      } catch let error as PluginError {
        emit("error", operationId: session.operationId, category: request.category, payload: ["code": error.code, "message": error.message])
        removeSyncItem()
      } catch {
        emit("error", operationId: session.operationId, category: request.category, payload: ["code": "invalid_arguments", "message": error.localizedDescription])
        removeSyncItem()
      }
    case 5:
      library.getBoDeviceData(device.deviceType, deviceSerialNum: device.serialNum) { [weak self] status, data in
        self?.emitMeasurement(status, operationId: session.operationId, category: request.category, data: self?.bloodOxygenData(data) ?? [])
      }
    default:
      failSyncItem(OMRONSDKStatus(rawValue: 7)!)
    }
  }

  private func readBloodGlucose(
    session: SyncSession,
    request: DeviceRequest,
    deviceType: String,
    serialNumber: String,
    peripheral: CBPeripheral
  ) {
    library.getBgDeviceData(
      deviceType,
      deviceSerialNum: serialNumber,
      peripheral: peripheral
    ) { [weak self] status, data in
      self?.emitMeasurement(status, operationId: session.operationId, category: request.category, data: self?.bgData(data ?? []) ?? [])
    }
  }

  private func emitMeasurement(
    _ status: OMRONSDKStatus,
    operationId: String,
    category: Int,
    data: [Any],
    extra: [String: Any?] = [:]
  ) {
    guard status.rawValue == 0 else {
      operationFailed(status, operationId: operationId, category: category, binding: false)
      return
    }
    var payload = extra
    payload["data"] = data
    emit("measurementData", operationId: operationId, category: category, payload: payload)
    removeSyncItem()
  }

  private func removeSyncItem() {
    guard let session = activeSync else { return }
    session.devices.removeFirst()
    DispatchQueue.main.async { [weak self] in
      self?.advanceSync()
    }
  }

  private func failSyncItem(_ status: OMRONSDKStatus) {
    guard let session = activeSync else { return }
    let category = session.devices.first?.category
    emit("error", operationId: session.operationId, category: category, payload: statusPayload(status))
    removeSyncItem()
  }

  private func startMonitoring(_ arguments: [String: Any], result: @escaping FlutterResult) throws {
    try requireRegistered()
    if activeMonitoringOperation != nil {
      throw PluginError("busy", "Monitoring is already active.")
    }
    let requests = try requiredList(arguments, "devices").map { try deviceRequest(try mapValue($0)) }
    guard let category = requests.first?.category else {
      throw PluginError("invalid_arguments", "devices must not be empty.")
    }
    guard requests.allSatisfy({ $0.category == category }) else {
      throw PluginError("invalid_arguments", "Monitoring devices must have the same category.")
    }
    let devices = requests.map { request in
      nativeDevice(request)?.bleDevice ?? makeDevice(
        category: OMRONDeviceCategory(rawValue: request.category)!,
        deviceType: request.deviceType,
        name: request.name,
        serialNumber: request.serialNumber,
        identifier: request.identifier,
        userIndex: request.userIndex,
        peripheral: nil
      ).bleDevice
    }
    let operationId = UUID().uuidString
    activeMonitoringOperation = operationId
    switch category {
    case 1:
      library.startBpMonitoring(devices) { [weak self] status, data in
        self?.emitMonitoring(status, operationId: operationId, category: category, data: self?.bpData(data ?? []) ?? [])
      }
    case 2:
      library.startBgMonitoring(devices) { [weak self] status, data in
        self?.emitMonitoring(status, operationId: operationId, category: category, data: self?.bgData(data ?? []) ?? [])
      }
    case 4:
      let profile = try requiredBodyProfile(try bodyProfile(arguments["bodyProfile"]))
      library.startBfMonitoring(
        devices,
        birthday: profile.birthday,
        height: CGFloat(profile.heightCentimeters),
        isMale: profile.isMale
      ) { [weak self] status, data, userInfo in
        self?.emitMonitoring(
          status,
          operationId: operationId,
          category: category,
          data: self?.bodyFatData(data ?? []) ?? [],
          extra: ["userInfo": userInfo]
        )
      }
    case 5:
      library.startBoMonitoring(devices) { [weak self] status, data in
        self?.emitMonitoring(status, operationId: operationId, category: category, data: self?.bloodOxygenData(data ?? []) ?? [])
      }
    default:
      throw PluginError("invalid_category", "Monitoring requires one concrete device category.")
    }
    emit("operationStarted", operationId: operationId, category: category)
    result(operationId)
  }

  private func emitMonitoring(
    _ status: OMRONSDKStatus,
    operationId: String,
    category: Int,
    data: [Any],
    extra: [String: Any?] = [:]
  ) {
    guard status.rawValue == 0 else {
      operationFailed(status, operationId: operationId, category: category, binding: false)
      activeMonitoringOperation = nil
      return
    }
    var payload = extra
    payload["data"] = data
    emit("measurementData", operationId: operationId, category: category, payload: payload)
  }

  private func emitBindResult(
    status: OMRONSDKStatus,
    operationId: String,
    category: Int,
    device: NativeDevice,
    deviceInfo: [String: Any?],
    data: [Any]
  ) {
    guard status.rawValue == 0 else {
      operationFailed(status, operationId: operationId, category: category, binding: true)
      return
    }
    emit(
      "deviceBound",
      operationId: operationId,
      category: category,
      payload: [
        "device": cacheDevice(device),
        "deviceInfo": deviceInfo,
        "data": data,
      ]
    )
    finishBinding(operationId)
  }

  private func operationFailed(
    _ status: OMRONSDKStatus,
    operationId: String,
    category: Int,
    binding: Bool
  ) {
    emit("error", operationId: operationId, category: category, payload: statusPayload(status))
    if binding {
      finishBinding(operationId)
    } else if activeSync?.operationId == operationId {
      failSyncItem(status)
    }
  }

  private func finishBinding(_ operationId: String) {
    guard activeBindingOperation == operationId else { return }
    bindingTimeoutWorkItem?.cancel()
    bindingTimeoutWorkItem = nil
    emit("operationCompleted", operationId: operationId)
    activeBindingOperation = nil
    pendingBodyFatIndex = nil
  }

  private func cacheDevice(_ device: NativeDevice) -> [String: Any?] {
    devices[device.token] = device
    return device.map
  }

  private func cacheDevice(_ device: OMRONBleDevice, peripheral: CBPeripheral?) -> [String: Any?] {
    return cacheDevice(makeDevice(
      category: device.deviceCategory,
      deviceType: device.deviceType,
      name: device.localName,
      serialNumber: device.serialNum,
      identifier: device.serialNum,
      userIndex: device.userIndex,
      peripheral: peripheral
    ))
  }

  private func makeDevice(
    category: OMRONDeviceCategory,
    deviceType: String,
    name: String,
    serialNumber: String,
    identifier: String,
    userIndex: String?,
    peripheral: CBPeripheral?
  ) -> NativeDevice {
    let bleDevice = OMRONBleDevice(name, deviceType: deviceType, deviceCategory: category)
    bleDevice.serialNum = serialNumber
    bleDevice.userIndex = userIndex ?? ""
    let token = "\(deviceType)|\(identifier)|\(serialNumber)"
    return NativeDevice(
      token: token,
      category: category.rawValue,
      deviceType: deviceType,
      name: name,
      identifier: identifier,
      serialNumber: serialNumber,
      userIndex: userIndex,
      bleDevice: bleDevice,
      peripheral: peripheral
    )
  }

  private func nativeDevice(_ request: DeviceRequest) -> NativeDevice? {
    if let token = request.token, let device = devices[token] {
      return device
    }
    return nil
  }

  private func deviceRequest(_ map: [String: Any]) throws -> DeviceRequest {
    let category = try requiredInt(map, "category")
    guard [1, 2, 4, 5].contains(category) else {
      throw PluginError("invalid_category", "A concrete device category is required.")
    }
    return DeviceRequest(
      category: category,
      deviceType: try requiredString(map, "deviceType"),
      name: optionalString(map, "name") ?? "",
      identifier: optionalString(map, "identifier") ?? "",
      serialNumber: optionalString(map, "serialNumber") ?? optionalString(map, "identifier") ?? "",
      token: optionalString(map, "token"),
      userIndex: optionalString(map, "userIndex")
    )
  }

  private func bodyProfile(_ value: Any?) throws -> BodyProfile? {
    guard let value else { return nil }
    // A null Dart value can arrive through StandardMessageCodec as NSNull.
    // Treat it as an omitted optional profile, not as a map to decode.
    if value is NSNull { return nil }
    let map = try mapValue(value)
    let birthday = try requiredString(map, "birthday")
    guard let height = map["heightCentimeters"] as? NSNumber else {
      throw PluginError("invalid_arguments", "heightCentimeters is required.")
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    guard let date = formatter.date(from: birthday) else {
      throw PluginError("invalid_arguments", "birthday must use yyyy-MM-dd.")
    }
    return BodyProfile(
      birthday: date,
      heightCentimeters: height.doubleValue,
      isMale: (map["isMale"] as? Bool) ?? false
    )
  }

  private func requiredBodyProfile(_ profile: BodyProfile?) throws -> BodyProfile {
    guard let profile else {
      throw PluginError("missing_body_profile", "Body-fat operations require birthday, height, and sex.")
    }
    return profile
  }

  private func deviceInfoMap(_ info: OMRONDeviceInfo?) -> [String: Any?] {
    guard let info else { return [:] }
    return [
      "modelName": info.modelName,
      "serialNumber": info.serialNumber,
      "hardwareVersion": info.hardwareVersion,
      "softwareVersion": info.softwareVersion,
      "firmwareVersion": info.firmwareVersion,
      "batteryLevel": info.batteryLevel,
      "powerSupplyMode": info.powerSupplyMode,
      "manufacturerName": info.manufacturerName,
      "modelNumber": info.modelNumber,
      "systemId": info.systemID,
    ]
  }

  private func bpData(_ values: [OMRONBPObject]) -> [Any] {
    values.map {
      [
        "systolic": $0.sbp,
        "diastolic": $0.dbp,
        "pulse": $0.pulse,
        "irregularHeartbeat": $0.ihb_flg,
        "bodyMovement": $0.bm_flg,
        "cuffWrap": $0.cws_flg,
        "measureUser": $0.measureUser,
        "afibMode": $0.afMode,
        "afib": $0.af_flg,
        "measuredAt": $0.measure_at,
        "deviceType": $0.device_type,
      ]
    }
  }

  private func bgData(_ values: [OMRONBGObject]) -> [Any] {
    values.map {
      [
        "sequenceNumber": $0.sequenceNumber,
        "measuredAt": $0.measureDate,
        "unit": $0.measureUnit,
        "measureType": $0.measureType,
        "value": $0.measureValue,
        "measureTypeDescription": $0.measureTypeDsc,
        "meal": $0.meal,
        "deviceType": $0.device_type,
      ]
    }
  }

  private func bodyFatData(_ values: [OMRONBFObject]) -> [Any] {
    values.map {
      [
        "bmi": $0.bmi,
        "basalMetabolism": $0.basal_metabolism,
        "bodyAge": $0.body_age,
        "bodyFatPercentage": $0.fat_rate,
        "weight": $0.weight,
        "userIndex": $0.userIndex,
        "visceralFat": $0.visceral_fat,
        "skeletalMuscle": $0.skeletal_muscles_rate,
        "measuredAt": $0.measure_at,
        "deviceType": $0.device_type,
        "height": $0.height,
        "birthday": $0.birthday,
        "gender": $0.gender,
      ]
    }
  }

  private func bloodOxygenData(_ values: [OMRONBOObject]) -> [Any] {
    values.map {
      [
        "oxygen": $0.spo,
        "pulse": $0.pulse,
        "measuredAt": $0.measure_at,
        "deviceType": $0.device_type,
      ]
    }
  }

  private func statusPayload(_ status: OMRONSDKStatus) -> [String: Any] {
    ["code": status.rawValue, "message": "OMRON SDK status \(status.rawValue)"]
  }

  private func emit(
    _ type: String,
    operationId: String? = nil,
    category: Int? = nil,
    payload: [String: Any?] = [:]
  ) {
    var event: [String: Any?] = ["type": type, "payload": payload]
    event["operationId"] = operationId
    event["category"] = category
    DispatchQueue.main.async { [weak self] in
      self?.eventSink?(event)
    }
  }

  private func arguments(_ call: FlutterMethodCall) -> [String: Any] {
    (call.arguments as? [String: Any]) ?? [:]
  }

  private func mapValue(_ value: Any) throws -> [String: Any] {
    if let value = value as? [String: Any] {
      return value
    }

    // Flutter's iOS StandardMessageCodec may bridge nested Dart maps as
    // NSDictionary or [AnyHashable: Any] instead of [String: Any]. Normalize
    // both forms before parsing device/body-profile arguments.
    if let value = value as? [AnyHashable: Any] {
      return try normalizeMap(value)
    }

    if let value = value as? NSDictionary {
      var bridged: [AnyHashable: Any] = [:]
      for (key, item) in value {
        guard let key = key as? AnyHashable else {
          throw PluginError("invalid_arguments", "Map keys must be hashable.")
        }
        bridged[key] = item
      }
      return try normalizeMap(bridged)
    }

    throw PluginError("invalid_arguments", "Expected a map.")
  }

  private func normalizeMap(_ value: [AnyHashable: Any]) throws -> [String: Any] {
    var result: [String: Any] = [:]
    for (key, item) in value {
      guard let key = key as? String else {
        throw PluginError("invalid_arguments", "Map keys must be strings.")
      }
      result[key] = item
    }
    return result
  }

  private func requiredMap(_ arguments: [String: Any], _ key: String) throws -> [String: Any] {
    guard let value = arguments[key] else {
      throw PluginError("invalid_arguments", "\(key) is required.")
    }
    return try mapValue(value)
  }

  private func requiredList(_ arguments: [String: Any], _ key: String) throws -> [Any] {
    if let values = arguments[key] as? [Any] {
      return values
    }
    if let values = arguments[key] as? NSArray {
      return values.map { $0 }
    }
    throw PluginError("invalid_arguments", "\(key) is required.")
  }

  private func requiredString(_ arguments: [String: Any], _ key: String) throws -> String {
    guard let value = optionalString(arguments, key), !value.isEmpty else {
      throw PluginError("invalid_arguments", "\(key) is required.")
    }
    return value
  }

  private func optionalString(_ arguments: [String: Any], _ key: String) -> String? {
    arguments[key] as? String
  }

  private func requiredInt(_ arguments: [String: Any], _ key: String) throws -> Int {
    guard let value = arguments[key] as? NSNumber else {
      throw PluginError("invalid_arguments", "\(key) is required.")
    }
    return value.intValue
  }

  private func category(_ arguments: [String: Any]) throws -> OMRONDeviceCategory {
    let value = try requiredInt(arguments, "category")
    guard let category = OMRONDeviceCategory(rawValue: value) else {
      throw PluginError("invalid_category", "Unsupported device category.")
    }
    return category
  }

  private func timeout(_ arguments: [String: Any]) -> Int {
    guard let timeout = arguments["timeoutSeconds"] as? NSNumber else {
      return Self.defaultTimeoutSeconds
    }
    return max(1, timeout.intValue)
  }

  private func requireRegistered() throws {
    if !library.isRegistered() {
      throw PluginError("not_registered", "Call register before using OMRON devices.")
    }
  }

  private struct DeviceRequest {
    let category: Int
    let deviceType: String
    let name: String
    let identifier: String
    let serialNumber: String
    let token: String?
    let userIndex: String?

    var map: [String: Any?] {
      [
        "category": category,
        "deviceType": deviceType,
        "name": name,
        "identifier": identifier,
        "serialNumber": serialNumber,
        "token": token,
        "userIndex": userIndex,
      ]
    }
  }

  private final class NativeDevice {
    let token: String
    let category: Int
    let deviceType: String
    let name: String
    let identifier: String
    let serialNumber: String
    let userIndex: String?
    let bleDevice: OMRONBleDevice
    let peripheral: CBPeripheral?

    init(
      token: String,
      category: Int,
      deviceType: String,
      name: String,
      identifier: String,
      serialNumber: String,
      userIndex: String?,
      bleDevice: OMRONBleDevice,
      peripheral: CBPeripheral?
    ) {
      self.token = token
      self.category = category
      self.deviceType = deviceType
      self.name = name
      self.identifier = identifier
      self.serialNumber = serialNumber
      self.userIndex = userIndex
      self.bleDevice = bleDevice
      self.peripheral = peripheral
    }

    var map: [String: Any?] {
      [
        "category": category,
        "deviceType": deviceType,
        "name": name,
        "identifier": identifier,
        "serialNumber": serialNumber,
        "token": token,
        "userIndex": userIndex,
      ]
    }
  }

  private struct BodyProfile {
    let birthday: Date
    let heightCentimeters: Double
    let isMale: Bool
  }

  private final class SyncSession {
    let operationId: String
    var devices: [DeviceRequest]
    let profile: BodyProfile?
    let timeoutSeconds: Int

    init(operationId: String, devices: [DeviceRequest], profile: BodyProfile?, timeoutSeconds: Int) {
      self.operationId = operationId
      self.devices = devices
      self.profile = profile
      self.timeoutSeconds = timeoutSeconds
    }
  }

  private struct PluginError: Error {
    let code: String
    let message: String

    init(_ code: String, _ message: String) {
      self.code = code
      self.message = message
    }
  }
}
