/// 图书馆（我去图书馆）登录保活续期。
///
/// 登录凭证约 2 小时过期。开启后（默认开），App 存活期间每隔约
/// 5 分钟发一次轻量请求（查我的预约 index）；响应 Set-Cookie 若下发
/// 新的 Authorization/SERVERID 就更新保存并刷新过期时间、重排过期
/// 前 10 分钟提醒。服务器是否真的续期以设置页「上次保活」记录为准。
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
  Future<void> ping({bool force = false}) async {
    if (_running) return;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_enabledKey) ?? true)) return;
    final int intervalMin = prefs.getInt(_intervalKey) ?? 5;
    if (!force) {
      final String? lastAtRaw = prefs.getString(_lastAtKey);
      final DateTime? lastAt =
          lastAtRaw == null ? null : DateTime.tryParse(lastAtRaw);
      if (lastAt != null &&
          DateTime.now().difference(lastAt) <
              Duration(minutes: intervalMin)) {
        return;
      }
    }
    final LibrarySession? session = await _service.loadSession();
    if (session == null || session.isExpired) return;

    _running = true;
    final DateTime? expiryBefore =
        session.expiresAt ?? TraceIntService.parseJwtExpiry(session.cookie);
    String? updatedCookie;
    try {
      await _service.fetchIndex(
        session.cookie,
        onCookieUpdated: (String newCookie) => updatedCookie = newCookie,
      );
      final DateTime now = DateTime.now();
      String result;
      if (updatedCookie != null && updatedCookie != session.cookie) {
        final DateTime? expiryAfter =
            TraceIntService.parseJwtExpiry(updatedCookie!);
        final LibrarySession updated = session.copyWith(
          cookie: updatedCookie,
          expiresAt: expiryAfter ?? session.expiresAt,
        );
        await _service.saveSession(updated);
        if (expiryAfter != null &&
            expiryBefore != null &&
            expiryAfter.isAfter(expiryBefore)) {
          result =
              '凭证已续期：过期时间 ${_fmt(expiryBefore)} → ${_fmt(expiryAfter)}';
          try {
            await NotificationService()
                .scheduleLibraryCookieExpiryReminder(expiryAfter);
          } catch (_) {
            // 提醒重排失败不影响保活本身。
          }
        } else {
          result = '服务器刷新了 Cookie，过期时间未延后'
              '（仍为 ${expiryAfter == null ? '未知' : _fmt(expiryAfter)}）';
        }
      } else {
        result = '请求成功，服务器未下发新凭证，过期时间未延后'
            '（${expiryBefore == null ? '未知' : _fmt(expiryBefore)}）';
      }
      await prefs.setString(_lastAtKey, now.toIso8601String());
      await prefs.setString(_lastResultKey, result);
    } catch (e) {
      await prefs.setString(_lastAtKey, DateTime.now().toIso8601String());
      await prefs.setString(_lastResultKey, '保活请求失败：$e');
    } finally {
      _running = false;
    }
  }

  String _fmt(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.month}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}
