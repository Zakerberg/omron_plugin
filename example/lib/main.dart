import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:omron_plugin/omron_plugin.dart';

void main() => runApp(const OmronExampleApp());

class OmronExampleApp extends StatelessWidget {
  const OmronExampleApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff43a795)),
      useMaterial3: true,
    ),
    home: const OmronTestPage(),
  );
}

class OmronTestPage extends StatefulWidget {
  const OmronTestPage({super.key});
  @override
  State<OmronTestPage> createState() => _OmronTestPageState();
}

class _OmronTestPageState extends State<OmronTestPage> {
  final plugin = OmronPlugin();
  StreamSubscription<OmronEvent>? _events;
  OmronDeviceCategory _category = OmronDeviceCategory.bloodPressure;
  final List<OmronDevice> _foundDevices = [];
  OmronDevice? _boundDevice;
  final List<Map<String, Object?>> _measurements = [];
  List<String> _supportedTypes = const [];
  String _status = '尚未注册';
  String _lastEvent = '请先注册 SDK，然后开始扫描。';
  bool _busy = false;

  // 仅用于本地 example 硬件联调；正式应用请改回安全运行时配置。
  static const _androidAppKey = '4c450823298949da9326e19c5892b0fd';
  static const _androidAppSecret =
      '8990e925c9acf3f6959a8ace276b570b0722ba8e15051338a7b96e1bc7ac0ebc';
  static const _iosAppKey = 'com.ynzykj.nuoxinan.dev';
  static const _iosAppSecret =
      '4b86a4ea1d29d49303128f16cb88ab749e8d95ca6ee08b5ee1195dbc5b594470';
  static const _license = String.fromEnvironment('OMRON_LICENSE');

  // 体脂仪绑定时由 OMRON SDK 要求提供这些资料；联调默认使用测试资料。
  static final _bodyProfile = OmronBodyProfile(
    birthday: DateTime(1990, 1, 1),
    heightCentimeters: 170,
    isMale: true,
  );

  String get _appKey =>
      defaultTargetPlatform == TargetPlatform.iOS ? _iosAppKey : _androidAppKey;

  String get _appSecret => defaultTargetPlatform == TargetPlatform.iOS
      ? _iosAppSecret
      : _androidAppSecret;

  @override
  void initState() {
    super.initState();
    // 必须在扫描、绑定、同步之前订阅，否则会错过异步事件。
    _events = plugin.events.listen(_onEvent);
  }

  @override
  void dispose() {
    _events?.cancel();
    super.dispose();
  }

  void _onEvent(OmronEvent event) {
    if (!mounted) return;
    setState(() {
      _lastEvent = '${event.type}: ${jsonEncode(event.payload)}';
      if (event.type == 'deviceDiscovered' && event.device != null) {
        final device = event.device!;
        if (!_foundDevices.any(
          (item) => item.toMap().toString() == device.toMap().toString(),
        )) {
          _foundDevices.add(device);
        }
      }
      if (event.type == 'deviceBound' && event.device != null) {
        _boundDevice = event.device;
        _busy = false;
        _status = '已绑定';
      }
      if (event.type == 'bodyFatUserIndexRequested') {
        _status = '正在绑定体脂仪用户 1';
        // 示例页默认选择体脂仪的用户 1；正式产品建议改成用户选择 UI。
        unawaited(
          plugin.completeBodyFatBinding(1).catchError((error) {
            _showError('$error');
          }),
        );
      }
      if (event.type == 'measurementData') {
        final data = event.payload['data'];
        if (data is List) {
          for (final item in data) {
            if (item is Map) _measurements.add(Map<String, Object?>.from(item));
          }
        } else if (data is Map) {
          _measurements.add(Map<String, Object?>.from(data));
        }
      }
      if (event.type == 'error' || event.type == 'registrationFailed') {
        _busy = false;
        _status = '发生错误';
      }
      if (event.type == 'operationCompleted') _busy = false;
    });
  }

  Future<void> _register() async {
    if (_appKey.isEmpty || _appSecret.isEmpty) {
      _showError('请使用 --dart-define 传入 OMRON_APP_KEY 和 OMRON_APP_SECRET。');
      return;
    }
    try {
      setState(() => _busy = true);
      final result = await plugin.register(
        OmronRegistrationConfig(
          appKey: _appKey,
          appSecret: _appSecret,
          license: _license.isEmpty ? null : _license,
          thirdUserId: 'example-test-user',
        ),
      );
      if (!result.registered) {
        _showError('OMRON 注册失败，状态码: ${result.status}');
        return;
      }
      final types = await plugin.getDeviceTypes(_category);
      if (!mounted) return;
      setState(() {
        _supportedTypes = types;
        _status = result.registered ? '注册成功' : '注册失败(${result.status})';
        _lastEvent = 'SDK registration status: ${result.status}';
        _busy = false;
      });
    } on PlatformException catch (error) {
      _showError('${error.code}: ${error.message}');
    } catch (error) {
      _showError('$error');
    }
  }

  Future<void> _scan() async {
    try {
      setState(() {
        _busy = true;
        _foundDevices.clear();
        _status = '正在搜索设备';
      });
      // iOS 血糖仪绑定必须使用普通扫描，以保留 SDK 回调里的 CBPeripheral。
      // 绑定扫描只返回设备信息，后续 bindBgDevice 会拿不到外设对象。
      if (defaultTargetPlatform == TargetPlatform.iOS &&
          _category == OmronDeviceCategory.bloodGlucose) {
        if (_supportedTypes.isEmpty) {
          throw StateError('请先注册 SDK 并获取血糖仪支持型号。');
        }
        await plugin.startDeviceScan(
          category: _category,
          deviceType: _supportedTypes.first,
          timeout: const Duration(seconds: 60),
        );
      } else {
        await plugin.startBindingScan(
          category: _category,
          timeout: const Duration(seconds: 60),
        );
      }
    } on PlatformException catch (error) {
      _showError('${error.code}: ${error.message}');
    }
  }

  Future<void> _bind(OmronDevice device) async {
    try {
      // 结束发现扫描后再进入绑定连接，避免 OMRON iOS SDK 的全局蓝牙流程重入。
      await plugin.stopScan();
      setState(() {
        _busy = true;
        _status = '正在绑定 ${device.name}';
      });
      await plugin.bind(
        device: device,
        bodyProfile: _category == OmronDeviceCategory.bodyFat
            ? _bodyProfile
            : null,
      );
    } on PlatformException catch (error) {
      _showError('${error.code}: ${error.message}');
    }
  }

  Future<void> _sync() async {
    final device = _boundDevice;
    if (device == null) {
      _showError('请先绑定设备。');
      return;
    }
    try {
      setState(() {
        _busy = true;
        _status = '正在同步历史测量数据';
      });
      await plugin.syncDevices(
        devices: [device],
        bodyProfile: _category == OmronDeviceCategory.bodyFat
            ? _bodyProfile
            : null,
      );
    } on PlatformException catch (error) {
      _showError('${error.code}: ${error.message}');
    }
  }

  Future<void> _stop() async {
    await plugin.stopScan();
    await plugin.stopConnection(_category);
    if (mounted) {
      setState(() {
        _busy = false;
        _status = '已停止';
      });
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = '错误';
      _lastEvent = message;
    });
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('欧姆龙设备测试'), centerTitle: true),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        _header(),
        const SizedBox(height: 12),
        _categoryCard(),
        const SizedBox(height: 12),
        _actionCard(),
        const SizedBox(height: 12),
        _devicesCard(),
        const SizedBox(height: 12),
        _measurementsCard(),
        const SizedBox(height: 12),
        _logCard(),
      ],
    ),
  );

  Widget _header() => Card(
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          const CircleAvatar(
            radius: 28,
            backgroundColor: Color(0xffdff5ef),
            child: Icon(
              Icons.monitor_heart,
              size: 32,
              color: Color(0xff279b87),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'OMRON BLE SDK',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 5),
                Text(
                  _status,
                  style: TextStyle(
                    color: _status == '已绑定' ? Colors.green : Colors.black54,
                  ),
                ),
              ],
            ),
          ),
          if (_busy)
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
        ],
      ),
    ),
  );

  Widget _categoryCard() => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('设备类型', style: TextStyle(fontWeight: FontWeight.bold)),
          DropdownButton<OmronDeviceCategory>(
            isExpanded: true,
            value: _category,
            items: const [
              DropdownMenuItem(
                value: OmronDeviceCategory.bloodPressure,
                child: Text('血压计'),
              ),
              DropdownMenuItem(
                value: OmronDeviceCategory.bloodGlucose,
                child: Text('血糖仪'),
              ),
              DropdownMenuItem(
                value: OmronDeviceCategory.bodyFat,
                child: Text('体脂仪（HBF-219T / HBF-229T）'),
              ),
              DropdownMenuItem(
                value: OmronDeviceCategory.bloodOxygen,
                child: Text('血氧仪（HPO-201T）'),
              ),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value != null) {
                      setState(() {
                        _category = value;
                        _supportedTypes = const [];
                      });
                    }
                  },
          ),
          if (_supportedTypes.isNotEmpty)
            Text(
              'SDK 支持型号：${_supportedTypes.join(', ')}',
              style: const TextStyle(color: Colors.black54),
            ),
        ],
      ),
    ),
  );

  Widget _actionCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _busy ? null : _register,
              icon: const Icon(Icons.key),
              label: const Text('1. 注册 SDK / 检查支持型号'),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _busy ? null : _scan,
              icon: const Icon(Icons.bluetooth_searching),
              label: const Text('2. 搜索并绑定设备'),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? _stop : null,
                  icon: const Icon(Icons.stop),
                  label: const Text('停止'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _boundDevice == null || _busy ? null : _sync,
                  icon: const Icon(Icons.sync),
                  label: const Text('同步数据'),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _devicesCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('发现的设备', style: TextStyle(fontWeight: FontWeight.bold)),
          if (_foundDevices.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text('暂无设备。请让设备进入蓝牙通信状态后再搜索。'),
            ),
          ..._foundDevices.map(
            (device) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const CircleAvatar(child: Icon(Icons.monitor_heart)),
              title: Text(
                device.name.isEmpty ? device.deviceType : device.name,
              ),
              subtitle: Text(
                '型号: ${device.deviceType}\n序列号: ${device.serialNumber ?? '-'}',
              ),
              trailing: FilledButton(
                onPressed: _busy ? null : () => _bind(device),
                child: const Text('绑定'),
              ),
            ),
          ),
          if (_boundDevice != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.check_circle, color: Colors.green),
              title: Text('已绑定：${_boundDevice!.name}'),
              subtitle: Text(_boundDevice!.toMap().toString()),
            ),
        ],
      ),
    ),
  );

  Widget _measurementsCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('测量数据', style: TextStyle(fontWeight: FontWeight.bold)),
              Text(
                '${_measurements.length} 条',
                style: const TextStyle(color: Colors.teal),
              ),
            ],
          ),
          if (_measurements.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text('暂无数据。绑定后先用仪器测量，再点击“同步数据”。'),
            ),
          ..._measurements.reversed.map(
            (item) => Padding(
              padding: const EdgeInsets.only(top: 10),
              child: SelectableText(
                const JsonEncoder.withIndent('  ').convert(item),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _logCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('最近事件', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          SelectableText(_lastEvent, style: const TextStyle(fontSize: 12)),
        ],
      ),
    ),
  );
}
