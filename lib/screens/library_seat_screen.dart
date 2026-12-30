/// 图书馆选座（我去图书馆）页面。
///
/// 入口在首页天气卡片下方；登录配置在设置页（个人页「图书馆选座」）。
/// 第一步范围：场馆列表/锁定、座位图、手动预约、我的预约、取消。
/// 协议参考 EJianZQ/IGoLibrary（MIT），见 traceint_service.dart。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../services/notification_service.dart';
import '../services/traceint_service.dart';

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
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ListTile(
        leading: Icon(
          Icons.event_seat_outlined,
          color: colorScheme.primary,
        ),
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

/// 图书馆选座页：场馆、座位图、我的预约。
class LibrarySeatScreen extends StatefulWidget {
  const LibrarySeatScreen({super.key});

  @override
  State<LibrarySeatScreen> createState() => _LibrarySeatScreenState();
}

class _LibrarySeatScreenState extends State<LibrarySeatScreen> {
  final TraceIntService _service = TraceIntService();
  LibrarySession? _session;
  List<TraceIntLib> _libs = const <TraceIntLib>[];
  TraceIntLib? _selectedLib;
  TraceIntLayout? _layout;
  TraceIntRule? _rule;
  TraceIntReservation? _reservation;
  bool _loading = true;
  bool _layoutLoading = false;
  bool _busy = false;
  String? _error;
  String? _layoutError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _onCookieUpdated(String newCookie) {
    final LibrarySession? session = _session;
    if (session == null) return;
    final LibrarySession updated = session.copyWith(cookie: newCookie);
    _session = updated;
    _service.saveSession(updated);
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
      if (!mounted) return;
      TraceIntLib? selected;
      for (final TraceIntLib lib in libs) {
        if (lib.libId == session.lockedLibId) selected = lib;
      }
      selected ??= libs.isNotEmpty ? libs.first : null;
      setState(() {
        _libs = libs;
        _selectedLib = selected;
        _reservation = index?.reservation;
        _loading = false;
      });
      if (selected != null) await _loadLayout(selected);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadLayout(TraceIntLib lib) async {
    final LibrarySession? session = _session;
    if (session == null) return;
    setState(() {
      _selectedLib = lib;
      _layoutLoading = true;
      _layoutError = null;
      _layout = null;
      _rule = null;
    });
    try {
      final TraceIntLayout layout = await _service.fetchLayout(
        session.cookie,
        lib.libId,
        onCookieUpdated: _onCookieUpdated,
      );
      TraceIntRule? rule;
      try {
        rule = await _service.fetchRule(
          _session!.cookie,
          lib.libId,
          onCookieUpdated: _onCookieUpdated,
        );
      } catch (_) {
        rule = null;
      }
      if (!mounted) return;
      setState(() {
        _layout = layout;
        _rule = rule;
        _layoutLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _layoutError = e.toString();
        _layoutLoading = false;
      });
    }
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
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(isLocked ? '已取消锁定场馆' : '已锁定场馆：${lib.displayName}'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _refreshReservation() async {
    final LibrarySession? session = _session;
    if (session == null) return;
    try {
      final TraceIntIndex index = await _service.fetchIndex(
        session.cookie,
        onCookieUpdated: _onCookieUpdated,
      );
      if (!mounted) return;
      setState(() => _reservation = index.reservation);
    } catch (_) {
      // 刷新失败保留旧状态，错误已在操作时提示。
    }
  }

  Future<void> _reserve(TraceIntSeat seat) async {
    final LibrarySession? session = _session;
    final TraceIntLib? lib = _selectedLib;
    if (session == null || lib == null || _busy) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('预约座位'),
        content: Text(
          '确定预约 ${lib.displayName} 的 ${seat.name} 号座位吗？'
          '${_reservation != null ? '\n\n你已有预约，服务器可能会拒绝或替换，请以服务器提示为准。' : ''}',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('预约'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final bool ok = await _service.reserveSeat(
        session.cookie,
        lib.libId,
        seat.key,
        onCookieUpdated: _onCookieUpdated,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(ok ? '预约成功：${seat.name} 号座位' : '预约未成功，座位可能已被占用'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      await _refreshReservation();
      if (mounted) await _loadLayout(lib);
    } catch (e) {
      if (!mounted) return;
      _showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel() async {
    final LibrarySession? session = _session;
    final TraceIntReservation? reservation = _reservation;
    if (session == null || reservation == null || _busy) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('取消预约'),
        content: Text(
          '确定取消 ${reservation.displayLib} ${reservation.seatName} 号座位的预约吗？',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('再想想'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('取消预约'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final String? message = await _service.cancelReservation(
        session.cookie,
        onCookieUpdated: _onCookieUpdated,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message ?? '取消预约成功'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      await _refreshReservation();
      final TraceIntLib? lib = _selectedLib;
      if (mounted && lib != null) await _loadLayout(lib);
    } catch (e) {
      if (!mounted) return;
      _showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showError(Object error) {
    final bool authDenied =
        error is TraceIntException && error.authDenied;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(error.toString()),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 5),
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
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final LibrarySession? session = _session;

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
      body: _buildBody(theme, colorScheme, session),
    );
  }

  Widget _buildBody(
    ThemeData theme,
    ColorScheme colorScheme,
    LibrarySession? session,
  ) {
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
          Text(
            '场馆',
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
            ..._libs.map(
              (TraceIntLib lib) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _buildLibCard(theme, colorScheme, lib),
              ),
            ),
          const SizedBox(height: 8),
          if (_selectedLib != null) ...<Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '座位图 · ${_selectedLib!.displayName}',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (_layout != null)
                  Text(
                    '空座 ${_layout!.seatsFree} / 共 ${_layout!.seatsTotal}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            _buildSeatMapArea(theme, colorScheme),
            if (_rule != null) ...<Widget>[
              const SizedBox(height: 12),
              _buildRuleCard(theme, colorScheme, _rule!),
            ],
          ],
          const SizedBox(height: 16),
          Text(
            '仅供学习研究，请遵守学校图书馆与平台规则；'
            '预约后请按时到馆签到，爽约可能被限制预约。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.outline,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReservationCard(
    ThemeData theme,
    ColorScheme colorScheme,
    TraceIntReservation reservation,
  ) {
    return Card(
      elevation: 0,
      color: colorScheme.primaryContainer.withValues(alpha: 0.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
                  '我的预约',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '${reservation.displayLib} · ${reservation.seatName} 号座位',
              style: theme.textTheme.bodyLarge,
            ),
            if (reservation.expDateStr != null)
              Text(
                '到期：${reservation.expDateStr}'
                '${reservation.diffStr != null ? '（${reservation.diffStr}）' : ''}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            if (reservation.validateDate != null)
              Text(
                '签到时间：${reservation.validateDate}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: _busy ? null : _cancel,
              style: OutlinedButton.styleFrom(
                foregroundColor: colorScheme.error,
                side: BorderSide(color: colorScheme.error),
              ),
              child: const Text('取消预约'),
            ),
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
    final bool selected = _selectedLib?.libId == lib.libId;
    final bool locked = _session?.lockedLibId == lib.libId;
    return Card(
      elevation: 0,
      color: selected
          ? colorScheme.primaryContainer.withValues(alpha: 0.5)
          : colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: selected
            ? BorderSide(color: colorScheme.primary, width: 2)
            : BorderSide(color: colorScheme.outlineVariant),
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
        trailing: IconButton(
          icon: Icon(locked ? Icons.lock : Icons.lock_open_outlined),
          tooltip: locked ? '取消锁定' : '锁定场馆',
          color: locked ? colorScheme.primary : colorScheme.outline,
          onPressed: () => _toggleLock(lib),
        ),
        onTap: _layoutLoading ? null : () => _loadLayout(lib),
      ),
    );
  }

  Widget _buildSeatMapArea(ThemeData theme, ColorScheme colorScheme) {
    if (_layoutLoading) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_layoutError != null) {
      return Card(
        elevation: 0,
        color: colorScheme.errorContainer.withValues(alpha: 0.4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text('座位图加载失败：$_layoutError'),
        ),
      );
    }
    final TraceIntLayout? layout = _layout;
    if (layout == null) return const SizedBox.shrink();
    if (layout.seats.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Text('该场馆暂无座位图数据'),
      );
    }

    const double cell = 36;
    final int widthCells = layout.maxX > 0
        ? layout.maxX + 1
        : layout.seats.map((TraceIntSeat s) => s.x).reduce(
                (int a, int b) => a > b ? a : b,
              ) +
              1;
    final int heightCells = layout.maxY > 0
        ? layout.maxY + 1
        : layout.seats.map((TraceIntSeat s) => s.y).reduce(
                (int a, int b) => a > b ? a : b,
              ) +
              1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _buildLegend(theme, colorScheme),
        const SizedBox(height: 8),
        Container(
          height: 420,
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colorScheme.outlineVariant),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: InteractiveViewer(
              minScale: 0.3,
              maxScale: 3,
              boundaryMargin: const EdgeInsets.all(80),
              child: SizedBox(
                width: widthCells * cell,
                height: heightCells * cell,
                child: Stack(
                  children: layout.seats
                      .map(
                        (TraceIntSeat seat) => Positioned(
                          left: seat.x * cell,
                          top: seat.y * cell,
                          width: cell,
                          height: cell,
                          child: _buildSeatCell(theme, colorScheme, seat),
                        ),
                      )
                      .toList(),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '双指缩放/拖动查看，点空座预约',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.outline,
          ),
        ),
      ],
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
      ],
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
    Color background;
    Color foreground;
    if (!seat.occupied) {
      background = Colors.green.shade100;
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
          onTap: _busy
              ? null
              : () {
                  if (seat.isFree) {
                    _reserve(seat);
                  } else {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('${seat.name} 号座位已被占用'),
                        behavior: SnackBarBehavior.floating,
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  }
                },
          child: Center(
            child: Text(
              seat.name,
              style: TextStyle(
                fontSize: seat.name.length > 3 ? 9 : 11,
                color: foreground,
                fontWeight: seat.isFree ? FontWeight.w600 : FontWeight.normal,
              ),
              maxLines: 1,
              overflow: TextOverflow.clip,
            ),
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
      lines.add('暂离保留：${rule.holdTtlMinutes} 分钟');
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
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
    if (!mounted) return;
    setState(() => _session = session);
  }

  /// 剪贴板自动识别带 code 的授权链接。
  Future<void> _detectClipboard() async {
    final ClipboardData? data = await Clipboard.getData(
      Clipboard.kTextPlain,
    );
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
    final ClipboardData? data = await Clipboard.getData(
      Clipboard.kTextPlain,
    );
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
      await Share.shareXFiles(
        <XFile>[
          XFile.fromData(
            bytes,
            name: 'library-auth-qr.png',
            mimeType: 'image/png',
          ),
        ],
        text: '我去图书馆授权二维码',
      );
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
          Card(
            elevation: 0,
            color: colorScheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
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
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
