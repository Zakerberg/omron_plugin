package com.ynzy.omron_plugin

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.omron.lib.BleScanDevice
import com.omron.lib.BleScanDeviceCallback
import com.omron.lib.IdentifierCallback
import com.omron.lib.MonitorStatusBlock
import com.omron.lib.OMRONLib
import com.omron.lib.common.OMRONBLEErrMsg
import com.omron.lib.device.DeviceInfo
import com.omron.lib.device.bf.OmronBfBleCallBack
import com.omron.lib.device.bg.OmronBgBleCallBack
import com.omron.lib.device.bo.OmronBoBleCallBack
import com.omron.lib.device.bp.OmronBpBleCallBack
import com.omron.lib.model.BPData
import com.omron.lib.model.BoData
import com.omron.lib.model.BodyfatData
import com.omron.lib.model.bg.BGData
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.ArrayDeque
import java.util.UUID

class OmronPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var applicationContext: Context
    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var sdk: OMRONLib
    private val mainHandler = Handler(Looper.getMainLooper())
    private val deviceCache = mutableMapOf<String, BleScanDevice>()
    private var eventSink: EventChannel.EventSink? = null
    private var activeScanOperation: String? = null
    private var activeBindingOperation: String? = null
    private var activeMonitoringOperation: String? = null
    private var bodyFatBindingOperation: String? = null
    private var activeSync: SyncSession? = null

    private val statusBlock = MonitorStatusBlock { status ->
        emit(
            type = "sdkStatus",
            payload = mapOf("status" to status.name),
        )
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = binding.applicationContext
        sdk = OMRONLib.init(applicationContext)
        sdk.setStatusBlock(statusBlock)
        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)
        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL)
        eventChannel.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        sdk.remStatusBlock(statusBlock)
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "register" -> register(arguments(call), result)
                "getDeviceTypes" -> {
                    requireRegistered()
                    val category = category(arguments(call))
                    result.success(sdk.getDeviceTypeList(category))
                }
                "scanDevices" -> scanDevices(arguments(call), result, false)
                "scanForBinding" -> scanDevices(arguments(call), result, true)
                "stopScan" -> {
                    sdk.stopScan()
                    completeScan()
                    result.success(null)
                }
                "bindDevice" -> bindDevice(arguments(call), result)
                "completeBodyFatBinding" -> completeBodyFatBinding(arguments(call), result)
                "syncDevices" -> syncDevices(arguments(call), result)
                "startMonitoring" -> startMonitoring(arguments(call), result)
                "stopMonitoring" -> {
                    stopMonitoring()
                    result.success(null)
                }
                "stopConnection" -> {
                    stopConnection(category(arguments(call)))
                    result.success(null)
                }
                "clearRegistration" -> {
                    sdk.cleanRegistration()
                    result.success(null)
                }
                "getDeviceFingerprint" -> result.error(
                    "unsupported",
                    "The Android OMRON SDK does not expose a documented device-fingerprint API.",
                    null,
                )
                "deleteOfflineDevice" -> result.error(
                    "unsupported",
                    "The Android OMRON SDK does not expose offline-device deletion.",
                    null,
                )
                "getStatus" -> result.success(
                    mapOf(
                        "registered" to sdk.isRegistered,
                        "bluetoothEnabled" to sdk.isBluetoothOn,
                        "monitoring" to sdk.isMonitoring,
                        "syncing" to (activeSync != null),
                    ),
                )
                "getCapabilities" -> result.success(
                    mapOf(
                        "deleteOfflineDevice" to false,
                        "deviceFingerprint" to false,
                        "synchronizingState" to false,
                        "bodyFatUserIndex" to true,
                    ),
                )
                else -> result.notImplemented()
            }
        } catch (error: PluginError) {
            result.error(error.code, error.message, null)
        } catch (error: IllegalArgumentException) {
            result.error("invalid_arguments", error.message, null)
        } catch (error: Exception) {
            result.error("sdk_error", error.message, null)
        }
    }

    private fun register(arguments: Map<String, Any?>, result: MethodChannel.Result) {
        val appKey = requiredString(arguments, "appKey")
        val appSecret = requiredString(arguments, "appSecret")
        val license = optionalString(arguments, "license") ?: ""
        val thirdUserId = optionalString(arguments, "thirdUserId") ?: ""
        sdk.requestIdentifier(
            appKey,
            appSecret,
            applicationContext.packageName,
            license,
            thirdUserId,
            object : IdentifierCallback {
                override fun onSuccess() {
                    result.success(mapOf("registered" to true, "status" to 1))
                }

                override fun onFail(error: OMRONBLEErrMsg) {
                    result.success(mapOf("registered" to false, "status" to error.errCode))
                    emit("registrationFailed", payload = errorPayload(error))
                }
            },
        )
    }

    private fun scanDevices(
        arguments: Map<String, Any?>,
        result: MethodChannel.Result,
        bindingScan: Boolean,
    ) {
        requireRegistered()
        if (activeScanOperation != null || activeSync != null) {
            throw PluginError("busy", "A device scan is already active.")
        }
        val operationId = newOperationId()
        val category = category(arguments)
        val timeoutSeconds = timeout(arguments)
        activeScanOperation = operationId
        val callback = object : BleScanDeviceCallback {
            override fun onBleScanFailure(error: OMRONBLEErrMsg) {
                emit("error", operationId, category, errorPayload(error))
                completeScan()
            }

            override fun onBleScan(device: BleScanDevice, rssi: Int, scanRecord: ByteArray?) {
                val mappedDevice = cacheDevice(device)
                emit(
                    "deviceDiscovered",
                    operationId,
                    category,
                    mapOf("device" to mappedDevice, "rssi" to rssi),
                )
            }

            override fun onCycleEnd() {
                emit("operationCompleted", operationId, category)
                completeScan()
            }
        }
        if (bindingScan) {
            sdk.startBindScan(category, timeoutSeconds, callback)
        } else {
            sdk.startScan(category, timeoutSeconds, optionalString(arguments, "deviceType") ?: "", callback)
        }
        emit("operationStarted", operationId, category)
        result.success(operationId)
    }

    private fun completeScan() {
        activeScanOperation = null
    }

    private fun bindDevice(arguments: Map<String, Any?>, result: MethodChannel.Result) {
        requireRegistered()
        if (activeBindingOperation != null || activeSync != null) {
            throw PluginError("busy", "Another device operation is active.")
        }
        val request = deviceRequest(requiredMap(arguments, "device"))
        val operationId = newOperationId()
        val profile = profile(arguments["bodyProfile"])
        activeBindingOperation = operationId
        when (request.category) {
            CATEGORY_BLOOD_PRESSURE -> sdk.bindBpDevice(
                request.deviceType,
                bpCallback(operationId, request.category, true),
                request.identifier,
            )
            CATEGORY_BLOOD_GLUCOSE -> {
                val device = cachedDevice(request)
                    ?: throw PluginError("missing_device_session", "Blood glucose binding requires a device returned by the current scan.")
                sdk.bindBgDevice(request.deviceType, device.bleDevice, bgCallback(operationId, request.category, true))
            }
            CATEGORY_BODY_FAT -> {
                val bodyProfile = profile ?: throw PluginError("missing_body_profile", "Body-fat operations require birthday, height, and sex.")
                bodyFatBindingOperation = operationId
                sdk.bindBfDevice(
                    request.deviceType,
                    bfCallback(operationId, request.category, true),
                    bodyProfile.birthday,
                    bodyProfile.gender,
                    bodyProfile.height,
                )
            }
            CATEGORY_BLOOD_OXYGEN -> sdk.bindBoDevice(
                request.deviceType,
                boCallback(operationId, request.category, true),
            )
            else -> throw PluginError("invalid_category", "Binding requires one concrete device category.")
        }
        emit("operationStarted", operationId, request.category)
        result.success(operationId)
    }

    private fun completeBodyFatBinding(arguments: Map<String, Any?>, result: MethodChannel.Result) {
        if (bodyFatBindingOperation == null) {
            throw PluginError("no_pending_body_fat_binding", "There is no body-fat user index request.")
        }
        val userIndex = requiredInt(arguments, "userIndex")
        sdk.bindBfUserIndex(userIndex)
        bodyFatBindingOperation = null
        result.success(null)
    }

    private fun syncDevices(arguments: Map<String, Any?>, result: MethodChannel.Result) {
        requireRegistered()
        if (activeScanOperation != null || activeBindingOperation != null || activeSync != null) {
            throw PluginError("busy", "Another device operation is active.")
        }
        val devices = requiredList(arguments, "devices").map { deviceRequest(mapValue(it)) }
        if (devices.isEmpty()) {
            throw PluginError("invalid_arguments", "devices must not be empty.")
        }
        val operationId = newOperationId()
        activeSync = SyncSession(
            operationId = operationId,
            devices = ArrayDeque(devices),
            timeoutSeconds = timeout(arguments),
            profile = profile(arguments["bodyProfile"]),
        )
        emit("operationStarted", operationId)
        startNextSync()
        result.success(operationId)
    }

    private fun startNextSync() {
        val sync = activeSync ?: return
        val request = sync.devices.firstOrNull()
        if (request == null) {
            emit("operationCompleted", sync.operationId)
            activeSync = null
            return
        }
        val target = cachedDevice(request) ?: BleScanDevice(
            request.deviceType,
            request.name,
            request.identifier,
        )
        sdk.startSyncScan(listOf(target), sync.timeoutSeconds, object : BleScanDeviceCallback {
            override fun onBleScanFailure(error: OMRONBLEErrMsg) {
                failSyncItem(error)
            }

            override fun onBleScan(device: BleScanDevice, rssi: Int, scanRecord: ByteArray?) {
                sdk.stopSyncScan()
                cacheDevice(device)
                emit(
                    "syncDeviceFound",
                    sync.operationId,
                    request.category,
                    mapOf("device" to deviceMap(device)),
                )
                readSyncedDevice(sync, request, device)
            }

            override fun onCycleEnd() {
                failSyncItem(OMRONBLEErrMsg.OMRON_SDK_NoDevice)
            }
        })
    }

    private fun readSyncedDevice(sync: SyncSession, request: DeviceRequest, device: BleScanDevice) {
        when (request.category) {
            CATEGORY_BLOOD_PRESSURE -> sdk.getBpDeviceData(
                device.deviceType,
                device.name,
                device.address,
                bpCallback(sync.operationId, request.category, false),
            )
            CATEGORY_BLOOD_GLUCOSE -> sdk.getBgDeviceData(
                device.deviceType,
                device.bleDevice,
                bgCallback(sync.operationId, request.category, false),
            )
            CATEGORY_BODY_FAT -> {
                val profile = sync.profile ?: throw PluginError("missing_body_profile", "Body-fat operations require birthday, height, and sex.")
                sdk.getBfDeviceData(
                    device.deviceType,
                    device.address,
                    bfCallback(sync.operationId, request.category, false),
                    request.userIndex?.toIntOrNull() ?: 1,
                    profile.birthday,
                    profile.gender,
                    profile.height,
                    device.name,
                )
            }
            CATEGORY_BLOOD_OXYGEN -> sdk.getBoDeviceData(
                device.deviceType,
                device.name,
                device.address,
                boCallback(sync.operationId, request.category, false),
            )
            else -> throw PluginError("invalid_category", "Synchronization requires one concrete device category.")
        }
    }

    private fun completeSyncItem() {
        val sync = activeSync ?: return
        if (sync.devices.isNotEmpty()) {
            sync.devices.removeFirst()
        }
        startNextSync()
    }

    private fun failSyncItem(error: OMRONBLEErrMsg) {
        val sync = activeSync ?: return
        val request = sync.devices.firstOrNull()
        emit("error", sync.operationId, request?.category, errorPayload(error))
        if (sync.devices.isNotEmpty()) {
            sync.devices.removeFirst()
        }
        startNextSync()
    }

    private fun startMonitoring(arguments: Map<String, Any?>, result: MethodChannel.Result) {
        requireRegistered()
        if (activeMonitoringOperation != null) {
            throw PluginError("busy", "Monitoring is already active.")
        }
        val requests = requiredList(arguments, "devices").map { deviceRequest(mapValue(it)) }
        val category = requests.firstOrNull()?.category
            ?: throw PluginError("invalid_arguments", "devices must not be empty.")
        if (requests.any { it.category != category }) {
            throw PluginError("invalid_arguments", "Monitoring devices must have the same category.")
        }
        val devices = requests.map { request ->
            cachedDevice(request) ?: BleScanDevice(request.deviceType, request.name, request.identifier)
        }
        val operationId = newOperationId()
        activeMonitoringOperation = operationId
        when (category) {
            CATEGORY_BLOOD_PRESSURE -> sdk.startBpMonitoring(devices, bpCallback(operationId, category, false))
            CATEGORY_BLOOD_GLUCOSE -> sdk.startBgMonitoring(devices, bgCallback(operationId, category, false))
            CATEGORY_BODY_FAT -> {
                val profile = profile(arguments["bodyProfile"])
                    ?: throw PluginError("missing_body_profile", "Body-fat operations require birthday, height, and sex.")
                sdk.startBfMonitoring(devices, bfCallback(operationId, category, false), profile.birthday, profile.gender, profile.height)
            }
            CATEGORY_BLOOD_OXYGEN -> sdk.startBoMonitoring(devices, boCallback(operationId, category, false))
            else -> throw PluginError("invalid_category", "Monitoring requires one concrete device category.")
        }
        emit("operationStarted", operationId, category)
        result.success(operationId)
    }

    private fun stopMonitoring() {
        sdk.stopBpMonitoring()
        sdk.stopBgMonitoring()
        sdk.stopBfMonitoring()
        sdk.stopBoMonitoring()
        activeMonitoringOperation?.let { emit("operationCompleted", it) }
        activeMonitoringOperation = null
    }

    private fun stopConnection(category: Int) {
        when (category) {
            CATEGORY_BLOOD_PRESSURE -> sdk.stopBpConnect()
            CATEGORY_BLOOD_GLUCOSE -> sdk.stopBgConnect()
            CATEGORY_BODY_FAT -> sdk.stopBfConnect()
            CATEGORY_BLOOD_OXYGEN -> sdk.stopBoConnect()
            else -> throw PluginError("invalid_category", "A concrete device category is required.")
        }
    }

    private fun bpCallback(operationId: String, category: Int, binding: Boolean) = object : OmronBpBleCallBack {
        override fun onFailure(error: OMRONBLEErrMsg) {
            emit("error", operationId, category, errorPayload(error))
            finishCallbackOperation(operationId, binding)
        }

        override fun onBindComplete(
            deviceType: String,
            deviceName: String,
            address: String,
            deviceInfo: DeviceInfo,
            data: List<BPData>,
        ) {
            emit(
                "deviceBound",
                operationId,
                category,
                mapOf("device" to callbackDevice(category, deviceType, deviceName, address), "deviceInfo" to deviceInfoMap(deviceInfo), "data" to bpData(data)),
            )
            finishCallbackOperation(operationId, true)
        }

        override fun onDataReadComplete(deviceType: String, deviceName: String, address: String, data: List<BPData>) {
            emit("measurementData", operationId, category, mapOf("data" to bpData(data)))
            if (activeSync?.operationId == operationId) completeSyncItem()
        }
    }

    private fun bgCallback(operationId: String, category: Int, binding: Boolean) = object : OmronBgBleCallBack {
        override fun onFailure(error: OMRONBLEErrMsg) {
            emit("error", operationId, category, errorPayload(error))
            finishCallbackOperation(operationId, binding)
        }

        override fun onBindComplete(deviceType: String, deviceName: String, address: String, data: List<BGData>) {
            emit(
                "deviceBound",
                operationId,
                category,
                mapOf("device" to callbackDevice(category, deviceType, deviceName, address), "data" to bgData(data)),
            )
            finishCallbackOperation(operationId, true)
        }

        override fun onDataReadComplete(deviceType: String, deviceName: String, address: String, data: List<BGData>) {
            emit("measurementData", operationId, category, mapOf("data" to bgData(data)))
            if (activeSync?.operationId == operationId) completeSyncItem()
        }
    }

    private fun bfCallback(operationId: String, category: Int, binding: Boolean) = object : OmronBfBleCallBack {
        override fun onFailure(error: OMRONBLEErrMsg) {
            emit("error", operationId, category, errorPayload(error))
            finishCallbackOperation(operationId, binding)
        }

        override fun onBindBodyFatComplete(
            deviceType: String,
            deviceName: String,
            userIndex: String,
            address: String,
            sex: String,
            height: String,
            birthday: String,
            deviceInfo: DeviceInfo,
            data: List<BodyfatData>,
        ) {
            emit(
                "deviceBound",
                operationId,
                category,
                mapOf(
                    "device" to callbackDevice(category, deviceType, deviceName, address, userIndex),
                    "deviceInfo" to deviceInfoMap(deviceInfo),
                    "data" to bodyFatData(data),
                    "bodyProfile" to mapOf("birthday" to birthday, "heightCentimeters" to height, "isMale" to (sex == "Male")),
                ),
            )
            finishCallbackOperation(operationId, true)
        }

        override fun onBodyFatDataReadComplete(
            deviceType: String,
            deviceName: String,
            userIndex: String,
            address: String,
            data: List<BodyfatData>,
            sex: String,
            height: String,
            birthday: String,
        ) {
            emit("measurementData", operationId, category, mapOf("data" to bodyFatData(data)))
            if (activeSync?.operationId == operationId) completeSyncItem()
        }

        override fun onScanBodyFatComplete() {
            bodyFatBindingOperation = operationId
            emit("bodyFatUserIndexRequested", operationId, category)
        }
    }

    private fun boCallback(operationId: String, category: Int, binding: Boolean) = object : OmronBoBleCallBack {
        override fun onFailure(error: OMRONBLEErrMsg) {
            emit("error", operationId, category, errorPayload(error))
            finishCallbackOperation(operationId, binding)
        }

        override fun onBoComplete(
            deviceType: String,
            deviceName: String,
            address: String,
            deviceInfo: DeviceInfo,
            data: List<BoData>,
        ) {
            emit(
                "deviceBound",
                operationId,
                category,
                mapOf("device" to callbackDevice(category, deviceType, deviceName, address), "deviceInfo" to deviceInfoMap(deviceInfo), "data" to bloodOxygenData(data)),
            )
            finishCallbackOperation(operationId, true)
        }

        override fun onBoDataReadComplete(deviceType: String, deviceName: String, address: String, data: List<BoData>) {
            emit("measurementData", operationId, category, mapOf("data" to bloodOxygenData(data)))
            if (activeSync?.operationId == operationId) completeSyncItem()
        }
    }

    private fun finishCallbackOperation(operationId: String, binding: Boolean) {
        if (binding && activeBindingOperation == operationId) {
            emit("operationCompleted", operationId)
            activeBindingOperation = null
            if (bodyFatBindingOperation == operationId) bodyFatBindingOperation = null
        }
        if (activeSync?.operationId == operationId) {
            failSyncItem(OMRONBLEErrMsg.OMRON_SDK_ConnectFail)
        }
        if (activeMonitoringOperation == operationId) {
            activeMonitoringOperation = null
        }
    }

    private fun deviceRequest(map: Map<String, Any?>): DeviceRequest {
        return DeviceRequest(
            category = category(map),
            deviceType = requiredString(map, "deviceType"),
            name = optionalString(map, "name") ?: "",
            identifier = optionalString(map, "identifier") ?: "",
            token = optionalString(map, "token"),
            userIndex = optionalString(map, "userIndex"),
        )
    }

    private fun cachedDevice(request: DeviceRequest): BleScanDevice? {
        return request.token?.let(deviceCache::get)
    }

    private fun cacheDevice(device: BleScanDevice): Map<String, Any?> {
        val token = deviceToken(device.deviceType, device.address)
        deviceCache[token] = device
        return deviceMap(device, token)
    }

    private fun callbackDevice(
        category: Int,
        deviceType: String,
        name: String,
        identifier: String,
        userIndex: String? = null,
    ): Map<String, Any?> {
        val token = deviceToken(deviceType, identifier)
        return mapOf(
            "category" to category,
            "deviceType" to deviceType,
            "name" to name,
            "identifier" to identifier,
            "serialNumber" to null,
            "userIndex" to userIndex,
            "token" to token,
        )
    }

    private fun deviceMap(device: BleScanDevice, token: String = deviceToken(device.deviceType, device.address)): Map<String, Any?> {
        return mapOf(
            "category" to device.deviceCategory,
            "deviceType" to device.deviceType,
            "name" to device.name,
            "identifier" to device.address,
            "serialNumber" to null,
            "userIndex" to device.userIndex,
            "token" to token,
        )
    }

    private fun deviceInfoMap(info: DeviceInfo): Map<String, Any?> = mapOf(
        "modelName" to info.modelName,
        "serialNumber" to info.serialNumber,
        "hardwareVersion" to info.hardwareVersion,
        "softwareVersion" to info.softwareVersion,
        "firmwareVersion" to info.firmwareVersion,
        "batteryLevel" to info.batteryLevel,
        "powerSupplyMode" to info.powerSupplyMode,
        "manufacturerName" to info.manufacturerName,
        "modelNumber" to info.modelNumber,
        "systemId" to info.systemID,
    )

    private fun bpData(data: List<BPData>): List<Map<String, Any>> = data.map {
        mapOf(
            "systolic" to it.systolic,
            "diastolic" to it.diastolic,
            "pulse" to it.pulse,
            "irregularHeartbeat" to it.arrhythmiaFlg,
            "bodyMovement" to it.bmFlg,
            "cuffWrap" to it.cwsFlg,
            "measureUser" to it.measureUser,
            "measuredAt" to it.measureTime,
            "afibMode" to it.afibMode,
            "afib" to it.afibFlg,
        )
    }

    private fun bgData(data: List<BGData>): List<Map<String, Any?>> = data.map {
        mapOf(
            "sequenceNumber" to it.sequenceNumber,
            "measuredAt" to it.time?.timeInMillis,
            "value" to it.glucoseConcentration,
            "unit" to it.unit?.description,
            "meal" to it.meal?.description,
        )
    }

    private fun bodyFatData(data: List<BodyfatData>): List<Map<String, String>> = data.map {
        mapOf(
            "measuredAt" to it.getmMeasureTime(),
            "weight" to it.getmWeight(),
            "bodyFatPercentage" to it.getmPercentage(),
            "skeletalMuscle" to it.getmSkeletal(),
            "basalMetabolism" to it.getmBasal(),
            "bmi" to it.getmBmi(),
            "bodyAge" to it.getmAge(),
            "visceralFat" to it.getmVisceral(),
        )
    }

    private fun bloodOxygenData(data: List<BoData>): List<Map<String, String>> = data.map {
        mapOf("oxygen" to it.oxygen, "pulse" to it.pulse)
    }

    private fun errorPayload(error: OMRONBLEErrMsg): Map<String, Any> = mapOf(
        "code" to error.errCode,
        "name" to error.name,
        "message" to error.errMsg,
    )

    private fun emit(
        type: String,
        operationId: String? = null,
        category: Int? = null,
        payload: Map<String, Any?> = emptyMap(),
    ) {
        val event = mutableMapOf<String, Any?>("type" to type, "payload" to payload)
        operationId?.let { event["operationId"] = it }
        category?.let { event["category"] = it }
        mainHandler.post { eventSink?.success(event) }
    }

    private fun arguments(call: MethodCall): Map<String, Any?> = mapValue(call.arguments)

    private fun mapValue(value: Any?): Map<String, Any?> {
        val map = value as? Map<*, *> ?: return emptyMap()
        return map.entries.associate { it.key.toString() to it.value }
    }

    private fun requiredMap(arguments: Map<String, Any?>, name: String): Map<String, Any?> {
        return arguments[name]?.let(::mapValue)
            ?.takeIf { it.isNotEmpty() }
            ?: throw PluginError("invalid_arguments", "$name is required.")
    }

    private fun requiredList(arguments: Map<String, Any?>, name: String): List<Any?> {
        return arguments[name] as? List<Any?>
            ?: throw PluginError("invalid_arguments", "$name is required.")
    }

    private fun requiredString(arguments: Map<String, Any?>, name: String): String {
        return optionalString(arguments, name)
            ?.takeIf { it.isNotBlank() }
            ?: throw PluginError("invalid_arguments", "$name is required.")
    }

    private fun optionalString(arguments: Map<String, Any?>, name: String): String? = arguments[name] as? String

    private fun requiredInt(arguments: Map<String, Any?>, name: String): Int {
        return (arguments[name] as? Number)?.toInt()
            ?: throw PluginError("invalid_arguments", "$name is required.")
    }

    private fun category(arguments: Map<String, Any?>): Int = requiredInt(arguments, "category")

    private fun timeout(arguments: Map<String, Any?>): Int {
        return ((arguments["timeoutSeconds"] as? Number)?.toInt() ?: DEFAULT_SCAN_TIMEOUT_SECONDS)
            .coerceAtLeast(1)
    }

    private fun profile(value: Any?): BodyProfile? {
        if (value == null) return null
        val profile = mapValue(value)
        return BodyProfile(
            birthday = requiredString(profile, "birthday"),
            height = (profile["heightCentimeters"] as? Number)?.toDouble()?.toString()
                ?: throw PluginError("invalid_arguments", "heightCentimeters is required."),
            gender = if (profile["isMale"] == true) "Male" else "Female",
        )
    }

    private fun requireRegistered() {
        if (!sdk.isRegistered) {
            throw PluginError("not_registered", "Call register before using OMRON devices.")
        }
    }

    private fun newOperationId(): String = UUID.randomUUID().toString()

    private fun deviceToken(deviceType: String, identifier: String): String = "$deviceType|$identifier"

    private data class DeviceRequest(
        val category: Int,
        val deviceType: String,
        val name: String,
        val identifier: String,
        val token: String?,
        val userIndex: String?,
    )

    private data class BodyProfile(val birthday: String, val height: String, val gender: String)

    private data class SyncSession(
        val operationId: String,
        val devices: ArrayDeque<DeviceRequest>,
        val timeoutSeconds: Int,
        val profile: BodyProfile?,
    )

    private class PluginError(val code: String, override val message: String) : RuntimeException(message)

    private companion object {
        const val METHOD_CHANNEL = "omron_plugin/methods"
        const val EVENT_CHANNEL = "omron_plugin/events"
        const val DEFAULT_SCAN_TIMEOUT_SECONDS = 30
        const val CATEGORY_BLOOD_PRESSURE = 1
        const val CATEGORY_BLOOD_GLUCOSE = 2
        const val CATEGORY_BODY_FAT = 4
        const val CATEGORY_BLOOD_OXYGEN = 5
    }
}
