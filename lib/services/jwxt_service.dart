/// 教务系统 API 服务（萍乡学院 · 超星教务系统）
///
/// 处理与萍乡学院教务系统（https://jw.pxu.edu.cn）的所有网络交互。
/// 接口说明：
/// - 登录：GET /admin/login 拿 cookie 与 RSA 公钥，POST 同地址
///   （username / RSA 加密的 password / jcaptchaCode），验证码只在
///   登录失败后才需要，图片在 /codegen/getCode。
/// - 课表：GET /admin/xsd/pkgl/xskb/queryKbForXsd 解析 xhid/xqdm/xnxq，
///   再 GET .../sdpkkbList 返回 JSON。
/// - 成绩：POST /admin/xsd/xsdcjcx/xsdQueryXscjList 返回 JSON。
/// - 考试：POST /admin/xsd/kcapcx/ajaxListxskc 返回 JSON。
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import '../utils/captcha_ocr.dart';

/// 登录结果
sealed class LoginResult {
  const LoginResult();
}

/// 登录成功
class LoginSuccess extends LoginResult {
  final User user;
  const LoginSuccess(this.user);
}

/// 登录失败
class LoginFailure extends LoginResult {
  final String message;
  const LoginFailure(this.message);
}

/// 需要验证码（OCR 识别失败时）
class LoginNeedCaptcha extends LoginResult {
  final Uint8List captchaImage;
  const LoginNeedCaptcha(this.captchaImage);
}

/// 教务系统服务（萍乡学院超星版）
class JwxtService {
  /// 教务系统基础 URL
  final String baseUrl;

  /// HTTP 客户端
  late final Dio _dio;

  /// Cookie 管理器
  final CookieJar _cookieJar = CookieJar();

  /// 是否已登录
  bool _isLoggedIn = false;
  bool get isLoggedIn => _isLoggedIn;

  /// 当前用户
  User? _currentUser;
  User? get currentUser => _currentUser;

  /// 当前学期（如 2026-2027-1，登录后从课表页解析）
  String? _currentSemester;

  /// 自动重登回调
  Future<bool> Function()? _autoReloginCallback;

  /// 设置自动重登回调
  void setAutoReloginCallback(Future<bool> Function()? callback) {
    _autoReloginCallback = callback;
  }

  /// RSA 公钥兜底 modulus（登录页解析失败时使用，1024 bit，e=65537）
  static final BigInt _fallbackModulus = BigInt.parse(
    'aaeebf8db78614a91aa035f20f1501f9b1de6c83a3e009b4cf66eed0a7c7ee37c2c8e74a900840fa3a26f46f'
    'd34a12b319ca715fd235d3132389d578c5c4b4e30b86f39dc37087d46bace6d20f1ce01b89dadf4f3590138e7a'
    '75c262bad2903108e42ec5fc4c9a173a238e34dc0685cfce73ced871abe05a41d3e2aa8ac353d5',
    radix: 16,
  );
  static final BigInt _exponent = BigInt.from(65537);

  JwxtService({required this.baseUrl}) {
    _dio = Dio(
      BaseOptions(
        baseUrl: baseUrl,
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 30),
        followRedirects: true,
        validateStatus: (status) => status != null && status < 500,
        headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0.0.0 Safari/537.36',
          'Accept':
              'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
          'Referer': '$baseUrl/admin/login',
        },
        responseType: ResponseType.plain,
      ),
    );
    _dio.interceptors.add(CookieManager(_cookieJar));
  }

  // ---------------------------------------------------------------- RSA

  /// 从登录页 HTML 解析 RSA 公钥 modulus，失败返回 null。
  /// 页面 JS 形如 publicKey = "MIGfMA0G..."（base64 DER，1024 bit，
  /// modulus 位于 DER 偏移 29 处共 128 字节）。
  BigInt? _parseModulus(String html) {
    final match = RegExp(
      r'publicKey\s*=\s*"([A-Za-z0-9+/=]+)"',
    ).firstMatch(html);
    if (match == null) return null;
    try {
      final der = base64Decode(match.group(1)!);
      if (der.length < 29 + 128) return null;
      var value = BigInt.zero;
      for (var i = 29; i < 29 + 128; i++) {
        value = (value << 8) | BigInt.from(der[i]);
      }
      return value;
    } catch (_) {
      return null;
    }
  }

  /// RSA PKCS#1 v1.5 加密，返回 base64。
  String _rsaEncrypt(String plain, BigInt modulus) {
    final data = utf8.encode(plain);
    const k = 128; // 1024 bit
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
    final cipher = message.modPow(_exponent, modulus);
    final hex = cipher.toRadixString(16).padLeft(k * 2, '0');
    final bytes = <int>[
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ];
    return base64Encode(bytes);
  }

  // -------------------------------------------------------------- 登录

  bool _looksLikeLoginPage(String body) {
    return body.contains('name="username"') && body.contains('jcaptchaCode');
  }

  String _extractErrorMessage(String html) {
    final patterns = [
      RegExp(r'(验证码[^<，。]{0,20})'),
      RegExp(r'(用户名或密码[^<，。]{0,20})'),
      RegExp(r'(密码[^<，。]{0,20}(错误|不正确))'),
      RegExp(r'(账号[^<，。]{0,20}(不存在|锁定|错误))'),
    ];
    for (final pattern in patterns) {
      final match = pattern.firstMatch(html);
      if (match != null) return match.group(1)!.trim();
    }
    // 兜底：剥掉标签后找含错误关键词的短句，方便定位服务器原话
    final text = html
        .replaceAll(RegExp(r'<script[\s\S]*?</script>'), ' ')
        .replaceAll(RegExp(r'<style[\s\S]*?</style>'), ' ')
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ');
    final fallback = RegExp(
      r'([^。；;]{0,30}(错误|失败|不正确|异常|锁定)[^。；;]{0,10})',
    ).firstMatch(text);
    if (fallback != null) {
      final msg = fallback.group(1)!.trim();
      if (msg.isNotEmpty && msg.length <= 40) return msg;
    }
    return '登录失败，请检查账号密码';
  }

  /// 执行登录。[captcha] 为空时不填验证码（萍乡教务首次登录不需要）。
  Future<LoginResult> login({
    required String username,
    required String password,
    required String captcha,
  }) async {
    // 学校 DNS/网络偶发缓慢，连接类错误自动重试几次
    for (var attempt = 1; attempt <= 3; attempt++) {
      try {
        return await _loginOnce(
          username: username,
          password: password,
          captcha: captcha,
        );
      } on DioException catch (e) {
        final retryable =
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.sendTimeout ||
            e.type == DioExceptionType.receiveTimeout;
        if (!retryable || attempt == 3) {
          return LoginFailure('网络连接教务系统超时，请检查网络后重试（可切换 Wi-Fi/流量）');
        }
        await Future<void>.delayed(Duration(seconds: attempt * 2));
      } catch (e) {
        return LoginFailure('登录失败：$e');
      }
    }
    return LoginFailure('网络连接教务系统超时，请检查网络后重试');
  }

  Future<LoginResult> _loginOnce({
    required String username,
    required String password,
    required String captcha,
  }) async {
    // 1. GET 登录页：拿 cookie + RSA 公钥
    final loginPage = await _dio.get<String>('/admin/login');
    final modulus = _parseModulus(loginPage.data ?? '') ?? _fallbackModulus;

    // 2. POST 登录表单（手动跟随重定向，确保跳转响应里的
    // Set-Cookie 被保存，否则后续请求会丢会话）
    final response = await _followRedirects(
      'POST',
      '/admin/login',
      data: {
        'username': username.trim(),
        'password': _rsaEncrypt(password.trim(), modulus),
        'vcode': '',
        'jcaptchaCode': captcha,
        'rememberMe': '',
      },
    );
    final body = response.data ?? '';
    final finalPath = response.realUri.path;

    if (finalPath.contains('/admin/login') || _looksLikeLoginPage(body)) {
      _isLoggedIn = false;
      return LoginFailure(_extractErrorMessage(body));
    }

    _isLoggedIn = true;
    _currentUser = User(studentId: username);
    // 顺带从课表页补姓名与当前学期（失败不影响登录）
    await _refreshUserFromSchedulePage();
    return LoginSuccess(_currentUser!);
  }

  /// 自动登录：先空验证码登录；若疑似需要验证码，用 OCR 识别重试；
  /// 仍失败则返回 [LoginNeedCaptcha] 让用户手动输入。
  Future<LoginResult> autoLogin({
    required String username,
    required String password,
    int maxRetry = 5,
    void Function(String message)? onProgress,
  }) async {
    onProgress?.call('正在登录萍乡学院教务系统...');
    final first = await login(
      username: username,
      password: password,
      captcha: '',
    );
    if (first is LoginSuccess) return first;
    if (first is LoginFailure && first.message.contains('网络')) {
      // 网络问题与验证码无关，直接返回
      return first;
    }
    // 其余失败（包括服务器要求验证码但提示不明确）都走验证码识别重试，
    // 识别不出来最后转手动输入。

    for (var attempt = 1; attempt <= maxRetry; attempt++) {
      onProgress?.call('正在识别验证码 ($attempt/$maxRetry)...');
      final image = await getCaptchaImage();
      if (image == null) continue;
      final captcha = await CaptchaOcr.recognize(image);
      if (captcha == null || captcha.isEmpty) continue;
      final result = await login(
        username: username,
        password: password,
        captcha: captcha,
      );
      if (result is LoginSuccess) return result;
      // 带验证码仍失败就继续换一张识别，最后转手动输入
    }

    final image = await getCaptchaImage();
    if (image != null) return LoginNeedCaptcha(image);
    return first;
  }

  /// 获取验证码图片
  Future<Uint8List?> getCaptchaImage() async {
    try {
      final response = await _dio.get<List<int>>(
        '/codegen/getCode',
        queryParameters: {'_': DateTime.now().millisecondsSinceEpoch},
        options: Options(responseType: ResponseType.bytes),
      );
      if (response.data == null) return null;
      return Uint8List.fromList(response.data!);
    } catch (_) {
      return null;
    }
  }

  /// 刷新验证码
  Future<Uint8List?> refreshCaptcha() => getCaptchaImage();

  /// 登出
  Future<void> logout() async {
    try {
      await _dio.get<String>('/admin/logout');
    } catch (_) {
      // 忽略登出错误
    } finally {
      clearSession();
    }
  }

  /// 清除会话（用于账号切换）
  void clearSession() {
    _isLoggedIn = false;
    _currentUser = null;
    _currentSemester = null;
    _cookieJar.deleteAll();
  }

  // ---------------------------------------------------------- 会话维护

  bool _isSessionExpired(Response response) {
    if (response.realUri.path.contains('/admin/login')) return true;
    final location = response.headers.value('location') ?? '';
    if (location.contains('/admin/login')) return true;
    final body = response.data?.toString() ?? '';
    return _looksLikeLoginPage(body);
  }

  /// 手动跟随重定向：Dio 自动重定向时跳转响应里的 Set-Cookie 会丢失，
  /// 教务系统的会话 Cookie 正是在登录跳转时下发的，必须逐跳保存。
  Future<Response<String>> _followRedirects(
    String method,
    String path, {
    Map<String, dynamic>? queryParameters,
    Map<String, dynamic>? data,
  }) async {
    var currentMethod = method;
    var currentPath = path;
    var currentQuery = queryParameters;
    var currentData = data;
    late Response<String> response;
    for (var hop = 0; hop <= 5; hop++) {
      final options = Options(
        followRedirects: false,
        validateStatus: (status) => status != null && status < 500,
        contentType: currentData != null
            ? Headers.formUrlEncodedContentType
            : null,
      );
      response = currentMethod == 'POST'
          ? await _dio.post<String>(
              currentPath,
              queryParameters: currentQuery,
              data: currentData,
              options: options,
            )
          : await _dio.get<String>(
              currentPath,
              queryParameters: currentQuery,
              options: options,
            );
      final status = response.statusCode ?? 0;
      final location = response.headers.value('location');
      if (![301, 302, 303, 307, 308].contains(status) || location == null) {
        return response;
      }
      if (location.contains('/admin/login')) {
        // 跳回登录页 = 会话过期，交给上层处理
        return response;
      }
      final uri = Uri.parse(location);
      currentPath = uri.path;
      currentQuery = uri.queryParameters.isEmpty ? null : uri.queryParameters;
      if (status == 303 ||
          ((status == 301 || status == 302) && currentMethod == 'POST')) {
        currentMethod = 'GET';
        currentData = null;
      }
    }
    return response;
  }

  Future<bool> _tryAutoRelogin() async {
    if (_autoReloginCallback == null) return false;
    _isLoggedIn = false;
    try {
      return await _autoReloginCallback!();
    } catch (_) {
      return false;
    }
  }

  /// GET 请求，会话过期时自动重登后重试一次。
  Future<Response<String>?> _getWithRelogin(
    String path, {
    Map<String, dynamic>? queryParameters,
  }) async {
    var response = await _followRedirects(
      'GET',
      path,
      queryParameters: queryParameters,
    );
    if (_isSessionExpired(response)) {
      if (!await _tryAutoRelogin()) return null;
      response = await _followRedirects(
        'GET',
        path,
        queryParameters: queryParameters,
      );
      if (_isSessionExpired(response)) return null;
    }
    return response;
  }

  /// POST 表单请求，会话过期时自动重登后重试一次。
  Future<Response<String>?> _postWithRelogin(
    String path, {
    Map<String, dynamic>? queryParameters,
    required Map<String, dynamic> data,
  }) async {
    Future<Response<String>> doPost() => _followRedirects(
      'POST',
      path,
      queryParameters: queryParameters,
      data: data,
    );
    var response = await doPost();
    if (_isSessionExpired(response)) {
      if (!await _tryAutoRelogin()) return null;
      response = await doPost();
      if (_isSessionExpired(response)) return null;
    }
    return response;
  }

  // -------------------------------------------------------------- 课表

  static String _stripHtml(String text) {
    return text
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll('&nbsp;', ' ')
        .trim();
  }

  /// 解析课表页隐藏域与姓名，返回 (xhid, xqdm, xnxq, 学期选项)。
  Future<({String xhid, String xqdm, String xnxq, List<String> semesters})?>
  _fetchSchedulePageMeta() async {
    final response = await _getWithRelogin(
      '/admin/xsd/pkgl/xskb/queryKbForXsd',
    );
    if (response == null) return null;
    final html = response.data ?? '';

    String? hidden(String id) =>
        RegExp('id="$id" value="([^"]+)"').firstMatch(html)?.group(1);
    final xhid = hidden('xhid');
    final xqdm = hidden('xqdm');
    final xnxq = hidden('xnxq');
    if (xhid == null || xqdm == null || xnxq == null) return null;

    // 页面文本含「2026-2027学年第1学期<姓名>的课表」
    final nameMatch = RegExp(r'学年第\d学期(.+?)的课表').firstMatch(_stripHtml(html));
    if (nameMatch != null && _currentUser != null) {
      _currentUser = _currentUser!.copyWith(name: nameMatch.group(1)!.trim());
    }
    _currentSemester = xnxq;

    final semesters =
        RegExp(
            r'<option[^>]*value="(\d{4}-\d{4}-[12])"',
          ).allMatches(html).map((m) => m.group(1)!).toSet().toList()
          ..sort((a, b) => b.compareTo(a));
    return (xhid: xhid, xqdm: xqdm, xnxq: xnxq, semesters: semesters);
  }

  Future<void> _refreshUserFromSchedulePage() async {
    try {
      await _fetchSchedulePageMeta();
    } catch (_) {
      // 补信息失败不影响登录
    }
  }

  List<int> _parseWeeks(Map<String, dynamic> row) {
    final zcstr = row['zcstr']?.toString() ?? '';
    if (zcstr.isNotEmpty) {
      return zcstr
          .split(',')
          .map((s) => int.tryParse(s.trim()))
          .whereType<int>()
          .toList()
        ..sort();
    }
    // 兜底解析 zc，如 "2-6,9-18"
    final weeks = <int>{};
    for (final part in (row['zc']?.toString() ?? '').split(',')) {
      final range = part.trim().split('-');
      if (range.length == 2) {
        final start = int.tryParse(range[0]);
        final end = int.tryParse(range[1]);
        if (start != null && end != null) {
          for (var w = start; w <= end; w++) {
            weeks.add(w);
          }
        }
      } else {
        final single = int.tryParse(part.trim());
        if (single != null) weeks.add(single);
      }
    }
    return weeks.toList()..sort();
  }

  /// 获取课程表。[xnxq] 为空则取当前学期。
  Future<Schedule?> getSchedule({String? xnxq}) async {
    if (!_isLoggedIn) return null;
    try {
      final meta = await _fetchSchedulePageMeta();
      if (meta == null) return null;
      final term = xnxq ?? meta.xnxq;

      final response = await _getWithRelogin(
        '/admin/xsd/pkgl/xskb/sdpkkbList',
        queryParameters: {
          'xnxq': term,
          'xhid': meta.xhid,
          'xqdm': meta.xqdm,
          'zdzc': '',
          'zxzc': '',
          'xskbxslx': 0,
        },
      );
      if (response == null) return null;
      final decoded = jsonDecode(response.data ?? '{}');
      final rows = (decoded['data'] as List<dynamic>? ?? [])
          .whereType<Map<String, dynamic>>()
          .toList();

      _deriveClassInfo(rows);

      // 每门课占连续两小节、每小节一行，按 课程+星期+周次+教师+教室 合并
      final grouped = <String, List<Map<String, dynamic>>>{};
      for (final row in rows) {
        final key = [
          _stripHtml(row['kcmc']?.toString() ?? ''),
          row['xingqi'],
          row['zc'],
          row['tmc'],
          row['croommc'],
        ].join('|');
        grouped.putIfAbsent(key, () => []).add(row);
      }

      final courses = <Course>[];
      var totalWeeks = 20;
      for (final group in grouped.values) {
        group.sort(
          (a, b) => (int.tryParse('${a['djc']}') ?? 0).compareTo(
            int.tryParse('${b['djc']}') ?? 0,
          ),
        );
        final first = group.first;
        final sections = group
            .map((r) => int.tryParse('${r['djc']}') ?? 1)
            .toList();
        final weeks = _parseWeeks(first);
        if (weeks.isNotEmpty && weeks.last > totalWeeks) {
          totalWeeks = weeks.last;
        }
        courses.add(
          Course(
            name: _stripHtml(first['kcmc']?.toString() ?? ''),
            teacher: first['tmc']?.toString(),
            location: first['croommc']?.toString(),
            weekday: int.tryParse('${first['xingqi']}') ?? 1,
            startSection: sections.reduce(min),
            endSection: sections.reduce(max),
            weekRange: '${first['zc'] ?? ''}周',
            weeks: weeks,
          ),
        );
      }
      courses.sort((a, b) {
        final byDay = a.weekday.compareTo(b.weekday);
        return byDay != 0 ? byDay : a.startSection.compareTo(b.startSection);
      });

      return Schedule(
        semester: term,
        currentWeek: await fetchCurrentWeek(),
        totalWeeks: totalWeeks,
        courses: courses,
      );
    } catch (e) {
      print('获取课表失败: $e');
      return null;
    }
  }

  /// 从教学班名称（如「无机非金属材料工程(电瓷方向)2401班」）提取
  /// 班级、专业、入学年份；学习层次按本科院校默认本科。
  /// 学校未开通学生基本信息页，这是教务数据里能拿到的最可靠来源。
  void _deriveClassInfo(List<Map<String, dynamic>> rows) {
    if (_currentUser == null || rows.isEmpty) return;
    final counts = <String, int>{};
    for (final row in rows) {
      final jxbmc = row['jxbmc']?.toString() ?? '';
      for (final part in jxbmc.split(',')) {
        final name = part.trim();
        if (name.endsWith('班') && name.length > 3) {
          counts[name] = (counts[name] ?? 0) + 1;
        }
      }
    }
    if (counts.isEmpty) return;
    final className = counts.entries
        .reduce((a, b) => a.value >= b.value ? a : b)
        .key;
    // 班级名尾部形如 2401班：前两位是入学年份后两位
    final codeMatch = RegExp(r'(\d{2})\d{2}班$').firstMatch(className);
    final enrollmentYear = codeMatch != null
        ? '${2000 + int.parse(codeMatch.group(1)!)}'
        : null;
    final major = className.replaceAll(RegExp(r'\d{4}班$'), '');
    _currentUser = _currentUser!.copyWith(
      className: className,
      major: major.isEmpty ? null : major,
      enrollmentYear: enrollmentYear,
      studyLevel: '本科',
    );
  }

  /// 获取可用学期列表（当前及以前学期，倒序）
  Future<List<String>> getAvailableSemesters() async {
    if (!_isLoggedIn) return [];
    try {
      final meta = await _fetchSchedulePageMeta();
      if (meta == null) return [];
      return meta.semesters.where((s) => s.compareTo(meta.xnxq) <= 0).toList();
    } catch (_) {
      return [];
    }
  }

  // -------------------------------------------------------------- 成绩

  /// 获取成绩。教务网页表单参数：startXnxq/endXnxq，
  /// "001" 表示入学以来/至今；分页参数为 page.pn/page.size
  /// （jqgrid prmNames 改名，page/rows 不生效）。
  /// [kksj] 指定学期时只返回该学期，为空返回入学以来全部学期。
  Future<List<SemesterGrades>?> getGrades({String? kksj}) async {
    if (!_isLoggedIn) return null;
    try {
      final rows = <Map<String, dynamic>>[];
      final seenIds = <String>{};
      for (var page = 1; page <= 20; page++) {
        final response = await _postWithRelogin(
          '/admin/xsd/xsdcjcx/xsdQueryXscjList',
          queryParameters: {'fxbz': 0, 'gridtype': 'jqgrid'},
          data: {
            'startXnxq': kksj ?? '001',
            'endXnxq': kksj ?? '001',
            'page.pn': page,
            'page.size': 50,
          },
        );
        if (response == null) return null;
        final decoded = jsonDecode(response.data ?? '{}');
        final results = (decoded['results'] as List<dynamic>? ?? [])
            .whereType<Map<String, dynamic>>()
            .toList();
        var added = 0;
        for (final row in results) {
          if (seenIds.add('${row['xnxq']}|${row['kcbh']}|${row['zhcj']}')) {
            rows.add(row);
            added++;
          }
        }
        if (added == 0) break;
        final totalPages = int.tryParse('${decoded['totalPages'] ?? 1}') ?? 1;
        if (page >= totalPages) break;
      }

      final byTerm = <String, List<Grade>>{};
      for (final row in rows) {
        final term = row['xnxq']?.toString() ?? '';
        if (kksj != null && term != kksj) continue;
        final rawName = row['kcmc']?.toString() ?? '';
        final codeMatch = RegExp(r'^\[(\d+)\]').firstMatch(rawName);
        byTerm
            .putIfAbsent(term, () => [])
            .add(
              Grade(
                courseName: rawName.replaceFirst(RegExp(r'^\[\d+\]'), ''),
                courseCode: row['kcbh']?.toString() ?? codeMatch?.group(1),
                score: row['zhcj']?.toString() ?? '',
                gpa: double.tryParse('${row['jd'] ?? ''}'),
                credit: double.tryParse('${row['xf'] ?? 0}') ?? 0,
                courseType: row['kcxz']?.toString(),
                examType: row['khfs']?.toString(),
                semester: term,
              ),
            );
      }

      final terms = byTerm.keys.toList()..sort((a, b) => b.compareTo(a));
      return [
        for (final term in terms)
          SemesterGrades(semester: term, grades: byTerm[term]!),
      ];
    } catch (e) {
      print('获取成绩失败: $e');
      return null;
    }
  }

  // -------------------------------------------------------------- 考试

  /// 获取考试安排。[xnxq] 为空则取当前学期。未排考时返回空列表。
  Future<List<Exam>> getExams({String? xnxq}) async {
    if (!_isLoggedIn) return [];
    try {
      var term = xnxq ?? _currentSemester;
      if (term == null) {
        final meta = await _fetchSchedulePageMeta();
        term = meta?.xnxq;
      }
      if (term == null) return [];
      final response = await _postWithRelogin(
        '/admin/xsd/kwglXsdKscx/ajaxXsksList',
        queryParameters: {'gridtype': 'jqgrid'},
        data: {'page.pn': 1, 'page.size': 50, 'xnxq': term},
      );
      if (response == null) return [];
      final decoded = jsonDecode(response.data ?? '{}');
      final rows = (decoded['results'] as List<dynamic>? ?? [])
          .whereType<Map<String, dynamic>>();
      return [
        for (final row in rows)
          Exam(
            examName: (row['ksmc'] ?? row['kspcmc'])?.toString(),
            courseName: _stripHtml(row['kcmc']?.toString() ?? ''),
            date: row['ksrq']?.toString(),
            time: row['kssj']?.toString(),
            location: (row['ksdd'] ?? row['jsmc'])?.toString(),
            seat: row['zwh']?.toString(),
          ),
      ];
    } catch (e) {
      print('获取考试安排失败: $e');
      return [];
    }
  }

  // ---------------------------------------------------------- 用户信息

  /// 获取用户信息（学号 + 课表页解析的姓名）
  Future<User?> getUserInfo() async {
    if (!_isLoggedIn) return null;
    if (_currentUser?.name == null) {
      await _refreshUserFromSchedulePage();
    }
    return _currentUser;
  }

  // -------------------------------------------------------------- 周次

  /// 获取当前周次：优先用户设置的开学日期，否则按日期估算。
  Future<int> fetchCurrentWeek() async {
    final userWeek = await _getUserDefinedCurrentWeek();
    if (userWeek > 0) return userWeek;
    return _estimateCurrentWeek();
  }

  /// 根据用户设置的开学日期计算当前周次
  Future<int> _getUserDefinedCurrentWeek() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final dateStr = prefs.getString('semester_start_date');
      if (dateStr == null) return 0;
      final startDate = DateTime.tryParse(dateStr);
      if (startDate == null) return 0;
      final difference = DateTime.now().difference(startDate).inDays;
      if (difference < 0) return 0;
      return ((difference ~/ 7) + 1).clamp(1, 25);
    } catch (_) {
      return 0;
    }
  }

  /// 根据日期估算当前周次（假设秋季 9 月 1 日、春季 2 月 26 日开学）
  int _estimateCurrentWeek() {
    final now = DateTime.now();
    final month = now.month;
    int startMonth;
    int startDay;
    if (month >= 9 || month == 1) {
      startMonth = 9;
      startDay = 1;
    } else if (month >= 2 && month <= 7) {
      startMonth = 2;
      startDay = 26;
    } else {
      return 1; // 8 月假期
    }
    final startYear = month == 1 ? now.year - 1 : now.year;
    final startDate = DateTime(startYear, startMonth, startDay);
    final difference = now.difference(startDate).inDays;
    if (difference < 0) return 1;
    return ((difference ~/ 7) + 1).clamp(1, 25);
  }

  /// 释放资源
  void dispose() {
    _dio.close();
  }
}
