/// I萍院（萍乡学院移动校园）登录服务 —— 联奕 ydxy 移动门户协议。
///
/// 协议流程参考同厂商开源项目 SDCJ-CampusHub 的 LysoftClient
/// （https://github.com/Scena-1145/SDCJ-CampusHub，MIT）：
///  1. GET  /mobileapi_ydxy/open/security/asym/key（头 Asym-Key: public）
///     取 RSA 公钥（base64 DER）；
///  2. 随机生成 AES-128 密钥，RSA/PKCS1 加密 {"sk":"<aesKeyBase64>"}，
///     POST 同地址（头 Asym-Key: private），响应 data 用该 AES 密钥
///     AES/ECB/PKCS5 解密得 onlyCode；
///  3. POST /mobileapi_ydxy/open/auth/login，请求体为 AES 加密的 JSON，
///     Access-Token 头为 AES 加密的会话头 JSON，Unique-Code=onlyCode，
///     响应 data AES 解密得用户信息（含 session_key）。
///
/// 会话（AES 密钥 / onlyCode / sessionKey / 用户信息）只存本机
/// SharedPreferences；本服务不存储密码、不写敏感日志（密码由
/// 账号管理与教务/学习通一致存本机用于自动登录）。
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 已登录会话
class YdxySession {
  final String aesKeyB64;
  final String onlyCode;
  final String sessionKey;
  final Map<String, dynamic> userInfo;

  /// 登录时输入的学号。登录响应若不含 userId 字段，业务接口
  /// Access-Token 头的 userId 用它兜底（参考 LysoftClient 同样
  /// 在响应缺 userId 时回退到登录输入）。
  final String loginUserId;

  /// 登录响应解密出的完整 user JSON 原文，仅本地保存供用户
  /// 信息展示，绝不进请求头：真机实测原文长达 20212 字
  /// （avatar 等大字段），加密后作 Access-Token 头触发
  /// nginx「400 Request Header Or Cookie Too Large」。
  /// Access-Token 与 H5 user_parm 都用构造的字段子集。
  final String rawUserJson;

  const YdxySession({
    required this.aesKeyB64,
    required this.onlyCode,
    required this.sessionKey,
    required this.userInfo,
    this.loginUserId = '',
    this.rawUserJson = '',
  });

  String _pick(List<String> keys) {
    for (final key in keys) {
      final value = userInfo[key]?.toString().trim() ?? '';
      if (value.isNotEmpty && value != 'null') return value;
    }
    return '';
  }

  String get userId {
    final fromInfo = _pick([
      'userId',
      'user_id',
      'xh',
      'studentId',
      'account',
      'username',
    ]);
    return fromInfo.isNotEmpty ? fromInfo : loginUserId;
  }

  String get userType {
    final fromInfo = _pick([
      'userType',
      'user_type',
      'type',
      'rylx',
      'userKind',
    ]);
    if (fromInfo.isNotEmpty) return fromInfo;
    // 参考项目实测登录响应 userType=1 表示学生，roleId/jsid 为
    // student。萍乡响应若缺 userType 但角色表明是学生，按 1 兜底；
    // 角色不明时不猜，留空并在原始数据调试信息中暴露。
    final role = _pick(['roleId', 'jsid', 'role', 'roleName']).toLowerCase();
    if (role.contains('student') || role.contains('学生')) return '1';
    return '';
  }

  /// 业务接口 Access-Token 头的 xxdm。注意它不等于登录用的
  /// schoolId：参考项目实测登录 schoolId=SDCJ，而响应 schoolId
  /// 是另一套代码（sdcjxy），后续 xxdm 必须用响应值。此前写死
  /// PXXY 是应用中心报 [1000] 用户未登录的头号嫌疑。响应缺失
  /// 时才兜底登录代码 PXXY。
  String get xxdm {
    // 实测登录响应字段：schoolId 与 lyyd3_school_id 并存，
    // 优先 schoolId，缺失用 lyyd3_school_id，再兜底 PXXY。
    final fromInfo = _pick([
      'schoolId',
      'lyyd3_school_id',
      'xxdm',
      'schoolCode',
    ]);
    return fromInfo.isNotEmpty ? fromInfo : YdxyService._schoolId;
  }

  String get name => _pick(['userName', 'xm', 'name']);
  String get className => _pick(['className']);
  String get department => _pick(['department']);
  String get schoolName => _pick(['schoolName']);
  String get professionName => _pick(['professionName']);
  String get grade => _pick(['grade']);

  Map<String, dynamic> toJson() => {
    'aesKeyB64': aesKeyB64,
    'onlyCode': onlyCode,
    'sessionKey': sessionKey,
    'userInfo': userInfo,
    'loginUserId': loginUserId,
    'rawUserJson': rawUserJson,
  };

  factory YdxySession.fromJson(Map<String, dynamic> json) => YdxySession(
    aesKeyB64: json['aesKeyB64']?.toString() ?? '',
    onlyCode: json['onlyCode']?.toString() ?? '',
    sessionKey: json['sessionKey']?.toString() ?? '',
    userInfo: Map<String, dynamic>.from((json['userInfo'] as Map?) ?? const {}),
    loginUserId: json['loginUserId']?.toString() ?? '',
    rawUserJson: json['rawUserJson']?.toString() ?? '',
  );
}

/// 登录结果
sealed class YdxyLoginResult {
  const YdxyLoginResult();
}

class YdxyLoginSuccess extends YdxyLoginResult {
  final YdxySession session;
  const YdxyLoginSuccess(this.session);
}

class YdxyLoginFailure extends YdxyLoginResult {
  /// 服务器返回的 code（本地错误为空串）
  final String code;

  /// 错误说明，服务器 msg 原样带出方便排查
  final String message;
  const YdxyLoginFailure(this.message, {this.code = ''});
}

/// 通用接口调用结果。data 为解密并 JSON 解析后的数据（结构未知，
/// 由调用方灵活解析）；rawText 为解密后的原始文本，供排查结构。
class YdxyApiResult {
  final bool ok;
  final String code;
  final String msg;
  final dynamic data;
  final String rawText;

  /// HTTP 状态码（网络错误为 null）。400 可能是请求头超限，
  /// 调用方据此降级 Access-Token 重试。
  final int? httpStatus;

  /// 非敏感调试信息：请求路径、Access-Token 头字段取值
  /// （sessionKey 只记长度）、响应 code/msg。供原始数据页排查，
  /// 绝不包含密码、完整 sessionKey 或 AES 密钥。
  final String debugText;

  const YdxyApiResult({
    required this.ok,
    this.code = '',
    this.msg = '',
    this.data,
    this.rawText = '',
    this.httpStatus,
    this.debugText = '',
  });

  /// 会话失效（密钥/onlyCode 失效、未授权或被挤下线），需要重新登录。
  /// 1000 为萍乡服务器实测的「用户未登录」。
  bool get sessionDead =>
      code == '0006' || code == '401' || code == '403' || code == '1000';

  String get errorText => code.isEmpty ? msg : '[$code] $msg';
}

/// 应用中心条目（灵活解析 allList / 首页模块未知结构得到）。
class YdxyAppEntry {
  final String name;
  final String url;
  final String icon;
  final String group;

  /// 应用描述（allList 的 YYMS 等），宫格不展示，原始条目里可见。
  final String description;

  /// 排序号（allList 的 PXH），无此字段为 null。
  final int? sortOrder;

  /// 状态标注（USEABLE/ZT 等原始值），语义未实测时只标注不
  /// 过滤，避免把可用条目静默吞掉。空表示无异常状态值。
  final String statusNote;
  final Map<String, dynamic> raw;

  const YdxyAppEntry({
    required this.name,
    this.url = '',
    this.icon = '',
    this.group = '',
    this.description = '',
    this.sortOrder,
    this.statusNote = '',
    this.raw = const {},
  });

  bool get hasWebUrl => url.startsWith('http://') || url.startsWith('https://');

  /// 名称带「内网」的条目校外大概率打不开，宫格与打开时标注。
  bool get isIntranet => name.contains('内网');
}

/// 应用条目打开目标：最终 WebView URL + 是否需带 ydxy 鉴权
/// 头/cookie + 打开方式分类（供 UI 标注与排查）。
class YdxyOpenTarget {
  final String url;
  final bool needsAuthHeaders;
  final String kind;

  const YdxyOpenTarget(this.url, {this.needsAuthHeaders = false, this.kind = ''});
}

/// 统一待办条目（灵活解析）。
class YdxyTodoEntry {
  final String title;
  final String time;
  final String source;
  final Map<String, dynamic> raw;

  const YdxyTodoEntry({
    required this.title,
    this.time = '',
    this.source = '',
    this.raw = const {},
  });
}

class YdxyService {
  static const String _host = 'http://ybg.pxc.jx.cn:8080';
  static const String _apiBase = '$_host/mobileapi_ydxy';
  static const String _schoolId = 'PXXY';
  static const String _clientVersion = '3.2.0';
  static const String _sessionKey = 'ydxy_session';
  static const String _deviceIdKey = 'ydxy_device_id';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 20),
      validateStatus: (_) => true,
      responseType: ResponseType.plain,
    ),
  );

  /// 读取本地已保存的会话，没有返回 null。
  Future<YdxySession?> loadSession() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_sessionKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final session = YdxySession.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
      return session.sessionKey.isEmpty ? null : session;
    } catch (_) {
      return null;
    }
  }

  /// 退出登录：清本地会话。
  Future<void> logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_sessionKey);
  }

  // ---------------------------------------------------------- 通用调用

  Map<String, String> _headJson(YdxySession session) => {
    'clientVersion': _clientVersion,
    'sessionKey': session.sessionKey,
    'userId': session.userId,
    'userType': session.userType,
    'xxdm': session.xxdm,
  };

  /// 业务请求头。抓包实测：mobileapi_ydxy 接口只有
  /// Access-Token + Unique-Code + AppType；ly-pd-mb 待办接口
  /// 额外带 userAuthType: YDXY。按实测分别组装，不多带。
  Map<String, String> _authHeaders(
    YdxySession session, {
    required bool includeUserAuthType,
  }) {
    final aesKey = base64Decode(session.aesKeyB64);
    return {
      // Access-Token = 字段子集 JSON 加密（实测字段名：
      // session_key/userId/userType/schoolId）。切勿用登录
      // 原文：20212 字含 avatar，加密后头超限 nginx 400。
      // 此前子集版 allList 曾成功拉到 164 条，[1000] 应是
      // 迁移老会话失效而非子集本身。
      'Access-Token': _AesEcb.encryptText(
        jsonEncode(_headJson(session)),
        aesKey,
      ).trim(),
      if (includeUserAuthType) 'userAuthType': 'YDXY',
      'Unique-Code': session.onlyCode,
      'AppType': 'ydxy',
    };
  }

  String _debugText(
    YdxySession session,
    String method,
    String path, {
    required bool includeUserAuthType,
    String code = '',
    String msg = '',
    int? httpStatus,
    String responseSnippet = '',
  }) {
    final head = _headJson(session);
    return [
      '请求：$method $path',
      'Access-Token 头字段：clientVersion=${head['clientVersion']} '
          'userId=${head['userId']} userType=${head['userType']} '
          'xxdm=${head['xxdm']} '
          'sessionKey长度=${session.sessionKey.length}',
      '请求头：Access-Token'
          '${includeUserAuthType ? ' + userAuthType: YDXY' : ''}'
          ' + Unique-Code(长度${session.onlyCode.length}) + AppType: ydxy',
      'Access-Token 来源：字段子集 JSON（登录原文${session.rawUserJson.length}字不进请求头）'
          '，加密后头长度=${_authHeaders(session, includeUserAuthType: includeUserAuthType)['Access-Token']!.length}',
      if (responseSnippet.isNotEmpty) '响应体片段：$responseSnippet',
      '登录响应字段名：${session.userInfo.keys.join(', ')}',
      if (httpStatus != null) 'HTTP 状态：$httpStatus',
      '响应 code=$code msg=$msg',
    ].join('\n');
  }

  /// 调用 mobileapi_ydxy 加密接口。path 形如 '/api/app/allList'。
  /// POST 时请求体为 AES 加密 JSON；响应 data 字符串先试 AES 解密，
  /// 解密失败按明文处理；data 已是对象/数组则直接使用。
  Future<YdxyApiResult> callEncrypted(
    YdxySession session,
    String path, {
    String method = 'GET',
    Map<String, dynamic>? bodyJson,
  }) async {
    try {
      final aesKey = base64Decode(session.aesKeyB64);
      final response = await _dio.request<String>(
        '$_apiBase$path',
        data: method == 'GET'
            ? null
            : _AesEcb.encryptText(jsonEncode(bodyJson ?? const {}), aesKey),
        options: Options(
          method: method,
          headers: <String, dynamic>{
            'User-Agent': 'okhttp/3.12.0',
            ..._authHeaders(session, includeUserAuthType: false),
          },
          contentType: method == 'GET' ? null : 'text/plain; charset=utf-8',
        ),
      );
      return _parseEnvelope(
        response,
        aesKey: aesKey,
        debugFor: (code, msg) => _debugText(
          session,
          method,
          '/mobileapi_ydxy$path',
          includeUserAuthType: false,
          code: code,
          msg: msg,
          httpStatus: response.statusCode,
        ),
      );
    } on DioException catch (e) {
      return YdxyApiResult(
        ok: false,
        msg: '网络错误：${e.message ?? e.type.name}',
        debugText: _debugText(
          session,
          method,
          '/mobileapi_ydxy$path',
          includeUserAuthType: false,
          msg: '网络错误 ${e.type.name}',
        ),
      );
    } catch (e) {
      return YdxyApiResult(ok: false, msg: '请求异常：$e');
    }
  }

  /// 统一待办（ly-pd-mb，明文 JSON，头同加密接口）。
  ///
  /// 请求体与抓包实测一致（字段全字符串）；抓包 pageSize=3，
  /// 这里先试 20 多取几条，服务器回 [500] 时按抓包原参数
  /// pageSize=3 重试一次，排除 pageSize 超限导致 500 的可能。
  Future<YdxyApiResult> fetchTodos(YdxySession session) async {
    final first = await _fetchTodosOnce(session, '20');
    if (first.code != '500') return first;
    final retry = await _fetchTodosOnce(session, '3');
    return YdxyApiResult(
      ok: retry.ok,
      code: retry.code,
      msg: retry.msg,
      data: retry.data,
      rawText: retry.rawText,
      debugText:
          '${retry.debugText}\n'
          '注：pageSize=20 返回 [500]，已按抓包原参数 pageSize=3 重试'
          '${retry.ok ? '成功' : '仍失败'}。',
    );
  }

  Future<YdxyApiResult> _fetchTodosOnce(
    YdxySession session,
    String pageSize,
  ) async {
    try {
      final response = await _dio.request<String>(
        '$_host/ly-pd-mb/todo/api/todo/client/list',
        data: jsonEncode({
          'sourceCode': '',
          'todoType': '6',
          'pageSize': pageSize,
          'page': '1',
          'keyWord': '',
        }),
        options: Options(
          method: 'POST',
          headers: <String, dynamic>{
            'User-Agent': 'okhttp/3.12.0',
            ..._authHeaders(session, includeUserAuthType: true),
          },
          contentType: 'application/json',
        ),
      );
      return _parseEnvelope(
        response,
        aesKey: base64Decode(session.aesKeyB64),
        debugFor: (code, msg) =>
            '${_debugText(session, 'POST', '/ly-pd-mb/todo/api/todo/client/list', includeUserAuthType: true, code: code, msg: msg, httpStatus: response.statusCode)}\n'
            '请求体：{"sourceCode":"","todoType":"6",'
            '"pageSize":"$pageSize","page":"1","keyWord":""}'
            '（明文 JSON，Content-Type: application/json）',
      );
    } on DioException catch (e) {
      return YdxyApiResult(
        ok: false,
        msg: '网络错误：${e.message ?? e.type.name}',
        debugText: _debugText(
          session,
          'POST',
          '/ly-pd-mb/todo/api/todo/client/list',
          includeUserAuthType: true,
          msg: '网络错误 ${e.type.name}',
        ),
      );
    } catch (e) {
      return YdxyApiResult(ok: false, msg: '请求异常：$e');
    }
  }

  YdxyApiResult _parseEnvelope(
    Response<String> response, {
    required Uint8List aesKey,
    String Function(String code, String msg)? debugFor,
  }) {
    final text = response.data ?? '';
    Map<String, dynamic> envelope;
    try {
      envelope = Map<String, dynamic>.from(jsonDecode(text) as Map);
    } catch (_) {
      final code = '${response.statusCode ?? ''}';
      final msg = '服务器响应异常（HTTP ${response.statusCode}）';
      final collapsed = text.replaceAll(RegExp(r'\s+'), ' ').trim();
      final snippet = collapsed.length > 200
          ? collapsed.substring(0, 200)
          : collapsed;
      return YdxyApiResult(
        ok: false,
        code: code,
        msg: msg,
        rawText: text,
        httpStatus: response.statusCode,
        debugText: '${debugFor?.call(code, msg) ?? ''}\n响应体片段：$snippet',
      );
    }
    final code = envelope['code']?.toString() ?? '';
    final msg = envelope['msg']?.toString() ?? '';
    final rawData = envelope['data'];
    dynamic data = rawData;
    var rawText = '';
    if (rawData is String && rawData.isNotEmpty) {
      rawText = rawData;
      try {
        final plain = _AesEcb.decryptText(rawData, aesKey);
        rawText = plain;
        try {
          data = jsonDecode(plain);
        } catch (_) {
          data = plain;
        }
      } catch (_) {
        try {
          data = jsonDecode(rawData);
        } catch (_) {
          data = rawData;
        }
      }
    } else if (rawData != null) {
      rawText = const JsonEncoder.withIndent('  ').convert(rawData);
    }
    // 待办接口 total 在信封层，合并进 data 便于展示
    if (data is List && envelope.containsKey('total')) {
      data = <String, dynamic>{'list': data, 'total': envelope['total']};
    }
    return YdxyApiResult(
      ok: code == '0',
      code: code,
      msg: msg,
      data: data,
      rawText: rawText,
      httpStatus: response.statusCode,
      debugText: debugFor?.call(code, msg) ?? '',
    );
  }

  // ---------------------------------------------------------- 灵活解析

  static String _pickString(Map<dynamic, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key]?.toString().trim() ?? '';
      if (value.isNotEmpty && value != 'null') return value;
    }
    return '';
  }

  static String _absoluteUrl(String url) {
    final v = url.trim();
    if (v.startsWith('http://') || v.startsWith('https://')) return v;
    if (v.startsWith('//')) return 'http:$v';
    if (v.startsWith('/')) return '$_host$v';
    // 域名形（xxx.pxc.jx.cn/...、example.com:8080/path）补协议。
    if (RegExp(
      r'^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+(:\d+)?(/.*)?$',
    ).hasMatch(v)) {
      return 'http://$v';
    }
    // 抓包实测应用 H5 入口形如 h5_separation/<应用>/，与业务
    // 接口同主机；相对路径补主机名。带斜杠的路径形值同样补
    // 主机名。其它无斜杠的短字符串多半是原生路由名，不当链接。
    if (v.contains('/')) return '$_host/${v.replaceFirst(RegExp(r'^\./'), '')}';
    return v;
  }

  /// 应用 H5 入口拼参。意见通 H5 公开静态 JS 分析证实：入口
  /// 形如 /h5_separation/<应用>/index.html?<密文>，整个 query
  /// 是 AES-128-ECB/Pkcs7 加密的 user_parm（原生构造的字段
  /// 子集，非登录原文），固定密钥为 JS 中 userInfoAeskey 解码后的
  /// 16 字符。H5 解密后自己协商密钥，Access-Token 同样是
  /// user JSON 原文加密。不同 H5 应用可能用不同固定密钥，
  /// 先按意见通实现，真机验证报修等是否同密钥。
  String h5UrlWithUserParm(String url, YdxySession session) {
    if (!url.contains('/h5_separation/')) return url;
    if (url.contains('?')) return url;
    // user_parm 用构造子集：五字段外加 userName/schoolName/
    // identity 等小字段供 H5 显示，严禁 avatar 等大字段，
    // 总长控制在 1KB 内（原文 20212 字拼 URL 同样会爆）。
    final parm = <String, dynamic>{
      ..._headJson(session),
      if (session.name.isNotEmpty) 'userName': session.name,
      if (session.schoolName.isNotEmpty) 'schoolName': session.schoolName,
      if ((session.userInfo['identity']?.toString() ?? '').isNotEmpty)
        'identity': session.userInfo['identity'].toString(),
    };
    var parmJson = jsonEncode(parm);
    if (parmJson.length > 1024) parmJson = jsonEncode(_headJson(session));
    final cipher = _AesEcb.encryptText(
      parmJson,
      Uint8List.fromList(utf8.encode('VlMmI3NDAtNTZjMi')),
    );
    return '$url?${Uri.encodeComponent(cipher)}';
  }

  /// WebView 打开 CAS 跳转时需带的鉴权头。HAR 实测（2026-12-30）：
  /// 原生打开应用先请求
  /// /thirdpart_ydxy/cas/index?yyid=SERVICE_CENTER_001&client=1
  /// &lightUrl=<目标>，带 access-token/unique-code 头与
  /// accessToken/uniqueCode cookie；服务器随后 302 到 CAS
  /// ssoVilidate（code/encrycode/appid 由服务器下发）→
  /// login?service=<目标> → 目标系统（带 ticket），全程
  /// WebView 内完成，CASTGC 等 cookie 由 WebView 保持。
  Map<String, String> webAuthHeaders(YdxySession session) => {
    'access-token': _authHeaders(
      session,
      includeUserAuthType: false,
    )['Access-Token']!,
    'unique-code': session.onlyCode,
  };

  String _casIndexUrl(String lightUrl) =>
      '$_host/thirdpart_ydxy/cas/index?yyid=SERVICE_CENTER_001'
      '&client=1&lightUrl=${Uri.encodeComponent(lightUrl)}';

  /// 已知应用的打开目标（HAR 实测映射，lightUrl 为目标系统
  /// 地址；H5 类目标为 springboard 跳板，yyid 为其应用标识）。
  static const Map<String, String> _knownLightUrls = {
    '维修申报': '$_host/thirdpart_ydxy/sso/cas/springboard?yyid=hqwx_front',
    '意见通': '$_host/thirdpart_ydxy/sso/cas/springboard?yyid=push_to_talk',
    '智慧学工': 'https://zhxg.pxc.jx.cn/ydxg/',
    '移动迎新': 'https://zhxg.pxc.jx.cn/ydyx/',
    '事务中心': 'https://swzx.pxc.jx.cn/ydswzx/',
    '心理健康平台': 'https://xlzx.pxc.jx.cn:8000/xlogin',
    '教务系统': 'https://jw.pxu.edu.cn/admin/caslogin'
        '?url=%2Fadmin%2Fsystem%2Fqywx%2Fnewlist',
    '新教务系统': 'https://jw.pxu.edu.cn/admin/caslogin'
        '?url=%2Fadmin%2Fsystem%2Fqywx%2Fnewlist',
    // 一卡通（完美校园）：lightUrl 是 CAS 登录页，service 指向
    // 完美校园 hub 跳板，之后由服务器流程下发 ticket/code
    // 完成 authorize/bootcallback，客户端不构造任何票据。
    '一卡通': 'https://cas.pxc.jx.cn/lyuapServer/login'
        '?service=https%3A%2F%2Fhub.17wanxiao.com%2Fbsacs%2Flight.action'
        '%3Fflag%3Dcassso30_pxxyxbk&ecardFunc=index',
  };

  /// 解析条目打开方式：
  /// 1. 已知应用走 HAR 实测 lightUrl + cas/index SSO 跳转；
  /// 2. 未知条目链接在学校域名（pxc.jx.cn/pxu.edu.cn）同样
  ///    包装 cas/index 走 SSO；
  /// 3. h5_separation 未知应用先试 springboard 跳板
  ///    （yyid 取路径段，意见通实测与路径段一致；维修申报
  ///    路径段与 yyid 不一致，已在已知映射里）；
  /// 4. 校外链接直开；无链接返回 null，UI 展示全部字段。
  /// 校外官方 H5 直开入口（不经 I萍院 CAS，登录态由
  /// WebView 自身保存）：赣青二课为江西省第二课堂平台
  /// 官方 H5（gqhw.jxmediacenter.com），首页含活动、
  /// 二课成绩、诚信值等，登录在页面内完成。
  static const Map<String, String> _directUrls = {
    '赣青二课': 'https://gqhw.jxmediacenter.com/',
  };

  YdxyOpenTarget? openTarget(YdxyAppEntry entry, YdxySession? session) {
    final direct = _directUrls[entry.name.trim()];
    if (direct != null) {
      return YdxyOpenTarget(direct, kind: '校外官方H5直开');
    }
    final known = _knownLightUrls[entry.name.trim()];
    if (known != null) {
      return YdxyOpenTarget(
        _casIndexUrl(known),
        needsAuthHeaders: true,
        kind: known.contains('springboard') ? 'H5·CAS跳板' : 'CAS单点登录',
      );
    }
    if (!entry.hasWebUrl) return null;
    final uri = Uri.tryParse(entry.url);
    final host = uri?.host ?? '';
    if (entry.url.contains('/h5_separation/')) {
      final segment = uri!.pathSegments.length > 1
          ? uri.pathSegments[1]
          : '';
      if (segment.isNotEmpty) {
        return YdxyOpenTarget(
          _casIndexUrl(
            '$_host/thirdpart_ydxy/sso/cas/springboard?yyid=$segment',
          ),
          needsAuthHeaders: true,
          kind: 'H5·CAS跳板(推测yyid)',
        );
      }
      return YdxyOpenTarget(
        session == null ? entry.url : h5UrlWithUserParm(entry.url, session),
        kind: 'H5直开',
      );
    }
    if (host.endsWith('pxc.jx.cn') || host.endsWith('pxu.edu.cn')) {
      return YdxyOpenTarget(
        _casIndexUrl(entry.url),
        needsAuthHeaders: true,
        kind: 'CAS单点登录(通用)',
      );
    }
    return YdxyOpenTarget(entry.url, kind: '校外链接直开');
  }

  /// 应用中心只保留的 9 个入口（小新决定，其余 allList 条目
  /// 不展示；赣青二课为校外官方 H5）。按分类分组。
  static const List<(String, String, List<String>)> curatedApps = [
    ('教务系统', '教学研究', ['教务系统', '新教务系统']),
    ('移动迎新', '学生工作', ['移动迎新']),
    ('智慧学工', '学生工作', ['智慧学工']),
    ('心理健康平台', '学生工作', ['心理健康平台', '心理健康中心']),
    ('事务中心', '学生工作', ['事务中心']),
    ('赣青二课', '学生工作', ['赣青二课']),
    ('一卡通', '生活服务', ['一卡通']),
    ('维修申报', '生活服务', ['维修申报', '报修']),
    ('意见通', '生活服务', ['意见通']),
  ];

  /// 从 allList 解析结果里挑出 9 个入口（借用其图标/原始
  /// 字段），匹配不到的用硬编码入口兜底（打开方式走
  /// [_knownLightUrls] 实测映射，不含任何凭证）。
  static List<YdxyAppEntry> curatedAppEntries(List<YdxyAppEntry> parsed) {
    return [
      for (final (name, group, aliases) in curatedApps)
        () {
          for (final alias in aliases) {
            for (final entry in parsed) {
              if (entry.name.trim() == alias) {
                return YdxyAppEntry(
                  name: name,
                  url: entry.url,
                  icon: entry.icon,
                  group: group,
                  description: entry.description,
                  sortOrder: entry.sortOrder,
                  statusNote: entry.statusNote,
                  raw: entry.raw,
                );
              }
            }
          }
          return YdxyAppEntry(name: name, group: group);
        }(),
    ];
  }

  /// 一卡通余额提取：优先 balance/ye 等字段，返回展示字符串。
  static String? extractBalance(dynamic data) {
    String? search(dynamic node, int depth) {
      if (depth > 5 || node == null) return null;
      if (node is Map) {
        for (final key in [
          'balance',
          'cardBalance',
          'ye',
          'money',
          'amount',
          'value',
        ]) {
          final value = node[key];
          if (value is num) return value.toStringAsFixed(2);
          if (value is String && double.tryParse(value.trim()) != null) {
            return double.parse(value.trim()).toStringAsFixed(2);
          }
        }
        for (final value in node.values) {
          final found = search(value, depth + 1);
          if (found != null) return found;
        }
      }
      if (node is List) {
        for (final value in node) {
          final found = search(value, depth + 1);
          if (found != null) return found;
        }
      }
      return null;
    }

    return search(data, 0);
  }

  /// 值是否像网页链接。allList 链接字段未实测确认，放宽识别：
  /// http(s)://、//域名、h5_separation、.html、以 / 开头、
  /// 域名形（a.b.cn/path）、带斜杠的路径形都算候选；无斜杠
  /// 的短字符串（原生路由名/方法名/代码值）不算。
  static bool _looksLikeLink(String value) {
    final v = value.trim();
    if (v.isEmpty || v == 'null' || v.contains(' ')) return false;
    // 图片/图标文件名不当页面链接
    if (RegExp(
      r'\.(png|jpe?g|gif|svg|ico|webp)(\?.*)?$',
      caseSensitive: false,
    ).hasMatch(v)) {
      return false;
    }
    if (v.startsWith('http://') ||
        v.startsWith('https://') ||
        v.startsWith('//') ||
        v.startsWith('/') ||
        v.contains('h5_separation') ||
        v.contains('.html')) {
      return true;
    }
    if (RegExp(
      r'^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+(:\d+)?(/.*)?$',
    ).hasMatch(v)) {
      return true;
    }
    // 路径形：含斜杠且不像日期/纯数字编号
    return v.contains('/') && RegExp(r'[a-zA-Z]').hasMatch(v);
  }

  /// 从任意字段值里提取链接：值本身像链接直接用；值是 JSON
  /// 串/长文本时正则抠出其中的 http(s) 地址。
  static String _extractLink(String value) {
    final v = value.trim();
    if (_looksLikeLink(v)) return v;
    final match = RegExp(r'https?://[^\s"'
        "'"
        r'<>\\]+').firstMatch(v);
    return match?.group(0) ?? '';
  }

  /// 图标地址补全：YYTB 等相对路径补业务主机名；纯名称类
  /// 值（无斜杠无扩展名）不当图标，返回空走首字头像回退。
  static String _absoluteIconUrl(String icon) {
    final v = icon.trim();
    if (v.isEmpty || v == 'null') return '';
    if (v.startsWith('http://') || v.startsWith('https://')) return v;
    if (v.startsWith('//')) return 'http:$v';
    if (v.startsWith('/')) return '$_host$v';
    if (v.contains('/') || v.contains('.')) {
      return '$_host/${v.replaceFirst(RegExp(r'^\./'), '')}';
    }
    return '';
  }

  /// USEABLE/ZT/ISOPENMENU/SFZSZYYLB 状态标注。真机实测：
  /// allList 164 条按「0=false=不可用」过滤只剩 18 条，说明
  /// 0 在这套数据里多半是正常值，过滤语义判断反了。这些
  /// 字段一律不再过滤，只把原始值标注出来供核对。
  static String _statusNote(Map<dynamic, dynamic> node) {
    final parts = <String>[];
    for (final key in ['USEABLE', 'ZT', 'ISOPENMENU', 'SFZSZYYLB']) {
      final value = node[key];
      if (value == null) continue;
      final text = value.toString().trim();
      if (text.isEmpty || text == '1' || text.toLowerCase() == 'true') {
        continue;
      }
      parts.add('$key=$text');
    }
    return parts.join(' ');
  }

  /// I萍院 原生应用中心分类顺序与已知条目归属（2026-12-30
  /// 小新真机截图对齐）。YYFL 若是代码值而非分类名，已知条目
  /// 按此表归组，保证分类与原生一致；未知条目用 YYFL 原样。
  static const List<String> nativeCategoryOrder = [
    '微查询',
    '行政办公',
    '教学研究',
    '学生工作',
    '生活服务',
  ];

  static const Map<String, String> _nativeCategoryByName = {
    '普通话成绩查询': '微查询',
    '中小学教师资格考试': '微查询',
    '全国计算机等级考试': '微查询',
    '全国英语等级考试': '微查询',
    '全国外语水平考试': '微查询',
    '计算机软考成绩查询': '微查询',
    '会计资格成绩查询': '微查询',
    '我的问卷': '微查询',
    '一表通': '行政办公',
    '新教务系统': '教学研究',
    '教务系统': '教学研究',
    '网络教学平台': '教学研究',
    '图书馆系统': '教学研究',
    '双创平台(内网)': '教学研究',
    '双创平台（内网）': '教学研究',
    '毕业论文设计': '教学研究',
    '英语写作平台': '教学研究',
    '智慧实验室(内网)': '教学研究',
    '智慧实验室（内网）': '教学研究',
    '移动迎新': '学生工作',
    '学信档案': '学生工作',
    '智慧学工': '学生工作',
    '心理健康平台': '学生工作',
    '调查问卷': '学生工作',
    '事务中心': '学生工作',
    '一卡通': '生活服务',
    '维修申报': '生活服务',
    '意见通': '生活服务',
  };

  /// 从未知结构递归提取应用条目：带 children 类列表的节点视为分组，
  /// 带名称且带链接/图标的节点视为应用。
  ///
  /// allList 真机实测结构（2026-12-30）：顶层数组 164 条，字段为
  /// 拼音首字母——YYMC 应用名称、YYTB 应用图标、YYMS 应用描述、
  /// YYFL 应用分类、PXH 排序号、YYID 应用ID、YYLX 应用类型、
  /// USEABLE 是否可用、ZT 状态、GXSJ 更新时间、DJCS 点击次数；
  /// 链接/打开方式在 OPENAPPLICATION/METHOD/LX/ZDLX/SK 之一
  /// （值未实测，按 [_looksLikeLink] 识别）。
  static List<YdxyAppEntry> parseAppEntries(dynamic data) {
    final entries = <YdxyAppEntry>[];
    final seen = <String>{};
    const nameKeys = [
      'YYMC',
      'appName',
      'name',
      'title',
      'appTitle',
      'menuName',
      'serviceName',
      'label',
      'text',
      'cnName',
      'moduleName',
    ];
    const urlKeys = [
      'url',
      'link',
      'appUrl',
      'h5Url',
      'href',
      'appLink',
      'openUrl',
      'targetUrl',
      'webUrl',
      'path',
      'route',
      'address',
      // allList 拼音字段：链接/打开方式候选，值需像链接才采用
      'OPENAPPLICATION',
      'METHOD',
      'SK',
      'ZDLX',
      'LX',
    ];
    const iconKeys = [
      'YYTB',
      'icon',
      'logo',
      'iconUrl',
      'image',
      'img',
      'pic',
      'iconPath',
      'appIcon',
    ];
    const groupKeys = [
      'YYFL',
      'groupName',
      'group',
      'categoryName',
      'category',
      'typeName',
      'classify',
      'parentName',
    ];
    const childKeys = [
      'children',
      'apps',
      'appList',
      'list',
      'items',
      'menus',
      'services',
      'subList',
      'childList',
      'data',
      'modules',
      'rows',
    ];

    void walk(dynamic node, String group, int depth) {
      if (depth > 8 || node == null) return;
      if (node is List) {
        for (final item in node) {
          walk(item, group, depth + 1);
        }
        return;
      }
      if (node is! Map) return;
      final name = _pickString(node, nameKeys);
      final childLists = <List<dynamic>>[
        for (final key in childKeys)
          if (node[key] is List && (node[key] as List).isNotEmpty)
            node[key] as List<dynamic>,
      ];
      if (childLists.isNotEmpty) {
        final childGroup = name.isNotEmpty ? name : group;
        for (final list in childLists) {
          walk(list, childGroup, depth + 1);
        }
        // 分组节点本身若也带链接，继续走条目判定
        if (_pickString(node, urlKeys).isEmpty) return;
      }
      if (name.isEmpty) {
        for (final value in node.values) {
          if (value is Map || value is List) walk(value, group, depth + 1);
        }
        return;
      }
      // 链接识别：先按候选字段优先级，再扫全部字段（跳过
      // 图标/名称/描述/日期类字段），任意值像链接即采用。
      var url = '';
      for (final key in urlKeys) {
        final candidate = _extractLink(node[key]?.toString() ?? '');
        if (candidate.isNotEmpty) {
          url = candidate;
          break;
        }
      }
      if (url.isEmpty) {
        const skipKeys = {
          'YYTB',
          'icon',
          'logo',
          'YYMC',
          'name',
          'title',
          'YYMS',
          'description',
          'GXSJ',
          'YYFL',
          'YYID',
        };
        for (final field in node.entries) {
          if (skipKeys.contains(field.key.toString())) continue;
          if (field.value is! String && field.value is! num) continue;
          final candidate = _extractLink(field.value.toString());
          if (candidate.isNotEmpty) {
            url = candidate;
            break;
          }
        }
      }
      final icon = _absoluteIconUrl(_pickString(node, iconKeys));
      // allList 条目带 YYMC/YYID 即认定为应用，即使没识别出
      // 链接/图标也要展示，点按看全部字段排查链接在哪个字段。
      final isAppListEntry =
          _pickString(node, ['YYMC']).isNotEmpty ||
          _pickString(node, ['YYID']).isNotEmpty;
      if (url.isEmpty &&
          icon.isEmpty &&
          childLists.isEmpty &&
          !isAppListEntry) {
        // 只有名字、没链接没图标，多半是中间节点，继续往下找
        for (final value in node.values) {
          if (value is Map || value is List) walk(value, group, depth + 1);
        }
        return;
      }
      final entryGroup = _pickString(node, groupKeys);
      // 已知条目按 I萍院 原生分类归组（YYFL 可能是代码值）；
      // 未知条目用 YYFL 原样，空分类归「其他」不丢弃。
      final nativeGroup = _nativeCategoryByName[name.trim()];
      final resolvedGroup =
          nativeGroup ??
          (entryGroup.isNotEmpty
              ? entryGroup
              : (group.isNotEmpty ? group : '其他'));
      final entry = YdxyAppEntry(
        name: name,
        url: _absoluteUrl(url),
        icon: icon,
        group: resolvedGroup,
        description: _pickString(node, [
          'YYMS',
          'description',
          'desc',
          'remark',
          'intro',
        ]),
        sortOrder: int.tryParse(_pickString(node, ['PXH'])),
        statusNote: _statusNote(node),
        raw: Map<String, dynamic>.from(
          node.map((k, v) => MapEntry(k.toString(), v)),
        ),
      );
      // 去重带上 YYID/id：同名无链接条目不能互相吞掉。
      // 状态字段不再过滤（实测过滤会误杀 164 条中的绝大多数），
      // 全部展示并标注 statusNote。
      final id = _pickString(node, ['YYID', 'id', 'appId']);
      final dedupeKey = '${entry.name}|${entry.url}|$id';
      if (!seen.add(dedupeKey)) return;
      entries.add(entry);
    }

    walk(data, '', 0);
    // 排序：分类按 I萍院 原生顺序（未知分类在其后、「其他」
    // 最后），组内已知条目按原生次序、其余按 PXH，最后以
    // 原始索引保证稳定。
    int groupRank(String group) {
      final index = nativeCategoryOrder.indexOf(group);
      if (index >= 0) return index;
      return group == '其他' ? 1000 : 100;
    }

    final nativeNameOrder = _nativeCategoryByName.keys.toList();
    int nameRank(String name) {
      final index = nativeNameOrder.indexOf(name.trim());
      return index >= 0 ? index : 1000;
    }

    final indexed = entries.asMap().entries.toList()
      ..sort((a, b) {
        final byGroup = groupRank(a.value.group).compareTo(
          groupRank(b.value.group),
        );
        if (byGroup != 0) return byGroup;
        // 同为未知分类时按分类名聚拢，避免同组条目被打散
        final byGroupName = a.value.group.compareTo(b.value.group);
        if (byGroupName != 0) return byGroupName;
        final byName = nameRank(a.value.name).compareTo(nameRank(b.value.name));
        if (byName != 0) return byName;
        final bySort = (a.value.sortOrder ?? 1 << 30).compareTo(
          b.value.sortOrder ?? 1 << 30,
        );
        return bySort != 0 ? bySort : a.key.compareTo(b.key);
      });
    return [for (final item in indexed) item.value];
  }

  /// 从未知结构提取待办条目。
  static List<YdxyTodoEntry> parseTodoEntries(dynamic data) {
    dynamic list = data;
    if (data is Map) {
      for (final key in ['list', 'data', 'rows', 'items', 'records']) {
        if (data[key] is List) {
          list = data[key];
          break;
        }
      }
    }
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map)
          YdxyTodoEntry(
            title: _pickString(item, [
              'title',
              'todoTitle',
              'name',
              'subject',
              'taskName',
              'content',
              'summary',
              'todoName',
            ]),
            time: _pickString(item, [
              'createTime',
              'createDate',
              'sendTime',
              'time',
              'date',
              'endTime',
              'deadline',
              'updateTime',
            ]),
            source: _pickString(item, [
              'sourceName',
              'source',
              'appName',
              'moduleName',
              'systemName',
              'typeName',
              'originName',
            ]),
            raw: Map<String, dynamic>.from(
              item.map((k, v) => MapEntry(k.toString(), v)),
            ),
          ),
    ].where((entry) => entry.title.isNotEmpty).toList();
  }

  /// 从未知结构提取一个数字（如图书馆借阅数）。
  static int? extractNumber(dynamic data) {
    if (data is num) return data.toInt();
    if (data is String) return int.tryParse(data.trim());
    if (data is Map) {
      for (final key in [
        'libraryNum',
        'borrowNum',
        'num',
        'count',
        'total',
        'value',
      ]) {
        final found = extractNumber(data[key]);
        if (found != null) return found;
      }
      for (final value in data.values) {
        final found = extractNumber(value);
        if (found != null) return found;
      }
    }
    if (data is List) {
      for (final value in data) {
        final found = extractNumber(value);
        if (found != null) return found;
      }
    }
    return null;
  }

  /// 解密后 JSON 的结构摘要，解析不到条目时展示方便排查。
  static String summarizeStructure(dynamic data) {
    String describe(dynamic node, int depth) {
      if (node == null) return 'null';
      if (node is List) {
        if (node.isEmpty) return '空数组';
        return '数组(${node.length})，首项：${describe(node.first, depth + 1)}';
      }
      if (node is Map) {
        final keys = node.keys.map((k) => k.toString()).toList();
        final shown = keys.take(20).join(', ');
        return '对象{${keys.length}个键：$shown${keys.length > 20 ? '…' : ''}}';
      }
      if (node is String) {
        return '字符串(${node.length}字)${node.length > 40 ? '：${node.substring(0, 40)}…' : '：$node'}';
      }
      return node.toString();
    }

    return describe(data, 0);
  }

  Future<String> _deviceId(SharedPreferences prefs) async {
    final existing = prefs.getString(_deviceIdKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final id =
        '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
    await prefs.setString(_deviceIdKey, id);
    return id;
  }

  /// 登录 I萍院。成功后会话存本地；密码不存储。
  Future<YdxyLoginResult> login(String userId, String password) async {
    try {
      // 1. 取 RSA 公钥
      final pubRes = await _request(
        'GET',
        '/open/security/asym/key',
        headers: {'Asym-Key': 'public'},
      );
      if (pubRes.code != '0') {
        return YdxyLoginFailure('获取公钥失败：${pubRes.msg}', code: pubRes.code);
      }
      final modulus = _parseRsaModulus(pubRes.data);
      if (modulus == null) {
        return const YdxyLoginFailure('获取公钥失败：公钥解析异常');
      }

      // 2. 协商 AES 密钥，换 onlyCode
      final random = Random.secure();
      final aesKey = Uint8List.fromList(
        List<int>.generate(16, (_) => random.nextInt(256)),
      );
      final aesKeyB64 = base64Encode(aesKey);
      final payload = _rsaEncrypt(jsonEncode({'sk': aesKeyB64}), modulus);
      final upRes = await _request(
        'POST',
        '/open/security/asym/key',
        body: payload,
        headers: {'Asym-Key': 'private'},
      );
      if (upRes.code != '0') {
        return YdxyLoginFailure('密钥协商失败：${upRes.msg}', code: upRes.code);
      }
      var onlyCode = _AesEcb.decryptText(upRes.data, aesKey).trim();
      try {
        final decoded = jsonDecode(onlyCode);
        if (decoded is Map) {
          onlyCode = (decoded['onlyCode'] ?? decoded['onlycode'] ?? '')
              .toString();
        }
      } catch (_) {
        // 明文即 onlyCode（UUID）
      }
      if (onlyCode.isEmpty) {
        return const YdxyLoginFailure('密钥协商失败：onlyCode 为空');
      }

      // 3. 登录
      final prefs = await SharedPreferences.getInstance();
      final head = {
        'clientVersion': _clientVersion,
        'sessionKey': '',
        'userId': '',
        'userType': '',
        'xxdm': _schoolId,
      };
      final body = {
        'passw': password,
        'schoolId': _schoolId,
        'userId': userId,
        'androidClientVersionCode': '67',
        'checkCode': '',
        'city': '',
        'clientVersion': _clientVersion,
        'deviceId': await _deviceId(prefs),
        'deviceModel': 'Android',
        'deviceType': '1',
        'deviceVersion': '',
        'imei': '',
        'latitude': '',
        'longitude': '',
        'phoneNum': '',
        'province': '',
        'serverApiVersion': _clientVersion,
      };
      final loginRes = await _request(
        'POST',
        '/open/auth/login',
        body: _AesEcb.encryptText(jsonEncode(body), aesKey),
        headers: {
          'Access-Token': _AesEcb.encryptText(jsonEncode(head), aesKey),
          'Unique-Code': onlyCode,
          'AppType': 'ydxy',
        },
      );
      if (loginRes.code != '0') {
        return YdxyLoginFailure(
          loginRes.msg.isEmpty ? '登录失败' : loginRes.msg,
          code: loginRes.code,
        );
      }
      final plain = _AesEcb.decryptText(loginRes.data, aesKey);
      final userInfo = Map<String, dynamic>.from(jsonDecode(plain) as Map);
      final sessionKey =
          (userInfo['session_key'] ?? userInfo['sessionKey'] ?? '').toString();
      if (sessionKey.isEmpty) {
        return const YdxyLoginFailure('登录成功但服务器未返回 session_key');
      }
      final session = YdxySession(
        aesKeyB64: aesKeyB64,
        onlyCode: onlyCode,
        sessionKey: sessionKey,
        userInfo: userInfo,
        loginUserId: userId,
        rawUserJson: plain,
      );
      await prefs.setString(_sessionKey, jsonEncode(session.toJson()));
      return YdxyLoginSuccess(session);
    } on DioException catch (e) {
      return YdxyLoginFailure('网络错误：${e.message ?? e.type.name}');
    } catch (e) {
      return YdxyLoginFailure('登录异常：$e');
    }
  }

  Future<({String code, String msg, String data})> _request(
    String method,
    String path, {
    String? body,
    Map<String, String> headers = const {},
  }) async {
    final response = await _dio.request<String>(
      '$_apiBase$path',
      data: body,
      options: Options(
        method: method,
        headers: <String, dynamic>{'User-Agent': 'okhttp/3.12.0', ...headers},
        contentType: body == null ? null : 'text/plain; charset=utf-8',
      ),
    );
    final text = response.data ?? '';
    try {
      final json = Map<String, dynamic>.from(jsonDecode(text) as Map);
      return (
        code: json['code']?.toString() ?? '',
        msg: json['msg']?.toString() ?? '',
        data: json['data']?.toString() ?? '',
      );
    } catch (_) {
      return (
        code: '${response.statusCode ?? ''}',
        msg: '服务器响应异常（HTTP ${response.statusCode}）',
        data: '',
      );
    }
  }

  // ---------------------------------------------------------------- RSA

  /// 从 base64 DER（SubjectPublicKeyInfo）解析 RSA modulus。
  BigInt? _parseRsaModulus(String base64Der) {
    try {
      final der = base64Decode(base64Der.trim());
      var offset = 0;

      (int, int) readLength() {
        var length = der[offset++];
        if (length & 0x80 != 0) {
          final count = length & 0x7f;
          length = 0;
          for (var i = 0; i < count; i++) {
            length = (length << 8) | der[offset++];
          }
        }
        return (length, offset);
      }

      // 外层 SEQUENCE
      if (der[offset++] != 0x30) return null;
      readLength();
      // 算法标识 SEQUENCE，整段跳过
      if (der[offset++] != 0x30) return null;
      final (algLength, algStart) = readLength();
      offset = algStart + algLength;
      // BIT STRING，首字节为未用位数
      if (der[offset++] != 0x03) return null;
      readLength();
      offset++; // unused bits
      // RSAPublicKey SEQUENCE
      if (der[offset++] != 0x30) return null;
      readLength();
      // modulus INTEGER
      if (der[offset++] != 0x02) return null;
      final (modLength, modStart) = readLength();
      var value = BigInt.zero;
      for (var i = modStart; i < modStart + modLength; i++) {
        value = (value << 8) | BigInt.from(der[i]);
      }
      return value;
    } catch (_) {
      return null;
    }
  }

  /// RSA PKCS#1 v1.5 加密（e=65537，1024 bit），返回 base64。
  String _rsaEncrypt(String plain, BigInt modulus) {
    final data = utf8.encode(plain);
    const k = 128;
    final random = Random.secure();
    final ps = List<int>.generate(
      k - data.length - 3,
      (_) => random.nextInt(255) + 1,
    );
    final em = <int>[0x00, 0x02, ...ps, 0x00, ...data];
    var message = BigInt.zero;
    for (final byte in em) {
      message = (message << 8) | BigInt.from(byte);
    }
    final cipher = message.modPow(BigInt.from(65537), modulus);
    final hex = cipher.toRadixString(16).padLeft(k * 2, '0');
    final bytes = <int>[
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ];
    return base64Encode(bytes);
  }
}

/// AES-128-ECB / PKCS5 纯 Dart 实现（避免新增依赖）。
class _AesEcb {
  static String encryptText(String plain, Uint8List key) {
    final data = utf8.encode(plain);
    final pad = 16 - (data.length % 16);
    final padded = Uint8List(data.length + pad)
      ..setAll(0, data)
      ..fillRange(data.length, data.length + pad, pad);
    final roundKeys = _expandKey(key);
    final out = Uint8List(padded.length);
    for (var i = 0; i < padded.length; i += 16) {
      out.setAll(
        i,
        _encryptBlock(Uint8List.sublistView(padded, i, i + 16), roundKeys),
      );
    }
    return base64Encode(out);
  }

  static String decryptText(String base64Text, Uint8List key) {
    final data = base64Decode(base64Text.trim());
    final roundKeys = _expandKey(key);
    final out = Uint8List(data.length);
    for (var i = 0; i < data.length; i += 16) {
      out.setAll(
        i,
        _decryptBlock(Uint8List.sublistView(data, i, i + 16), roundKeys),
      );
    }
    final pad = out.isEmpty ? 0 : out.last;
    final end = (pad >= 1 && pad <= 16) ? out.length - pad : out.length;
    return utf8.decode(Uint8List.sublistView(out, 0, end));
  }

  // -------------------------------------------------------------- GF(2^8)

  static int _mul(int a, int b) {
    var result = 0;
    var x = a;
    var y = b;
    while (y != 0) {
      if (y & 1 != 0) result ^= x;
      x = (x << 1) ^ ((x & 0x80) != 0 ? 0x11b : 0);
      x &= 0xff;
      y >>= 1;
    }
    return result;
  }

  static int _pow(int a, int e) {
    var result = 1;
    var base = a;
    var exp = e;
    while (exp != 0) {
      if (exp & 1 != 0) result = _mul(result, base);
      base = _mul(base, base);
      exp >>= 1;
    }
    return result;
  }

  static final List<int> _sBox = _buildSBox();
  static final List<int> _invSBox = _buildInvSBox();

  static List<int> _buildSBox() {
    return List<int>.generate(256, (i) {
      final inv = i == 0 ? 0 : _pow(i, 254);
      var s = inv;
      for (var shift = 1; shift <= 4; shift++) {
        s ^= ((inv << shift) | (inv >> (8 - shift))) & 0xff;
      }
      return (s ^ 0x63) & 0xff;
    });
  }

  static List<int> _buildInvSBox() {
    final inv = List<int>.filled(256, 0);
    for (var i = 0; i < 256; i++) {
      inv[_sBox[i]] = i;
    }
    return inv;
  }

  static const List<int> _rcon = [
    0x01,
    0x02,
    0x04,
    0x08,
    0x10,
    0x20,
    0x40,
    0x80,
    0x1b,
    0x36,
  ];

  static List<Uint8List> _expandKey(Uint8List key) {
    final words = List<Uint8List>.generate(44, (_) => Uint8List(4));
    for (var i = 0; i < 4; i++) {
      words[i].setAll(0, Uint8List.sublistView(key, i * 4, i * 4 + 4));
    }
    for (var i = 4; i < 44; i++) {
      var temp = Uint8List.fromList(words[i - 1]);
      if (i % 4 == 0) {
        temp = Uint8List.fromList([
          _sBox[temp[1]] ^ _rcon[i ~/ 4 - 1],
          _sBox[temp[2]],
          _sBox[temp[3]],
          _sBox[temp[0]],
        ]);
      }
      for (var j = 0; j < 4; j++) {
        words[i][j] = words[i - 4][j] ^ temp[j];
      }
    }
    return List<Uint8List>.generate(11, (round) {
      final roundKey = Uint8List(16);
      for (var col = 0; col < 4; col++) {
        roundKey.setAll(col * 4, words[round * 4 + col]);
      }
      return roundKey;
    });
  }

  static void _addRoundKey(Uint8List state, Uint8List roundKey) {
    for (var i = 0; i < 16; i++) {
      state[i] ^= roundKey[i];
    }
  }

  static void _shiftRows(Uint8List state, {required bool inverse}) {
    final copy = Uint8List.fromList(state);
    for (var row = 0; row < 4; row++) {
      for (var col = 0; col < 4; col++) {
        final sourceCol = inverse ? (col - row + 4) % 4 : (col + row) % 4;
        state[col * 4 + row] = copy[sourceCol * 4 + row];
      }
    }
  }

  static void _mixColumns(Uint8List state, {required bool inverse}) {
    for (var col = 0; col < 4; col++) {
      final i = col * 4;
      final a = state[i], b = state[i + 1], c = state[i + 2], d = state[i + 3];
      if (!inverse) {
        state[i] = _mul(a, 2) ^ _mul(b, 3) ^ c ^ d;
        state[i + 1] = a ^ _mul(b, 2) ^ _mul(c, 3) ^ d;
        state[i + 2] = a ^ b ^ _mul(c, 2) ^ _mul(d, 3);
        state[i + 3] = _mul(a, 3) ^ b ^ c ^ _mul(d, 2);
      } else {
        state[i] = _mul(a, 14) ^ _mul(b, 11) ^ _mul(c, 13) ^ _mul(d, 9);
        state[i + 1] = _mul(a, 9) ^ _mul(b, 14) ^ _mul(c, 11) ^ _mul(d, 13);
        state[i + 2] = _mul(a, 13) ^ _mul(b, 9) ^ _mul(c, 14) ^ _mul(d, 11);
        state[i + 3] = _mul(a, 11) ^ _mul(b, 13) ^ _mul(c, 9) ^ _mul(d, 14);
      }
    }
  }

  static Uint8List _encryptBlock(Uint8List block, List<Uint8List> keys) {
    final state = Uint8List.fromList(block);
    _addRoundKey(state, keys[0]);
    for (var round = 1; round < 10; round++) {
      for (var i = 0; i < 16; i++) {
        state[i] = _sBox[state[i]];
      }
      _shiftRows(state, inverse: false);
      _mixColumns(state, inverse: false);
      _addRoundKey(state, keys[round]);
    }
    for (var i = 0; i < 16; i++) {
      state[i] = _sBox[state[i]];
    }
    _shiftRows(state, inverse: false);
    _addRoundKey(state, keys[10]);
    return state;
  }

  static Uint8List _decryptBlock(Uint8List block, List<Uint8List> keys) {
    final state = Uint8List.fromList(block);
    _addRoundKey(state, keys[10]);
    for (var round = 9; round >= 1; round--) {
      _shiftRows(state, inverse: true);
      for (var i = 0; i < 16; i++) {
        state[i] = _invSBox[state[i]];
      }
      _addRoundKey(state, keys[round]);
      _mixColumns(state, inverse: true);
    }
    _shiftRows(state, inverse: true);
    for (var i = 0; i < 16; i++) {
      state[i] = _invSBox[state[i]];
    }
    _addRoundKey(state, keys[0]);
    return state;
  }
}
