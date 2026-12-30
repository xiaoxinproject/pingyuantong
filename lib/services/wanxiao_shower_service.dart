/// 完美校园水卡（洗浴控制，ncap.pxu.edu.cn 用水服务）。
///
/// 登录态获取：经 I萍院→一卡通 CAS 跳转链在 WebView 里进入
/// 用水服务页，页面把 cloud-water-user-token（即 jwt cookie）
/// 存入 localStorage；App 读取后只存本机，之后原生调用
/// ncap API。接口与签名方式由用户真机探测 + 页面 JS bundle
/// 分析确认（2026-12-30）：
/// - 鉴权头 Authorization: Bearer <token>，另带 Captcha
///   （16 位随机十六进制）与 Signdata（SM3 签名，见 [_sign]）
/// - 常用设备 GET /api/v1/app/base-user-dev?pageSize&pageIndex
/// - 余额 GET /api/v1/app/account-user-data/getAccountBalance
/// - 用户 GET /api/v1/app/base-user/getUserData?hostFlag=entranceWx
/// - 今日记录 GET /api/v1/app/base-bath-room/todayRecord
/// - 设备状态 GET /api/v1/app/device-remote/sc/<deviceCode>
///   （无 code 时返回自己正在使用的设备）
/// - 开阀 POST /api/v1/app/device-remote/sc/open
///   {deviceCode, transactionId, openType}
/// - 关阀 POST /api/v1/app/device-remote/sc/close {deviceCode}
/// 响应 {code:200, data, msg}；开/关阀 data={ok, code,
/// transactionId}，code 语义见 [WanxiaoShowerService.stateLabel]。
/// 凭证只存本机，不记录、不外传。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_manager.dart';

/// SM3 国密哈希（GB/T 32905），签名头 Signdata 需要。
/// 纯 Dart 实现，已用标准测试向量校验（"abc" →
/// 66c7f0f4...8f4ba8e0）。
Uint8List sm3Hash(List<int> input) {
  const List<int> iv = <int>[
    0x7380166f, 0x4914b2b9, 0x172442d7, 0xda8a0600,
    0xa96f30bc, 0x163138aa, 0xe38dee4d, 0xb0fb0e4e,
  ];
  int rotl(int x, int n) =>
      ((x << n) | (x >>> (32 - n))) & 0xffffffff;
  int p0(int x) => x ^ rotl(x, 9) ^ rotl(x, 17);
  int p1(int x) => x ^ rotl(x, 15) ^ rotl(x, 23);

  final int bitLen = input.length * 8;
  final List<int> msg = List<int>.of(input)..add(0x80);
  while (msg.length % 64 != 56) {
    msg.add(0);
  }
  for (int i = 7; i >= 0; i--) {
    msg.add((bitLen >>> (8 * i)) & 0xff);
  }

  final List<int> v = List<int>.of(iv);
  final List<int> w = List<int>.filled(68, 0);
  final List<int> wp = List<int>.filled(64, 0);
  for (int block = 0; block < msg.length; block += 64) {
    for (int i = 0; i < 16; i++) {
      final int o = block + i * 4;
      w[i] =
          (msg[o] << 24) | (msg[o + 1] << 16) | (msg[o + 2] << 8) | msg[o + 3];
    }
    for (int i = 16; i < 68; i++) {
      w[i] =
          (p1(w[i - 16] ^ w[i - 9] ^ rotl(w[i - 3], 15)) ^
                  rotl(w[i - 13], 7) ^
                  w[i - 6]) &
              0xffffffff;
    }
    for (int i = 0; i < 64; i++) {
      wp[i] = w[i] ^ w[i + 4];
    }
    int a = v[0], b = v[1], c = v[2], d = v[3];
    int e = v[4], f = v[5], g = v[6], h = v[7];
    for (int i = 0; i < 64; i++) {
      final int t = i < 16 ? 0x79cc4519 : 0x7a879d8a;
      final int ss1 = rotl(
        (rotl(a, 12) + e + rotl(t, i % 32)) & 0xffffffff,
        7,
      );
      final int ss2 = ss1 ^ rotl(a, 12);
      final int tt1 =
          ((i < 16 ? (a ^ b ^ c) : ((a & b) | (a & c) | (b & c))) +
                  d +
                  ss2 +
                  wp[i]) &
              0xffffffff;
      final int tt2 =
          ((i < 16 ? (e ^ f ^ g) : ((e & f) | (~e & g))) + h + ss1 + w[i]) &
              0xffffffff;
      d = c;
      c = rotl(b, 9);
      b = a;
      a = tt1;
      h = g;
      g = rotl(f, 19);
      f = e;
      e = p0(tt2);
    }
    v[0] ^= a;
    v[1] ^= b;
    v[2] ^= c;
    v[3] ^= d;
    v[4] ^= e;
    v[5] ^= f;
    v[6] ^= g;
    v[7] ^= h;
  }
  final Uint8List out = Uint8List(32);
  for (int i = 0; i < 8; i++) {
    out[i * 4] = (v[i] >>> 24) & 0xff;
    out[i * 4 + 1] = (v[i] >>> 16) & 0xff;
    out[i * 4 + 2] = (v[i] >>> 8) & 0xff;
    out[i * 4 + 3] = v[i] & 0xff;
  }
  return out;
}

/// 常用设备（base-user-dev 列表项，字段灵活解析）。
class ShowerDevice {
  final String deviceCode;
  final String remark;
  final String useCase;
  final String connectMode;
  final Map<String, dynamic> raw;

  const ShowerDevice({
    required this.deviceCode,
    this.remark = '',
    this.useCase = '',
    this.connectMode = '',
    this.raw = const <String, dynamic>{},
  });

  String get displayName => remark.isNotEmpty ? remark : deviceCode;

  /// SCP 为网络远程开阀设备（页面 JS 以 useCase 含 SCP 判定）。
  bool get isRemote => useCase.contains('SCP');

  factory ShowerDevice.fromJson(Map<String, dynamic> json) => ShowerDevice(
    deviceCode: json['deviceCode']?.toString() ?? '',
    remark: json['remark']?.toString() ?? '',
    useCase: json['useCase']?.toString() ?? '',
    connectMode: json['connectMode']?.toString() ?? '',
    raw: json,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'deviceCode': deviceCode,
    'remark': remark,
    'useCase': useCase,
    'connectMode': connectMode,
  };
}

/// 设备状态（device-remote/sc 返回）。
class ShowerDeviceState {
  /// deviceState 原值：0 不存在 1 故障 2 可使用 3 他人使用中
  /// 4 自己使用中 5 开阀失败 9 余额不足 99 离线 100 获取失败。
  final int state;
  final String deviceCode;
  final String remark;
  final int usedTimeSec;
  final String transactionId;
  final Map<String, dynamic> raw;

  const ShowerDeviceState({
    required this.state,
    this.deviceCode = '',
    this.remark = '',
    this.usedTimeSec = 0,
    this.transactionId = '',
    this.raw = const <String, dynamic>{},
  });

  bool get isUsing => state == 4;
  bool get isAvailable => state == 2;

  factory ShowerDeviceState.fromJson(Map<String, dynamic> json) {
    int toInt(Object? v) =>
        v is num ? v.toInt() : int.tryParse(v?.toString() ?? '') ?? -1;
    return ShowerDeviceState(
      state: toInt(json['deviceState']),
      deviceCode: json['deviceCode']?.toString() ?? '',
      remark: json['remark']?.toString() ?? '',
      usedTimeSec: toInt(json['usedTime']) < 0
          ? 0
          : toInt(json['usedTime']),
      transactionId: json['transactionId']?.toString() ?? '',
      raw: json,
    );
  }
}

class WanxiaoShowerException implements Exception {
  final String message;

  /// 登录态失效（401），需要重新同步登录。
  final bool authExpired;

  const WanxiaoShowerException(this.message, {this.authExpired = false});

  @override
  String toString() => message;
}

class WanxiaoShowerService {
  static const String _base = 'https://ncap.pxu.edu.cn';
  // HTTP 头只能 ASCII：UA 里不能带中文（此前 lyAppName/I萍院
  // 会让 HttpClient 直接抛错，表现为 DioExceptionType.unknown）。
  static const String _userAgent =
      'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36 '
      'lyAppVersion/3.2.0_67 lySource/lyydxy';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 25),
      responseType: ResponseType.plain,
      validateStatus: (int? status) => true,
    ),
  )..httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final HttpClient client = HttpClient();
        // 学校站证书链可能不全：仅对 ncap.pxu.edu.cn 放宽校验，
        // 其他域名仍走系统校验。
        client.badCertificateCallback =
            (X509Certificate cert, String host, int port) =>
                host == 'ncap.pxu.edu.cn';
        return client;
      },
    );

  // ───────────── 本地存储（按萍苑通账号隔离） ─────────────

  Future<String> _slot() async {
    final AccountManager manager = AccountManager();
    await manager.init();
    return manager.activeAccount?.id ?? 'default';
  }

  Future<String?> loadToken() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? token = prefs.getString(
      'wanxiao_shower_token_${await _slot()}',
    );
    return (token == null || token.isEmpty) ? null : token;
  }

  Future<void> saveToken(String token) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString('wanxiao_shower_token_${await _slot()}', token);
  }

  Future<void> clearToken() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.remove('wanxiao_shower_token_${await _slot()}');
  }

  /// 首页卡片摘要缓存（余额/设备/状态文案）。
  Future<(String, int?)> loadSummary() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String slot = await _slot();
    return (
      prefs.getString('wanxiao_shower_summary_$slot') ?? '',
      prefs.getInt('wanxiao_shower_summary_at_$slot'),
    );
  }

  Future<void> saveSummary(String summary) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String slot = await _slot();
    await prefs.setString('wanxiao_shower_summary_$slot', summary);
    await prefs.setInt(
      'wanxiao_shower_summary_at_$slot',
      DateTime.now().millisecondsSinceEpoch,
    );
  }

  // ───────────── 签名与请求 ─────────────

  /// Signdata：Captcha 后 8 位 + "300248" + 前 8 位，按十六进制
  /// 解码为字节后 SM3，输出大写十六进制（页面 JS getSmData）。
  static String _sign(String captcha) {
    final String mixed =
        '${captcha.substring(8)}300248${captcha.substring(0, 8)}';
    final List<int> bytes = <int>[];
    for (int i = 0; i + 1 < mixed.length; i += 2) {
      bytes.add(int.parse(mixed.substring(i, i + 2), radix: 16));
    }
    return sm3Hash(
      bytes,
    ).map((int b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
  }

  static String _captcha() {
    const String chars = '0123456789ABCDEF';
    final Random random = Random.secure();
    return List<String>.generate(
      16,
      (_) => chars[random.nextInt(chars.length)],
    ).join();
  }

  /// 区分错误类型展示，不再只报 DioExceptionType.unknown。
  static String _describeDioError(DioException e) {
    final Object? cause = e.error;
    final String detail = cause?.toString() ?? e.message ?? '';
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return '连接用水服务超时，请检查网络后重试';
      case DioExceptionType.badCertificate:
        return '用水服务证书校验失败，请稍后再试（$detail）';
      case DioExceptionType.connectionError:
        return '无法连接用水服务（ncap.pxu.edu.cn），'
            '请检查网络或稍后再试';
      case DioExceptionType.badResponse:
        return '用水服务返回异常（HTTP ${e.response?.statusCode}）';
      case DioExceptionType.cancel:
        return '请求已取消';
      case DioExceptionType.unknown:
        if (cause is HandshakeException || cause is TlsException) {
          return '用水服务 TLS 握手失败，可能是证书问题，请稍后再试';
        }
        if (cause is SocketException) {
          return '无法连接用水服务，请检查网络后重试';
        }
        return '网络请求失败${detail.isEmpty ? '' : '：$detail'}';
    }
  }

  Future<dynamic> _call(
    String method,
    String path, {
    Map<String, Object?> query = const <String, Object?>{},
    Map<String, Object?>? body,
  }) async {
    final String? token = await loadToken();
    if (token == null) {
      throw const WanxiaoShowerException(
        '尚未同步完美校园水卡登录态',
        authExpired: true,
      );
    }
    final String captcha = _captcha();
    final Response<dynamic> response;
    try {
      response = await _dio.request<dynamic>(
        '$_base$path',
        queryParameters: query.isEmpty ? null : query,
        data: body == null ? null : jsonEncode(body),
        options: Options(
          method: method,
          headers: <String, String>{
            'Authorization': 'Bearer $token',
            'Captcha': captcha,
            'Signdata': _sign(captcha),
            'User-Agent': _userAgent,
            'Referer': '$_base/user/',
            'Origin': _base,
            'Accept': 'application/json, text/plain, */*',
            if (body != null) 'Content-Type': 'application/json',
          },
        ),
      );
    } on DioException catch (e) {
      throw WanxiaoShowerException(_describeDioError(e));
    }
    final String text = response.data?.toString() ?? '';
    if (response.statusCode == 401 || response.statusCode == 403) {
      await clearToken();
      throw const WanxiaoShowerException(
        '水卡登录态已失效，请重新同步登录',
        authExpired: true,
      );
    }
    Map<String, dynamic> json;
    try {
      json = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      throw WanxiaoShowerException(
        '服务器返回异常（HTTP ${response.statusCode}）',
      );
    }
    final int code = (json['code'] as num?)?.toInt() ?? -1;
    if (code == 401) {
      await clearToken();
      throw const WanxiaoShowerException(
        '水卡登录态已失效，请重新同步登录',
        authExpired: true,
      );
    }
    if (code != 200) {
      throw WanxiaoShowerException(
        json['msg']?.toString() ?? json['message']?.toString() ?? '请求失败（$code）',
      );
    }
    return json['data'];
  }

  // ───────────── 接口 ─────────────

  /// 账户余额（元）。
  Future<double?> fetchBalance() async {
    final dynamic data = await _call(
      'GET',
      '/api/v1/app/account-user-data/getAccountBalance',
    );
    if (data is Map) {
      final Object? balance = data['balance'];
      if (balance is num) return balance.toDouble();
      return double.tryParse(balance?.toString() ?? '');
    }
    return null;
  }

  /// 用户信息（含 contractStatus 签约状态，字段以实际返回为准）。
  Future<Map<String, dynamic>> fetchUserData() async {
    final dynamic data = await _call(
      'GET',
      '/api/v1/app/base-user/getUserData',
      query: const <String, Object?>{'hostFlag': 'entranceWx'},
    );
    return data is Map
        ? Map<String, dynamic>.from(data)
        : <String, dynamic>{};
  }

  /// 常用设备列表。
  Future<List<ShowerDevice>> fetchDevices() async {
    final dynamic data = await _call(
      'GET',
      '/api/v1/app/base-user-dev',
      query: const <String, Object?>{'pageSize': 10, 'pageIndex': 1},
    );
    final List<dynamic> list = data is Map && data['list'] is List
        ? data['list'] as List<dynamic>
        : data is List
        ? data
        : const <dynamic>[];
    return <ShowerDevice>[
      for (final dynamic item in list)
        if (item is Map)
          ShowerDevice.fromJson(Map<String, dynamic>.from(item)),
    ].where((ShowerDevice d) => d.deviceCode.isNotEmpty).toList();
  }

  /// 今日用水记录（原始列表，字段以实际返回为准）。
  Future<List<Map<String, dynamic>>> fetchTodayRecords() async {
    final dynamic data = await _call(
      'GET',
      '/api/v1/app/base-bath-room/todayRecord',
    );
    final List<dynamic> list = data is List
        ? data
        : data is Map && data['list'] is List
        ? data['list'] as List<dynamic>
        : const <dynamic>[];
    return <Map<String, dynamic>>[
      for (final dynamic item in list)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// 设备状态；[deviceCode] 为空时查自己正在使用的设备
  /// （无进行中订单时服务器可能返回 403/空，调用方需容错）。
  Future<ShowerDeviceState?> fetchDeviceState([String deviceCode = '']) async {
    final String path = deviceCode.isEmpty
        ? '/api/v1/app/device-remote/sc'
        : '/api/v1/app/device-remote/sc/${Uri.encodeComponent(deviceCode)}';
    final dynamic data = await _call('GET', path);
    if (data is Map && data.isNotEmpty) {
      return ShowerDeviceState.fromJson(Map<String, dynamic>.from(data));
    }
    return null;
  }

  /// 开阀（开始使用）。返回服务器 data；ok=false 时 code 为
  /// 失败原因码。开阀即开始计费，调用前必须经用户确认。
  Future<Map<String, dynamic>> openValve(String deviceCode) async {
    final dynamic data = await _call(
      'POST',
      '/api/v1/app/device-remote/sc/open',
      body: <String, Object?>{
        'deviceCode': deviceCode,
        'transactionId': '',
        'openType': 0,
      },
    );
    return data is Map
        ? Map<String, dynamic>.from(data)
        : <String, dynamic>{};
  }

  /// 关阀（结束使用），结算本次用水。
  Future<Map<String, dynamic>> closeValve(String deviceCode) async {
    final dynamic data = await _call(
      'POST',
      '/api/v1/app/device-remote/sc/close',
      body: <String, Object?>{'deviceCode': deviceCode},
    );
    return data is Map
        ? Map<String, dynamic>.from(data)
        : <String, dynamic>{};
  }

  /// 状态/失败码文案（页面 JS devStatusArr 与开/关阀分支）。
  static String stateLabel(int state) => switch (state) {
    0 => '设备不存在',
    1 => '设备故障',
    2 => '可使用',
    3 => '他人使用中',
    4 => '使用中',
    5 => '设备离线',
    6 => '状态获取失败',
    7 => '支付中',
    9 => '余额不足，请先充值',
    99 => '设备离线',
    100 => '状态获取失败，请稍后再试',
    _ => '状态未知（$state）',
  };
}
