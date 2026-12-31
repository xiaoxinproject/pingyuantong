/// 图书馆选座（我去图书馆）页面。
///
/// 入口在首页天气卡片下方；登录配置在设置页（个人页「图书馆选座」）。
/// 场馆列表（限定区域滑动）→ 二级座位图选座、常用座位一键预约、
/// 我的预约按状态操作（未签到取消/蓝牙/二维码签到，已签到暂留/退座）。
/// 协议参考 EJianZQ/IGoLibrary（MIT），见 traceint_service.dart。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:pointycastle/export.dart'
    show PKCS1Encoding, PublicKeyParameter, RSAEngine, RSAPublicKey;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../services/library_keep_alive.dart';
import '../services/notification_service.dart';
import '../services/traceint_service.dart';
import '../services/traceint_web_executor.dart';

String _formatDateTime(DateTime time) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} '
      '${two(time.hour)}:${two(time.minute)}';
}

String _expiryText(LibrarySession session) {
  final DateTime? expiresAt = session.expiresAt;
  if (expiresAt == null) return '过期时间未知';
  if (session.isExpired) return '已过期（${_formatDateTime(expiresAt)}）';
  final Duration remain = expiresAt.difference(DateTime.now());
  final String remainText = remain.inHours >= 1
      ? '还剩 ${remain.inHours} 小时 ${remain.inMinutes % 60} 分钟'
      : '还剩 ${remain.inMinutes} 分钟';
  return '${_formatDateTime(expiresAt)} 过期，$remainText';
}

/// 首页天气下方图书馆选座卡片。
class LibraryHomeCard extends StatefulWidget {
  const LibraryHomeCard({super.key});

  @override
  State<LibraryHomeCard> createState() => _LibraryHomeCardState();
}

/// 带验证码重试执行操作：先空验证码试，服务器要求验证码时
/// 弹出验证码图片+输入框（手动输入，不自动识别），输入后带
/// captcha/captchaCode 重试；验证码错误可刷新重输。
Future<T> _runWithCaptcha<T>({
  required BuildContext context,
  required TraceIntService service,
  required LibrarySession session,
  required void Function(String newCookie) onCookieUpdated,
  required Future<T> Function(String captcha, String captchaCode) action,
}) async {
  try {
    return await action('', '');
  } on TraceIntException catch (e) {
    if (!e.needsCaptcha) rethrow;
  }
  while (true) {
    if (!context.mounted) {
      throw const TraceIntException('已取消验证码输入');
    }
    final ({String input, String code})? entered =
        await showDialog<({String input, String code})>(
          context: context,
          barrierDismissible: false,
          builder: (BuildContext context) => _CaptchaDialog(
            service: service,
            session: session,
            onCookieUpdated: onCookieUpdated,
          ),
        );
    if (entered == null) {
      throw const TraceIntException('已取消验证码输入');
    }
    try {
      return await action(entered.input, entered.code);
    } on TraceIntException catch (e) {
      if (!e.needsCaptcha) rethrow;
      // 验证码错误/过期：循环重新弹框刷新图片重输
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }
}

class _CaptchaDialog extends StatefulWidget {
  final TraceIntService service;
  final LibrarySession session;
  final void Function(String newCookie) onCookieUpdated;

  const _CaptchaDialog({
    required this.service,
    required this.session,
    required this.onCookieUpdated,
  });

  @override
  State<_CaptchaDialog> createState() => _CaptchaDialogState();
}

class _CaptchaDialogState extends State<_CaptchaDialog> {
  final TextEditingController _controller = TextEditingController();
  Uint8List? _image;
  String _code = '';
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ({String code, Uint8List image}) captcha = await widget.service
          .fetchCaptcha(
            widget.session.cookie,
            onCookieUpdated: widget.onCookieUpdated,
          );
      if (!mounted) return;
      setState(() {
        _code = captcha.code;
        _image = captcha.image;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('请输入验证码'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (_loading)
            const SizedBox(
              height: 64,
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            )
          else if (_image != null)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Image.memory(_image!, height: 56, fit: BoxFit.contain),
                IconButton(
                  icon: const Icon(Icons.refresh),
                  tooltip: '换一张',
                  onPressed: _fetch,
                ),
              ],
            ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: '验证码',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _loading || _image == null ? null : _submit,
          child: const Text('确定'),
        ),
      ],
    );
  }

  void _submit() {
    final String input = _controller.text.trim();
    if (input.isEmpty) return;
    Navigator.pop(context, (input: input, code: _code));
  }
}

/// 暂离时长文案：60 分钟=1 小时，30 分钟=半小时。
String _holdDurationText(int minutes) {
  if (minutes >= 60) return '1 小时（$minutes 分钟）';
  if (minutes == 30) return '半小时（30 分钟）';
  return '$minutes 分钟';
}

class _LibraryHomeCardState extends State<LibraryHomeCard> {
  final TraceIntService _service = TraceIntService();
  LibrarySession? _session;
  TraceIntReservation? _reservation;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final LibrarySession? session = await _service.loadSession();
    if (!mounted) return;
    setState(() {
      _session = session;
      _loading = session != null && !session.isExpired;
      _error = null;
      _reservation = null;
    });
    if (session == null || session.isExpired) return;
    try {
      final TraceIntIndex index = await _service.fetchIndex(
        session.cookie,
        onCookieUpdated: (String newCookie) {
          _service.saveSession(session.copyWith(cookie: newCookie));
        },
      );
      if (!mounted) return;
      setState(() {
        _reservation = index.reservation;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _open() async {
    final LibrarySession? session = _session;
    if (session == null || session.isExpired) {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (BuildContext context) => const LibrarySettingsScreen(),
        ),
      );
    } else {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (BuildContext context) => const LibrarySeatScreen(),
        ),
      );
    }
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final LibrarySession? session = _session;
    final TraceIntReservation? reservation = _reservation;

    String subtitle;
    if (session == null) {
      subtitle = '未登录，点此去设置页配置';
    } else if (session.isExpired) {
      subtitle = '登录已过期，点此重新扫码登录';
    } else if (_loading) {
      subtitle = '正在查询预约状态…';
    } else if (_error != null) {
      subtitle = '查询失败：$_error';
    } else if (reservation != null) {
      subtitle =
          '已预约 ${reservation.displayLib} ${reservation.seatName} 号座位'
          '${reservation.expDateStr != null ? '，到期 ${reservation.expDateStr}' : ''}';
    } else {
      subtitle = '暂无预约，点此选座';
    }

    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      child: ListTile(
        leading: Icon(Icons.event_seat_outlined, color: colorScheme.primary),
        title: const Text('图书馆选座'),
        subtitle: Text(
          subtitle,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: _open,
      ),
    );
  }
}

/// 图书馆选座一级页：我的预约（按状态显示操作）、常用座位、
/// 场馆列表（限定高度区域内上下滑动，点击进入二级座位图页）。
class LibrarySeatScreen extends StatefulWidget {
  const LibrarySeatScreen({super.key});

  @override
  State<LibrarySeatScreen> createState() => _LibrarySeatScreenState();
}

class _LibrarySeatScreenState extends State<LibrarySeatScreen>
    with WidgetsBindingObserver {
  final TraceIntService _service = TraceIntService();
  LibrarySession? _session;
  List<TraceIntLib> _libs = const <TraceIntLib>[];
  TraceIntReservation? _reservation;
  List<TraceIntOftenSeat> _oftenSeats = const <TraceIntOftenSeat>[];
  String? _signedMark;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  /// 本地暂离标记：暂留成功后立即置位，按钮马上变「回座签到」，
  /// 不等服务器 hold_date 刷新（此前只靠 holdDateTs 判断，
  /// 服务器未及时回填时按钮不变）。
  String? _localHoldMark;
  int? _localHoldUntilTs;

  Timer? _pollTimer;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    // 页面停留期间 20 秒轻量轮询预约状态：微信端回座/退座后
    // App 端自动同步。凭证过期/页面离开时停止。
    _pollTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      final LibrarySession? session = _session;
      if (!mounted || session == null || session.isExpired || _busy) return;
      _refreshReservation();
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // App 回到前台自动刷新：微信里回座后切回萍苑通即同步。
    if (state == AppLifecycleState.resumed) {
      final LibrarySession? session = _session;
      if (session != null && !session.isExpired) {
        _refreshReservation();
      }
    }
  }

  bool _isHolding(TraceIntReservation r) {
    if (r.isHolding) return true;
    final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return _localHoldMark == _markOf(r) &&
        _localHoldUntilTs != null &&
        _localHoldUntilTs! > now;
  }

  int? _holdUntilTs(TraceIntReservation r) {
    if (r.holdDateTs != null && r.holdDateTs! > 0) return r.holdDateTs;
    if (_localHoldMark == _markOf(r)) return _localHoldUntilTs;
    return null;
  }

  void _onCookieUpdated(String newCookie) {
    final LibrarySession? session = _session;
    if (session == null) return;
    final LibrarySession updated = session.copyWith(cookie: newCookie);
    _session = updated;
    _service.saveSession(updated);
  }

  String _markOf(TraceIntReservation r) => '${r.libId}|${r.seatKey}|${r.date}';

  bool get _signedIn {
    final TraceIntReservation? r = _reservation;
    if (r == null || _isHolding(r)) return false;
    return r.looksSignedIn || _signedMark == _markOf(r);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final LibrarySession? session = await _service.loadSession();
    if (!mounted) return;
    if (session == null || session.isExpired) {
      setState(() {
        _session = session;
        _loading = false;
      });
      return;
    }
    _session = session;
    try {
      final List<TraceIntLib> libs = await _service.fetchLibraries(
        session.cookie,
        onCookieUpdated: _onCookieUpdated,
      );
      TraceIntIndex? index;
      try {
        index = await _service.fetchIndex(
          _session!.cookie,
          onCookieUpdated: _onCookieUpdated,
        );
      } catch (_) {
        index = null;
      }
      final List<TraceIntOftenSeat> local = await _service
          .loadLocalOftenSeats();
      final String? signedMark = await _service.loadSignedMark();
      // 常用座位以服务器为准（oftenseat.list），本地仅缓存：
      // 微信端增删后 App 同步，App 删除调 set 后微信同步。
      // index 拉取失败时才用本地缓存兜底。
      final List<TraceIntOftenSeat> merged;
      if (index != null) {
        merged = <TraceIntOftenSeat>[];
        for (final TraceIntOftenSeat srv in index.oftenSeats) {
          String libName = '';
          String seatName = srv.info ?? '';
          for (final TraceIntLib lib in libs) {
            if (lib.libId == srv.libId) libName = lib.displayName;
          }
          for (final TraceIntOftenSeat m in local) {
            if (m.libId == srv.libId && m.seatKey == srv.seatKey) {
              if (libName.isEmpty) libName = m.libName;
              if (seatName.isEmpty) seatName = m.seatName;
            }
          }
          merged.add(
            TraceIntOftenSeat(
              id: srv.id,
              libId: srv.libId,
              libName: libName,
              seatKey: srv.seatKey,
              seatName: seatName,
              info: srv.info,
              status: srv.status,
            ),
          );
        }
        await _service.saveLocalOftenSeats(merged);
      } else {
        merged = local;
      }
      if (!mounted) return;
      setState(() {
        _libs = libs;
        _reservation = index?.reservation;
        _oftenSeats = merged;
        _signedMark = signedMark;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _refreshReservation() async {
    final LibrarySession? session = _session;
    if (session == null || session.isExpired || _refreshing) return;
    _refreshing = true;
    try {
      final TraceIntIndex index = await _service.fetchIndex(
        session.cookie,
        onCookieUpdated: _onCookieUpdated,
      );
      if (!mounted) return;
      setState(() {
        _reservation = index.reservation;
        // 服务器已显示不在暂离（微信回座/暂离过期）：清本地标记，
        // 按钮恢复暂留/退座。服务器 hold_date 未回填时保留本地
        // 标记，避免刚暂留成功又被刷新冲掉。
        final TraceIntReservation? r = index.reservation;
        if (r == null) {
          _localHoldMark = null;
          _localHoldUntilTs = null;
        } else if (!r.isHolding && r.holdDateTs != null && r.holdDateTs! > 0) {
          _localHoldMark = null;
          _localHoldUntilTs = null;
        }
      });
      if (index.reservation == null) {
        await _service.clearSignedMark();
        if (mounted) setState(() => _signedMark = null);
      }
    } catch (_) {
      // 刷新失败保留旧状态。
    } finally {
      _refreshing = false;
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  void _showError(Object error) {
    if (!mounted) return;
    final bool authDenied = error is TraceIntException && error.authDenied;
    final bool riskBlocked = error is TraceIntException && error.riskBlocked;
    final LibrarySession? session = _session;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(error.toString()),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 8),
        action: authDenied
            ? SnackBarAction(
                label: '重新登录',
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (BuildContext context) =>
                          const LibrarySettingsScreen(),
                    ),
                  );
                  if (mounted) _load();
                },
              )
            : (riskBlocked && session != null)
            ? SnackBarAction(
                label: '官方页',
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (BuildContext context) =>
                          TraceIntOfficialPage(cookie: session.cookie),
                    ),
                  );
                },
              )
            : null,
      ),
    );
  }

  Future<bool> _confirm(String title, String content, String okText) async {
    final bool? result = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('再想想'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(okText),
          ),
        ],
      ),
    );
    return result == true && mounted;
  }

  // ------------------------------------------------------------ 预约操作

  Future<void> _cancel() async {
    final LibrarySession? session = _session;
    final TraceIntReservation? r = _reservation;
    if (session == null || r == null || _busy) return;
    if (!await _confirm(
      '取消预约',
      '确定取消 ${r.displayLib} ${r.seatName} 号座位的预约吗？',
      '取消预约',
    )) {
      return;
    }
    setState(() => _busy = true);
    try {
      final String? message = await _service.cancelReservation(
        session.cookie,
        onCookieUpdated: _onCookieUpdated,
      );
      _snack(message ?? '取消预约成功');
      await _refreshReservation();
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _hold() async {
    final LibrarySession? session = _session;
    final TraceIntReservation? r = _reservation;
    if (session == null || r == null || _busy) return;
    // 暂离时长由场馆规则 lib_hold_ttl 决定：GraphQL 内省确认
    // reserveHold 无任何参数，客户端无法传 60/30 分钟。
    // 目标 1 小时；规则不足 1 小时（如 30 分钟）自动按规则
    // 时长暂离，并把最终生效时长显示给用户。
    int? ruleMinutes;
    if (r.libId != null) {
      try {
        final TraceIntRule rule = await _service.fetchRule(
          session.cookie,
          r.libId!,
          onCookieUpdated: _onCookieUpdated,
        );
        ruleMinutes = int.tryParse(rule.holdTtlMinutes ?? '');
      } catch (_) {
        // 规则拉取失败不挡暂离，时长以服务器实际返回为准。
      }
    }
    final String durationHint = ruleMinutes == null
        ? '暂离保留时长以场馆规则为准（目标 1 小时，'
              '不支持时自动按半小时/规则时长）'
        : ruleMinutes >= 60
        ? '暂离保留 ${_holdDurationText(ruleMinutes)}'
        : '本场馆暂离上限 ${_holdDurationText(ruleMinutes)}，'
              '不足 1 小时，将自动按该时长暂离';
    if (!mounted) return;
    if (!await _confirm(
      '暂留座位',
      '确定暂离 ${r.displayLib} ${r.seatName} 号座位吗？'
          '$durationHint，请在保留时间内回来，超时座位会被释放。',
      '暂留座位',
    )) {
      return;
    }
    setState(() => _busy = true);
    try {
      final int? result = await _service.holdSeat(
        session.cookie,
        onCookieUpdated: _onCookieUpdated,
      );
      // 本地立即切暂离中：按钮马上变「回座签到」，不等服务器回填
      final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (mounted) {
        setState(() {
          _localHoldMark = _markOf(r);
          _localHoldUntilTs = nowSec + (ruleMinutes ?? 30) * 60;
        });
      }
      await _refreshReservation();
      // 最终生效时长：优先按服务器暂离截止时间反推，
      // 其次规则时长，再次服务器返回数值。
      final int? holdTs = _reservation?.holdDateTs;
      final int? remainMinutes = (holdTs != null && holdTs > 0)
          ? ((holdTs - DateTime.now().millisecondsSinceEpoch ~/ 1000) / 60)
                .ceil()
          : null;
      final int? effective = (remainMinutes != null && remainMinutes > 0)
          ? remainMinutes
          : (ruleMinutes ?? result);
      _snack(
        effective != null
            ? '已暂留座位，暂离保留 ${_holdDurationText(effective)}'
                  '${holdTs != null && holdTs > 0 ? '（至 ${_tsText(holdTs)}）' : ''}'
            : '已暂留座位',
      );
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _holdCancel() async {
    final LibrarySession? session = _session;
    if (session == null || _busy) return;
    setState(() => _busy = true);
    try {
      await _service.holdCancel(
        session.cookie,
        onCookieUpdated: _onCookieUpdated,
      );
      if (mounted) {
        setState(() {
          _localHoldMark = null;
          _localHoldUntilTs = null;
        });
      }
      final TraceIntReservation? r = _reservation;
      if (r != null) {
        final String mark = _markOf(r);
        await _service.markSignedIn(mark);
        if (mounted) setState(() => _signedMark = mark);
      }
      _snack('回座签到成功，继续使用座位');
      await _refreshReservation();
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _release() async {
    final LibrarySession? session = _session;
    final TraceIntReservation? r = _reservation;
    if (session == null || r == null || _busy || r.libId == null) return;
    if (!await _confirm(
      '退座',
      '确定退座并释放 ${r.displayLib} ${r.seatName} 号座位吗？',
      '退座',
    )) {
      return;
    }
    setState(() => _busy = true);
    try {
      final int? result = await _runWithCaptcha<int?>(
        context: context,
        service: _service,
        session: session,
        onCookieUpdated: _onCookieUpdated,
        action: (String captcha, String captchaCode) => _service.releaseSeat(
          session.cookie,
          r.libId!,
          r.seatName,
          captcha: captcha,
          captchaCode: captchaCode,
          onCookieUpdated: _onCookieUpdated,
        ),
      );
      _snack(result != null ? '退座成功（服务器返回：$result）' : '退座成功');
      await _refreshReservation();
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ------------------------------------------------------------ 签到

  Future<void> _afterSignIn(String how) async {
    final TraceIntReservation? r = _reservation;
    if (r != null) {
      final String mark = _markOf(r);
      await _service.markSignedIn(mark);
      if (mounted) setState(() => _signedMark = mark);
    }
    _snack('$how签到成功');
    await _refreshReservation();
  }

  Future<void> _qrSign() async {
    final LibrarySession? session = _session;
    if (session == null || _busy) return;
    final String? qrData = await Navigator.push<String>(
      context,
      MaterialPageRoute<String>(
        builder: (BuildContext context) => const _LibraryQrScanScreen(),
      ),
    );
    if (qrData == null || qrData.isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      final String result = await _service.offlineScan(
        session.cookie,
        qrData,
        onCookieUpdated: _onCookieUpdated,
      );
      _snack('服务器返回：$result');
      await _afterSignIn('二维码');
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _blueSign() async {
    final LibrarySession? session = _session;
    if (session == null || _busy) return;
    setState(() => _busy = true);
    try {
      // 权限：蓝牙扫描/连接 + 定位（Android 扫描信标需要）。
      final Map<Permission, PermissionStatus> statuses = await <Permission>[
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.locationWhenInUse,
      ].request();
      final bool denied = statuses.values.any(
        (PermissionStatus s) => s.isDenied || s.isPermanentlyDenied,
      );
      if (denied) {
        throw const TraceIntException(
          '蓝牙/定位权限未授予，请在系统设置中允许后重试（现场签到需要扫描图书馆蓝牙信标）',
        );
      }
      if (!await FlutterBluePlus.isSupported) {
        throw const TraceIntException('本机不支持蓝牙');
      }
      final BluetoothAdapterState adapter = await FlutterBluePlus
          .adapterState
          .first
          .timeout(
            const Duration(seconds: 5),
            onTimeout: () => BluetoothAdapterState.unknown,
          );
      if (adapter != BluetoothAdapterState.on) {
        throw const TraceIntException('蓝牙未开启，请打开蓝牙后重试');
      }

      // 服务器下发的允许 UUID（拿不到就不过滤，扫到 iBeacon 就试）。
      List<String> allowed = <String>[];
      try {
        allowed = await _service.fetchBlueDevices(
          session.cookie,
          onCookieUpdated: _onCookieUpdated,
        );
      } catch (_) {
        allowed = <String>[];
      }

      if (!mounted) return;
      // 扫描对话框（可取消）。
      final _Beacon? beacon = await showDialog<_Beacon>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) =>
            _BeaconScanDialog(allowedUuids: allowed),
      );
      if (beacon == null) {
        _snack('未扫描到图书馆蓝牙信标，请确认已到馆、靠近座位区域后重试');
        return;
      }
      final String devices = base64Encode(
        utf8.encode(
          jsonEncode(<List<Object>>[
            <Object>[beacon.uuid.toUpperCase(), beacon.major, beacon.minor],
          ]),
        ),
      );
      String? serverTime;
      try {
        serverTime = await _service.fetchServerTime(
          _session!.cookie,
          onCookieUpdated: _onCookieUpdated,
        );
      } catch (_) {
        serverTime = null;
      }
      final String timestamp = (serverTime != null && serverTime.isNotEmpty)
          ? serverTime
          : '${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
      final String pass = _encryptSignPass(timestamp);
      final String channel = await _service.blueSign(
        _session!.cookie,
        devices,
        pass,
        onCookieUpdated: _onCookieUpdated,
      );
      _snack('信标 ${beacon.uuid}（$channel）');
      await _afterSignIn('蓝牙');
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// pass = 服务器时间戳经官方 RSA-2048 公钥 PKCS#1 v1.5 加密后 Base64
  /// （公钥取自 IGoLibrary，MIT；原为官方小程序前端硬编码公钥）。
  String _encryptSignPass(String timestamp) {
    final BigInt modulus = BigInt.parse(
      'd1d9a6916e313daf878414f269ad1d8006f47d56514baee32b8cb5e4142d8632'
      '7f66e519426adb1aa846eebc27c5f9bb83e9c51fdcc4c9153928b5f7b72f63a'
      '4dacf8f283b14117d3af04360712df376fbed6de67c18e99a84c93addbb13b4'
      '59e089c7a89423a92128e1bc353c3cf63819ad94d2255ccbb4540f08d01877f'
      '610419e6d28a2e455ec576a133029f27b05edadd5b81629c7dc5e93e711562a'
      '74a4c5c8d405cce9b9b2596373574a229105b86486eeb600f389331e5b6f339'
      '7f8516d6f47b77e30d2c598cb1ba6b8baf5ab0796dea9f1c9c9f7ce7e3bc1e'
      '1587ba9c9a7bd73fa5815b4d4c6b68c0d3cfa812d7aaeb2fc1ffae3614b2d70'
      '29016953',
      radix: 16,
    );
    final RSAPublicKey key = RSAPublicKey(modulus, BigInt.from(65537));
    final PKCS1Encoding cipher = PKCS1Encoding(RSAEngine())
      ..init(true, PublicKeyParameter<RSAPublicKey>(key));
    final Uint8List plain = Uint8List.fromList(utf8.encode(timestamp));
    return base64Encode(cipher.process(plain));
  }

  // ------------------------------------------------------------ 常用座位

  Future<void> _reserveOften(TraceIntOftenSeat seat) async {
    final LibrarySession? session = _session;
    if (session == null || _busy) return;
    if (!await _confirm(
      '一键预约',
      '确定预约 ${seat.displayName} 吗？'
          '${_reservation != null ? '\n\n你已有预约，服务器可能会拒绝或替换，请以服务器提示为准。' : ''}',
      '预约',
    )) {
      return;
    }
    setState(() => _busy = true);
    try {
      final bool ok = await _runWithCaptcha<bool>(
        context: context,
        service: _service,
        session: session,
        onCookieUpdated: _onCookieUpdated,
        action: (String captcha, String captchaCode) => _service.reserveSeat(
          session.cookie,
          seat.libId,
          seat.seatKey,
          captcha: captcha,
          captchaCode: captchaCode,
          onCookieUpdated: _onCookieUpdated,
        ),
      );
      _snack(ok ? '预约成功：${seat.displayName}' : '预约未成功，座位可能已被占用');
      await _refreshReservation();
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeOften(TraceIntOftenSeat seat) async {
    final LibrarySession? session = _session;
    final List<TraceIntOftenSeat> updated = _oftenSeats
        .where(
          (TraceIntOftenSeat s) =>
              !(s.libId == seat.libId && s.seatKey == seat.seatKey),
        )
        .toList();
    // 以服务器为准：先调 oftenseat.set 同步删除（微信端同步变化），
    // 成功才更新本地；失败保留条目并提示，不假装已同步。
    if (session != null && !session.isExpired) {
      try {
        final bool ok = await _service.setOftenSeats(
          session.cookie,
          updated,
          onCookieUpdated: _onCookieUpdated,
        );
        if (!ok) throw const TraceIntException('服务器未确认删除');
      } catch (e) {
        _showError('删除同步到服务器失败，未删除：$e');
        return;
      }
    }
    await _service.saveLocalOftenSeats(updated);
    if (!mounted) return;
    setState(() => _oftenSeats = updated);
    _snack('已移除常用座位：${seat.displayName}');
  }

  Future<void> _toggleLock(TraceIntLib lib) async {
    final LibrarySession? session = _session;
    if (session == null) return;
    final bool isLocked = session.lockedLibId == lib.libId;
    final LibrarySession updated = isLocked
        ? session.copyWith(clearLockedLib: true)
        : session.copyWith(
            lockedLibId: lib.libId,
            lockedLibName: lib.displayName,
          );
    await _service.saveSession(updated);
    if (!mounted) return;
    setState(() => _session = updated);
    _snack(isLocked ? '已取消锁定场馆' : '已锁定场馆：${lib.displayName}');
  }

  Future<void> _openSeatMap(TraceIntLib lib) async {
    final LibrarySession? session = _session;
    if (session == null) return;
    await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
        builder: (BuildContext context) =>
            LibrarySeatMapScreen(lib: lib, session: session),
      ),
    );
    if (mounted) _load();
  }

  // ------------------------------------------------------------ 界面

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('图书馆选座'),
        actions: <Widget>[
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: _loading || _busy ? null : _load,
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: '登录设置',
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (BuildContext context) =>
                      const LibrarySettingsScreen(),
                ),
              );
              if (mounted) _load();
            },
          ),
        ],
      ),
      body: _buildBody(theme, colorScheme),
    );
  }

  Widget _buildBody(ThemeData theme, ColorScheme colorScheme) {
    final LibrarySession? session = _session;
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (session == null || session.isExpired) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.event_seat_outlined,
                size: 64,
                color: colorScheme.outline,
              ),
              const SizedBox(height: 16),
              Text(
                session == null ? '尚未配置图书馆登录' : '图书馆登录已过期',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                '在设置页用微信扫码授权后粘贴链接登录',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (BuildContext context) =>
                          const LibrarySettingsScreen(),
                    ),
                  );
                  if (mounted) _load();
                },
                child: const Text('去设置页配置'),
              ),
            ],
          ),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.error_outline, size: 48, color: colorScheme.error),
              const SizedBox(height: 12),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          if (_reservation != null) ...<Widget>[
            _buildReservationCard(theme, colorScheme, _reservation!),
            const SizedBox(height: 16),
          ],
          Row(
            children: <Widget>[
              Icon(Icons.star_outline, size: 18, color: colorScheme.primary),
              const SizedBox(width: 6),
              Text(
                '常用座位',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_oftenSeats.isEmpty)
            Text(
              '暂无常用座位。进入场馆座位图，点座位时可收藏为常用座位，之后在这里一键预约。',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            )
          else
            ..._oftenSeats.map(
              (TraceIntOftenSeat seat) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Card(
                  elevation: 0,
                  color: colorScheme.surfaceContainerLow,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: colorScheme.outlineVariant),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(Icons.star, color: colorScheme.primary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            seat.displayName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                          onPressed: _busy ? null : () => _reserveOften(seat),
                          child: const Text('一键预约'),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline),
                          tooltip: '移除常用座位',
                          onPressed: _busy ? null : () => _removeOften(seat),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 16),
          Text(
            '场馆（点场馆进入选座）',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          if (_libs.isEmpty)
            Text(
              '服务器未返回可用场馆',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            )
          else
            Container(
              // 场馆太多时在限定区域内上下滑动，不拉长整页。
              height: 380,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: colorScheme.outlineVariant),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Scrollbar(
                  child: ListView.builder(
                    padding: const EdgeInsets.all(8),
                    itemCount: _libs.length,
                    itemBuilder: (BuildContext context, int i) {
                      final TraceIntLib lib = _libs[i];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _buildLibCard(theme, colorScheme, lib),
                      );
                    },
                  ),
                ),
              ),
            ),
          const SizedBox(height: 16),
          Text(
            '仅供学习研究，请遵守学校图书馆与平台规则；'
            '预约后请按时到馆签到，爽约可能被限制预约。'
            '蓝牙/二维码签到须本人在馆内现场操作。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.outline,
            ),
          ),
        ],
      ),
    );
  }

  String _tsText(int? seconds) {
    if (seconds == null || seconds <= 0) return '';
    return _formatDateTime(DateTime.fromMillisecondsSinceEpoch(seconds * 1000));
  }

  Widget _buildReservationCard(
    ThemeData theme,
    ColorScheme colorScheme,
    TraceIntReservation r,
  ) {
    final bool holding = _isHolding(r);
    final bool signed = _signedIn;
    final String stateText = holding
        ? '暂离中'
        : signed
        ? '使用中（已签到）'
        : '已预约（未签到）';
    return Card(
      elevation: 0,
      color: colorScheme.primaryContainer.withValues(alpha: 0.5),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.event_seat, color: colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  '我的预约 · $stateText',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '${r.displayLib} · ${r.seatName} 号座位',
              style: theme.textTheme.bodyLarge,
            ),
            if (r.expDateStr != null)
              Text(
                '到期：${r.expDateStr}'
                '${r.diffStr != null ? '（${r.diffStr}）' : ''}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            if (!signed &&
                !holding &&
                r.validateDateTs != null &&
                r.validateDateTs! > 0)
              Text(
                '签到截止：${_tsText(r.validateDateTs)}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            if (holding)
              Text(
                '暂离保留至：${_tsText(_holdUntilTs(r))}'
                '${_holdUntilTs(r) != null ? '（剩余约 ${((_holdUntilTs(r)! - DateTime.now().millisecondsSinceEpoch ~/ 1000) / 60).ceil()} 分钟）' : ''}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            if (r.status != null)
              Text(
                '服务器状态码：${r.status}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.outline,
                ),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                if (!signed && !holding) ...<Widget>[
                  FilledButton.icon(
                    onPressed: _busy ? null : _blueSign,
                    icon: const Icon(Icons.bluetooth),
                    label: const Text('蓝牙签到'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: (_busy || (r.forbidQrValid?.isNotEmpty ?? false))
                        ? null
                        : _qrSign,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('二维码签到'),
                  ),
                  OutlinedButton(
                    onPressed: _busy ? null : _cancel,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colorScheme.error,
                      side: BorderSide(color: colorScheme.error),
                    ),
                    child: const Text('取消预约'),
                  ),
                ],
                if (signed && !holding) ...<Widget>[
                  FilledButton.icon(
                    onPressed: _busy ? null : _hold,
                    icon: const Icon(Icons.pause_circle_outline),
                    label: const Text('暂留座位'),
                  ),
                  OutlinedButton(
                    onPressed: _busy ? null : _release,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colorScheme.error,
                      side: BorderSide(color: colorScheme.error),
                    ),
                    child: const Text('退座'),
                  ),
                ],
                if (holding) ...<Widget>[
                  FilledButton.icon(
                    onPressed: _busy ? null : _holdCancel,
                    icon: const Icon(Icons.play_circle_outline),
                    label: const Text('回座签到'),
                  ),
                  OutlinedButton(
                    onPressed: _busy ? null : _release,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colorScheme.error,
                      side: BorderSide(color: colorScheme.error),
                    ),
                    child: const Text('退座'),
                  ),
                ],
              ],
            ),
            if (!signed &&
                !holding &&
                (r.forbidQrValid?.isNotEmpty ?? false)) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                '服务器提示禁止二维码签到：${r.forbidQrValid}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildLibCard(
    ThemeData theme,
    ColorScheme colorScheme,
    TraceIntLib lib,
  ) {
    final bool locked = _session?.lockedLibId == lib.libId;
    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colorScheme.outlineVariant),
      ),
      child: ListTile(
        title: Text(lib.displayName),
        subtitle: Text(
          '${lib.isOpen ? '开放中' : '未开放'} · 空座 ${lib.seatsFree} / 共 ${lib.seatsTotal}'
          '${lib.openTimeStr != null ? ' · ${lib.openTimeStr}-${lib.closeTimeStr ?? ''}' : ''}',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            IconButton(
              icon: Icon(locked ? Icons.lock : Icons.lock_open_outlined),
              tooltip: locked ? '取消锁定' : '锁定场馆',
              color: locked ? colorScheme.primary : colorScheme.outline,
              onPressed: () => _toggleLock(lib),
            ),
            const Icon(Icons.chevron_right_rounded),
          ],
        ),
        onTap: _busy ? null : () => _openSeatMap(lib),
      ),
    );
  }
}

/// 二级界面：单个场馆的座位图选座。
class LibrarySeatMapScreen extends StatefulWidget {
  final TraceIntLib lib;
  final LibrarySession session;

  const LibrarySeatMapScreen({
    super.key,
    required this.lib,
    required this.session,
  });

  @override
  State<LibrarySeatMapScreen> createState() => _LibrarySeatMapScreenState();
}

class _LibrarySeatMapScreenState extends State<LibrarySeatMapScreen> {
  final TraceIntService _service = TraceIntService();
  late LibrarySession _session;
  TraceIntLayout? _layout;
  TraceIntRule? _rule;
  List<TraceIntOftenSeat> _oftenSeats = const <TraceIntOftenSeat>[];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _session = widget.session;
    _load();
  }

  void _onCookieUpdated(String newCookie) {
    _session = _session.copyWith(cookie: newCookie);
    _service.saveSession(_session);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final TraceIntLayout layout = await _service.fetchLayout(
        _session.cookie,
        widget.lib.libId,
        onCookieUpdated: _onCookieUpdated,
      );
      TraceIntRule? rule;
      try {
        rule = await _service.fetchRule(
          _session.cookie,
          widget.lib.libId,
          onCookieUpdated: _onCookieUpdated,
        );
      } catch (_) {
        rule = null;
      }
      final List<TraceIntOftenSeat> often = await _service
          .loadLocalOftenSeats();
      if (!mounted) return;
      setState(() {
        _layout = layout;
        _rule = rule;
        _oftenSeats = often;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  bool _isOften(TraceIntSeat seat) => _oftenSeats.any(
    (TraceIntOftenSeat s) =>
        s.libId == widget.lib.libId && s.seatKey == seat.key,
  );

  Future<void> _toggleOften(TraceIntSeat seat) async {
    final bool removing = _isOften(seat);
    final List<TraceIntOftenSeat> updated = List<TraceIntOftenSeat>.of(
      _oftenSeats,
    );
    if (removing) {
      updated.removeWhere(
        (TraceIntOftenSeat s) =>
            s.libId == widget.lib.libId && s.seatKey == seat.key,
      );
    } else {
      updated.add(
        TraceIntOftenSeat(
          libId: widget.lib.libId,
          libName: widget.lib.displayName,
          seatKey: seat.key,
          seatName: seat.name,
        ),
      );
    }
    // 以服务器为准同步收藏/取消（微信端同步），失败不改本地。
    try {
      final bool ok = await _service.setOftenSeats(
        _session.cookie,
        updated,
        onCookieUpdated: _onCookieUpdated,
      );
      if (!ok) throw const TraceIntException('服务器未确认');
    } catch (e) {
      _snack('${removing ? '取消收藏' : '收藏'}同步到服务器失败：$e');
      return;
    }
    await _service.saveLocalOftenSeats(updated);
    if (!mounted) return;
    setState(() => _oftenSeats = updated);
    _snack(
      removing
          ? '已取消收藏 ${seat.name} 号座位'
          : '已收藏为常用座位：${widget.lib.displayName} ${seat.name} 号',
    );
  }

  Future<void> _onSeatTap(TraceIntSeat seat) async {
    if (_busy) return;
    final bool often = _isOften(seat);
    final String? action = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text('${seat.name} 号座位'),
        content: Text(
          seat.isFree
              ? '${widget.lib.displayName}，当前空座。'
              : '${widget.lib.displayName}，当前已被占用'
                    '${seat.seatStatus == 4 ? '（暂离）' : ''}。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
          TextButton.icon(
            onPressed: () => Navigator.pop(context, 'often'),
            icon: Icon(often ? Icons.star : Icons.star_outline),
            label: Text(often ? '取消收藏' : '收藏为常用座位'),
          ),
          if (seat.isFree)
            FilledButton(
              onPressed: () => Navigator.pop(context, 'reserve'),
              child: const Text('预约'),
            ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'often') {
      await _toggleOften(seat);
    } else if (action == 'reserve') {
      await _reserve(seat);
    }
  }

  Future<void> _reserve(TraceIntSeat seat) async {
    setState(() => _busy = true);
    try {
      final bool ok = await _runWithCaptcha<bool>(
        context: context,
        service: _service,
        session: _session,
        onCookieUpdated: _onCookieUpdated,
        action: (String captcha, String captchaCode) => _service.reserveSeat(
          _session.cookie,
          widget.lib.libId,
          seat.key,
          captcha: captcha,
          captchaCode: captchaCode,
          onCookieUpdated: _onCookieUpdated,
        ),
      );
      _snack(ok ? '预约成功：${seat.name} 号座位' : '预约未成功，座位可能已被占用');
      if (ok && mounted) {
        Navigator.pop(context, true);
        return;
      }
      await _load();
    } catch (e) {
      if (!mounted) return;
      final bool riskBlocked = e is TraceIntException && e.riskBlocked;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 8),
          action: riskBlocked
              ? SnackBarAction(
                  label: '官方页',
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (BuildContext context) =>
                            TraceIntOfficialPage(cookie: _session.cookie),
                      ),
                    );
                  },
                )
              : null,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.lib.displayName),
        actions: <Widget>[
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新座位图',
            onPressed: _loading || _busy ? null : _load,
          ),
        ],
      ),
      body: _buildBody(theme, colorScheme),
    );
  }

  Widget _buildBody(ThemeData theme, ColorScheme colorScheme) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.error_outline, size: 48, color: colorScheme.error),
              const SizedBox(height: 12),
              Text('座位图加载失败：$_error', textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final TraceIntLayout? layout = _layout;
    if (layout == null || layout.seats.isEmpty) {
      return const Center(child: Text('该场馆暂无座位图数据'));
    }
    // 座位图不能放在 ListView/RefreshIndicator 里：父级纵向滚动手势会
    // 抢走 InteractiveViewer 的双指缩放（真机反馈无法双指缩放）。
    // 改为固定 Column 布局，座位图 Expanded 独占手势，规则卡单独滚动；
    // 刷新走 AppBar 刷新按钮。
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '座位图',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                '空座 ${layout.seatsFree} / 共 ${layout.seatsTotal}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _buildLegend(theme, colorScheme),
          const SizedBox(height: 8),
          Expanded(child: _buildSeatMap(theme, colorScheme, layout)),
          const SizedBox(height: 4),
          Text(
            '双指缩放/拖动查看，点座位可预约或收藏为常用座位',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.outline,
            ),
          ),
          if (_rule != null) ...<Widget>[
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 132),
              child: SingleChildScrollView(
                child: _buildRuleCard(theme, colorScheme, _rule!),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLegend(ThemeData theme, ColorScheme colorScheme) {
    Widget item(Color color, String label) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: colorScheme.outlineVariant),
            ),
          ),
          const SizedBox(width: 4),
          Text(label, style: theme.textTheme.bodySmall),
        ],
      );
    }

    return Wrap(
      spacing: 12,
      runSpacing: 4,
      children: <Widget>[
        item(Colors.green.shade100, '空座'),
        item(colorScheme.surfaceContainerHighest, '已占'),
        item(Colors.orange.shade100, '暂离'),
        item(Colors.blue.shade100, '平台已选'),
        item(Colors.amber.shade200, '常用座位'),
      ],
    );
  }

  Widget _buildSeatMap(
    ThemeData theme,
    ColorScheme colorScheme,
    TraceIntLayout layout,
  ) {
    return _SeatMapView(
      layout: layout,
      cellBuilder: (TraceIntSeat seat) =>
          _buildSeatCell(theme, colorScheme, seat),
      background: colorScheme.surfaceContainerLow,
      borderColor: colorScheme.outlineVariant,
    );
  }

  Widget _buildSeatCell(
    ThemeData theme,
    ColorScheme colorScheme,
    TraceIntSeat seat,
  ) {
    if (!seat.isSeat) {
      return _buildFacilityCell(theme, colorScheme, seat);
    }
    final bool often = _isOften(seat);
    Color background;
    Color foreground;
    if (!seat.occupied) {
      background = often ? Colors.amber.shade200 : Colors.green.shade100;
      foreground = Colors.green.shade900;
    } else if (seat.seatStatus == 4) {
      background = Colors.orange.shade100;
      foreground = Colors.orange.shade900;
    } else if (seat.seatStatus == 2) {
      background = Colors.blue.shade100;
      foreground = Colors.blue.shade900;
    } else {
      background = colorScheme.surfaceContainerHighest;
      foreground = colorScheme.onSurfaceVariant;
    }
    return Padding(
      padding: const EdgeInsets.all(2),
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: _busy ? null : () => _onSeatTap(seat),
          child: Stack(
            children: <Widget>[
              Center(
                child: Text(
                  seat.name,
                  style: TextStyle(
                    fontSize: seat.name.length > 3 ? 9 : 11,
                    color: foreground,
                    fontWeight: seat.isFree
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                ),
              ),
              if (often)
                const Positioned(
                  top: 0,
                  right: 0,
                  child: Icon(Icons.star, size: 10, color: Colors.amber),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFacilityCell(
    ThemeData theme,
    ColorScheme colorScheme,
    TraceIntSeat seat,
  ) {
    String label = '';
    IconData? icon;
    switch (seat.type) {
      case 2:
        icon = Icons.table_restaurant_outlined;
        break;
      case 3:
        label = '入口';
        break;
      case 6:
        label = '柱';
        break;
      case 7:
        label = '窗';
        break;
      case 8:
        label = seat.name.isNotEmpty ? seat.name : '书架';
        break;
      default:
        label = seat.name;
    }
    return Padding(
      padding: const EdgeInsets.all(2),
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Center(
          child: icon != null
              ? Icon(icon, size: 14, color: colorScheme.outline)
              : Text(
                  label,
                  style: TextStyle(fontSize: 9, color: colorScheme.outline),
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                ),
        ),
      ),
    );
  }

  Widget _buildRuleCard(
    ThemeData theme,
    ColorScheme colorScheme,
    TraceIntRule rule,
  ) {
    final List<String> lines = <String>[];
    if (rule.openTimeStr != null || rule.closeTimeStr != null) {
      lines.add('开放时间：${rule.openTimeStr ?? ''} - ${rule.closeTimeStr ?? ''}');
    }
    if (rule.seatTtlMinutes != null) {
      lines.add('预约有效时长：${rule.seatTtlMinutes} 分钟');
    }
    if (rule.holdTtlMinutes != null) {
      final int? holdMinutes = int.tryParse(rule.holdTtlMinutes!);
      lines.add(
        holdMinutes != null
            ? '暂离保留：${_holdDurationText(holdMinutes)}'
            : '暂离保留：${rule.holdTtlMinutes} 分钟',
      );
    }
    if (rule.validateTime != null) {
      lines.add('签到时限：${rule.validateTime}');
    }
    if (rule.advanceBooking != null) {
      lines.add('提前预约：${rule.advanceBooking}');
    }
    if (lines.isEmpty) return const SizedBox.shrink();
    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '场馆规则',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            ...lines.map(
              (String line) => Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  line,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 座位图视图：初始完整显示全场馆（fit 全图并居中），
/// 双指缩放/拖动查看细节，边缘座位不被裁剪。
class _SeatMapView extends StatefulWidget {
  final TraceIntLayout layout;
  final Widget Function(TraceIntSeat seat) cellBuilder;
  final Color background;
  final Color borderColor;

  const _SeatMapView({
    required this.layout,
    required this.cellBuilder,
    required this.background,
    required this.borderColor,
  });

  @override
  State<_SeatMapView> createState() => _SeatMapViewState();
}

class _SeatMapViewState extends State<_SeatMapView> {
  static const double _cell = 36;
  static const double _padding = 12;
  final TransformationController _controller = TransformationController();
  Size? _fittedFor;
  Matrix4? _fitMatrix;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final List<TraceIntSeat> seats = widget.layout.seats;
    // 坐标范围以座位数据本身为准（max_x/max_y 语义不一，且坐标未必从 0 开始），
    // 归一化后加边距，边缘座位不被画布截断。
    int minX = seats.first.x, maxX = seats.first.x;
    int minY = seats.first.y, maxY = seats.first.y;
    for (final TraceIntSeat seat in seats) {
      if (seat.x < minX) minX = seat.x;
      if (seat.x > maxX) maxX = seat.x;
      if (seat.y < minY) minY = seat.y;
      if (seat.y > maxY) maxY = seat.y;
    }
    final double contentW = (maxX - minX + 1) * _cell + _padding * 2;
    final double contentH = (maxY - minY + 1) * _cell + _padding * 2;

    return Container(
      decoration: BoxDecoration(
        color: widget.background,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: widget.borderColor),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Size viewport = Size(
              constraints.maxWidth,
              constraints.maxHeight,
            );
            // fit 比例随场馆大小变化，缩放上下限按 fit 比例动态给：
            // minScale 不高于 fit（否则初始矩阵低于下限、首次缩放跳变），
            // maxScale 至少放大到 fit 的 8 倍看清单个座位。
            final double scaleX = viewport.width / contentW;
            final double scaleY = viewport.height / contentH;
            final double fitScale = scaleX < scaleY ? scaleX : scaleY;
            if (_fittedFor != viewport) {
              _fittedFor = viewport;
              // 初始 fit 全图：等比缩放至完整可见并居中。
              final double dx = (viewport.width - contentW * fitScale) / 2;
              final double dy = (viewport.height - contentH * fitScale) / 2;
              _fitMatrix = Matrix4.identity()
                ..translateByDouble(dx, dy, 0, 1)
                ..scaleByDouble(fitScale, fitScale, fitScale, 1);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted || _fitMatrix == null) return;
                _controller.value = _fitMatrix!.clone();
              });
            }
            return InteractiveViewer(
              transformationController: _controller,
              minScale: fitScale * 0.8,
              maxScale: fitScale * 8 > 4 ? fitScale * 8 : 4,
              boundaryMargin: const EdgeInsets.all(120),
              constrained: false,
              child: SizedBox(
                width: contentW,
                height: contentH,
                child: Stack(
                  children: seats
                      .map(
                        (TraceIntSeat seat) => Positioned(
                          left: _padding + (seat.x - minX) * _cell,
                          top: _padding + (seat.y - minY) * _cell,
                          width: _cell,
                          height: _cell,
                          child: widget.cellBuilder(seat),
                        ),
                      )
                      .toList(),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 扫到的 iBeacon。
class _Beacon {
  final String uuid;
  final int major;
  final int minor;
  final int rssi;

  const _Beacon(this.uuid, this.major, this.minor, this.rssi);
}

/// 蓝牙信标扫描对话框：扫 12 秒，返回信号最强且 UUID 在允许列表内的
/// iBeacon（允许列表为空则返回最强的任意 iBeacon），取消/超时返回 null。
class _BeaconScanDialog extends StatefulWidget {
  final List<String> allowedUuids;

  const _BeaconScanDialog({required this.allowedUuids});

  @override
  State<_BeaconScanDialog> createState() => _BeaconScanDialogState();
}

class _BeaconScanDialogState extends State<_BeaconScanDialog> {
  StreamSubscription<List<ScanResult>>? _sub;
  Timer? _timer;
  final Map<String, _Beacon> _found = <String, _Beacon>{};
  int _secondsLeft = 12;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    _sub = FlutterBluePlus.scanResults.listen((List<ScanResult> results) {
      for (final ScanResult r in results) {
        final _Beacon? beacon = _parseIBeacon(r);
        if (beacon == null) continue;
        if (widget.allowedUuids.isNotEmpty &&
            !widget.allowedUuids.contains(beacon.uuid.toUpperCase())) {
          continue;
        }
        final String key = '${beacon.uuid}|${beacon.major}|${beacon.minor}';
        final _Beacon? old = _found[key];
        if (old == null || beacon.rssi > old.rssi) {
          _found[key] = beacon;
        }
      }
      if (mounted) setState(() {});
    });
    try {
      await FlutterBluePlus.startScan(
        timeout: const Duration(seconds: 12),
        androidUsesFineLocation: true,
      );
    } catch (_) {
      // 扫描启动失败按超时处理。
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (Timer t) {
      if (!mounted) return;
      setState(() => _secondsLeft--);
      if (_secondsLeft <= 0) _finish();
    });
  }

  /// iBeacon manufacturer data：公司标识 0x004C，前缀 0x02 0x15，
  /// 随后 UUID 16 字节、Major/Minor 大端各 2 字节。
  _Beacon? _parseIBeacon(ScanResult r) {
    final List<int>? data = r.advertisementData.manufacturerData[0x004C];
    if (data == null || data.length < 23) return null;
    if (data[0] != 0x02 || data[1] != 0x15) return null;
    final StringBuffer hex = StringBuffer();
    for (int i = 2; i < 18; i++) {
      hex.write(data[i].toRadixString(16).padLeft(2, '0'));
    }
    final String h = hex.toString().toUpperCase();
    final String uuid =
        '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}'
        '-${h.substring(16, 20)}-${h.substring(20)}';
    final int major = (data[18] << 8) | data[19];
    final int minor = (data[20] << 8) | data[21];
    return _Beacon(uuid, major, minor, r.rssi);
  }

  void _finish() {
    _timer?.cancel();
    FlutterBluePlus.stopScan();
    if (!mounted) return;
    if (_found.isEmpty) {
      Navigator.pop(context);
      return;
    }
    final List<_Beacon> sorted = _found.values.toList()
      ..sort((_Beacon a, _Beacon b) => b.rssi.compareTo(a.rssi));
    Navigator.pop(context, sorted.first);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _sub?.cancel();
    FlutterBluePlus.stopScan();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('蓝牙签到'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(
            '正在扫描图书馆蓝牙信标…（$_secondsLeft 秒）\n'
            '已发现 ${_found.length} 个信标，请确认本人在馆内。',
            textAlign: TextAlign.center,
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () {
            _timer?.cancel();
            FlutterBluePlus.stopScan();
            Navigator.pop(context);
          },
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _found.isEmpty ? null : _finish,
          child: const Text('立即签到'),
        ),
      ],
    );
  }
}

/// 二维码签到扫码页：扫座位二维码，内容原样返回。
class _LibraryQrScanScreen extends StatefulWidget {
  const _LibraryQrScanScreen();

  @override
  State<_LibraryQrScanScreen> createState() => _LibraryQrScanScreenState();
}

class _LibraryQrScanScreenState extends State<_LibraryQrScanScreen> {
  final MobileScannerController _controller = MobileScannerController();
  bool _done = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('二维码签到')),
      body: Stack(
        children: <Widget>[
          MobileScanner(
            controller: _controller,
            onDetect: (BarcodeCapture capture) {
              if (_done) return;
              final Barcode? barcode = capture.barcodes.firstOrNull;
              final String? value = barcode?.rawValue;
              if (value != null && value.isNotEmpty) {
                _done = true;
                Navigator.pop(context, value);
              }
            },
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 32,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Text(
                  '扫描座位上的二维码完成签到',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 图书馆登录设置页（设置页入口）：扫码授权、粘贴链接、状态与过期。
class LibrarySettingsScreen extends StatefulWidget {
  const LibrarySettingsScreen({super.key});

  @override
  State<LibrarySettingsScreen> createState() => _LibrarySettingsScreenState();
}

class _LibrarySettingsScreenState extends State<LibrarySettingsScreen>
    with WidgetsBindingObserver {
  final TraceIntService _service = TraceIntService();
  final TextEditingController _linkController = TextEditingController();
  LibrarySession? _session;
  bool _loggingIn = false;
  String? _error;
  String? _lastDetectedCode;
  bool _keepAliveEnabled = true;
  int _keepAliveInterval = 5;
  DateTime? _keepAliveLastAt;
  String? _keepAliveResult;
  bool _keepAliveBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSession();
    _detectClipboard();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _linkController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _detectClipboard();
    }
  }

  Future<void> _loadSession() async {
    final LibrarySession? session = await _service.loadSession();
    final status = await LibraryKeepAlive.instance.status();
    if (!mounted) return;
    setState(() {
      _session = session;
      _keepAliveEnabled = status.enabled;
      _keepAliveInterval = status.intervalMin;
      _keepAliveLastAt = status.lastAt;
      _keepAliveResult = status.result;
    });
  }

  /// 剪贴板自动识别带 code 的授权链接。
  Future<void> _detectClipboard() async {
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    final String text = data?.text ?? '';
    final String? code = TraceIntService.extractCode(text);
    if (code == null || code == _lastDetectedCode) return;
    _lastDetectedCode = code;
    if (!mounted) return;
    if (_linkController.text.trim() != text.trim()) {
      setState(() => _linkController.text = text.trim());
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('已从剪贴板识别到授权链接，点「登录」完成'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _pasteFromClipboard() async {
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    final String text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('剪贴板为空'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    setState(() {
      _linkController.text = text;
      _error = null;
    });
  }

  Future<void> _login() async {
    final String text = _linkController.text.trim();
    final String? code = TraceIntService.extractCode(text);
    if (code == null) {
      setState(() {
        _error = '未在链接中找到授权 code，请确认粘贴的是微信授权页复制的完整链接';
      });
      return;
    }
    setState(() {
      _loggingIn = true;
      _error = null;
    });
    try {
      final LibrarySession session = await _service.loginWithCode(code);
      try {
        await NotificationService().scheduleLibraryCookieExpiryReminder(
          session.expiresAt,
        );
      } catch (_) {
        // 提醒安排失败不影响登录本身。
      }
      LibraryKeepAlive.instance.start();
      if (!mounted) return;
      setState(() {
        _session = session;
        _linkController.clear();
        _lastDetectedCode = code;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '图书馆登录成功${session.userName != null ? '：${session.userName}' : ''}',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loggingIn = false);
    }
  }

  Future<void> _clearLogin() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('退出图书馆登录'),
        content: const Text('确定清除本机保存的图书馆登录凭证吗？'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _service.clearSession();
    try {
      await NotificationService().cancelLibraryCookieExpiryReminder();
    } catch (_) {
      // 忽略提醒取消失败。
    }
    if (!mounted) return;
    setState(() {
      _session = null;
      _error = null;
    });
  }

  Future<void> _shareQrCode() async {
    try {
      final QrPainter painter = QrPainter(
        data: TraceIntService.wechatAuthUrl,
        version: QrVersions.auto,
        gapless: false,
        color: const Color(0xFF000000),
        emptyColor: const Color(0xFFFFFFFF),
      );
      final ByteData? byteData = await painter.toImageData(
        600,
        format: ui.ImageByteFormat.png,
      );
      if (byteData == null) throw Exception('二维码生成失败');
      final Uint8List bytes = byteData.buffer.asUint8List();
      await Share.shareXFiles(<XFile>[
        XFile.fromData(
          bytes,
          name: 'library-auth-qr.png',
          mimeType: 'image/png',
        ),
      ], text: '我去图书馆授权二维码');
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('分享二维码失败：$e'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final LibrarySession? session = _session;

    return Scaffold(
      appBar: AppBar(title: const Text('图书馆选座设置')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          _buildStatusCard(theme, colorScheme, session),
          const SizedBox(height: 16),
          _buildKeepAliveCard(theme, colorScheme),
          const SizedBox(height: 16),
          Card(
            elevation: 0,
            color: colorScheme.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    session != null && !session.isExpired
                        ? '重新登录（凭证过期或失效时）'
                        : '微信扫码登录',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: QrImageView(
                        data: TraceIntService.wechatAuthUrl,
                        version: QrVersions.auto,
                        size: 200,
                        backgroundColor: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    '1. 点下方按钮把二维码分享到微信（发给文件传输助手），'
                    '在微信里长按识别；也可以用另一台设备扫码\n'
                    '2. 进入「我去图书馆」授权页后，点右上角「… → 复制链接」\n'
                    '3. 回到这里，链接会自动从剪贴板识别，点「登录」',
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _shareQrCode,
                    icon: const Icon(Icons.share_outlined),
                    label: const Text('分享二维码到微信'),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _linkController,
                    decoration: InputDecoration(
                      labelText: '授权链接',
                      hintText: '粘贴微信复制的链接',
                      prefixIcon: const Icon(Icons.link_outlined, size: 20),
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.content_paste_outlined),
                        tooltip: '从剪贴板粘贴',
                        onPressed: _pasteFromClipboard,
                      ),
                    ),
                    minLines: 1,
                    maxLines: 3,
                    keyboardType: TextInputType.url,
                  ),
                  if (_error != null) ...<Widget>[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _loggingIn ? null : _login,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                    ),
                    child: _loggingIn
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('登录'),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '授权链接里的 code 只能用一次，过期或已用需重新扫码。'
                    '登录凭证只保存在本机，不上传；有效期较短（小时级），'
                    '过期前 10 分钟会提醒重新登录。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (session != null) ...<Widget>[
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: _clearLogin,
              style: OutlinedButton.styleFrom(
                foregroundColor: colorScheme.error,
                side: BorderSide(color: colorScheme.error),
                minimumSize: const Size.fromHeight(52),
              ),
              child: const Text('退出图书馆登录'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildKeepAliveCard(ThemeData theme, ColorScheme colorScheme) {
    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.favorite_border, color: colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '登录保活（不能续期）',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Switch(
                  value: _keepAliveEnabled,
                  onChanged: (bool value) async {
                    setState(() => _keepAliveEnabled = value);
                    await LibraryKeepAlive.instance.setEnabled(value);
                    await _loadSession();
                  },
                ),
              ],
            ),
            Text(
              '登录凭证约 2 小时过期。真机实测服务器只刷新 SERVERID、'
              '不重发鉴权 JWT，保活不能延长过期时间；周期请求只跟随 '
              'SERVERID 并监测变化。过期前 10 分钟会提醒，点提醒直达'
              '本页，扫码复制链接回来即可快速重登。',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                const Text('保活间隔'),
                const SizedBox(width: 12),
                for (final int minutes in <int>[3, 5, 10, 15]) ...<Widget>[
                  ChoiceChip(
                    label: Text('$minutes 分钟'),
                    selected: _keepAliveInterval == minutes,
                    onSelected: _keepAliveEnabled
                        ? (_) async {
                            setState(() => _keepAliveInterval = minutes);
                            await LibraryKeepAlive.instance.setIntervalMinutes(
                              minutes,
                            );
                          }
                        : null,
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
            const SizedBox(height: 12),
            Text(
              _session == null ? '凭证状态：尚未登录' : '凭证状态：${_expiryText(_session!)}',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _keepAliveLastAt == null
                  ? '上次保活：暂无记录（登录后等待一个间隔，或点下方按钮立即试一次）'
                  : '上次保活：${_formatDateTime(_keepAliveLastAt!)}'
                        '${_keepAliveResult != null ? '\n$_keepAliveResult' : ''}',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _keepAliveBusy
                  ? null
                  : () async {
                      setState(() => _keepAliveBusy = true);
                      String result;
                      try {
                        result = await LibraryKeepAlive.instance.ping(
                          force: true,
                          manual: true,
                        );
                      } catch (e) {
                        result = '保活失败：$e';
                      }
                      await _loadSession();
                      if (!mounted) return;
                      setState(() => _keepAliveBusy = false);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(result.split('\n').first),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
              icon: _keepAliveBusy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
              label: Text(_keepAliveBusy ? '保活中…' : '立即保活一次（含续期探测）'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusCard(
    ThemeData theme,
    ColorScheme colorScheme,
    LibrarySession? session,
  ) {
    final bool loggedIn = session != null && !session.isExpired;
    return Card(
      elevation: 0,
      color: loggedIn
          ? colorScheme.primaryContainer.withValues(alpha: 0.5)
          : colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  loggedIn
                      ? Icons.check_circle_outline
                      : Icons.event_seat_outlined,
                  color: loggedIn
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Text(
                  session == null
                      ? '未登录'
                      : loggedIn
                      ? '已登录'
                      : '登录已过期',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            if (session != null) ...<Widget>[
              const SizedBox(height: 8),
              if (session.userName != null ||
                  session.studentNo != null ||
                  session.schoolName != null)
                Text(
                  <String>[
                    if (session.userName != null) session.userName!,
                    if (session.studentNo != null) session.studentNo!,
                    if (session.schoolName != null) session.schoolName!,
                  ].join(' · '),
                  style: theme.textTheme.bodyMedium,
                ),
              Text(
                _expiryText(session),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: session.isExpired
                      ? colorScheme.error
                      : colorScheme.onSurfaceVariant,
                ),
              ),
              if (session.lockedLibName != null)
                Text(
                  '锁定场馆：${session.lockedLibName}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
