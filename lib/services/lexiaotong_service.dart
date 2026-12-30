/// 乐校通热水（洗澡水控）服务。
///
/// 乐校通无面向个人开发者的官方开放 API；本实现按乐校通系水电控
/// 微信小程序的请求协议用 Dart 独立复刻，协议依据参考开源项目
/// wjhwjhnb/dorm-hotwater（MIT）的协议说明。仅操作用户本人账号
/// 权限内的设备，用水按乐校通正常计费。
///
/// 协议要点（家族 A）：
/// - X-Sign = md5("1FF75E512" + F)；POST 时 F 为实际发送的 JSON
///   字符串（键顺序一致），GET 时 F = "k=v&k=v"（字面量顺序，
///   bool 用小写 true/false）。
/// - X-Ghost 为毫秒时间戳 hex 的累加/异或校验指纹，不是随机数。
/// - 登录：手机号 + 密码 + 图片验证码（无短信）；token 在响应头
///   Set-Cookie 的 tokenInfo 里，业务域名用登录返回的 url。
/// - 密码错误服务器会倒计时锁号：本服务绝不自动重试密码，
///   错误 Code/Message 原样抛给 UI 显示。
/// - 开/关阀走服务器下发（4G 机，deviceVer 第二段为 07）；
///   communicationVal 只在开阀返回里下发，关阀/查状态必须回传，
///   因此持久化保存，App 被杀重启后仍能关阀。
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_manager.dart';

/// 乐校通接口异常，携带服务器原始 Code/Message。
class LexiaotongException implements Exception {
  final int? code;
  final String message;

  const LexiaotongException(this.message, {this.code});

  bool get isSessionExpired => code == -44;

  @override
  String toString() =>
      code == null ? message : 'Code=$code $message';
}

/// 乐校通本地配置（按当前萍苑通账号隔离存储，无账号用默认槽位）。
class LexiaotongConfig {
  String mobile;
  String savedPassword;
  bool rememberPassword;
  String token;
  String baseUrl;
  String studentId;
  String studentHex;
  String studentName;

  /// 开阀方式：'ble' 蓝牙 / 'server' 服务器下发 / '' 按 deviceVer 自动判定
  /// （判定不确定时默认蓝牙，小新实测为蓝牙开阀）。
  String openMode;
  String bleMac;
  String bleName;
  String lastBleResult;

  String schoolId;
  String schoolName;
  String investorId;

  // 常用设备
  String machineId;
  String machineName;
  String machineAddress;
  String deviceVer;
  String siteId;
  int siteFlag;
  int typeId;

  // 开阀记录（communicationVal 只在开阀返回里下发，必须持久化）
  String communicationVal;
  int? openedAtMs;
  int modeValue;

  // 诊断（不含 token/密码/手机号全号）
  String lastAction;
  int? lastCode;
  String lastMessage;

  LexiaotongConfig({
    this.mobile = '',
    this.savedPassword = '',
    this.rememberPassword = false,
    this.token = '',
    this.baseUrl = '',
    this.studentId = '',
    this.studentHex = '',
    this.studentName = '',
    this.openMode = '',
    this.bleMac = '',
    this.bleName = '',
    this.lastBleResult = '',
    this.schoolId = '',
    this.schoolName = '',
    this.investorId = '',
    this.machineId = '',
    this.machineName = '',
    this.machineAddress = '',
    this.deviceVer = '',
    this.siteId = '',
    this.siteFlag = 0,
    this.typeId = 1,
    this.communicationVal = '',
    this.openedAtMs,
    this.modeValue = 0,
    this.lastAction = '',
    this.lastCode,
    this.lastMessage = '',
  });

  bool get isLoggedIn => token.isNotEmpty;
  bool get hasDevice => machineId.isNotEmpty;
  /// 本地有开阀记录（蓝牙开阀没有 communicationVal，只看开阀时间）。
  bool get hasOpenRecord => openedAtMs != null;

  /// deviceVer 第二段为 07 是 4G 机（服务器下发开/关阀）；
  /// 其它多半是蓝牙机（本轮未适配 BLE）；为空为未知。
  String get deviceTypeText {
    final List<String> parts = deviceVer.split(',');
    if (parts.length < 2 || parts[1].trim().isEmpty) return '未知';
    return parts[1].trim() == '07' ? '4G 机（服务器开阀）' : '疑似蓝牙机';
  }

  /// 实际使用的开阀方式：用户选择优先；自动时 4G 机走服务器，
  /// 蓝牙机/未知默认蓝牙。
  String get effectiveOpenMode {
    if (openMode == 'ble' || openMode == 'server') return openMode;
    final List<String> parts = deviceVer.split(',');
    if (parts.length >= 2 && parts[1].trim() == '07') return 'server';
    return 'ble';
  }

  /// 蓝牙授权 ID（8 字节 hex）：studentHex 右补 0 到 8 位再拼 00000000。
  String get id8 {
    final String hex = studentHex.toUpperCase().padRight(8, '0');
    return ('$hex' '00000000').substring(0, 16);
  }

  bool get isBluetoothLike {
    final List<String> parts = deviceVer.split(',');
    return parts.length >= 2 &&
        parts[1].trim().isNotEmpty &&
        parts[1].trim() != '07';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'mobile': mobile,
        'savedPassword': rememberPassword ? savedPassword : '',
        'rememberPassword': rememberPassword,
        'token': token,
        'baseUrl': baseUrl,
        'studentId': studentId,
        'studentHex': studentHex,
        'studentName': studentName,
        'openMode': openMode,
        'bleMac': bleMac,
        'bleName': bleName,
        'lastBleResult': lastBleResult,
        'schoolId': schoolId,
        'schoolName': schoolName,
        'investorId': investorId,
        'machineId': machineId,
        'machineName': machineName,
        'machineAddress': machineAddress,
        'deviceVer': deviceVer,
        'siteId': siteId,
        'siteFlag': siteFlag,
        'typeId': typeId,
        'communicationVal': communicationVal,
        'openedAtMs': openedAtMs,
        'modeValue': modeValue,
        'lastAction': lastAction,
        'lastCode': lastCode,
        'lastMessage': lastMessage,
      };

  factory LexiaotongConfig.fromJson(Map<String, dynamic> json) {
    String s(String key) => json[key]?.toString() ?? '';
    return LexiaotongConfig(
      mobile: s('mobile'),
      savedPassword: s('savedPassword'),
      rememberPassword: json['rememberPassword'] == true,
      token: s('token'),
      baseUrl: s('baseUrl'),
      studentId: s('studentId'),
      studentHex: s('studentHex'),
      studentName: s('studentName'),
      openMode: s('openMode'),
      bleMac: s('bleMac'),
      bleName: s('bleName'),
      lastBleResult: s('lastBleResult'),
      schoolId: s('schoolId'),
      schoolName: s('schoolName'),
      investorId: s('investorId'),
      machineId: s('machineId'),
      machineName: s('machineName'),
      machineAddress: s('machineAddress'),
      deviceVer: s('deviceVer'),
      siteId: s('siteId'),
      siteFlag: (json['siteFlag'] as num?)?.toInt() ?? 0,
      typeId: (json['typeId'] as num?)?.toInt() ?? 1,
      communicationVal: s('communicationVal'),
      openedAtMs: (json['openedAtMs'] as num?)?.toInt(),
      modeValue: (json['modeValue'] as num?)?.toInt() ?? 0,
      lastAction: s('lastAction'),
      lastCode: (json['lastCode'] as num?)?.toInt(),
      lastMessage: s('lastMessage'),
    );
  }
}

class LexiaotongSchool {
  final String schoolId;
  final String schoolName;
  final String investorId;
  const LexiaotongSchool({
    required this.schoolId,
    required this.schoolName,
    this.investorId = '',
  });
}

class LexiaotongArea {
  final String id;
  final String name;
  final List<LexiaotongArea> children;
  const LexiaotongArea({
    required this.id,
    required this.name,
    this.children = const <LexiaotongArea>[],
  });
  bool get isLeaf => children.isEmpty;
}

class LexiaotongRoom {
  final String name;

  /// 完整地址（demo），重名宿舍靠它区分，绝不按房号过滤。
  final String address;
  final String siteId;
  final int siteFlag;
  const LexiaotongRoom({
    required this.name,
    required this.address,
    required this.siteId,
    required this.siteFlag,
  });
}

class LexiaotongMachine {
  final String machineId;
  final String machineName;
  final String addressMsg;
  final int? curStatus;
  final String curStatusMsg;
  final String deviceVer;
  final String mac;
  const LexiaotongMachine({
    required this.machineId,
    required this.machineName,
    required this.addressMsg,
    this.curStatus,
    this.curStatusMsg = '',
    this.deviceVer = '',
    this.mac = '',
  });

  String get statusText =>
      curStatusMsg.isNotEmpty ? curStatusMsg : (curStatus == 0 ? '空闲' : '使用中');
}

class LexiaotongService {
  static const String _topService = 'https://topservice.lxt6.cn';
  static const String _fallbackBaseUrl = 'https://v3-app.lxt6.cn';
  static const String _v3Md5 = '1FF75E512';
  static const String _v3Sid = '2021011300001';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) MicroMessenger/7.0.20.1781 MiniProgramEnv/Windows';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 25),
      responseType: ResponseType.plain,
      validateStatus: (int? status) => true,
    ),
  );
  final Random _random = Random.secure();

  // ───────────── 本地存储（按萍苑通账号隔离） ─────────────

  Future<String> _slotKey() async {
    final AccountManager manager = AccountManager();
    await manager.init();
    final String slot = manager.activeAccount?.id ?? 'default';
    return 'lexiaotong_config_$slot';
  }

  Future<LexiaotongConfig> loadConfig() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? raw = prefs.getString(await _slotKey());
    if (raw == null || raw.isEmpty) return LexiaotongConfig();
    try {
      return LexiaotongConfig.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return LexiaotongConfig();
    }
  }

  Future<void> saveConfig(LexiaotongConfig config) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(await _slotKey(), jsonEncode(config.toJson()));
  }

  // ───────────── 签名 ─────────────

  String _jsVal(Object? value) {
    if (value == true) return 'true';
    if (value == false) return 'false';
    if (value == null) return 'null';
    return value.toString();
  }

  String _serializeGet(Map<String, Object?> params) =>
      params.entries.map((e) => '${e.key}=${_jsVal(e.value)}').join('&');

  String _xSign(String signed) =>
      md5.convert(utf8.encode(_v3Md5 + signed)).toString();

  String _xGhost() {
    final String hex = DateTime.now()
        .millisecondsSinceEpoch
        .toRadixString(16)
        .toUpperCase()
        .padLeft(12, '0');
    int sum = 0;
    int xor = 0;
    for (int i = 0; i + 2 <= hex.length; i += 2) {
      final int byte = int.parse(hex.substring(i, i + 2), radix: 16);
      sum += byte;
      xor ^= byte;
    }
    String two(int v) => v.toRadixString(16).toUpperCase().padLeft(2, '0');
    return '${two(sum % 256)}$hex${two(xor)}';
  }

  String _b3() {
    const String chars = '0123456789abcdef';
    return List<String>.generate(16, (_) => chars[_random.nextInt(16)])
        .join();
  }

  Map<String, String> _headers(String signed, {String token = ''}) {
    final Map<String, String> headers = <String, String>{
      'content-type': 'application/json',
      'X-Sid': _v3Sid,
      'X-Sign': _xSign(signed),
      'X-B3-TraceId': _b3(),
      'X-B3-SpanId': _b3(),
      'X-Product-Ver': '3.11.3#?release',
      'X-Mobile-Info': 'windows#?PC#?Windows 10 x64',
      'X-Ghost': _xGhost(),
      'User-Agent': _userAgent,
    };
    if (token.isNotEmpty) {
      headers['x-token'] = token;
      headers['Cookie'] = 'tokenInfo=$token';
    }
    return headers;
  }

  // ───────────── 通用请求 ─────────────

  /// 发起家族 A 请求，返回 Data（无 Data 时返回整包）。
  /// 非 0 Code 抛 [LexiaotongException]（原始 Code/Message），
  /// 并把最近一次结果写入 config 诊断字段后持久化。
  Future<dynamic> _call(
    LexiaotongConfig config, {
    required String action,
    required String baseUrl,
    required String path,
    required String method,
    Map<String, Object?> params = const <String, Object?>{},
    bool withToken = true,
  }) async {
    final String token = withToken ? config.token : '';
    Response<dynamic> response;
    try {
      if (method == 'GET') {
        final String signed = _serializeGet(params);
        final String query = params.entries
            .map((e) =>
                '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(_jsVal(e.value))}')
            .join('&');
        final String url =
            '$baseUrl/$path${query.isEmpty ? '' : '?$query'}';
        response = await _dio.get<dynamic>(
          url,
          options: Options(headers: _headers(signed, token: token)),
        );
      } else {
        // 键顺序与签名必须一致：先序列化，再用同一串签名和发送。
        final String body = jsonEncode(params);
        response = await _dio.post<dynamic>(
          '$baseUrl/$path',
          data: body,
          options: Options(headers: _headers(body, token: token)),
        );
      }
    } on DioException catch (e) {
      config.lastAction = action;
      config.lastCode = null;
      config.lastMessage = '网络错误：${e.message ?? e.type.name}';
      await saveConfig(config);
      throw LexiaotongException(config.lastMessage);
    }

    dynamic decoded;
    try {
      decoded = jsonDecode(response.data?.toString() ?? '');
    } catch (_) {
      config.lastAction = action;
      config.lastCode = null;
      config.lastMessage = 'HTTP ${response.statusCode} 返回非 JSON';
      await saveConfig(config);
      throw LexiaotongException(config.lastMessage);
    }
    if (decoded is! Map) {
      throw const LexiaotongException('服务器返回格式异常');
    }
    final Map<dynamic, dynamic> json = decoded;
    final int? code = (json['Code'] as num?)?.toInt();
    final String message = json['Message']?.toString() ?? '';
    config.lastAction = action;
    config.lastCode = code;
    config.lastMessage = message;
    await saveConfig(config);
    if (code != 0) {
      throw LexiaotongException(
        message.isEmpty ? '请求失败' : message,
        code: code,
      );
    }
    return json.containsKey('Data') ? json['Data'] : json;
  }

  String _baseUrlOf(LexiaotongConfig config) =>
      config.baseUrl.isNotEmpty ? config.baseUrl : _fallbackBaseUrl;

  // ───────────── 登录 ─────────────

  /// 取图片验证码（base64 Data URI 解码为图片字节）。
  Future<Uint8List> fetchCaptcha(
    LexiaotongConfig config,
    String mobile,
  ) async {
    final dynamic data = await _call(
      config,
      action: '取验证码',
      baseUrl: _topService,
      path: 'user/authentication/getCode',
      method: 'GET',
      params: <String, Object?>{'account': mobile, 'topservice': true},
      withToken: false,
    );
    final String text = data?.toString() ?? '';
    final String b64 = text.contains(',') ? text.split(',').last : text;
    if (b64.isEmpty) {
      throw const LexiaotongException('验证码图片为空，请刷新重试');
    }
    return base64Decode(b64);
  }

  /// 提交一次登录。密码错误会消耗尝试次数（倒计时锁号），
  /// 因此只提交这一次，绝不自动重试；错误原样抛出。
  Future<void> login(
    LexiaotongConfig config, {
    required String mobile,
    required String password,
    required String captchaCode,
    required bool rememberPassword,
  }) async {
    // 键顺序：studentMobile, loginPassword, code, topservice
    final Map<String, Object?> params = <String, Object?>{
      'studentMobile': mobile,
      'loginPassword': password,
      'code': captchaCode,
      'topservice': true,
    };
    final String body = jsonEncode(params);
    Response<dynamic> response;
    try {
      response = await _dio.post<dynamic>(
        '$_topService/user/login/userLoginV2',
        data: body,
        options: Options(headers: _headers(body)),
      );
    } on DioException catch (e) {
      throw LexiaotongException('网络错误：${e.message ?? e.type.name}');
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(response.data?.toString() ?? '');
    } catch (_) {
      throw LexiaotongException('HTTP ${response.statusCode} 返回非 JSON');
    }
    if (decoded is! Map) {
      throw const LexiaotongException('服务器返回格式异常');
    }
    final Map<dynamic, dynamic> json = decoded;
    final int? code = (json['Code'] as num?)?.toInt();
    final String message = json['Message']?.toString() ?? '';
    config.lastAction = '登录';
    config.lastCode = code;
    config.lastMessage = message;
    if (code != 0) {
      await saveConfig(config);
      throw LexiaotongException(
        message.isEmpty ? '登录失败' : message,
        code: code,
      );
    }

    // token 在 Set-Cookie 的 tokenInfo 里，不在返回体。
    String token = '';
    final List<String>? cookies = response.headers['set-cookie'];
    if (cookies != null) {
      for (final String cookie in cookies) {
        final RegExpMatch? match =
            RegExp(r'tokenInfo=([^;]+)').firstMatch(cookie);
        if (match != null) {
          token = match.group(1)!.trim();
          break;
        }
      }
    }
    if (token.isEmpty) {
      final String? xToken = response.headers.value('x-token');
      if (xToken != null && xToken.contains('tokenInfo=')) {
        token = xToken.split('tokenInfo=').last.split(';').first.trim();
      }
    }
    if (token.isEmpty) {
      await saveConfig(config);
      throw const LexiaotongException(
        '登录返回成功但未拿到 tokenInfo，请刷新验证码后重试',
      );
    }

    final dynamic data = json['Data'];
    config.mobile = mobile;
    config.rememberPassword = rememberPassword;
    config.savedPassword = rememberPassword ? password : '';
    config.token = token;
    if (data is Map) {
      config.studentId = data['studentId']?.toString() ?? config.studentId;
      final String url = data['url']?.toString() ?? '';
      // 业务域名用登录返回值，不要写死；缺失时才回退默认域名。
      config.baseUrl = url.isNotEmpty ? url.replaceAll(RegExp(r'/$'), '') : _fallbackBaseUrl;
    } else {
      config.baseUrl = _fallbackBaseUrl;
    }
    await saveConfig(config);
  }

  /// 退出登录：清 token 与开阀记录（保留手机号/常用设备方便重登）。
  Future<void> logout(LexiaotongConfig config) async {
    config.token = '';
    config.communicationVal = '';
    config.openedAtMs = null;
    config.modeValue = 0;
    await saveConfig(config);
  }

  // ───────────── 选设备链路 ─────────────

  String _pick(Map<dynamic, dynamic> map, List<String> keys) {
    for (final String key in keys) {
      final dynamic value = map[key];
      if (value != null && value.toString().isNotEmpty) {
        return value.toString();
      }
    }
    return '';
  }

  Future<List<LexiaotongSchool>> fetchSchools(
    LexiaotongConfig config,
  ) async {
    final dynamic data = await _call(
      config,
      action: '获取学校列表',
      baseUrl: _baseUrlOf(config),
      path: 'user/binding/getSchoolInfo',
      method: 'GET',
    );
    dynamic list = data;
    if (data is Map) {
      list = data['schoolList'] ?? data['list'] ?? data['schools'];
      if (list == null && (data['schoolId'] != null || data['id'] != null)) {
        list = <dynamic>[data];
      }
    }
    final List<LexiaotongSchool> schools = <LexiaotongSchool>[];
    final Set<String> seen = <String>{};
    if (list is List) {
      for (final dynamic item in list) {
        // 实测形态：schoolList 是学校 ID 的列表（元素为字符串/数字，
        // 如 "80058"），不是对象列表；也兼容元素为 Map 的形态。
        final String id;
        String name = '';
        String investorId = '';
        if (item is Map) {
          id = _pick(item, <String>['schoolId', 'id', 'school_id']);
          name = _pick(item, <String>['schoolName', 'name', 'school_name']);
          investorId = _pick(item, <String>['investorId', 'investor_id']);
        } else if (item is String || item is num) {
          id = item.toString().trim();
        } else {
          continue;
        }
        if (id.isEmpty || !seen.add(id)) continue;
        schools.add(
          LexiaotongSchool(
            schoolId: id,
            schoolName: name,
            investorId: investorId,
          ),
        );
      }
    }
    // 只有一所学校且此前已保存过学校名时补上显示名，不编造。
    if (schools.length == 1 &&
        schools.first.schoolName.isEmpty &&
        config.schoolName.isNotEmpty &&
        (config.schoolId.isEmpty || config.schoolId == schools.first.schoolId)) {
      schools[0] = LexiaotongSchool(
        schoolId: schools.first.schoolId,
        schoolName: config.schoolName,
        investorId: schools.first.investorId,
      );
    }
    return schools;
  }

  Future<String> fetchInvestorId(
    LexiaotongConfig config,
    String schoolId,
  ) async {
    final dynamic data = await _call(
      config,
      action: '获取投资方信息',
      baseUrl: _baseUrlOf(config),
      path: 'operation/getInvestorInfoByShoolidV2',
      method: 'GET',
      params: <String, Object?>{'schoolId': schoolId},
    );
    // 实测形态：返回列表，investorId 在 [0].investorInfo.investorId；
    // 也兼容 Map 形态和第一项直接带 investorId。
    dynamic node = data;
    if (node is List) {
      if (node.isEmpty) return '';
      node = node.first;
    }
    if (node is Map) {
      final dynamic info = node['investorInfo'] ?? node;
      if (info is Map) {
        return _pick(info, <String>['investorId', 'id', 'investor_id']);
      }
      return _pick(node, <String>['investorId', 'investor_id']);
    }
    if (node is String || node is num) return node.toString();
    return '';
  }

  int? _toInt(dynamic value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  LexiaotongArea _parseArea(dynamic node) {
    final Map<dynamic, dynamic> map =
        node is Map ? node : const <dynamic, dynamic>{};
    final dynamic kids = map['childList'] ?? map['children'] ?? map['list'];
    return LexiaotongArea(
      id: _pick(map, <String>['id', 'areaId']),
      name: _pick(map, <String>['name', 'areaName']),
      children: kids is List
          ? kids.map(_parseArea).toList()
          : const <LexiaotongArea>[],
    );
  }

  /// 区域/楼栋/楼层树（叶子是楼层）。
  Future<List<LexiaotongArea>> fetchAreas(
    LexiaotongConfig config,
    String schoolId,
  ) async {
    final dynamic data = await _call(
      config,
      action: '获取区域列表',
      baseUrl: _baseUrlOf(config),
      path: 'baseDict/site/getLowerAreas',
      method: 'GET',
      params: <String, Object?>{'areaId': schoolId},
    );
    if (data is List) return data.map(_parseArea).toList();
    if (data is Map) {
      final dynamic list = data['list'] ?? data['childList'];
      if (list is List) return list.map(_parseArea).toList();
    }
    return const <LexiaotongArea>[];
  }

  /// 某楼层下的宿舍（全部返回，重名靠完整地址区分，不做过滤）。
  Future<List<LexiaotongRoom>> fetchRooms(
    LexiaotongConfig config,
    String floorId,
  ) async {
    final dynamic data = await _call(
      config,
      action: '获取宿舍列表',
      baseUrl: _baseUrlOf(config),
      path: 'baseDict/site/getDormitoryOrPublicRoom',
      method: 'GET',
      params: <String, Object?>{'areaId': floorId, 'typeId': config.typeId},
    );
    final List<LexiaotongRoom> rooms = <LexiaotongRoom>[];
    if (data is List) {
      for (final dynamic item in data) {
        if (item is! Map) continue;
        final String name = _pick(item, <String>['name', 'roomName']);
        rooms.add(
          LexiaotongRoom(
            name: name,
            address: _pick(item, <String>['demo', 'address', 'addressMsg'])
                .ifEmpty(name),
            siteId: _pick(item, <String>['id', 'siteId']),
            siteFlag: _toInt(item['siteFlag']) ?? 0,
          ),
        );
      }
    }
    return rooms;
  }

  LexiaotongMachine _parseMachine(Map<dynamic, dynamic> item) {
    return LexiaotongMachine(
      machineId: _pick(item, <String>['machineId', 'id']),
      machineName: _pick(item, <String>['machineName', 'name']),
      addressMsg: _pick(item, <String>['addressMsg', 'address', 'demo']),
      curStatus: _toInt(item['curStatus']),
      curStatusMsg: _pick(item, <String>['curStatusMsg', 'statusMsg']),
      deviceVer: _pick(
        item,
        <String>['deviceVer', 'machineVer', 'device_ver', 'ver'],
      ),
      mac: _pick(item, <String>['mac', 'machineMac', 'macAddress']),
    );
  }

  /// 某宿舍下的设备与空闲/使用中状态。
  Future<List<LexiaotongMachine>> fetchMachines(
    LexiaotongConfig config, {
    required String schoolId,
    required String investorId,
    required String siteId,
    required int siteFlag,
  }) async {
    final dynamic data = await _call(
      config,
      action: '获取设备列表',
      baseUrl: _baseUrlOf(config),
      path: 'bath/machine/status/getList',
      method: 'GET',
      params: <String, Object?>{
        'schoolId': schoolId,
        'investorId': investorId,
        'siteId': siteId,
        'siteFlag': siteFlag,
        'typeId': config.typeId,
      },
    );
    final List<LexiaotongMachine> machines = <LexiaotongMachine>[];
    if (data is Map) {
      final dynamic list = data['machineStatusList'] ?? data['list'];
      if (list is List) {
        for (final dynamic item in list) {
          if (item is Map) machines.add(_parseMachine(item));
        }
      }
    } else if (data is List) {
      for (final dynamic item in data) {
        if (item is Map) machines.add(_parseMachine(item));
      }
    }
    return machines;
  }

  String? _findDeviceVer(dynamic node) {
    if (node is Map) {
      final String direct = _pick(
        node,
        <String>['deviceVer', 'machineVer', 'device_ver'],
      );
      if (direct.isNotEmpty) return direct;
      for (final dynamic value in node.values) {
        final String? found = _findDeviceVer(value);
        if (found != null && found.isNotEmpty) return found;
      }
    } else if (node is List) {
      for (final dynamic value in node) {
        final String? found = _findDeviceVer(value);
        if (found != null && found.isNotEmpty) return found;
      }
    }
    return null;
  }

  /// 设备列表可能不带 deviceVer；尽力补齐（按 MAC 查 / 查缓存），
  /// 补不到返回空串，由 UI 显示「未知」并在开阀失败时诚实报错。
  Future<String> enrichDeviceVer(
    LexiaotongConfig config,
    LexiaotongMachine machine,
  ) async {
    if (machine.deviceVer.isNotEmpty) return machine.deviceVer;
    if (machine.mac.isNotEmpty) {
      try {
        final String raw = machine.mac.replaceAll(':', '').toUpperCase();
        final List<String> pairs = <String>[];
        for (int i = 0; i + 2 <= raw.length; i += 2) {
          pairs.add(raw.substring(i, i + 2));
        }
        final dynamic data = await _call(
          config,
          action: '按 MAC 查设备',
          baseUrl: _baseUrlOf(config),
          path: 'mgapp/machine/getMachineByMac',
          method: 'GET',
          params: <String, Object?>{
            'mac': pairs.join(':'),
            'typeId': config.typeId,
          },
        );
        final String? ver = _findDeviceVer(data);
        if (ver != null && ver.isNotEmpty) return ver;
      } catch (_) {
        // 补齐失败不阻断选设备，诊断字段已记录最近一次结果。
      }
    }
    try {
      final dynamic data = await _call(
        config,
        action: '查设备缓存',
        baseUrl: _baseUrlOf(config),
        path: 'mgapp/machine/getCache',
        method: 'GET',
        params: <String, Object?>{
          'machineId': machine.machineId,
          'typeId': config.typeId,
        },
      );
      final String? ver = _findDeviceVer(data);
      if (ver != null && ver.isNotEmpty) return ver;
    } catch (_) {
      // 同上，不阻断。
    }
    return '';
  }

  // ───────────── 开/关阀与状态 ─────────────

  Map<String, Object?> _valveBodyBase(LexiaotongConfig config) {
    // 键顺序：typeId, channelWay, machineId, deviceVer
    return <String, Object?>{
      'typeId': config.typeId,
      'channelWay': 4,
      'machineId': config.machineId,
      'deviceVer': config.deviceVer.isNotEmpty ? config.deviceVer : '01,07',
    };
  }

  /// 开阀（服务器下发）。成功保存 communicationVal 与开阀时间。
  Future<void> openValve(LexiaotongConfig config) async {
    final Map<String, Object?> body = _valveBodyBase(config);
    body['machineInfoJson'] = <String, Object?>{
      'lastPosMoney': '0000',
      'lastPosSerial': '0000',
    };
    final dynamic data = await _call(
      config,
      action: '开阀',
      baseUrl: _baseUrlOf(config),
      path: 'bath/valve/open',
      method: 'POST',
      params: body,
    );
    String communicationVal = '';
    if (data is Map) {
      communicationVal = data['communicationVal']?.toString() ?? '';
    }
    config.communicationVal = communicationVal;
    config.openedAtMs = DateTime.now().millisecondsSinceEpoch;
    config.modeValue = 1;
    await saveConfig(config);
  }

  /// 关阀。本地无 communicationVal 时仍尝试（服务器可能拒绝），
  /// 调用方需先向用户说明可能要回微信端结算。
  Future<void> closeValve(LexiaotongConfig config) async {
    final Map<String, Object?> body = _valveBodyBase(config);
    body['machineInfoJson'] = <String, Object?>{
      'machineId': config.machineId,
      'communicationVal': config.communicationVal,
    };
    final dynamic data = await _call(
      config,
      action: '关阀',
      baseUrl: _baseUrlOf(config),
      path: 'bath/valve/close',
      method: 'POST',
      params: body,
    );
    if (data is Map) {
      final String cv = data['communicationVal']?.toString() ?? '';
      if (cv.isNotEmpty) config.communicationVal = cv;
    }
    config.openedAtMs = null;
    config.modeValue = 2;
    await saveConfig(config);
  }

  /// 查阀门状态（需 communicationVal）。返回 statusMsg 文案，
  /// 无开阀记录时返回 null（接口设计如此，不代表故障）。
  Future<String?> fetchValveStatus(LexiaotongConfig config) async {
    if (config.communicationVal.isEmpty) return null;
    // 键顺序：typeId, machineId, deviceVer, modeValue, communicationVal
    final dynamic data = await _call(
      config,
      action: '查阀门状态',
      baseUrl: _baseUrlOf(config),
      path: 'bath/valve/getStatus',
      method: 'GET',
      params: <String, Object?>{
        'typeId': config.typeId,
        'machineId': config.machineId,
        'deviceVer':
            config.deviceVer.isNotEmpty ? config.deviceVer : '01,07',
        'modeValue': config.modeValue,
        'communicationVal': config.communicationVal,
      },
    );
    if (data is Map) {
      final String msg = _pick(data, <String>['statusMsg', 'curStatusMsg']);
      if (msg.isNotEmpty) return msg;
      final dynamic status = data['status'] ?? data['curStatus'];
      if (status != null) return 'status=$status';
    }
    return '状态未知';
  }

  /// 获取用户信息（studentHex 是蓝牙授权 ID 的来源）。
  Future<void> fetchUserInfo(LexiaotongConfig config) async {
    final dynamic data = await _call(
      config,
      action: '获取用户信息',
      baseUrl: _baseUrlOf(config),
      path: 'user/basic/getUserInfo',
      method: 'GET',
    );
    if (data is Map) {
      config.studentHex =
          _pick(data, <String>['studentHex', 'student_hex'])
              .ifEmpty(config.studentHex);
      config.studentName =
          _pick(data, <String>['studentName', 'name'])
              .ifEmpty(config.studentName);
      config.studentId =
          _pick(data, <String>['studentId', 'id']).ifEmpty(config.studentId);
      config.schoolName =
          _pick(data, <String>['schoolName', 'school_name'])
              .ifEmpty(config.schoolName);
      await saveConfig(config);
    }
  }

  /// 蓝牙开阀的服务器令牌：把设备挑战送 bath/handleData，
  /// 服务器签发 systemData/systemTime/agreementNoHex/systemType。
  Future<Map<String, String>> fetchBleToken(
    LexiaotongConfig config, {
    required String machineId,
    required String deviceVer,
    required int openClientType,
    required String machineData,
    required String machineRandom,
    required String posSystemTime,
    required int temperature,
    required String machineDataFull,
  }) async {
    // 键顺序与小程序一致：typeId, channelWay, machineId, deviceVer,
    // openClientType, machineInfoJson, machineDataFull, randomKey
    final dynamic data = await _call(
      config,
      action: '蓝牙开阀换令牌',
      baseUrl: _baseUrlOf(config),
      path: 'bath/handleData',
      method: 'POST',
      params: <String, Object?>{
        'typeId': config.typeId,
        'channelWay': 1,
        'machineId': machineId,
        'deviceVer': deviceVer,
        'openClientType': openClientType,
        'machineInfoJson': <String, Object?>{
          'machineData': machineData,
          'machineRandom': machineRandom,
          'posSystemTime': posSystemTime,
          'temperature': temperature,
        },
        'machineDataFull': machineDataFull,
        'randomKey': machineRandom,
      },
    );
    if (data is! Map) {
      throw const LexiaotongException('服务器未返回开阀令牌');
    }
    return <String, String>{
      'systemData': _pick(data, <String>['systemData', 'machineData']),
      'systemTime': _pick(data, <String>['systemTime', 'posSystemTime']),
      'agreement': _pick(data, <String>['agreementNoHex', 'signatureFile']),
      'systemType': _pick(data, <String>['systemType', 'type']),
    };
  }

  /// 刷新常用设备在设备列表中的空闲/使用中状态
  /// （微信端开阀后切回来也能同步）。查不到返回 null。
  Future<LexiaotongMachine?> refreshMachineStatus(
    LexiaotongConfig config,
  ) async {
    if (!config.hasDevice || config.siteId.isEmpty) return null;
    final List<LexiaotongMachine> machines = await fetchMachines(
      config,
      schoolId: config.schoolId,
      investorId: config.investorId,
      siteId: config.siteId,
      siteFlag: config.siteFlag,
    );
    for (final LexiaotongMachine machine in machines) {
      if (machine.machineId == config.machineId) {
        if (machine.deviceVer.isNotEmpty &&
            machine.deviceVer != config.deviceVer) {
          config.deviceVer = machine.deviceVer;
          await saveConfig(config);
        }
        return machine;
      }
    }
    return null;
  }
}

extension _StringIfEmpty on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
