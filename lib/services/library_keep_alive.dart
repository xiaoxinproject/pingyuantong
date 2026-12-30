/// 图书馆（我去图书馆）登录保活续期。
///
/// 登录凭证约 2 小时过期。真机实测（2026-12-30）：周期请求只会让
/// 服务器刷新 SERVERID，鉴权 JWT 不重发、exp 不延后，即保活不能
/// 延长过期时间（与 IGoLibrary 只有到期提醒、无续期机制一致）。
/// 保留周期请求跟随 SERVERID 并监测 exp 是否变化；手动「立即保活」
/// 额外探测预约网页/授权页两条路径。过期靠提前 10 分钟提醒 +
/// 快速重登（扫码复制链接、剪贴板自动识别）。
///
/// 后台说明：现有工程无前台服务/WorkManager 周期任务，App 被系统
/// 杀死后保活停止；回到前台时若距上次保活超过间隔会立即补一次。
/// 过期前 10 分钟本地通知兜底，点通知直达设置页快速重登。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'notification_service.dart';
import 'traceint_service.dart';

class LibraryKeepAlive with WidgetsBindingObserver {
  LibraryKeepAlive._();
  static final LibraryKeepAlive instance = LibraryKeepAlive._();

  static const String _enabledKey = 'library_keep_alive_enabled';
  static const String _intervalKey = 'library_keep_alive_interval_min';
  static const String _lastAtKey = 'library_keep_alive_last_at';
  static const String _lastResultKey = 'library_keep_alive_last_result';

  final TraceIntService _service = TraceIntService();
  Timer? _timer;
  bool _running = false;
  DateTime? _runningSince;
  bool _started = false;

  /// 设置页展示用：上次保活时间与结果文案。
  Future<({DateTime? lastAt, String? result, bool enabled, int intervalMin})>
  status() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? lastAtRaw = prefs.getString(_lastAtKey);
    return (
      lastAt: lastAtRaw == null ? null : DateTime.tryParse(lastAtRaw),
      result: prefs.getString(_lastResultKey),
      enabled: prefs.getBool(_enabledKey) ?? true,
      intervalMin: prefs.getInt(_intervalKey) ?? 5,
    );
  }

  Future<void> setEnabled(bool enabled) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, enabled);
    if (enabled) {
      await _restartTimer();
      unawaited(ping(force: true));
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> setIntervalMinutes(int minutes) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_intervalKey, minutes);
    await _restartTimer();
  }

  /// App 启动时调用一次。
  Future<void> start() async {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    await _restartTimer();
    // 启动后不久补一次（距上次超过间隔才发，避免频繁请求）。
    unawaited(ping());
  }

  Future<void> _restartTimer() async {
    _timer?.cancel();
    _timer = null;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_enabledKey) ?? true)) return;
    final int minutes = prefs.getInt(_intervalKey) ?? 5;
    _timer = Timer.periodic(
      Duration(minutes: minutes),
      (_) => unawaited(ping(force: true)),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 回前台：距上次保活超过间隔就立即补一次。
      unawaited(ping());
    }
  }

  /// 执行一次保活。非 force 时，距上次保活不足间隔则跳过。
  /// 返回结果文案（手动点击时 UI 直接展示）；任何提前返回都给出
  /// 明确原因并记录，不再静默无反馈。手动保活不受保活开关限制。
  Future<String> ping({bool force = false, bool manual = false}) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    Future<String> finish(String result, {bool record = true}) async {
      if (record) {
        await prefs.setString(_lastAtKey, DateTime.now().toIso8601String());
        await prefs.setString(_lastResultKey, result);
      }
      return result;
    }

    if (_running) {
      final DateTime? since = _runningSince;
      if (since != null &&
          DateTime.now().difference(since) > const Duration(seconds: 90)) {
        // 上一次疑似挂死，复位后继续本次。
        _running = false;
        _runningSince = null;
      } else {
        return finish('已有一次保活正在执行，请稍候再点', record: manual);
      }
    }
    if (!manual && !(prefs.getBool(_enabledKey) ?? true)) {
      return '保活开关已关闭';
    }
    final int intervalMin = prefs.getInt(_intervalKey) ?? 5;
    if (!force) {
      final String? lastAtRaw = prefs.getString(_lastAtKey);
      final DateTime? lastAt = lastAtRaw == null
          ? null
          : DateTime.tryParse(lastAtRaw);
      if (lastAt != null &&
          DateTime.now().difference(lastAt) < Duration(minutes: intervalMin)) {
        return '距上次保活不足 $intervalMin 分钟，已跳过';
      }
    }
    final LibrarySession? session = await _service.loadSession();
    if (session == null) {
      return finish('尚未登录图书馆，无法保活，请先扫码登录', record: manual);
    }
    if (session.isExpired) {
      return finish('登录凭证已过期，无法保活，请重新扫码登录', record: manual);
    }

    _running = true;
    _runningSince = DateTime.now();
    final DateTime? expiryBefore =
        session.expiresAt ?? TraceIntService.parseJwtExpiry(session.cookie);
    String? updatedCookie;
    try {
      await _service
          .fetchIndex(
            session.cookie,
            onCookieUpdated: (String newCookie) => updatedCookie = newCookie,
          )
          .timeout(const Duration(seconds: 20));
      String result;
      bool extended = false;
      String currentCookie = session.cookie;
      if (updatedCookie != null && updatedCookie != session.cookie) {
        final DateTime? expiryAfter = TraceIntService.parseJwtExpiry(
          updatedCookie!,
        );
        final bool jwtChanged =
            TraceIntService.cookieValue(updatedCookie!, 'Authorization') !=
            TraceIntService.cookieValue(session.cookie, 'Authorization');
        final bool serverIdChanged =
            TraceIntService.cookieValue(updatedCookie!, 'SERVERID') !=
            TraceIntService.cookieValue(session.cookie, 'SERVERID');
        currentCookie = updatedCookie!;
        await _service.saveSession(
          session.copyWith(
            cookie: updatedCookie,
            expiresAt: expiryAfter ?? session.expiresAt,
          ),
        );
        if (expiryAfter != null &&
            expiryBefore != null &&
            expiryAfter.isAfter(expiryBefore)) {
          extended = true;
          result = '凭证已续期：过期时间 ${_fmt(expiryBefore)} → ${_fmt(expiryAfter)}';
        } else if (!jwtChanged && serverIdChanged) {
          result =
              '仅 SERVERID 被刷新，鉴权 JWT 未重发，'
              '过期时间未延后（仍为 ${expiryBefore == null ? '未知' : _fmt(expiryBefore)}）';
        } else if (jwtChanged) {
          result =
              'JWT 已重发但 exp 未延后'
              '（仍为 ${expiryAfter == null ? '未知' : _fmt(expiryAfter)}）';
        } else {
          result =
              'Cookie 有变化，过期时间未延后'
              '（仍为 ${expiryBefore == null ? '未知' : _fmt(expiryBefore)}）';
        }
      } else {
        result =
            '请求成功，服务器未下发新凭证，过期时间未延后'
            '（${expiryBefore == null ? '未知' : _fmt(expiryBefore)}）';
      }
      // 手动保活且未续期：再探测预约网页/授权页两条路径。
      if (manual && !extended) {
        try {
          final probes = await _service
              .probeRenewal(currentCookie)
              .timeout(const Duration(seconds: 30));
          for (final probe in probes) {
            result += '\n· ${probe.label}：${probe.verdict}';
            if (probe.renewedCookie != null) {
              extended = true;
              final DateTime? expiryAfter = TraceIntService.parseJwtExpiry(
                probe.renewedCookie!,
              );
              final LibrarySession? latest = await _service.loadSession();
              if (latest != null) {
                await _service.saveSession(
                  latest.copyWith(
                    cookie: probe.renewedCookie,
                    expiresAt: expiryAfter ?? latest.expiresAt,
                  ),
                );
              }
            }
          }
        } catch (e) {
          result += '\n· 续期探测失败：$e';
        }
        if (!extended) {
          result +=
              '\n结论：服务器 JWT 过期时间固定，保活不能续期，'
              '到期前请重新扫码登录。';
        }
      }
      if (extended) {
        final LibrarySession? latest = await _service.loadSession();
        final DateTime? expiryAfter = latest?.expiresAt;
        if (expiryAfter != null) {
          try {
            await NotificationService().scheduleLibraryCookieExpiryReminder(
              expiryAfter,
            );
          } catch (_) {
            // 提醒重排失败不影响保活本身。
          }
        }
      }
      return await finish(result);
    } catch (e) {
      return await finish('保活请求失败：$e');
    } finally {
      _running = false;
      _runningSince = null;
    }
  }

  String _fmt(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.month}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}
