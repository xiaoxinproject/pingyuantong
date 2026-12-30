/// 完美校园智能水电（宿舍水电查询）。
///
/// 接口为完美校园 xqh5 智能水电服务 SWAEServlet，只做查询、
/// 不做充值缴费。萍乡学院 customercode=2468 由一卡通 H5
/// 跳转轨迹与 localStorage 三处一致确认（2026-12-30 真机探测）。
///
/// 请求/响应形态参考公开资料核对后 Dart 独立复刻：
/// - Apifox 共享文档「完美校园 API」（s.apifox.cn）
/// - 开源项目 DragonYH/astrbot_plugin_wanxiao_electricity
///   （AGPL-3.0，仅参考接口字段事实，未复制代码）
/// - 开源项目 ZCST_EletricityReminder 的接口说明
/// 请求姿势按开源实现核对：POST 表单体
/// param=JSON&customercode&method&command=JBSWaterElecService，
/// 带 Referer、X-Requested-With 与完美校园 WebView UA；
/// timestamp 为 yyyyMMddHHmmssfff。日报 cmd=getstroomday
/// （businesstype 0=电，data[] 含 statdate/dayuse/odd/sumse）。
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_manager.dart';

/// 宿舍水电配置（按当前萍苑通账号隔离存储，切换不串号）。
class WanxiaoWaterConfig {
  /// 查询账号：默认当前教务账号学号；部分学校是完美校园
  /// outid（一般为身份证号），只存本机。
  String account;

  /// 学校代码 customercode，萍乡学院预填 2468，可改。
  String customerCode;

  /// 记住的选中房间。
  String selectedRoomVerify;
  String selectedRoomName;

  /// 首页卡片摘要缓存（上次查询结果）。
  String cachedSummary;
  int? cachedAtMs;

  /// 低电量提醒阈值（度），默认 10。
  double lowThreshold;

  /// 上次低电量通知去重键（房间+日期），避免反复弹。
  String lastLowAlertKey;

  /// 上次表读数/日报缓存 JSON（离线或接口失败时展示）。
  String cachedMetersJson;
  String cachedDailyJson;

  WanxiaoWaterConfig({
    this.account = '',
    this.customerCode = '2468',
    this.selectedRoomVerify = '',
    this.selectedRoomName = '',
    this.cachedSummary = '',
    this.cachedAtMs,
    this.lowThreshold = 10,
    this.lastLowAlertKey = '',
    this.cachedMetersJson = '',
    this.cachedDailyJson = '',
  });

  bool get isConfigured => account.trim().isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'account': account,
    'customerCode': customerCode,
    'selectedRoomVerify': selectedRoomVerify,
    'selectedRoomName': selectedRoomName,
    'cachedSummary': cachedSummary,
    'cachedAtMs': cachedAtMs,
    'lowThreshold': lowThreshold,
    'lastLowAlertKey': lastLowAlertKey,
    'cachedMetersJson': cachedMetersJson,
    'cachedDailyJson': cachedDailyJson,
  };

  factory WanxiaoWaterConfig.fromJson(Map<String, dynamic> json) {
    String s(String key) => json[key]?.toString() ?? '';
    return WanxiaoWaterConfig(
      account: s('account'),
      customerCode: s('customerCode').isEmpty ? '2468' : s('customerCode'),
      selectedRoomVerify: s('selectedRoomVerify'),
      selectedRoomName: s('selectedRoomName'),
      cachedSummary: s('cachedSummary'),
      cachedAtMs: (json['cachedAtMs'] as num?)?.toInt(),
      lowThreshold: (json['lowThreshold'] as num?)?.toDouble() ?? 10,
      lastLowAlertKey: s('lastLowAlertKey'),
      cachedMetersJson: s('cachedMetersJson'),
      cachedDailyJson: s('cachedDailyJson'),
    );
  }
}

/// 一块表（电/水）的读数，字段以接口实际返回为准、灵活解析。
class WanxiaoMeter {
  /// 电 / 水 / 空（未知）。
  final String typeLabel;
  final String deviceName;

  /// 剩余量 odd。
  final String odd;

  /// 已用量 use（绑定房间明细里有）。
  final String use;

  /// 今日用量 todayuse（h5 首页数据里有）。
  final String todayUse;

  /// 累计购入 sumbuy。
  final String sumBuy;

  /// 状态 status 原值（1 正常、0 异常/欠费，见公开说明）。
  final String status;

  /// 原始字段（诊断/兜底展示用）。
  final Map<String, dynamic> raw;

  const WanxiaoMeter({
    this.typeLabel = '',
    this.deviceName = '',
    this.odd = '',
    this.use = '',
    this.todayUse = '',
    this.sumBuy = '',
    this.status = '',
    this.raw = const <String, dynamic>{},
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'typeLabel': typeLabel,
    'deviceName': deviceName,
    'odd': odd,
    'use': use,
    'todayUse': todayUse,
    'sumBuy': sumBuy,
    'status': status,
  };

  factory WanxiaoMeter.fromJson(Map<String, dynamic> json) {
    String s(String k) => json[k]?.toString() ?? '';
    return WanxiaoMeter(
      typeLabel: s('typeLabel'),
      deviceName: s('deviceName'),
      odd: s('odd'),
      use: s('use'),
      todayUse: s('todayUse'),
      sumBuy: s('sumBuy'),
      status: s('status'),
    );
  }

  double? get oddValue => double.tryParse(odd);
  double? get useValue => double.tryParse(use);

  String get title {
    if (typeLabel.isNotEmpty && deviceName.isNotEmpty) {
      return '$typeLabel · $deviceName';
    }
    if (typeLabel.isNotEmpty) return '$typeLabel表';
    if (deviceName.isNotEmpty) return deviceName;
    return '水电表';
  }
}

/// 绑定房间。
class WanxiaoRoom {
  final String name;
  final String roomVerify;

  /// getbindroom 明细（detaillist）解析出的表读数，可能为空。
  final List<WanxiaoMeter> meters;

  const WanxiaoRoom({
    required this.name,
    required this.roomVerify,
    this.meters = const <WanxiaoMeter>[],
  });
}

/// 一次查询结果（房间列表 + 原始数据诊断文本，账号已打码）。
class WanxiaoQueryResult {
  final List<WanxiaoRoom> rooms;
  final String rawBindRoom;
  const WanxiaoQueryResult({required this.rooms, required this.rawBindRoom});
}

/// 房间详情结果（h5_getstuindexpage）。
class WanxiaoRoomDetail {
  final List<WanxiaoMeter> meters;
  final String raw;
  const WanxiaoRoomDetail({required this.meters, required this.raw});
}

/// 日报一条（getstroomday data[]）。
class WanxiaoDailyRecord {
  final String date; // yyyy-MM-dd
  final double dayUse;
  final double? odd;
  final double? sumUse; // 累计读数 sumse
  const WanxiaoDailyRecord({
    required this.date,
    required this.dayUse,
    this.odd,
    this.sumUse,
  });
  Map<String, dynamic> toJson() => <String, dynamic>{
    'date': date,
    'dayUse': dayUse,
    'odd': odd,
    'sumUse': sumUse,
  };
  factory WanxiaoDailyRecord.fromJson(Map<String, dynamic> json) =>
      WanxiaoDailyRecord(
        date: json['date']?.toString() ?? '',
        dayUse: (json['dayUse'] as num?)?.toDouble() ?? 0,
        odd: (json['odd'] as num?)?.toDouble(),
        sumUse: (json['sumUse'] as num?)?.toDouble(),
      );
}

class WanxiaoWaterException implements Exception {
  final String message;
  const WanxiaoWaterException(this.message);
  @override
  String toString() => message;
}

class WanxiaoWaterService {
  static const String _apiUrl =
      'https://xqh5.17wanxiao.com/smartWaterAndElectricityService/SWAEServlet';
  static const String _userAgent =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Version/4.0 Chrome/127.0.6533.103 '
      'Mobile Safari/537.36 Wanxiao/5.8.6';
  static const String _referer =
      'https://xqh5.17wanxiao.com/userwaterelecmini/index.html';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 25),
      responseType: ResponseType.plain,
      validateStatus: (int? status) => true,
    ),
  );

  // ───────────── 本地存储（按萍苑通账号隔离） ─────────────

  Future<String> _slotKey() async {
    final AccountManager manager = AccountManager();
    await manager.init();
    final String slot = manager.activeAccount?.id ?? 'default';
    return 'wanxiao_water_config_$slot';
  }

  /// 默认账号取当前萍苑通教务账号学号。
  Future<String> _defaultAccount() async {
    final AccountManager manager = AccountManager();
    await manager.init();
    return manager.activeAccount?.username ?? '';
  }

  Future<WanxiaoWaterConfig> loadConfig() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? raw = prefs.getString(await _slotKey());
    WanxiaoWaterConfig config;
    if (raw == null || raw.isEmpty) {
      config = WanxiaoWaterConfig();
    } else {
      try {
        config = WanxiaoWaterConfig.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
      } catch (_) {
        config = WanxiaoWaterConfig();
      }
    }
    if (config.account.trim().isEmpty) {
      config.account = await _defaultAccount();
    }
    return config;
  }

  Future<void> saveConfig(WanxiaoWaterConfig config) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(await _slotKey(), jsonEncode(config.toJson()));
  }

  // ───────────── 接口 ─────────────

  String _timestamp() {
    final DateTime now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final String ms = now.millisecond.toString().padLeft(3, '0');
    return '${now.year}${two(now.month)}${two(now.day)}'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}$ms';
  }

  String _maskAccount(String text, String account) {
    if (account.isEmpty) return text;
    final String masked = account.length <= 4
        ? '****'
        : '${account.substring(0, 2)}****'
              '${account.substring(account.length - 2)}';
    return text.replaceAll(account, masked);
  }

  /// 发一次 SWAEServlet 请求，返回内层 body 与打码原始文本。
  Future<(Map<String, dynamic>, String)> _call(
    WanxiaoWaterConfig config,
    String cmd,
    Map<String, Object?> payload,
  ) async {
    final String account = config.account.trim();
    final Map<String, Object?> body = <String, Object?>{
      'cmd': cmd,
      ...payload,
      'timestamp': _timestamp(),
    };
    final Map<String, String> params = <String, String>{
      'param': jsonEncode(body),
      'customercode': config.customerCode.trim(),
      'method': cmd,
      'command': 'JBSWaterElecService',
    };
    final Response<dynamic> response;
    try {
      response = await _dio.post<dynamic>(
        _apiUrl,
        data: params,
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: <String, String>{
            'User-Agent': _userAgent,
            'Referer': _referer,
            'X-Requested-With': 'com.newcapec.mobile.ncp',
            'Accept': '*/*',
          },
        ),
      );
    } on DioException catch (e) {
      throw WanxiaoWaterException('网络请求失败：${e.message ?? e.type}');
    }
    final String text = response.data?.toString() ?? '';
    final String maskedRaw = _maskAccount(text, account);
    if (response.statusCode != 200) {
      throw WanxiaoWaterException(
        '服务器返回 HTTP ${response.statusCode}'
        '${maskedRaw.isEmpty ? '' : '：${maskedRaw.length > 300 ? maskedRaw.substring(0, 300) : maskedRaw}'}',
      );
    }
    final dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      throw WanxiaoWaterException(
        '接口响应不是 JSON：'
        '${maskedRaw.length > 300 ? maskedRaw.substring(0, 300) : maskedRaw}',
      );
    }
    if (decoded is! Map) {
      throw const WanxiaoWaterException('接口响应格式错误');
    }
    final Map<String, dynamic> outer = Map<String, dynamic>.from(decoded);
    String serverMsg(Map<dynamic, dynamic> map) {
      for (final String key in <String>[
        'msg',
        'message',
        'errmsg',
        'error',
        'resultmsg',
      ]) {
        final dynamic v = map[key];
        if (v != null && v.toString().trim().isNotEmpty) {
          return v.toString().trim();
        }
      }
      return '';
    }

    if (outer.containsKey('code_') && outer['code_'].toString() != '0') {
      final String msg = serverMsg(outer);
      throw WanxiaoWaterException(
        '接口返回失败（code_=${outer['code_']}）'
        '${msg.isEmpty ? '' : '：$msg'}',
      );
    }
    dynamic inner = outer['body'] ?? outer;
    if (inner is String) {
      try {
        inner = jsonDecode(inner);
      } catch (_) {
        throw const WanxiaoWaterException('接口响应 body 不是 JSON');
      }
    }
    if (inner is! Map) {
      throw const WanxiaoWaterException('接口响应格式错误');
    }
    final Map<String, dynamic> innerMap = Map<String, dynamic>.from(inner);
    final dynamic result = innerMap['result'];
    if (result != null && result.toString() != '0') {
      final String msg = serverMsg(innerMap);
      throw WanxiaoWaterException(
        '接口返回失败（result=$result）${msg.isEmpty ? '' : '：$msg'}',
      );
    }
    return (innerMap, maskedRaw);
  }

  String _pick(Map<dynamic, dynamic> map, List<String> keys) {
    for (final String key in keys) {
      final dynamic value = map[key];
      if (value != null && value.toString().trim().isNotEmpty) {
        return value.toString().trim();
      }
    }
    return '';
  }

  WanxiaoMeter _parseMeter(Map<dynamic, dynamic> item) {
    final String type = _pick(item, <String>['bussnesstype', 'businesstype']);
    final String deviceName = _pick(item, <String>['devicename', 'deviceName']);
    String label = '';
    if (type == '0') {
      label = '电';
    } else if (type == '1') {
      label = '水';
    } else if (deviceName.contains('水')) {
      label = '水';
    } else if (deviceName.contains('电')) {
      label = '电';
    }
    return WanxiaoMeter(
      typeLabel: label,
      deviceName: deviceName,
      odd: _pick(item, <String>['odd']),
      use: _pick(item, <String>['use']),
      todayUse: _pick(item, <String>['todayuse', 'todayUse']),
      sumBuy: _pick(item, <String>['sumbuy', 'sumBuy']),
      status: _pick(item, <String>['status']),
      raw: Map<String, dynamic>.from(item),
    );
  }

  List<WanxiaoMeter> _parseMeters(dynamic list) {
    if (list is! List) return const <WanxiaoMeter>[];
    return list.whereType<Map<dynamic, dynamic>>().map(_parseMeter).toList();
  }

  WanxiaoRoom _parseRoom(Map<dynamic, dynamic> item, int index) {
    final String name = _pick(item, <String>[
      'roomfullname',
      'roomname',
      'roomName',
      'room_name',
      'room',
      'dormname',
      'dormName',
    ]);
    return WanxiaoRoom(
      name: name.isEmpty ? '房间 ${index + 1}' : name,
      roomVerify: _pick(item, <String>['roomverify', 'roomVerify']),
      meters: _parseMeters(item['detaillist'] ?? item['modlist']),
    );
  }

  /// 查账号绑定房间（getbindroom）。
  Future<WanxiaoQueryResult> fetchBoundRooms(WanxiaoWaterConfig config) async {
    final (Map<String, dynamic> body, String raw) = await _call(
      config,
      'getbindroom',
      <String, Object?>{'account': config.account.trim()},
    );
    final String existFlag = body['existflag']?.toString().trim() ?? '';
    final List<WanxiaoRoom> rooms = <WanxiaoRoom>[];
    if (existFlag == '0') {
      return WanxiaoQueryResult(rooms: rooms, rawBindRoom: raw);
    }
    final dynamic roomList = body['roomlist'];
    if (roomList is List && roomList.isNotEmpty) {
      for (int i = 0; i < roomList.length; i++) {
        final dynamic item = roomList[i];
        if (item is Map) rooms.add(_parseRoom(item, i));
      }
    } else if (body['roomverify'] != null) {
      rooms.add(_parseRoom(body, 0));
    }
    rooms.removeWhere((WanxiaoRoom r) => r.roomVerify.isEmpty);
    return WanxiaoQueryResult(rooms: rooms, rawBindRoom: raw);
  }

  /// 查指定房间水电详情（h5_getstuindexpage）。
  Future<WanxiaoRoomDetail> fetchRoomDetail(
    WanxiaoWaterConfig config,
    String roomVerify,
  ) async {
    final (Map<String, dynamic> body, String raw) = await _call(
      config,
      'h5_getstuindexpage',
      <String, Object?>{
        'roomverify': roomVerify,
        'account': config.account.trim(),
      },
    );
    List<WanxiaoMeter> meters = _parseMeters(body['modlist']);
    if (meters.isEmpty) meters = _parseMeters(body['detaillist']);
    return WanxiaoRoomDetail(meters: meters, raw: raw);
  }

  /// 拉日报（getstroomday）：近 [days] 天每日用量。
  /// businessType 0=电、1=水。失败抛异常，由调用方静默降级。
  Future<List<WanxiaoDailyRecord>> fetchDaily(
    WanxiaoWaterConfig config,
    String roomVerify, {
    String businessType = '0',
    int days = 90,
  }) async {
    final DateTime now = DateTime.now();
    final DateTime start = now.subtract(Duration(days: days - 1));
    String fmt(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
    final (
      Map<String, dynamic> body,
      String _,
    ) = await _call(config, 'getstroomday', <String, Object?>{
      'businesstype': businessType,
      'roomverify': roomVerify,
      'account': config.account.trim(),
      'starttime': fmt(start),
      'endtime': fmt(now),
      'page': 1,
      'pagesize': 250,
    });
    final dynamic data = body['data'];
    final Map<String, WanxiaoDailyRecord> byDate =
        <String, WanxiaoDailyRecord>{};
    if (data is List) {
      for (final dynamic item in data) {
        if (item is! Map) continue;
        final String date = _pick(item, <String>['statdate', 'date']);
        final double? dayUse = double.tryParse(
          _pick(item, <String>['dayuse', 'dayUse']),
        );
        if (date.length != 10 || dayUse == null || dayUse < 0) continue;
        byDate[date] = WanxiaoDailyRecord(
          date: date,
          dayUse: dayUse,
          odd: double.tryParse(_pick(item, <String>['odd'])),
          sumUse: double.tryParse(_pick(item, <String>['sumse', 'sumuse'])),
        );
      }
    }
    final List<WanxiaoDailyRecord> list = byDate.values.toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    return list;
  }

  /// 首页卡片摘要：电/水剩余量。
  static String summaryOf(List<WanxiaoMeter> meters) {
    final List<String> parts = <String>[];
    for (final WanxiaoMeter meter in meters) {
      if (meter.odd.isEmpty) continue;
      final String label = meter.typeLabel.isEmpty
          ? '剩余'
          : '${meter.typeLabel}剩余';
      parts.add('$label ${meter.odd} ${meter.typeLabel == '水' ? '吨' : '度'}');
    }
    return parts.join(' · ');
  }
}
