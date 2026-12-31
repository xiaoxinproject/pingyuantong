/// 「我去图书馆」(TraceInt) 图书馆座位服务。
///
/// 协议参考开源项目 EJianZQ/IGoLibrary（MIT）与
/// a164759920/I_Goto_Library（MIT）的实现：微信 OAuth 一次性 code
/// 换 Authorization + SERVERID 两枚 Cookie，之后全部操作走单一
/// GraphQL 端点。Cookie 只存本机 SharedPreferences，不上传。
/// 仅供学习研究，使用请遵守学校图书馆与平台规则。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'traceint_web_executor.dart';

/// TraceInt 接口异常，message 为服务器原样提示。
class TraceIntException implements Exception {
  final String message;

  /// 是否为登录失效（code=40001 access denied 等）。
  final bool authDenied;

  /// 服务器错误码（可能为空）。
  final int? code;

  /// 服务器要求输入验证码（退座/预约等操作），UI 应弹验证码后重试。
  final bool needsCaptcha;

  /// 服务器风控拦截（「访问行为异常，请求已拦截」），应暂停重试。
  final bool riskBlocked;

  const TraceIntException(
    this.message, {
    this.authDenied = false,
    this.code,
    this.needsCaptcha = false,
    this.riskBlocked = false,
  });

  /// 是否为风控拦截文案。
  static bool isRiskBlockedText(String text) =>
      text.contains('访问行为异常') ||
      text.contains('请求已拦截') ||
      text.contains('行为异常');

  /// 风控拦截时的友好提示（保留服务器编号供联系管理员）。
  static String riskBlockedMessage(String raw) {
    final RegExpMatch? id = RegExp(r'【(\d+)】').firstMatch(raw);
    return '服务器风控拦截了这次请求${id != null ? '（编号 ${id.group(1)}）' : ''}。'
        '请先停几分钟不要反复点，可点「官方页」在官方预约页手动操作；'
        '如持续拦截，可能是账号/IP 被标记需冷却，'
        '请携带编号联系图书馆管理员核查。';
  }

  /// 由服务器原样文案构造，自动识别风控拦截并换友好提示。
  factory TraceIntException.fromMessage(String msg) {
    if (isRiskBlockedText(msg)) {
      return TraceIntException(riskBlockedMessage(msg), riskBlocked: true);
    }
    return TraceIntException(
      msg,
      needsCaptcha:
          msg.contains('验证码') || msg.toLowerCase().contains('captcha'),
    );
  }

  @override
  String toString() => message;
}

/// 本地保存的图书馆登录会话。
class LibrarySession {
  /// "Authorization=...; SERVERID=..." 形式的 Cookie 串。
  final String cookie;

  /// JWT 过期时间（解析不到为 null）。
  final DateTime? expiresAt;

  /// 登录后服务器返回的姓名/学号/学校（可能为空）。
  final String? userName;
  final String? studentNo;
  final String? schoolName;

  /// 锁定的场馆（可选）。
  final int? lockedLibId;
  final String? lockedLibName;

  const LibrarySession({
    required this.cookie,
    this.expiresAt,
    this.userName,
    this.studentNo,
    this.schoolName,
    this.lockedLibId,
    this.lockedLibName,
  });

  bool get isExpired =>
      expiresAt != null && !expiresAt!.isAfter(DateTime.now());

  LibrarySession copyWith({
    String? cookie,
    DateTime? expiresAt,
    String? userName,
    String? studentNo,
    String? schoolName,
    int? lockedLibId,
    String? lockedLibName,
    bool clearLockedLib = false,
  }) {
    return LibrarySession(
      cookie: cookie ?? this.cookie,
      expiresAt: expiresAt ?? this.expiresAt,
      userName: userName ?? this.userName,
      studentNo: studentNo ?? this.studentNo,
      schoolName: schoolName ?? this.schoolName,
      lockedLibId: clearLockedLib ? null : (lockedLibId ?? this.lockedLibId),
      lockedLibName: clearLockedLib
          ? null
          : (lockedLibName ?? this.lockedLibName),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'cookie': cookie,
    'expiresAt': expiresAt?.toIso8601String(),
    'userName': userName,
    'studentNo': studentNo,
    'schoolName': schoolName,
    'lockedLibId': lockedLibId,
    'lockedLibName': lockedLibName,
  };

  factory LibrarySession.fromJson(Map<String, dynamic> json) {
    final String? exp = json['expiresAt'] as String?;
    return LibrarySession(
      cookie: json['cookie'] as String? ?? '',
      expiresAt: exp == null ? null : DateTime.tryParse(exp),
      userName: json['userName'] as String?,
      studentNo: json['studentNo'] as String?,
      schoolName: json['schoolName'] as String?,
      lockedLibId: (json['lockedLibId'] as num?)?.toInt(),
      lockedLibName: json['lockedLibName'] as String?,
    );
  }
}

/// 场馆信息。
class TraceIntLib {
  final int libId;
  final String libName;
  final String libFloor;
  final bool isOpen;
  final int seatsTotal;
  final int seatsUsed;
  final int seatsBooking;
  final String? openTimeStr;
  final String? closeTimeStr;

  const TraceIntLib({
    required this.libId,
    required this.libName,
    required this.libFloor,
    required this.isOpen,
    required this.seatsTotal,
    required this.seatsUsed,
    required this.seatsBooking,
    this.openTimeStr,
    this.closeTimeStr,
  });

  int get seatsFree {
    final int free = seatsTotal - seatsUsed - seatsBooking;
    return free < 0 ? 0 : free;
  }

  String get displayName =>
      libFloor.isEmpty || libFloor == '0' ? libName : '$libName · $libFloor';
}

/// 座位图中的一个元素（座位或设施）。
class TraceIntSeat {
  final int x;
  final int y;
  final String key;
  final int type;
  final String name;

  /// 细状态：1 空闲 2 平台已选 3 有人 4 暂离，设施 0。
  final int? seatStatus;

  /// true = 被占，可预约只看它。
  final bool occupied;

  const TraceIntSeat({
    required this.x,
    required this.y,
    required this.key,
    required this.type,
    required this.name,
    required this.seatStatus,
    required this.occupied,
  });

  bool get isSeat => type == 1;
  bool get isFree => isSeat && !occupied;
}

/// 场馆座位图。
class TraceIntLayout {
  final int libId;
  final String libName;
  final bool isOpen;
  final int seatsTotal;
  final int seatsUsed;
  final int seatsBooking;
  final int maxX;
  final int maxY;
  final List<TraceIntSeat> seats;

  const TraceIntLayout({
    required this.libId,
    required this.libName,
    required this.isOpen,
    required this.seatsTotal,
    required this.seatsUsed,
    required this.seatsBooking,
    required this.maxX,
    required this.maxY,
    required this.seats,
  });

  int get seatsFree {
    final int free = seatsTotal - seatsUsed - seatsBooking;
    return free < 0 ? 0 : free;
  }
}

/// 场馆规则。
class TraceIntRule {
  final String? advanceBooking;
  final String? seatTtlMinutes;
  final String? holdTtlMinutes;
  final String? renewTime;
  final String? openTimeStr;
  final String? closeTimeStr;
  final String? validateTime;

  const TraceIntRule({
    this.advanceBooking,
    this.seatTtlMinutes,
    this.holdTtlMinutes,
    this.renewTime,
    this.openTimeStr,
    this.closeTimeStr,
    this.validateTime,
  });
}

/// 当前预约。
class TraceIntReservation {
  final int? libId;
  final String libName;
  final String libFloor;
  final String seatKey;
  final String seatName;
  final String? date;
  final String? expDateStr;
  final String? validateDate;
  final String? diffStr;
  final int? mistakeNum;

  /// 服务器预约状态码（语义未公开，界面按下方启发式判断并展示原码供核对）。
  final int? status;

  /// Unix 秒：到期 / 签到截止 / 暂离截止（0 或 null 表示无）。
  final int? expDate;
  final int? validateDateTs;
  final int? holdDateTs;

  /// 非空表示服务器禁止二维码签到（原样文案）。
  final String? forbidQrValid;

  const TraceIntReservation({
    this.libId,
    required this.libName,
    required this.libFloor,
    required this.seatKey,
    required this.seatName,
    this.date,
    this.expDateStr,
    this.validateDate,
    this.diffStr,
    this.mistakeNum,
    this.status,
    this.expDate,
    this.validateDateTs,
    this.holdDateTs,
    this.forbidQrValid,
  });

  static int get _nowSec => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// 暂离中：暂离截止时间在未来。
  bool get isHolding => holdDateTs != null && holdDateTs! > _nowSec;

  /// 已签到（启发式）：状态码 >= 2 且不在暂离中。
  /// 状态码语义未经真机确认，界面同时展示原码，签到成功后本地也会标记。
  bool get looksSignedIn => !isHolding && (status ?? 0) >= 2;

  String get displayLib =>
      libFloor.isEmpty || libFloor == '0' ? libName : '$libName · $libFloor';
}

/// 常用座位（服务器 oftenseat.list / 本地收藏共用）。
class TraceIntOftenSeat {
  final int? id;
  final int libId;
  final String libName;
  final String seatKey;
  final String seatName;
  final String? info;
  final int? status;

  const TraceIntOftenSeat({
    this.id,
    required this.libId,
    this.libName = '',
    required this.seatKey,
    this.seatName = '',
    this.info,
    this.status,
  });

  String get displayName {
    // 去重拼接：seatName/info 可能已含场馆名（如
    // 「社会科学阅览室(2)157」），场馆名只出现一次。
    String seat = seatName.trim();
    final String lib = libName.trim();
    if (lib.isNotEmpty) {
      // libName 形如「社会科学阅览室(2) · 3楼」，逐段去重
      for (final String part in lib.split('·')) {
        final String p = part.trim();
        if (p.isNotEmpty && seat.startsWith(p)) {
          seat = seat.substring(p.length).trim();
        }
      }
      if (seat.startsWith(lib)) seat = seat.substring(lib.length).trim();
    }
    final String seatText = seat.isNotEmpty ? '$seat 号座位' : '座位 $seatKey';
    return lib.isEmpty ? seatText : '$lib · $seatText';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'libId': libId,
    'libName': libName,
    'seatKey': seatKey,
    'seatName': seatName,
  };

  factory TraceIntOftenSeat.fromJson(Map<String, dynamic> json) {
    return TraceIntOftenSeat(
      id: (json['id'] as num?)?.toInt(),
      libId: (json['libId'] as num?)?.toInt() ?? 0,
      libName: json['libName'] as String? ?? '',
      seatKey: json['seatKey'] as String? ?? '',
      seatName: json['seatName'] as String? ?? '',
    );
  }
}

/// index 查询结果：当前预约 + 取消令牌 + 用户信息。
class TraceIntIndex {
  final TraceIntReservation? reservation;
  final String? sToken;
  final String? userName;
  final String? studentNo;
  final String? schoolName;
  final String? denyDeadline;
  final List<TraceIntOftenSeat> oftenSeats;

  const TraceIntIndex({
    this.reservation,
    this.sToken,
    this.userName,
    this.studentNo,
    this.schoolName,
    this.denyDeadline,
    this.oftenSeats = const <TraceIntOftenSeat>[],
  });
}

class TraceIntService {
  static const String _sessionKey = 'library_traceint_session';
  static const String _graphqlUrl =
      'https://wechat.v2.traceint.com/index.php/graphql/';
  static const String _authUrlBase =
      'http://wechat.v2.traceint.com/index.php/urlNew/auth.html';
  static const String _returnUrl = 'https://web.traceint.com/web/index.html';

  /// 微信授权二维码内容（与 IGoLibrary 内嵌二维码一致，MIT）。
  static const String wechatAuthUrl =
      'https://open.weixin.qq.com/connect/oauth2/authorize'
      '?appid=wx2996d437cd442527'
      '&redirect_uri=https%3A//wechat.v2.traceint.com/index.php/graphql'
      '%3FoperationName%3Dindex%26query%3Dquery%257BuserAuth%257BtongJi'
      '%257Brank%257D%257D%257D'
      '&response_type=code&scope=snsapi_userinfo&state=1&connect_redirect=1';

  // 与近期更新的 NJX912/libseat 抓包一致的新版微信 UA；
  // 旧 Chrome/81 UA 与新版 App-Version 不匹配易触发风控。
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 NetType/WIFI '
      'MicroMessenger/7.0.20.1781(0x6700143B) WindowsWechat(0x63090a13) '
      'UnifiedPCWindowsWechat(0xf2542035) XWEB/26134 Flue';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 20),
      validateStatus: (_) => true,
      responseType: ResponseType.plain,
    ),
  );

  // ---------------------------------------------------------- 本地会话

  Future<LibrarySession?> loadSession() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? raw = prefs.getString(_sessionKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final LibrarySession session = LibrarySession.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
      return session.cookie.isEmpty ? null : session;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSession(LibrarySession session) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_sessionKey, jsonEncode(session.toJson()));
  }

  Future<void> clearSession() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.remove(_sessionKey);
  }

  // ---------------------------------------------------------- 登录

  /// 从粘贴文本中提取 32 位 code（与 IGoLibrary CodeLinkParser 一致）。
  static String? extractCode(String text) {
    final RegExpMatch? match = RegExp(
      r'code=([A-Za-z0-9]{32})',
      caseSensitive: false,
    ).firstMatch(text);
    return match?.group(1);
  }

  /// 解析 Authorization JWT 的过期时间（expireAt 优先，其次 exp）。
  static DateTime? parseJwtExpiry(String cookie) {
    for (final String part in cookie.split(';')) {
      final String trimmed = part.trim();
      if (!trimmed.startsWith('Authorization=')) continue;
      final String jwt = trimmed.substring('Authorization='.length);
      final List<String> segments = jwt.split('.');
      if (segments.length < 2) return null;
      try {
        String payload = segments[1].replaceAll('-', '+').replaceAll('_', '/');
        while (payload.length % 4 != 0) {
          payload += '=';
        }
        final Map<String, dynamic> json = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(base64.decode(payload))) as Map,
        );
        final num? seconds =
            (json['expireAt'] as num?) ?? (json['exp'] as num?);
        if (seconds == null) return null;
        return DateTime.fromMillisecondsSinceEpoch(seconds.toInt() * 1000);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /// 用一次性 code 换 Cookie 并验证（查场馆列表 + 用户信息）。
  /// 成功后保存会话并返回；失败抛 [TraceIntException]。
  Future<LibrarySession> loginWithCode(String code) async {
    final String url =
        '$_authUrlBase?r=${Uri.encodeComponent(_returnUrl)}'
        '&code=${Uri.encodeComponent(code)}&state=1';

    // 手动跟随重定向，逐跳收集 Set-Cookie（与教务登录经验一致）。
    final Map<String, String> cookies = <String, String>{};
    String currentUrl = url;
    for (int hop = 0; hop < 6; hop++) {
      final Response<dynamic> response;
      try {
        response = await _dio.get<dynamic>(
          currentUrl,
          options: Options(
            followRedirects: false,
            headers: <String, String>{'User-Agent': _userAgent},
          ),
        );
      } on DioException catch (e) {
        throw TraceIntException('获取 Cookie 请求失败：${e.message ?? e.type}');
      }
      _collectSetCookies(response, cookies);
      final int status = response.statusCode ?? 0;
      final String? location = response.headers.value('location');
      if (status >= 300 && status < 400 && location != null) {
        currentUrl = Uri.parse(currentUrl).resolve(location).toString();
        continue;
      }
      break;
    }

    final String? authorization = cookies['Authorization'];
    if (authorization == null || authorization.isEmpty) {
      throw const TraceIntException(
        'Cookie 不包含关键身份信息，可能是 code 已过期或已被使用，请重新扫码复制链接',
      );
    }
    // 保存完整 Cookie 集合（PHPSESSID/SERVERID/Authorization 等）
    // 并原样带上：真实微信会话不止两枚，只带 Authorization+
    // SERVERID 易被风控判定异常（对照 NJX912/libseat 抓包组合）。
    final List<String> parts = <String>[
      for (final MapEntry<String, String> e in cookies.entries)
        if (e.value.isNotEmpty) '${e.key}=${e.value}',
    ];
    final String cookie = parts.join('; ');
    final DateTime? expiresAt = parseJwtExpiry(cookie);
    if (expiresAt != null && !expiresAt.isAfter(DateTime.now())) {
      throw const TraceIntException('登录凭证已过期，请重新扫码复制链接');
    }

    // 验证：场馆列表能通才算登录成功；顺带取用户信息。
    await fetchLibraries(cookie);
    String? userName;
    String? studentNo;
    String? schoolName;
    try {
      final TraceIntIndex index = await fetchIndex(cookie);
      userName = index.userName;
      studentNo = index.studentNo;
      schoolName = index.schoolName;
    } catch (_) {
      // 用户信息取不到不影响登录。
    }

    final LibrarySession? previous = await loadSession();
    final LibrarySession session = LibrarySession(
      cookie: cookie,
      expiresAt: expiresAt,
      userName: userName,
      studentNo: studentNo,
      schoolName: schoolName,
      lockedLibId: previous?.lockedLibId,
      lockedLibName: previous?.lockedLibName,
    );
    await saveSession(session);
    return session;
  }

  /// 取 Cookie 串中某枚的值（无则 null）。
  static String? cookieValue(String cookie, String name) {
    for (final String part in cookie.split(';')) {
      final String trimmed = part.trim();
      if (trimmed.startsWith('$name=')) {
        return trimmed.substring(name.length + 1);
      }
    }
    return null;
  }

  /// 续期探测：带现有 Cookie 访问预约网页与授权页，看服务器是否
  /// 下发 exp 更晚的新 Authorization。只返回判定与（若续期成功）
  /// 新 Cookie，绝不因探测覆盖现有凭证。手动保活时调用，避免
  /// 周期性多打请求。
  Future<List<({String label, String verdict, String? renewedCookie})>>
  probeRenewal(String cookie) async {
    final DateTime? expiryBefore = parseJwtExpiry(cookie);
    final List<({String label, String verdict, String? renewedCookie})>
    results = <({String label, String verdict, String? renewedCookie})>[];
    final List<({String label, String url})> targets =
        <({String label, String url})>[
          (label: '预约网页', url: _returnUrl),
          (
            label: '授权页（无 code）',
            url: '$_authUrlBase?r=${Uri.encodeComponent(_returnUrl)}&state=1',
          ),
        ];
    for (final target in targets) {
      try {
        final Map<String, String> cookies = <String, String>{};
        String currentUrl = target.url;
        for (int hop = 0; hop < 4; hop++) {
          final Response<dynamic> response = await _dio.get<dynamic>(
            currentUrl,
            options: Options(
              followRedirects: false,
              headers: <String, String>{
                'User-Agent': _userAgent,
                'Cookie': cookie,
              },
            ),
          );
          _collectSetCookies(response, cookies);
          final int status = response.statusCode ?? 0;
          final String? location = response.headers.value('location');
          if (status >= 300 && status < 400 && location != null) {
            currentUrl = Uri.parse(currentUrl).resolve(location).toString();
            continue;
          }
          break;
        }
        final String? newAuth = cookies['Authorization'];
        if (newAuth == null || newAuth.isEmpty) {
          results.add((
            label: target.label,
            verdict: '未下发新 Authorization',
            renewedCookie: null,
          ));
          continue;
        }
        final String renewed = _replaceCookieValue(
          cookie,
          'Authorization',
          newAuth,
        );
        final DateTime? expiryAfter = parseJwtExpiry(renewed);
        final bool extended =
            expiryAfter != null &&
            expiryBefore != null &&
            expiryAfter.isAfter(expiryBefore);
        results.add((
          label: target.label,
          verdict: extended
              ? '已续期至 $expiryAfter'
              : '下发了 Authorization 但 exp 未延后',
          renewedCookie: extended ? renewed : null,
        ));
        if (extended) break;
      } catch (e) {
        results.add((
          label: target.label,
          verdict: '请求失败：$e',
          renewedCookie: null,
        ));
      }
    }
    return results;
  }

  void _collectSetCookies(
    Response<dynamic> response,
    Map<String, String> cookies,
  ) {
    final List<String>? setCookies = response.headers['set-cookie'];
    if (setCookies == null) return;
    for (final String header in setCookies) {
      final String first = header.split(';').first.trim();
      final int eq = first.indexOf('=');
      if (eq <= 0) continue;
      cookies[first.substring(0, eq).trim()] = first.substring(eq + 1).trim();
    }
  }

  // ---------------------------------------------------------- GraphQL

  /// 发送 GraphQL 请求；[onCookieUpdated] 在 SERVERID 被服务端刷新时回调。
  /// 全局请求节流：串行化并保持最小间隔，避免轮询/保活/操作
  /// 叠加成高频请求触发 traceint 风控（真机已出现拦截）。
  static Future<void> _requestChain = Future<void>.value();
  static DateTime _lastRequestAt = DateTime.fromMillisecondsSinceEpoch(0);

  Future<Map<String, dynamic>> _graphql(
    String cookie,
    String body, {
    void Function(String newCookie)? onCookieUpdated,
  }) {
    final Future<Map<String, dynamic>> task = _requestChain.then((_) async {
      final Duration since = DateTime.now().difference(_lastRequestAt);
      const Duration minGap = Duration(milliseconds: 900);
      if (since < minGap) {
        await Future<void>.delayed(minGap - since);
      }
      _lastRequestAt = DateTime.now();
      return _graphqlNow(cookie, body, onCookieUpdated: onCookieUpdated);
    });
    _requestChain = task.then((_) {}, onError: (_) {});
    return task;
  }

  Future<Map<String, dynamic>> _graphqlNow(
    String cookie,
    String body, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final Response<dynamic> response;
    try {
      response = await _dio.post<dynamic>(
        _graphqlUrl,
        data: body,
        options: Options(
          headers: <String, String>{
            'User-Agent': _userAgent,
            'Referer': 'https://web.traceint.com/',
            'Origin': 'https://web.traceint.com',
            // libseat 近期抓包为 2.2.9，旧 2.0.11 已过时。
            'App-Version': '2.2.9',
            'app-version': '2.2.9',
            'Cookie': cookie,
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            'Connection': 'keep-alive',
            'Accept-Language': 'zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7',
            'Sec-Fetch-Site': 'same-site',
            'Sec-Fetch-Mode': 'cors',
            'Sec-Fetch-Dest': 'empty',
          },
        ),
      );
    } on DioException catch (e) {
      throw TraceIntException('网络请求失败：${e.message ?? e.type}');
    }

    // SERVERID / Authorization 跟随刷新：响应 Set-Cookie 有新值就更新保存
    // （保活续期靠 Authorization 刷新，见 library_keep_alive.dart）。
    final Map<String, String> refreshed = <String, String>{};
    _collectSetCookies(response, refreshed);
    String updatedCookie = cookie;
    for (final MapEntry<String, String> e in refreshed.entries) {
      if (e.value.isNotEmpty &&
          !updatedCookie.contains('${e.key}=${e.value}')) {
        updatedCookie = _replaceCookieValue(updatedCookie, e.key, e.value);
      }
    }
    if (updatedCookie != cookie) {
      onCookieUpdated?.call(updatedCookie);
    }

    final int status = response.statusCode ?? 0;
    if (status == 401 || status == 403) {
      throw TraceIntException(
        '登录已失效（HTTP $status），请重新扫码登录',
        authDenied: true,
        code: status,
      );
    }
    final String text = response.data?.toString() ?? '';
    Map<String, dynamic> json;
    try {
      json = Map<String, dynamic>.from(jsonDecode(text) as Map);
    } catch (_) {
      if (TraceIntException.isRiskBlockedText(text)) {
        throw TraceIntException(
          TraceIntException.riskBlockedMessage(text),
          riskBlocked: true,
          code: status,
        );
      }
      throw TraceIntException(
        '服务器返回无法解析（HTTP $status）：'
        '${text.length > 200 ? text.substring(0, 200) : text}',
      );
    }
    return json;
  }

  /// 写操作改走 WebView 页面环境执行（原生请求真机仍被风控
  /// 拦截，见 traceint_web_executor.dart）。响应解析与错误判定
  /// 与原生一致；执行后读回 WebView Cookie 刷新会话。
  Future<Map<String, dynamic>> _graphqlWrite(
    String cookie,
    String body, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final ({int status, String text}) response;
    try {
      response = await TraceIntWebExecutor.instance.postGraphql(cookie, body);
    } on TraceIntWebException catch (e) {
      throw TraceIntException(e.message);
    }
    final String? refreshed = await readTraceIntCookies();
    if (refreshed != null && refreshed != cookie) {
      onCookieUpdated?.call(refreshed);
    }
    final int status = response.status;
    if (status == 401 || status == 403) {
      throw TraceIntException(
        '登录已失效（HTTP $status），请重新扫码登录',
        authDenied: true,
        code: status,
      );
    }
    final String text = response.text;
    try {
      return Map<String, dynamic>.from(jsonDecode(text) as Map);
    } catch (_) {
      if (TraceIntException.isRiskBlockedText(text)) {
        throw TraceIntException(
          TraceIntException.riskBlockedMessage(text),
          riskBlocked: true,
          code: status,
        );
      }
      throw TraceIntException(
        '服务器返回无法解析（HTTP $status）：'
        '${text.length > 200 ? text.substring(0, 200) : text}',
      );
    }
  }

  String _replaceCookieValue(String cookie, String name, String value) {
    final List<String> parts = cookie
        .split(';')
        .map((String p) => p.trim())
        .where((String p) => p.isNotEmpty && !p.startsWith('$name='))
        .toList();
    parts.add('$name=$value');
    return parts.join('; ');
  }

  /// 检查 GraphQL errors，有则抛服务器原样提示。
  void _throwIfError(Map<String, dynamic> json) {
    final Object? errors = json['errors'];
    if (errors is! List || errors.isEmpty) return;
    final Object? first = errors.first;
    if (first is! Map) return;
    final Map<String, dynamic> error = Map<String, dynamic>.from(first);
    final String msg = (error['msg'] ?? error['message'] ?? '未知错误').toString();
    final int? code = _asInt(error['code']);
    final Object? data = json['data'];
    final bool userAuthNull = data is Map && (data['userAuth'] == null);
    final bool authDenied =
        code == 40001 &&
        msg.toLowerCase().startsWith('access denied') &&
        userAuthNull;
    final bool needsCaptcha =
        msg.contains('验证码') || msg.toLowerCase().contains('captcha');
    final bool riskBlocked = TraceIntException.isRiskBlockedText(msg);
    throw TraceIntException(
      riskBlocked ? TraceIntException.riskBlockedMessage(msg) : msg,
      authDenied: authDenied,
      code: code,
      needsCaptcha: needsCaptcha && !riskBlocked,
      riskBlocked: riskBlocked,
    );
  }

  Map<String, dynamic>? _userAuth(Map<String, dynamic> json) {
    final Object? data = json['data'];
    if (data is! Map) return null;
    final Object? userAuth = data['userAuth'];
    if (userAuth is! Map) return null;
    return Map<String, dynamic>.from(userAuth);
  }

  // ---------------------------------------------------------- 操作

  /// 场馆列表（兼 Cookie 验证）。lib_floor 为 "0" 的跳过。
  Future<List<TraceIntLib>> fetchLibraries(
    String cookie, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final Map<String, dynamic> json = await _graphql(
      cookie,
      _queryLibrariesBody,
      onCookieUpdated: onCookieUpdated,
    );
    _throwIfError(json);
    final Map<String, dynamic>? userAuth = _userAuth(json);
    final Object? reserve = userAuth?['reserve'];
    final Object? libs = reserve is Map ? reserve['libs'] : null;
    final List<TraceIntLib> result = <TraceIntLib>[];
    if (libs is List) {
      for (final Object? item in libs) {
        if (item is! Map) continue;
        final Map<String, dynamic> lib = Map<String, dynamic>.from(item);
        final String floor = _asString(lib['lib_floor']) ?? '';
        if (floor == '0') continue;
        final Object? rt = lib['lib_rt'];
        final Map<String, dynamic> libRt = rt is Map
            ? Map<String, dynamic>.from(rt)
            : <String, dynamic>{};
        result.add(
          TraceIntLib(
            libId: _asInt(lib['lib_id']) ?? 0,
            libName: _asString(lib['lib_name']) ?? '未命名场馆',
            libFloor: floor,
            isOpen: _asBool(lib['is_open']) ?? false,
            seatsTotal: _asInt(libRt['seats_total']) ?? 0,
            seatsUsed: _asInt(libRt['seats_used']) ?? 0,
            seatsBooking: _asInt(libRt['seats_booking']) ?? 0,
            openTimeStr: _asString(libRt['open_time_str']),
            closeTimeStr: _asString(libRt['close_time_str']),
          ),
        );
      }
    }
    return result;
  }

  /// 座位图。
  Future<TraceIntLayout> fetchLayout(
    String cookie,
    int libId, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final String body = _queryLayoutBody.replaceAll(
      'ReplaceMe',
      libId.toString(),
    );
    final Map<String, dynamic> json = await _graphql(
      cookie,
      body,
      onCookieUpdated: onCookieUpdated,
    );
    _throwIfError(json);
    final Map<String, dynamic>? userAuth = _userAuth(json);
    final Object? reserve = userAuth?['reserve'];
    final Object? libs = reserve is Map ? reserve['libs'] : null;
    Map<String, dynamic>? lib;
    if (libs is List && libs.isNotEmpty && libs.first is Map) {
      lib = Map<String, dynamic>.from(libs.first as Map);
    }
    if (lib == null) {
      throw const TraceIntException('未获取到场馆座位图数据');
    }
    final Object? layoutRaw = lib['lib_layout'];
    final Map<String, dynamic> layout = layoutRaw is Map
        ? Map<String, dynamic>.from(layoutRaw)
        : <String, dynamic>{};
    final List<TraceIntSeat> seats = <TraceIntSeat>[];
    final Object? seatsRaw = layout['seats'];
    if (seatsRaw is List) {
      for (final Object? item in seatsRaw) {
        if (item is! Map) continue;
        final Map<String, dynamic> seat = Map<String, dynamic>.from(item);
        seats.add(
          TraceIntSeat(
            x: _asInt(seat['x']) ?? 0,
            y: _asInt(seat['y']) ?? 0,
            key: _asString(seat['key']) ?? '',
            type: _asInt(seat['type']) ?? 1,
            name: _asString(seat['name']) ?? '',
            seatStatus: _asInt(seat['seat_status']),
            occupied: _asBool(seat['status']) ?? false,
          ),
        );
      }
    }
    return TraceIntLayout(
      libId: _asInt(lib['lib_id']) ?? libId,
      libName: _asString(lib['lib_name']) ?? '',
      isOpen: _asBool(lib['is_open']) ?? false,
      seatsTotal: _asInt(layout['seats_total']) ?? 0,
      seatsUsed: _asInt(layout['seats_used']) ?? 0,
      seatsBooking: _asInt(layout['seats_booking']) ?? 0,
      maxX: _asInt(layout['max_x']) ?? 0,
      maxY: _asInt(layout['max_y']) ?? 0,
      seats: seats,
    );
  }

  /// 场馆规则。
  Future<TraceIntRule> fetchRule(
    String cookie,
    int libId, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final String body = _queryRuleBody.replaceAll(
      'ReplaceMe',
      libId.toString(),
    );
    final Map<String, dynamic> json = await _graphql(
      cookie,
      body,
      onCookieUpdated: onCookieUpdated,
    );
    _throwIfError(json);
    final Map<String, dynamic>? userAuth = _userAuth(json);
    final Object? reserve = userAuth?['reserve'];
    final Object? ruleRaw = reserve is Map ? reserve['libRule'] : null;
    final Map<String, dynamic> rule = ruleRaw is Map
        ? Map<String, dynamic>.from(ruleRaw)
        : <String, dynamic>{};
    return TraceIntRule(
      advanceBooking: _asString(rule['advance_booking']),
      seatTtlMinutes: _asString(rule['lib_seat_ttl']),
      holdTtlMinutes: _asString(rule['lib_hold_ttl']),
      renewTime: _asString(rule['lib_renew_time']),
      openTimeStr: _asString(rule['open_time_str']),
      closeTimeStr: _asString(rule['close_time_str']),
      validateTime: _asString(rule['lib_validate_time']),
    );
  }

  /// 我的预约 + 取消令牌 + 用户信息。
  Future<TraceIntIndex> fetchIndex(
    String cookie, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final Map<String, dynamic> json = await _graphql(
      cookie,
      _queryIndexBody,
      onCookieUpdated: onCookieUpdated,
    );
    _throwIfError(json);
    final Map<String, dynamic>? userAuth = _userAuth(json);
    final Object? reserve = userAuth?['reserve'];
    final Map<String, dynamic> reserveMap = reserve is Map
        ? Map<String, dynamic>.from(reserve)
        : <String, dynamic>{};
    TraceIntReservation? reservation;
    final Object? reserveRaw = reserveMap['reserve'];
    if (reserveRaw is Map) {
      final Map<String, dynamic> r = Map<String, dynamic>.from(reserveRaw);
      if ((_asString(r['seat_key']) ?? '').isNotEmpty ||
          (_asString(r['seat_name']) ?? '').isNotEmpty) {
        reservation = TraceIntReservation(
          libId: _asInt(r['lib_id']),
          libName: _asString(r['lib_name']) ?? '',
          libFloor: _asString(r['lib_floor']) ?? '',
          seatKey: _asString(r['seat_key']) ?? '',
          seatName: _asString(r['seat_name']) ?? '',
          date: _asString(r['date']),
          expDateStr: _asString(r['exp_date_str']),
          validateDate: _asString(r['validate_date']),
          diffStr: _asString(r['diff_str']),
          mistakeNum: _asInt(r['mistakeNum']),
          status: _asInt(r['status']),
          expDate: _asTimestamp(r['exp_date']),
          validateDateTs: _asTimestamp(r['validate_date']),
          holdDateTs: _asTimestamp(r['hold_date']),
          forbidQrValid: _asString(r['forbidQrValid']),
        );
      }
    }
    final Object? userRaw = userAuth?['currentUser'];
    final Map<String, dynamic> user = userRaw is Map
        ? Map<String, dynamic>.from(userRaw)
        : <String, dynamic>{};
    final Object? denyRaw = user['user_deny'];
    final Map<String, dynamic> deny = denyRaw is Map
        ? Map<String, dynamic>.from(denyRaw)
        : <String, dynamic>{};
    final List<TraceIntOftenSeat> oftenSeats = <TraceIntOftenSeat>[];
    final Object? oftenRaw = userAuth?['oftenseat'];
    final Object? oftenList = oftenRaw is Map ? oftenRaw['list'] : null;
    if (oftenList is List) {
      for (final Object? item in oftenList) {
        if (item is! Map) continue;
        final Map<String, dynamic> m = Map<String, dynamic>.from(item);
        final String seatKey = _asString(m['seat_key']) ?? '';
        if (seatKey.isEmpty) continue;
        oftenSeats.add(
          TraceIntOftenSeat(
            id: _asInt(m['id']),
            libId: _asInt(m['lib_id']) ?? 0,
            seatKey: seatKey,
            info: _asString(m['info']),
            status: _asInt(m['status']),
          ),
        );
      }
    }
    return TraceIntIndex(
      reservation: reservation,
      oftenSeats: oftenSeats,
      sToken: _asString(reserveMap['getSToken']),
      userName:
          _asString(user['user_student_name']) ?? _asString(user['user_nick']),
      studentNo: _asString(user['user_student_no']),
      schoolName: _asString(user['user_sch']),
      denyDeadline: _asString(deny['deny_deadline']),
    );
  }

  /// 手动预约座位。成功返回 true；失败抛服务器原样提示。
  Future<bool> reserveSeat(
    String cookie,
    int libId,
    String seatKey, {
    String captcha = '',
    String captchaCode = '',
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final String body = _opBody(
      'reserueSeat',
      'mutation reserueSeat(\$libId: Int!, \$seatKey: String!, '
          '\$captchaCode: String, \$captcha: String!) '
          '{ userAuth { reserve { reserueSeat(libId: \$libId, '
          'seatKey: \$seatKey, captchaCode: \$captchaCode, '
          'captcha: \$captcha) } } }',
      <String, dynamic>{
        'libId': libId,
        'seatKey': seatKey,
        'captchaCode': captchaCode,
        'captcha': captcha,
      },
    );
    final Map<String, dynamic> json = await _graphqlWrite(
      cookie,
      body,
      onCookieUpdated: onCookieUpdated,
    );
    _throwIfError(json);
    final Map<String, dynamic>? userAuth = _userAuth(json);
    final Object? reserve = userAuth?['reserve'];
    final Object? result = reserve is Map ? reserve['reserueSeat'] : null;
    return _asBool(result) ?? false;
  }

  /// 取消当前预约（内部先查 index 拿最新 sToken）。
  /// 返回服务器提示文案（可能含冷却信息），无文案时返回 null。
  Future<String?> cancelReservation(
    String cookie, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final TraceIntIndex index = await fetchIndex(
      cookie,
      onCookieUpdated: onCookieUpdated,
    );
    final String? sToken = index.sToken;
    if (sToken == null || sToken.isEmpty) {
      throw const TraceIntException('未获取到取消令牌，可能当前没有预约');
    }
    final String body = _cancelBody.replaceAll('ReplaceMe', sToken);
    final Map<String, dynamic> json = await _graphqlWrite(
      cookie,
      body,
      onCookieUpdated: onCookieUpdated,
    );
    // 取消判定特殊（IGoLibrary MapCancelReservation）：全树找 msg，
    // 含「成功」才算成功；无 msg 但 reserveCancle 节点存在也算成功。
    final String? msg = _findMessage(json);
    if (msg != null) {
      if (msg.contains('成功')) return msg;
      throw TraceIntException.fromMessage(msg);
    }
    final Map<String, dynamic>? userAuth = _userAuth(json);
    final Object? reserve = userAuth?['reserve'];
    final Object? node = reserve is Map ? reserve['reserveCancle'] : null;
    if (node != null) {
      // 节点可能含冷却信息（timerange/hours/mins），拼给用户看。
      if (node is Map) {
        final Map<String, dynamic> map = Map<String, dynamic>.from(node);
        final List<String> hints = <String>[];
        final String? timerange = _asString(map['timerange']);
        final String? hours = _asString(map['hours']);
        final String? mins = _asString(map['mins']);
        if (timerange != null && timerange.isNotEmpty) {
          hints.add('timerange: $timerange');
        }
        if (hours != null && hours.isNotEmpty && hours != '0') {
          hints.add('$hours 小时');
        }
        if (mins != null && mins.isNotEmpty && mins != '0') {
          hints.add('$mins 分钟');
        }
        if (hints.isNotEmpty) {
          return '取消成功（服务器返回：${hints.join('，')}）';
        }
      }
      return null;
    }
    throw const TraceIntException('取消预约失败，服务器未返回明确结果');
  }

  // ---------------------------------------------------------- 暂离/退座/签到/常用座位
  // 以下操作名与参数经 GraphQL 内省确认（ReserveMutationType /
  // OftenseatMutationType），IGoLibrary 未实现，语义以服务器返回为准。

  String _opBody(
    String operationName,
    String query,
    Map<String, dynamic> variables,
  ) {
    return jsonEncode(<String, dynamic>{
      'operationName': operationName,
      'query': query,
      'variables': variables,
    });
  }

  /// 取 userAuth.reserve.<field>，errors 时抛服务器原样提示。
  Object? _reserveField(Map<String, dynamic> json, String field) {
    _throwIfError(json);
    final Map<String, dynamic>? userAuth = _userAuth(json);
    final Object? reserve = userAuth?['reserve'];
    return reserve is Map ? reserve[field] : null;
  }

  /// 获取验证码图片。GraphQL 内省确认：
  /// userAuth.prereserve.captcha 的 code/data 字段，code 为验证码
  /// 标识（提交时作 captchaCode），data 为图片（Base64 或
  /// data URI）。用户手动输入，不做自动识别。
  Future<({String code, Uint8List image})> fetchCaptcha(
    String cookie, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final Map<String, dynamic> json = await _graphqlWrite(
      cookie,
      _opBody(
        'captcha',
        'query captcha { userAuth { prereserve { captcha { code data } } } }',
        <String, dynamic>{},
      ),
      onCookieUpdated: onCookieUpdated,
    );
    _throwIfError(json);
    final Map<String, dynamic>? userAuth = _userAuth(json);
    final Object? prereserve = userAuth?['prereserve'];
    final Object? captcha = prereserve is Map ? prereserve['captcha'] : null;
    if (captcha is! Map) {
      throw const TraceIntException('服务器未返回验证码图片');
    }
    final Map<String, dynamic> map = Map<String, dynamic>.from(captcha);
    final String code = _asString(map['code']) ?? '';
    String data = _asString(map['data']) ?? '';
    if (data.contains(',')) data = data.split(',').last;
    if (data.isEmpty) {
      throw const TraceIntException('服务器返回的验证码图片为空');
    }
    return (code: code, image: base64Decode(data.trim()));
  }

  /// 暂离（暂留座位）。返回服务器给的数值（疑为暂离分钟数），无则 null。
  Future<int?> holdSeat(
    String cookie, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final Map<String, dynamic> json = await _graphqlWrite(
      cookie,
      _opBody(
        'reserveHold',
        'mutation reserveHold { userAuth { reserve { reserveHold } } }',
        <String, dynamic>{},
      ),
      onCookieUpdated: onCookieUpdated,
    );
    final String? msg = _findMessage(json);
    final Object? result = _reserveField(json, 'reserveHold');
    if (result == null && msg != null && !msg.contains('成功')) {
      throw TraceIntException.fromMessage(msg);
    }
    return _asInt(result);
  }

  /// 取消暂离（回来继续使用）。
  Future<bool> holdCancel(
    String cookie, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final Map<String, dynamic> json = await _graphqlWrite(
      cookie,
      _opBody(
        'reserveHoldCancle',
        'mutation reserveHoldCancle { userAuth { reserve { reserveHoldCancle } } }',
        <String, dynamic>{},
      ),
      onCookieUpdated: onCookieUpdated,
    );
    final String? msg = _findMessage(json);
    final Object? result = _reserveField(json, 'reserveHoldCancle');
    if ((_asBool(result) ?? false) || (msg != null && msg.contains('成功'))) {
      return true;
    }
    throw TraceIntException.fromMessage(msg ?? '取消暂离失败，服务器未返回明确结果');
  }

  /// 退座（释放已签到座位）。libId/seatName 取当前预约。
  Future<int?> releaseSeat(
    String cookie,
    int libId,
    String seatName, {
    String captcha = '',
    String captchaCode = '',
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final Map<String, dynamic> json = await _graphqlWrite(
      cookie,
      _opBody(
        'reserveRelease',
        'mutation reserveRelease(\$libId: Int!, \$seatName: String!, '
            '\$proofId: String, \$captcha: String, \$captchaCode: String) '
            '{ userAuth { reserve { reserveRelease(libId: \$libId, '
            'seatName: \$seatName, proofId: \$proofId, captcha: \$captcha, '
            'captchaCode: \$captchaCode) } } }',
        <String, dynamic>{
          'libId': libId,
          'seatName': seatName,
          'proofId': '',
          'captcha': captcha,
          'captchaCode': captchaCode,
        },
      ),
      onCookieUpdated: onCookieUpdated,
    );
    final String? msg = _findMessage(json);
    final Object? result = _reserveField(json, 'reserveRelease');
    if (result == null && msg != null && !msg.contains('成功')) {
      throw TraceIntException.fromMessage(msg);
    }
    return _asInt(result);
  }

  /// 当前预约场馆允许的蓝牙信标 UUID 列表（无预约时可能为空）。
  Future<List<String>> fetchBlueDevices(
    String cookie, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final Map<String, dynamic> json = await _graphql(
      cookie,
      _opBody(
        'blueDevices',
        'query blueDevices { userAuth { reserve { blueDevices } } }',
        <String, dynamic>{},
      ),
      onCookieUpdated: onCookieUpdated,
    );
    final Object? result = _reserveField(json, 'blueDevices');
    if (result is List) {
      return result
          .map((Object? e) => e.toString().trim().toUpperCase())
          .where((String e) => e.isNotEmpty)
          .toList();
    }
    return <String>[];
  }

  /// 服务器时间（Unix 秒字符串），签到 pass 用。
  Future<String?> fetchServerTime(
    String cookie, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final Map<String, dynamic> json = await _graphql(
      cookie,
      _opBody(
        'getTime',
        'query getTime { userAuth { reserve { getTime } } }',
        <String, dynamic>{},
      ),
      onCookieUpdated: onCookieUpdated,
    );
    return _asString(_reserveField(json, 'getTime'));
  }

  /// 蓝牙签到。[devices] 为 Base64(JSON [[UUID大写, Major, Minor]])，
  /// [pass] 为服务器时间戳 RSA 加密 Base64。先试 blueSign，
  /// 失败再试 blueSignByApp；返回实际成功的通道名。
  Future<String> blueSign(
    String cookie,
    String devices,
    String pass, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    Object? firstError;
    try {
      final Map<String, dynamic> json = await _graphqlWrite(
        cookie,
        _opBody(
          'blueSign',
          'mutation blueSign(\$devices: String!) '
              '{ userAuth { reserve { blueSign(devices: \$devices) } } }',
          <String, dynamic>{'devices': devices},
        ),
        onCookieUpdated: onCookieUpdated,
      );
      final String? msg = _findMessage(json);
      final Object? result = _reserveField(json, 'blueSign');
      if ((_asBool(result) ?? false) || (msg != null && msg.contains('成功'))) {
        return 'blueSign';
      }
      firstError = TraceIntException(msg ?? '蓝牙签到未成功');
    } catch (e) {
      firstError = e;
    }
    // App 通道：带 pass 再试一次。
    try {
      final Map<String, dynamic> json = await _graphqlWrite(
        cookie,
        _opBody(
          'blueSignByApp',
          'mutation blueSignByApp(\$devices: String!, \$pass: String!) '
              '{ userAuth { reserve { blueSignByApp(devices: \$devices, '
              'pass: \$pass) } } }',
          <String, dynamic>{'devices': devices, 'pass': pass},
        ),
        onCookieUpdated: onCookieUpdated,
      );
      final String? msg = _findMessage(json);
      final Object? result = _reserveField(json, 'blueSignByApp');
      if ((_asBool(result) ?? false) || (msg != null && msg.contains('成功'))) {
        return 'blueSignByApp';
      }
      throw TraceIntException.fromMessage(msg ?? '蓝牙签到未成功');
    } catch (e) {
      throw TraceIntException('蓝牙签到失败：$e（首次通道提示：$firstError）');
    }
  }

  /// 二维码签到：把扫到的座位二维码内容原样提交 offlineScan。
  Future<String> offlineScan(
    String cookie,
    String qrData, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final Map<String, dynamic> json = await _graphqlWrite(
      cookie,
      _opBody(
        'offlineScan',
        'mutation offlineScan(\$qrData: String!) '
            '{ userAuth { reserve { offlineScan(qrData: \$qrData) } } }',
        <String, dynamic>{'qrData': qrData},
      ),
      onCookieUpdated: onCookieUpdated,
    );
    final String? msg = _findMessage(json);
    final Object? result = _reserveField(json, 'offlineScan');
    final String? text = _asString(result);
    if (text != null) return text;
    if (msg != null) {
      if (msg.contains('成功')) return msg;
      throw TraceIntException.fromMessage(msg);
    }
    throw const TraceIntException('二维码签到失败，服务器未返回明确结果');
  }

  /// 同步常用座位到服务器（oftenseat.set，整表覆盖）。
  Future<bool> setOftenSeats(
    String cookie,
    List<TraceIntOftenSeat> seats, {
    void Function(String newCookie)? onCookieUpdated,
  }) async {
    final Map<String, dynamic> json = await _graphqlWrite(
      cookie,
      _opBody(
        'setOftenSeat',
        'mutation setOftenSeat(\$oftenSeats: [OffenSeat]) '
            '{ userAuth { oftenseat { set(oftenSeats: \$oftenSeats) } } }',
        <String, dynamic>{
          'oftenSeats': seats
              .map(
                (TraceIntOftenSeat s) => <String, dynamic>{
                  if (s.id != null) 'id': s.id,
                  'lib_id': s.libId.toString(),
                  'seat_key': s.seatKey,
                },
              )
              .toList(),
        },
      ),
      onCookieUpdated: onCookieUpdated,
    );
    _throwIfError(json);
    final Map<String, dynamic>? userAuth = _userAuth(json);
    final Object? often = userAuth?['oftenseat'];
    final Object? result = often is Map ? often['set'] : null;
    return _asBool(result) ?? false;
  }

  // ---------------------------------------------------------- 本地常用座位

  static const String _oftenSeatsKey = 'library_often_seats';
  static const String _signedMarkKey = 'library_signed_mark';

  Future<List<TraceIntOftenSeat>> loadLocalOftenSeats() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? raw = prefs.getString(_oftenSeatsKey);
    if (raw == null || raw.isEmpty) return <TraceIntOftenSeat>[];
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! List) return <TraceIntOftenSeat>[];
      return decoded
          .whereType<Map<dynamic, dynamic>>()
          .map(
            (Map<dynamic, dynamic> m) =>
                TraceIntOftenSeat.fromJson(Map<String, dynamic>.from(m)),
          )
          .where((TraceIntOftenSeat s) => s.seatKey.isNotEmpty)
          .toList();
    } catch (_) {
      return <TraceIntOftenSeat>[];
    }
  }

  Future<void> saveLocalOftenSeats(List<TraceIntOftenSeat> seats) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _oftenSeatsKey,
      jsonEncode(seats.map((TraceIntOftenSeat s) => s.toJson()).toList()),
    );
  }

  /// 本地记录「已通过本 App 签到」的预约标识（libId|seatKey|date），
  /// 用于状态码语义未确认时正确切换按钮。
  Future<void> markSignedIn(String mark) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_signedMarkKey, mark);
  }

  Future<String?> loadSignedMark() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    return prefs.getString(_signedMarkKey);
  }

  Future<void> clearSignedMark() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.remove(_signedMarkKey);
  }

  String? _findMessage(Object? node) {
    if (node is Map) {
      for (final String key in <String>['msg', 'message']) {
        final Object? value = node[key];
        if (value is String && value.isNotEmpty) return value;
      }
      for (final Object? value in node.values) {
        final String? found = _findMessage(value);
        if (found != null) return found;
      }
    } else if (node is List) {
      for (final Object? item in node) {
        final String? found = _findMessage(item);
        if (found != null) return found;
      }
    }
    return null;
  }

  // ---------------------------------------------------------- 宽容解析

  /// 时间戳解析：兼容 Unix 秒、毫秒与日期时间字符串
  /// （hold_date 等字段形态未实测，逐字状态判断依赖它）。
  static int? _asTimestamp(Object? value) {
    final int? n = _asInt(value);
    if (n != null) {
      if (n <= 0) return n;
      // 毫秒时间戳归一为秒
      return n > 100000000000 ? n ~/ 1000 : n;
    }
    if (value is String && value.trim().isNotEmpty) {
      final DateTime? dt = DateTime.tryParse(value.trim().replaceAll(' ', 'T'));
      if (dt != null) return dt.millisecondsSinceEpoch ~/ 1000;
    }
    return null;
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  static bool? _asBool(Object? value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final String v = value.trim().toLowerCase();
      if (v == 'true' || v == '1') return true;
      if (v == 'false' || v == '0') return false;
    }
    return null;
  }

  static String? _asString(Object? value) {
    if (value == null) return null;
    final String text = value.toString().trim();
    return text.isEmpty ? null : text;
  }

  // ---------------------------------------------------------- 协议模板
  // 以下模板照抄 IGoLibrary DefaultTraceIntProtocolTemplates（MIT），
  // 含服务端拼写 reserueSeat / reserveCancle，勿改。

  static const String _queryLibrariesBody =
      '{"operationName":"list","query":"query list {\\n userAuth {\\n reserve {\\n libs(libType: -1) {\\n lib_id\\n lib_floor\\n is_open\\n lib_name\\n lib_type\\n lib_group_id\\n lib_comment\\n lib_rt {\\n seats_total\\n seats_used\\n seats_booking\\n seats_has\\n reserve_ttl\\n open_time\\n open_time_str\\n close_time\\n close_time_str\\n advance_booking\\n }\\n }\\n libGroups {\\n id\\n group_name\\n }\\n reserve {\\n isRecordUser\\n }\\n }\\n record {\\n libs {\\n lib_id\\n lib_floor\\n is_open\\n lib_name\\n lib_type\\n lib_group_id\\n lib_comment\\n lib_color_name\\n lib_rt {\\n seats_total\\n seats_used\\n seats_booking\\n seats_has\\n reserve_ttl\\n open_time\\n open_time_str\\n close_time\\n close_time_str\\n advance_booking\\n }\\n }\\n }\\n rule {\\n signRule\\n }\\n }\\n}"}';

  static const String _queryLayoutBody =
      '{"operationName":"libLayout","query":"query libLayout(\$libId: Int, \$libType: Int) {\\n userAuth {\\n reserve {\\n libs(libType: \$libType, libId: \$libId) {\\n lib_id\\n is_open\\n lib_floor\\n lib_name\\n lib_type\\n lib_layout {\\n seats_total\\n seats_booking\\n seats_used\\n max_x\\n max_y\\n seats {\\n x\\n y\\n key\\n type\\n name\\n seat_status\\n status\\n }\\n }\\n }\\n }\\n }\\n}","variables":{"libId":ReplaceMe}}';

  static const String _queryRuleBody =
      '{"operationName":"libRule","query":"query libRule(\$libId: Int!) {\\n userAuth {\\n reserve {\\n libRule(libId: \$libId) {\\n advance_booking\\n lib_seat_ttl\\n lib_hold_ttl\\n lib_renew_time\\n hold_reason\\n close_start_date\\n close_end_date\\n open_time\\n open_time_str\\n close_time\\n close_time_str\\n lib_validate_time\\n }\\n }\\n }\\n}","variables":{"libId":ReplaceMe}}';

  static const String _queryIndexBody =
      '{"operationName":"index","query":"query index(\$pos: String!, \$param: [hash]) {\\n userAuth {\\n oftenseat {\\n list {\\n id\\n info\\n lib_id\\n seat_key\\n status\\n }\\n }\\n message {\\n new(from: \\"system\\") {\\n has\\n from_user\\n title\\n num\\n }\\n indexMsg {\\n message_id\\n title\\n content\\n isread\\n isused\\n from_user\\n create_time\\n }\\n }\\n reserve {\\n reserve {\\n token\\n status\\n user_id\\n user_nick\\n sch_name\\n lib_id\\n lib_name\\n lib_floor\\n seat_key\\n seat_name\\n date\\n exp_date\\n exp_date_str\\n validate_date\\n hold_date\\n diff\\n diff_str\\n mark_source\\n isRecordUser\\n isChooseSeat\\n isRecord\\n mistakeNum\\n openTime\\n threshold\\n daynum\\n mistakeNum\\n closeTime\\n timerange\\n forbidQrValid\\n renewTimeNext\\n forbidRenewTime\\n forbidWechatCancle\\n }\\n getSToken\\n }\\n currentUser {\\n user_id\\n user_nick\\n user_mobile\\n user_sex\\n user_sch_id\\n user_sch\\n user_last_login\\n user_avatar(size: MIDDLE)\\n user_adate\\n user_student_no\\n user_student_name\\n area_name\\n user_deny {\\n deny_deadline\\n }\\n sch {\\n sch_id\\n sch_name\\n activityUrl\\n isShowCommon\\n isBusy\\n }\\n }\\n }\\n ad(pos: \$pos, param: \$param) {\\n name\\n pic\\n url\\n }\\n}","variables":{"pos":"App-首页"}}';

  static const String _cancelBody =
      '{"operationName":"reserveCancle","query":"mutation reserveCancle(\$sToken: String!) {\\n userAuth {\\n reserve {\\n reserveCancle(sToken: \$sToken) {\\n timerange\\n img\\n hours\\n mins\\n per\\n }\\n }\\n }\\n}","variables":{"sToken":"ReplaceMe"}}';
}
