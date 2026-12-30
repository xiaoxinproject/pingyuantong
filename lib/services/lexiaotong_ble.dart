/// 乐校通水控器蓝牙（BLE）开/关阀。
///
/// 协议依据参考开源项目 wjhwjhnb/dorm-hotwater（MIT）的协议说明，
/// Dart 独立复刻。流程：扫描匹配常用设备 → 连接 FFE0 服务 →
/// F0 取设备信息（SN/MAC）→ 08 取随机数 → 02 授权取设备挑战 →
/// 服务器 bath/handleData 签发令牌 → 06（或机型 01/93 用 46）
/// 把令牌发回设备开阀；关阀发 14。只操作用户选定的常用设备，
/// 用水按乐校通正常计费。
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import 'lexiaotong_service.dart';

typedef LexiaotongBleProgress = void Function(String stage);
typedef LexiaotongBleChooser = Future<ScanResult?> Function(
  List<ScanResult> candidates,
);

class _Frame {
  final String cmd;
  final String type;
  final String status;
  final String data;
  final String raw;
  const _Frame({
    required this.cmd,
    required this.type,
    required this.status,
    required this.data,
    required this.raw,
  });
}

class LexiaotongBle {
  static final Guid _serviceGuid = Guid('0000ffe0-0000-1000-8000-00805f9b34fb');
  static final Guid _notifyGuid = Guid('0000ffe1-0000-1000-8000-00805f9b34fb');
  static final Guid _writeGuid = Guid('0000ffe2-0000-1000-8000-00805f9b34fb');
  static final Guid _rwGuid = Guid('0000ffe3-0000-1000-8000-00805f9b34fb');

  final LexiaotongService _service;
  final Random _random = Random.secure();

  BluetoothDevice? _device;
  BluetoothCharacteristic? _writeChar;
  StreamSubscription<List<int>>? _notifySub;
  String _accHex = '';
  Completer<String>? _frameCompleter;

  LexiaotongBle(this._service);

  // ───────────── 帧编解码 ─────────────

  String _hex2(int v) =>
      (v & 0xFF).toRadixString(16).toUpperCase().padLeft(2, '0');

  int _u(int x, int t, int r) => (0xAA + (x ^ t ^ r)) & 0xFF;
  int _i(int x, int t, int r) => ((x - 0xAA) & 0xFF) ^ t ^ r;

  String _escape(String frameHex) {
    final String body = frameHex.substring(2);
    final StringBuffer out = StringBuffer('A5');
    int p = 0;
    while (p < body.length) {
      final String b = body.substring(p, p + 2);
      if (b == 'A5') {
        out.write('1BE7');
      } else if (p + 4 <= body.length && body.substring(p, p + 4) == '1BE7') {
        out.write('1B00E7');
        p += 2;
      } else {
        out.write(b);
      }
      p += 2;
    }
    return out.toString();
  }

  String _unescape(String frameHex) {
    final String body = frameHex.substring(2);
    final StringBuffer out = StringBuffer('A5');
    int p = 0;
    while (p < body.length) {
      final String g = body.substring(p, p + 2);
      if (g == '1B' && p + 4 <= body.length && body.substring(p + 2, p + 4) == 'E7') {
        out.write('A5');
        p += 2;
      } else if (g == '1B' &&
          p + 6 <= body.length &&
          body.substring(p + 2, p + 6) == '00E7') {
        out.write('1BE7');
        p += 4;
      } else {
        out.write(g);
        p += 2;
      }
    }
    return out.toString();
  }

  /// 发送帧：A5 <len> <d> <g> <c1> <c2> <c3> <data> <sum>，整体转义。
  List<int> _buildFrame(String cmd, [String dataHex = '']) {
    final int d = _random.nextInt(256);
    final int g = _random.nextInt(256);
    final int rns0 = _random.nextInt(256);
    final int rns1 = _random.nextInt(256);
    final String body = '${_hex2(d)}${_hex2(g)}'
        '${_hex2(_u(rns1, g, d))}${_hex2(_u(rns0, g, d))}'
        '${_hex2(_u(int.parse(cmd, radix: 16), g, d))}'
        '${dataHex.toUpperCase()}';
    int sum = 0;
    for (int k = 0; k < body.length; k += 2) {
      sum += int.parse(body.substring(k, k + 2), radix: 16);
    }
    final String raw =
        'A5${_hex2(body.length ~/ 2)}$body${_hex2(sum & 0xFF)}';
    final String escaped = _escape(raw);
    return <int>[
      for (int k = 0; k < escaped.length; k += 2)
        int.parse(escaped.substring(k, k + 2), radix: 16),
    ];
  }

  /// 接收帧：A5 <len> <rns3> <rns2> 后 7 字节用 i(x,rns2,rns3) 解码。
  _Frame _parseFrame(String frameHex) {
    final String raw =
        frameHex.contains('1B') ? _unescape(frameHex) : frameHex;
    final String r = raw.substring(4, raw.length - 2);
    final int rns3 = int.parse(r.substring(0, 2), radix: 16);
    final int rns2 = int.parse(r.substring(2, 4), radix: 16);
    String field(int index) => _hex2(
          _i(int.parse(r.substring(4 + index * 2, 6 + index * 2), radix: 16),
              rns2, rns3),
        );
    return _Frame(
      cmd: field(2),
      type: field(3),
      status: field(6),
      data: r.length > 18 ? r.substring(18) : '',
      raw: raw,
    );
  }

  void _onNotify(List<int> data) {
    _accHex += data
        .map((int b) => b.toRadixString(16).toUpperCase().padLeft(2, '0'))
        .join();
    // 通知可能分包：反转义后按帧长规则（len+3 == 总字节数）拼包。
    String decoded;
    try {
      decoded = _unescape(_accHex);
    } catch (_) {
      return;
    }
    if (decoded.length < 4) return;
    final int totalHex = 2 * int.parse(decoded.substring(2, 4), radix: 16) + 6;
    if (decoded.length >= totalHex) {
      final String frame = decoded.substring(0, totalHex);
      _accHex = '';
      final Completer<String>? completer = _frameCompleter;
      if (completer != null && !completer.isCompleted) {
        completer.complete(frame);
      }
    }
  }

  Future<_Frame> _send(String cmd, [String dataHex = '']) async {
    final BluetoothCharacteristic? char = _writeChar;
    if (char == null) {
      throw const LexiaotongException('蓝牙未连接');
    }
    _accHex = '';
    final Completer<String> completer = Completer<String>();
    _frameCompleter = completer;
    final List<int> payload = _buildFrame(cmd, dataHex);
    try {
      await char.write(
        payload,
        withoutResponse: char.properties.writeWithoutResponse,
      );
    } catch (_) {
      await char.write(payload, withoutResponse: false);
    }
    final String frameHex = await completer.future.timeout(
      const Duration(seconds: 6),
      onTimeout: () => throw LexiaotongException(
        '设备无响应（命令 $cmd 等待超时），请靠近水控器重试',
      ),
    );
    return _parseFrame(frameHex);
  }

  // ───────────── 扫描与连接 ─────────────

  Future<void> _ensureBluetooth() async {
    final Map<Permission, PermissionStatus> statuses = await <Permission>[
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();
    final bool denied = statuses.values.any(
      (PermissionStatus s) => s.isDenied || s.isPermanentlyDenied,
    );
    if (denied) {
      throw const LexiaotongException(
        '蓝牙/定位权限未授予，请在系统设置中允许萍苑通使用蓝牙后重试',
      );
    }
    if (!await FlutterBluePlus.isSupported) {
      throw const LexiaotongException('本机不支持蓝牙');
    }
    final BluetoothAdapterState adapter = await FlutterBluePlus.adapterState
        .first
        .timeout(
          const Duration(seconds: 5),
          onTimeout: () => BluetoothAdapterState.unknown,
        );
    if (adapter != BluetoothAdapterState.on) {
      throw const LexiaotongException('蓝牙未开启，请打开蓝牙后重试');
    }
  }

  bool _isCandidate(ScanResult result, LexiaotongConfig config) {
    final String mac = result.device.remoteId.str.toUpperCase();
    if (config.bleMac.isNotEmpty) {
      return mac == config.bleMac.toUpperCase();
    }
    final String name = result.advertisementData.advName.toUpperCase();
    final bool hasService = result.advertisementData.serviceUuids
        .any((Guid g) => g == _serviceGuid);
    return hasService ||
        name.startsWith('BT') ||
        name.contains('ZKBT') ||
        name.contains('LXT');
  }

  Future<BluetoothDevice> _scanAndPick(
    LexiaotongConfig config,
    LexiaotongBleProgress onProgress,
    LexiaotongBleChooser? chooseDevice,
  ) async {
    onProgress('正在扫描附近的水控器…');
    final Map<String, ScanResult> found = <String, ScanResult>{};
    final StreamSubscription<List<ScanResult>> sub =
        FlutterBluePlus.scanResults.listen((List<ScanResult> results) {
      for (final ScanResult r in results) {
        if (!_isCandidate(r, config)) continue;
        final String key = r.device.remoteId.str;
        final ScanResult? old = found[key];
        if (old == null || r.rssi > old.rssi) found[key] = r;
      }
    });
    try {
      await FlutterBluePlus.startScan(
        timeout: const Duration(seconds: 12),
        androidUsesFineLocation: true,
      );
      // 等扫描结束或提前找到已绑定的设备。
      final DateTime deadline =
          DateTime.now().add(const Duration(seconds: 12));
      while (DateTime.now().isBefore(deadline)) {
        if (config.bleMac.isNotEmpty && found.isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    } finally {
      await FlutterBluePlus.stopScan();
      await sub.cancel();
    }
    if (found.isEmpty) {
      throw LexiaotongException(
        config.bleMac.isNotEmpty
            ? '找不到已绑定的水控器（MAC 后四位 '
                '${config.bleMac.replaceAll(':', '').substring(config.bleMac.replaceAll(':', '').length - 4)}），'
                '请确认在宿舍内、靠近水控器且它未被他人占用'
            : '附近没扫到乐校通水控器，请确认在宿舍内、靠近水控器后重试；'
                '若设备已被微信小程序连接占用，请先在微信端断开/结算',
      );
    }
    final List<ScanResult> candidates = found.values.toList()
      ..sort((ScanResult a, ScanResult b) => b.rssi.compareTo(a.rssi));
    ScanResult picked = candidates.first;
    if (config.bleMac.isEmpty && candidates.length > 1 && chooseDevice != null) {
      final ScanResult? chosen = await chooseDevice(candidates);
      if (chosen == null) {
        throw const LexiaotongException('已取消选择蓝牙设备');
      }
      picked = chosen;
    }
    return picked.device;
  }

  Future<void> _connect(
    LexiaotongConfig config,
    BluetoothDevice device,
    LexiaotongBleProgress onProgress,
  ) async {
    onProgress('正在连接水控器…');
    _device = device;
    try {
      await device.connect(timeout: const Duration(seconds: 15));
    } catch (e) {
      throw LexiaotongException('连接水控器失败：$e');
    }
    try {
      await device.requestMtu(247);
    } catch (_) {
      // MTU 协商失败不阻断，靠通知拼包。
    }
    final List<BluetoothService> services = await device.discoverServices();
    BluetoothCharacteristic? notifyChar;
    BluetoothCharacteristic? writeChar;
    for (final BluetoothService service in services) {
      if (service.uuid != _serviceGuid) continue;
      for (final BluetoothCharacteristic c in service.characteristics) {
        if (c.uuid == _notifyGuid) {
          notifyChar = c;
          if (c.properties.write || c.properties.writeWithoutResponse) {
            writeChar = c;
          }
        } else if (c.uuid == _writeGuid) {
          writeChar = c;
        } else if (c.uuid == _rwGuid) {
          notifyChar ??= c;
          writeChar ??= c;
        }
      }
    }
    if (notifyChar == null || writeChar == null) {
      throw const LexiaotongException(
        '连上的设备没有乐校通 FFE0 服务，可能选错了蓝牙设备',
      );
    }
    _writeChar = writeChar;
    await notifyChar.setNotifyValue(true);
    _notifySub = notifyChar.onValueReceived.listen(_onNotify);
    config.bleMac = device.remoteId.str.toUpperCase();
    final String name = device.platformName;
    if (name.isNotEmpty) config.bleName = name;
    await _service.saveConfig(config);
  }

  Future<void> _disconnect() async {
    await _notifySub?.cancel();
    _notifySub = null;
    _writeChar = null;
    try {
      await _device?.disconnect();
    } catch (_) {}
    _device = null;
  }

  Future<void> _prepare(
    LexiaotongConfig config,
    LexiaotongBleProgress onProgress,
    LexiaotongBleChooser? chooseDevice,
  ) async {
    await _ensureBluetooth();
    if (config.studentHex.isEmpty) {
      onProgress('正在获取乐校通用户信息…');
      await _service.fetchUserInfo(config);
      if (config.studentHex.isEmpty) {
        throw const LexiaotongException(
          '未拿到 studentHex，无法做蓝牙授权；请重新登录乐校通后再试',
        );
      }
    }
    final BluetoothDevice device =
        await _scanAndPick(config, onProgress, chooseDevice);
    await _connect(config, device, onProgress);
  }

  String _formatMac(String hex12) {
    final List<String> pairs = <String>[];
    for (int i = 0; i + 2 <= hex12.length; i += 2) {
      pairs.add(hex12.substring(i, i + 2));
    }
    return pairs.join(':');
  }

  // ───────────── 开阀 / 关阀 ─────────────

  /// 蓝牙开阀完整链路。成功后写入开阀时间并返回。
  Future<void> openValveBle(
    LexiaotongConfig config, {
    required LexiaotongBleProgress onProgress,
    LexiaotongBleChooser? chooseDevice,
  }) async {
    try {
      await _prepare(config, onProgress, chooseDevice);

      onProgress('正在读取设备信息…');
      final _Frame r0 = await _send('F0');
      if (r0.data.length < 44) {
        throw const LexiaotongException('取设备信息失败（回复太短）');
      }
      final String sn = r0.data.substring(0, 16);
      final String macHex = r0.data.substring(16, 28);
      final String mac = _formatMac(macHex);
      config.bleMac = mac;
      await _service.saveConfig(config);

      String deviceVer = config.deviceVer;
      if (deviceVer.isEmpty) {
        onProgress('正在向服务器查询设备版本…');
        final LexiaotongMachine probe = LexiaotongMachine(
          machineId: sn,
          machineName: '',
          addressMsg: '',
          mac: mac,
        );
        deviceVer = await _service.enrichDeviceVer(config, probe);
        if (deviceVer.isNotEmpty) {
          config.deviceVer = deviceVer;
          await _service.saveConfig(config);
        }
      }
      if (deviceVer.isEmpty) {
        throw const LexiaotongException(
          '查不到 deviceVer，无法向服务器换开阀令牌；'
          '请先在选设备里重新选择宿舍设备后再试（诊断里有最近一次接口结果）',
        );
      }

      onProgress('正在与设备握手…');
      final _Frame r08 = await _send('08');
      final String machineRandom = r08.data;
      if (machineRandom.isEmpty) {
        throw const LexiaotongException('取随机数失败（回复为空）');
      }

      final _Frame r02 = await _send('02', '01${config.id8}');
      final String d = r02.data;
      final String code02 = d.length >= 2 ? d.substring(0, 2) : '';
      const Map<String, String> busy = <String, String>{
        '03': '设备正忙，无法使用',
        '06': '该设备正被他人使用中，请稍后再试',
        '02': '设备连接异常，请重试',
      };
      if (busy.containsKey(code02) && d.length < 50) {
        throw LexiaotongException(busy[code02]!);
      }
      if (d.length < 50) {
        throw LexiaotongException(
          '授权回复异常（${d.length ~/ 2} 字节，状态码 ${code02.isEmpty ? '空' : code02}）',
        );
      }
      final String machineData = d.substring(20, 36);
      final String posSystemTime = d.substring(36, 48);
      final int openClientType = int.parse(d.substring(2, 4), radix: 16);
      final int temperature = int.parse(d.substring(48, 50), radix: 16);

      onProgress('正在向服务器换开阀令牌…');
      final Map<String, String> token = await _service.fetchBleToken(
        config,
        machineId: sn,
        deviceVer: deviceVer,
        openClientType: openClientType,
        machineData: machineData,
        machineRandom: machineRandom,
        posSystemTime: posSystemTime,
        temperature: temperature,
        machineDataFull: r02.raw,
      );
      final String systemData = token['systemData'] ?? '';
      final String systemTime = token['systemTime'] ?? '';
      if (systemData.isEmpty || systemTime.isEmpty) {
        throw const LexiaotongException('服务器未返回完整的开阀令牌');
      }
      String systemType = token['systemType'] ?? '';
      if (systemType.isEmpty) systemType = '01';
      if (systemType.length == 1) systemType = '0$systemType';

      // 机型 01/93 用 cmd 46，其余用 06。
      final List<String> verParts = deviceVer.split(',');
      final String machineType =
          verParts.isNotEmpty ? verParts[0].replaceFirst(RegExp(r'^0+'), '') : '';
      final String machineVer = verParts.length > 1 ? verParts[1].trim() : '';
      final String cmd =
          (machineType == '1' && machineVer == '93') ? '46' : '06';

      onProgress('正在开阀…');
      final _Frame r06 = await _send(
        cmd,
        '$systemType$systemData$systemTime${token['agreement'] ?? ''}',
      );
      final String st = r06.data.length >= 2 ? r06.data.substring(0, 2) : '';
      if (st == '00' || st == 'AA') {
        config.openedAtMs = DateTime.now().millisecondsSinceEpoch;
        config.modeValue = 1;
        config.lastBleResult = '蓝牙开阀成功';
        await _service.saveConfig(config);
        return;
      }
      if (st == '01') {
        throw const LexiaotongException('授权失败（设备拒绝令牌），请重试或回微信端确认账号状态');
      }
      if (st == '03') {
        throw const LexiaotongException('设备正忙，无法使用');
      }
      if (st == '06') {
        throw const LexiaotongException('该设备正被他人使用中，请稍后再试');
      }
      throw LexiaotongException('开阀返回异常（status=$st）');
    } catch (e) {
      config.lastBleResult = '蓝牙开阀失败：$e';
      await _service.saveConfig(config);
      rethrow;
    } finally {
      await _disconnect();
    }
  }

  /// 蓝牙关阀（cmd 14），成功后清开阀记录。
  Future<void> closeValveBle(
    LexiaotongConfig config, {
    required LexiaotongBleProgress onProgress,
    LexiaotongBleChooser? chooseDevice,
  }) async {
    try {
      await _prepare(config, onProgress, chooseDevice);
      onProgress('正在关阀结算…');
      final _Frame r14 = await _send('14', '00${config.id8}');
      final String st = r14.data.length >= 2 ? r14.data.substring(0, 2) : '';
      if (st == '01') {
        throw const LexiaotongException('关阀授权失败，请回微信端确认结算状态');
      }
      if (st == '03') {
        throw const LexiaotongException('设备正忙，关阀未完成，请稍后再试');
      }
      config.openedAtMs = null;
      config.modeValue = 2;
      config.lastBleResult = '蓝牙关阀成功（status=$st）';
      await _service.saveConfig(config);
    } catch (e) {
      config.lastBleResult = '蓝牙关阀失败：$e';
      await _service.saveConfig(config);
      rethrow;
    } finally {
      await _disconnect();
    }
  }
}
