import 'dart:async';

import 'package:flutter/services.dart';

enum OmronDeviceCategory {
  all(0),
  bloodPressure(1),
  bloodGlucose(2),
  bodyFat(4),
  bloodOxygen(5);

  const OmronDeviceCategory(this.value);

  final int value;

  static OmronDeviceCategory? fromValue(Object? value) {
    final number = value is num ? value.toInt() : int.tryParse('$value');
    for (final category in values) {
      if (category.value == number) {
        return category;
      }
    }
    return null;
  }
}

class OmronRegistrationConfig {
  const OmronRegistrationConfig({
    required this.appKey,
    required this.appSecret,
    this.license,
    this.thirdUserId,
  });

  final String appKey;
  final String appSecret;
  final String? license;
  final String? thirdUserId;

  Map<String, Object?> toMap() => {
    'appKey': appKey,
    'appSecret': appSecret,
    'license': license,
    'thirdUserId': thirdUserId,
  };
}

class OmronRegistrationResult {
  const OmronRegistrationResult({
    required this.registered,
    required this.status,
  });

  factory OmronRegistrationResult.fromMap(Map<Object?, Object?> map) {
    return OmronRegistrationResult(
      registered: map['registered'] == true,
      status: (map['status'] as num?)?.toInt() ?? -1,
    );
  }

  final bool registered;
  final int status;
}

class OmronBodyProfile {
  const OmronBodyProfile({
    required this.birthday,
    required this.heightCentimeters,
    required this.isMale,
  });

  final DateTime birthday;
  final double heightCentimeters;
  final bool isMale;

  Map<String, Object> toMap() {
    final date = birthday;
    return {
      'birthday':
          '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
      'heightCentimeters': heightCentimeters,
      'isMale': isMale,
    };
  }
}

class OmronDevice {
  const OmronDevice({
    required this.category,
    required this.deviceType,
    required this.name,
    this.token,
    this.identifier,
    this.serialNumber,
    this.userIndex,
  });

  factory OmronDevice.fromMap(Map<Object?, Object?> map) {
    final category = OmronDeviceCategory.fromValue(map['category']);
    if (category == null) {
      throw ArgumentError.value(map['category'], 'category');
    }
    return OmronDevice(
      category: category,
      deviceType: map['deviceType'] as String? ?? '',
      name: map['name'] as String? ?? '',
      token: map['token'] as String?,
      identifier: map['identifier'] as String?,
      serialNumber: map['serialNumber'] as String?,
      userIndex: map['userIndex'] as String?,
    );
  }

  final OmronDeviceCategory category;
  final String deviceType;
  final String name;
  final String? token;
  final String? identifier;
  final String? serialNumber;
  final String? userIndex;

  Map<String, Object?> toMap() => {
    'category': category.value,
    'deviceType': deviceType,
    'name': name,
    'token': token,
    'identifier': identifier,
    'serialNumber': serialNumber,
    'userIndex': userIndex,
  };
}

class OmronEvent {
  const OmronEvent({
    required this.type,
    required this.payload,
    this.operationId,
    this.category,
  });

  factory OmronEvent.fromMap(Map<Object?, Object?> map) {
    final rawPayload = map['payload'];
    return OmronEvent(
      type: map['type'] as String? ?? 'unknown',
      operationId: map['operationId'] as String?,
      category: OmronDeviceCategory.fromValue(map['category']),
      payload: rawPayload is Map
          ? Map<String, Object?>.from(rawPayload)
          : const <String, Object?>{},
    );
  }

  final String type;
  final String? operationId;
  final OmronDeviceCategory? category;
  final Map<String, Object?> payload;

  OmronDevice? get device {
    final rawDevice = payload['device'];
    return rawDevice is Map
        ? OmronDevice.fromMap(Map<Object?, Object?>.from(rawDevice))
        : null;
  }
}

class OmronPlugin {
  OmronPlugin({MethodChannel? methodChannel, EventChannel? eventChannel})
    : _methodChannel = methodChannel ?? const MethodChannel(_methodChannelName),
      _eventChannel = eventChannel ?? const EventChannel(_eventChannelName);

  static const _methodChannelName = 'omron_plugin/methods';
  static const _eventChannelName = 'omron_plugin/events';

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  Stream<OmronEvent>? _events;

  Stream<OmronEvent> get events {
    return _events ??= _eventChannel.receiveBroadcastStream().map(
      (event) => OmronEvent.fromMap(Map<Object?, Object?>.from(event as Map)),
    );
  }

  Future<OmronRegistrationResult> register(
    OmronRegistrationConfig configuration,
  ) async {
    final result = await _methodChannel.invokeMapMethod<Object?, Object?>(
      'register',
      configuration.toMap(),
    );
    return OmronRegistrationResult.fromMap(result ?? const {});
  }

  Future<List<String>> getDeviceTypes(OmronDeviceCategory category) async {
    final result = await _methodChannel.invokeListMethod<String>(
      'getDeviceTypes',
      {'category': category.value},
    );
    return result ?? const [];
  }

  Future<String> startDeviceScan({
    required OmronDeviceCategory category,
    Duration timeout = const Duration(seconds: 30),
    String? deviceType,
    String? serialNumber,
  }) {
    return _startOperation('scanDevices', {
      'category': category.value,
      'timeoutSeconds': timeout.inSeconds,
      'deviceType': deviceType,
      'serialNumber': serialNumber,
    });
  }

  Future<String> startBindingScan({
    required OmronDeviceCategory category,
    Duration timeout = const Duration(seconds: 30),
  }) {
    return _startOperation('scanForBinding', {
      'category': category.value,
      'timeoutSeconds': timeout.inSeconds,
    });
  }

  Future<void> stopScan() => _methodChannel.invokeMethod<void>('stopScan');

  Future<String> bind({
    required OmronDevice device,
    OmronBodyProfile? bodyProfile,
  }) {
    final arguments = <String, Object?>{'device': device.toMap()};
    if (bodyProfile != null) {
      arguments['bodyProfile'] = bodyProfile.toMap();
    }
    return _startOperation('bindDevice', arguments);
  }

  Future<void> completeBodyFatBinding(int userIndex) {
    if (userIndex < 1) {
      throw ArgumentError.value(userIndex, 'userIndex', 'Must be positive.');
    }
    return _methodChannel.invokeMethod<void>('completeBodyFatBinding', {
      'userIndex': userIndex,
    });
  }

  Future<String> syncDevices({
    required List<OmronDevice> devices,
    OmronBodyProfile? bodyProfile,
    Duration timeout = const Duration(seconds: 30),
  }) {
    if (devices.isEmpty) {
      throw ArgumentError.value(devices, 'devices', 'Must not be empty.');
    }
    final arguments = <String, Object?>{
      'devices': devices.map((device) => device.toMap()).toList(),
      'timeoutSeconds': timeout.inSeconds,
    };
    if (bodyProfile != null) {
      arguments['bodyProfile'] = bodyProfile.toMap();
    }
    return _startOperation('syncDevices', arguments);
  }

  Future<String> startMonitoring({
    required List<OmronDevice> devices,
    OmronBodyProfile? bodyProfile,
  }) {
    if (devices.isEmpty) {
      throw ArgumentError.value(devices, 'devices', 'Must not be empty.');
    }
    final arguments = <String, Object?>{
      'devices': devices.map((device) => device.toMap()).toList(),
    };
    if (bodyProfile != null) {
      arguments['bodyProfile'] = bodyProfile.toMap();
    }
    return _startOperation('startMonitoring', arguments);
  }

  Future<void> stopMonitoring() {
    return _methodChannel.invokeMethod<void>('stopMonitoring');
  }

  Future<void> stopConnection(OmronDeviceCategory category) {
    return _methodChannel.invokeMethod<void>('stopConnection', {
      'category': category.value,
    });
  }

  Future<void> clearRegistration() {
    return _methodChannel.invokeMethod<void>('clearRegistration');
  }

  Future<String> getDeviceFingerprint() async {
    try {
      final fingerprint = await _methodChannel.invokeMethod<String>(
        'getDeviceFingerprint',
      );
      if (fingerprint == null) {
        throw StateError('The OMRON SDK did not return a device fingerprint.');
      }
      return fingerprint;
    } on PlatformException catch (error) {
      if (error.code == 'unsupported') {
        throw UnsupportedError(
          error.message ?? 'This platform does not support this operation.',
        );
      }
      rethrow;
    }
  }

  Future<void> deleteOfflineDevice(String deviceDigitalId) async {
    try {
      await _methodChannel.invokeMethod<void>('deleteOfflineDevice', {
        'deviceDigitalId': deviceDigitalId,
      });
    } on PlatformException catch (error) {
      if (error.code == 'unsupported') {
        throw UnsupportedError(
          error.message ?? 'This platform does not support this operation.',
        );
      }
      rethrow;
    }
  }

  Future<Map<String, Object?>> getStatus() async {
    final status = await _methodChannel.invokeMapMethod<Object?, Object?>(
      'getStatus',
    );
    return Map<String, Object?>.from(status ?? const {});
  }

  Future<Map<String, Object?>> getCapabilities() async {
    final capabilities = await _methodChannel.invokeMapMethod<Object?, Object?>(
      'getCapabilities',
    );
    return Map<String, Object?>.from(capabilities ?? const {});
  }

  Future<String> _startOperation(
    String method,
    Map<String, Object?> arguments,
  ) async {
    final operationId = await _methodChannel.invokeMethod<String>(
      method,
      arguments,
    );
    if (operationId == null) {
      throw StateError('$method did not return an operation identifier.');
    }
    return operationId;
  }
}
