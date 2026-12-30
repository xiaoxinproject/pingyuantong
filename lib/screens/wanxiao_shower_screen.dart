/// 完美校园水卡（洗浴控制）：首页独立卡片，与乐校通热水、
/// 宿舍水电分开。登录态经一卡通 CAS 跳转同步一次后存本机，
/// 之后原生调用 ncap 接口查余额/常用设备/今日记录并远程
/// 开阀关阀；校园卡充值走官方充值页（支付不原生复刻）。
/// 接口见 wanxiao_shower_service.dart。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../services/wanxiao_shower_service.dart';
import 'ydxy_login_screen.dart' show openEcardPage;

String _fmtMoney(double v) => v.toStringAsFixed(2);

String _fmtDuration(int sec) {
  final int m = sec ~/ 60;
  final int s = sec % 60;
  if (m >= 60) return '${m ~/ 60}小时${m % 60}分';
  return m > 0 ? '$m分${s.toString().padLeft(2, '0')}秒' : '$s秒';
}

/// 首页「完美校园水卡」卡片（乐校通热水之后，独立入口）。
class WanxiaoShowerHomeCard extends StatefulWidget {
  const WanxiaoShowerHomeCard({super.key});

  @override
  State<WanxiaoShowerHomeCard> createState() =>
      _WanxiaoShowerHomeCardState();
}

class _WanxiaoShowerHomeCardState extends State<WanxiaoShowerHomeCard> {
  final WanxiaoShowerService _service = WanxiaoShowerService();
  bool? _hasToken;
  String _summary = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final String? token = await _service.loadToken();
    final (String summary, int? _) = await _service.loadSummary();
    if (!mounted) return;
    setState(() {
      _hasToken = token != null;
      _summary = summary;
    });
  }

  Future<void> _open() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const WanxiaoShowerScreen()),
    );
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final String subtitle = _hasToken == null
        ? '正在加载…'
        : !_hasToken!
        ? '未同步登录，点此经一卡通同步一次'
        : _summary.isNotEmpty
        ? _summary
        : '点此查看洗浴设备与余额';
    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      child: ListTile(
        leading: Icon(Icons.shower_outlined, color: colorScheme.primary),
        title: const Text('完美校园水卡'),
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

/// 设置页「完美校园水卡」配置：登录同步状态与重新同步/清除。
class WanxiaoShowerSettingsScreen extends StatefulWidget {
  const WanxiaoShowerSettingsScreen({super.key});

  @override
  State<WanxiaoShowerSettingsScreen> createState() =>
      _WanxiaoShowerSettingsScreenState();
}

class _WanxiaoShowerSettingsScreenState
    extends State<WanxiaoShowerSettingsScreen> {
  final WanxiaoShowerService _service = WanxiaoShowerService();
  bool? _hasToken;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final String? token = await _service.loadToken();
    if (!mounted) return;
    setState(() => _hasToken = token != null);
  }

  Future<void> _sync() async {
    bool synced = false;
    await openEcardPage(
      context,
      title: '同步水卡登录',
      onShowerToken: (String token) async {
        synced = true;
        await _service.saveToken(token);
      },
    );
    if (!mounted) return;
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          synced ? '水卡登录已同步' : '未捕获到水卡登录态，请进入「用水消费」页后再返回',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('完美校园水卡')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            elevation: 0,
            color: theme.colorScheme.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _hasToken == null
                        ? '正在加载…'
                        : _hasToken!
                        ? '登录态已同步（只存本机）'
                        : '尚未同步登录态',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '同步会经 I萍院 单点登录打开一卡通并自动进入'
                    '「用水消费」，捕获洗浴登录态后返回即可。'
                    '失效时重新同步一次。',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _sync,
                    icon: const Icon(Icons.sync_outlined),
                    label: Text(_hasToken == true ? '重新同步登录' : '同步登录'),
                  ),
                  if (_hasToken == true) ...[
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: () async {
                        await _service.clearToken();
                        await _load();
                      },
                      child: const Text('清除本机登录态'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 水卡详情：余额、常用设备开/关阀、今日记录、校园卡充值入口。
class WanxiaoShowerScreen extends StatefulWidget {
  const WanxiaoShowerScreen({super.key});

  @override
  State<WanxiaoShowerScreen> createState() => _WanxiaoShowerScreenState();
}

class _WanxiaoShowerScreenState extends State<WanxiaoShowerScreen> {
  final WanxiaoShowerService _service = WanxiaoShowerService();

  bool _loading = true;
  bool _hasToken = false;
  bool _busy = false;
  String? _error;
  double? _balance;
  List<ShowerDevice> _devices = const <ShowerDevice>[];
  Map<String, ShowerDeviceState> _states =
      const <String, ShowerDeviceState>{};
  ShowerDeviceState? _usingState;
  List<Map<String, dynamic>> _todayRecords =
      const <Map<String, dynamic>>[];
  Timer? _pollTimer;
  int _usingBaseSec = 0;
  DateTime? _usingSince;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final String? token = await _service.loadToken();
    if (!mounted) return;
    if (token == null) {
      setState(() {
        _hasToken = false;
        _loading = false;
      });
      return;
    }
    _hasToken = true;
    try {
      final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
        _service.fetchBalance(),
        _service.fetchDevices(),
        _service.fetchTodayRecords(),
      ]);
      if (!mounted) return;
      final List<ShowerDevice> devices = results[1] as List<ShowerDevice>;
      setState(() {
        _balance = results[0] as double?;
        _devices = devices;
        _todayRecords = results[2] as List<Map<String, dynamic>>;
        _loading = false;
      });
      await _refreshStates();
      _saveSummary();
    } on WanxiaoShowerException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
        if (e.authExpired) _hasToken = false;
      });
    }
  }

  Future<void> _refreshStates() async {
    final Map<String, ShowerDeviceState> states =
        <String, ShowerDeviceState>{};
    for (final ShowerDevice device in _devices) {
      try {
        final ShowerDeviceState? state = await _service.fetchDeviceState(
          device.deviceCode,
        );
        if (state != null) states[device.deviceCode] = state;
      } catch (_) {
        // 单设备状态失败不阻塞整页，卡片上显示状态未知。
      }
    }
    ShowerDeviceState? using;
    for (final ShowerDeviceState state in states.values) {
      if (state.isUsing) using = state;
    }
    if (!mounted) return;
    setState(() {
      _states = states;
      _usingState = using;
      if (using != null) {
        _usingBaseSec = using.usedTimeSec;
        _usingSince = DateTime.now();
      } else {
        _usingSince = null;
      }
    });
    _pollTimer?.cancel();
    if (using != null) {
      // 使用中每 15 秒同步一次状态/时长（官方页 3 秒，App 放宽防风控）。
      _pollTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        if (mounted && !_busy) _refreshStates();
      });
    }
  }

  void _saveSummary() {
    final StringBuffer summary = StringBuffer();
    if (_devices.isNotEmpty) {
      summary.write(_devices.first.displayName);
    }
    if (_balance != null) {
      if (summary.isNotEmpty) summary.write(' · ');
      summary.write('余额 ${_fmtMoney(_balance!)} 元');
    }
    final ShowerDeviceState? using = _usingState;
    if (using != null) {
      if (summary.isNotEmpty) summary.write(' · ');
      summary.write('使用中');
    }
    if (summary.isNotEmpty) _service.saveSummary(summary.toString());
  }

  Future<void> _syncLogin() async {
    bool synced = false;
    await openEcardPage(
      context,
      title: '同步水卡登录',
      onShowerToken: (String token) async {
        synced = true;
        await _service.saveToken(token);
      },
    );
    if (!mounted) return;
    if (synced) {
      await _load();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未捕获到水卡登录态，请进入「用水消费」页后再返回')),
      );
      setState(() => _loading = false);
    }
  }

  Future<void> _openRecharge() async {
    await openEcardPage(
      context,
      title: '校园卡充值',
      afterLoginUrl:
          'https://ecardh5.17wanxiao.com/ecardh5/ecard_t/recharge.html',
    );
    if (mounted && _hasToken) _load();
  }

  Future<void> _toggleValve(ShowerDevice device) async {
    final ShowerDeviceState? state = _states[device.deviceCode];
    final bool using = state?.isUsing ?? false;
    if (!using) {
      final bool? confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: const Text('开始使用'),
          content: Text(
            '对设备「${device.displayName}」（编号 ${device.deviceCode}）开阀，'
            '开阀后按用水量从水卡余额扣费'
            '${_balance == null ? '' : '（当前余额 ${_fmtMoney(_balance!)} 元）'}。'
            '确认开始？',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('开阀'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() => _busy = true);
    try {
      final Map<String, dynamic> result = using
          ? await _service.closeValve(device.deviceCode)
          : await _service.openValve(device.deviceCode);
      if (!mounted) return;
      final bool ok = result['ok'] == true;
      final int code = (result['code'] as num?)?.toInt() ?? -1;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? (using ? '已关阀，正在结算' : '已开阀，开始用水')
                : '${using ? '关阀' : '开阀'}失败：'
                      '${WanxiaoShowerService.stateLabel(code)}',
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 800));
      await _refreshStates();
      if (using) await _load();
      _saveSummary();
    } on WanxiaoShowerException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
      if (e.authExpired) setState(() => _hasToken = false);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  int get _usingElapsedSec {
    final DateTime? since = _usingSince;
    if (since == null) return _usingBaseSec;
    return _usingBaseSec + DateTime.now().difference(since).inSeconds;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('完美校园水卡'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: _loading || _busy ? null : _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : !_hasToken
          ? _buildSyncGuide(theme)
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                children: [
                  if (_error != null) ...[
                    Card(
                      elevation: 0,
                      color: theme.colorScheme.errorContainer.withValues(
                        alpha: 0.5,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(_error!),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  _buildBalanceCard(theme),
                  const SizedBox(height: 12),
                  Text('常用设备', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  if (_devices.isEmpty)
                    Card(
                      elevation: 0,
                      color: theme.colorScheme.surfaceContainerLow,
                      child: const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('暂无常用设备，请先在官方用水服务页添加设备。'),
                      ),
                    )
                  else
                    for (final ShowerDevice device in _devices) ...[
                      _buildDeviceCard(theme, device),
                      const SizedBox(height: 10),
                    ],
                  const SizedBox(height: 6),
                  Text('今日用水', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  _buildTodayCard(theme),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: _openRecharge,
                    icon: const Icon(Icons.account_balance_wallet_outlined),
                    label: const Text('校园卡充值（官方页）'),
                  ),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: _syncLogin,
                    icon: const Icon(Icons.sync_outlined),
                    label: const Text('重新同步登录'),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _buildSyncGuide(ThemeData theme) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          elevation: 0,
          color: theme.colorScheme.surfaceContainerLow,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('尚未同步水卡登录态', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                Text(
                  _error ??
                      '同步会经 I萍院 单点登录打开一卡通并自动进入'
                          '「用水消费」，捕获登录态后即可在 App 内'
                          '查余额、远程开阀关阀。登录态只存本机。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _syncLogin,
                  icon: const Icon(Icons.sync_outlined),
                  label: const Text('同步登录'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBalanceCard(ThemeData theme) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(
              Icons.shower_outlined,
              color: theme.colorScheme.primary,
              size: 32,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '水卡余额',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    _balance == null ? '—' : '${_fmtMoney(_balance!)} 元',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            FilledButton.tonal(
              onPressed: _openRecharge,
              child: const Text('充值'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceCard(ThemeData theme, ShowerDevice device) {
    final ShowerDeviceState? state = _states[device.deviceCode];
    final bool using = state?.isUsing ?? false;
    final bool available = state?.isAvailable ?? false;
    final String stateText = state == null
        ? '状态未知'
        : WanxiaoShowerService.stateLabel(state.state);
    return Card(
      elevation: 0,
      color: using
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.55)
          : theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        device.displayName,
                        style: theme.textTheme.titleMedium,
                      ),
                      Text(
                        '编号 ${device.deviceCode}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Chip(
                  label: Text(stateText),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            if (using) ...[
              const SizedBox(height: 8),
              Text(
                '已使用 ${_fmtDuration(_usingElapsedSec)}',
                style: theme.textTheme.bodyMedium,
              ),
            ],
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _busy || (!using && !available)
                  ? null
                  : () => _toggleValve(device),
              icon: Icon(using ? Icons.stop_circle_outlined : Icons.play_circle_outline),
              label: Text(_busy ? '处理中…' : (using ? '结束使用（关阀）' : '开始使用（开阀）')),
            ),
            if (!device.isRemote) ...[
              const SizedBox(height: 6),
              Text(
                '该设备可能为蓝牙/离线设备，远程开阀以服务器结果为准。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTodayCard(ThemeData theme) {
    if (_todayRecords.isEmpty) {
      return Card(
        elevation: 0,
        color: theme.colorScheme.surfaceContainerLow,
        child: const Padding(
          padding: EdgeInsets.all(16),
          child: Text('今日暂无用水记录'),
        ),
      );
    }
    String pick(Map<String, dynamic> r, List<String> keys) {
      for (final String key in keys) {
        final Object? v = r[key];
        if (v != null && v.toString().isNotEmpty) return v.toString();
      }
      return '';
    }

    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        children: [
          for (int i = 0; i < _todayRecords.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 16, endIndent: 16),
            ListTile(
              leading: const Icon(Icons.water_drop_outlined),
              title: Text(
                pick(_todayRecords[i], <String>[
                  'remark',
                  'deviceName',
                  'deviceCode',
                ]).ifEmpty('用水记录'),
              ),
              subtitle: Text(
                <String>[
                  pick(_todayRecords[i], <String>[
                    'startTime',
                    'createTime',
                    'time',
                  ]),
                  pick(_todayRecords[i], <String>[
                    'amount',
                    'money',
                    'consumeAmount',
                  ]).ifEmpty('').withPrefix('扣费 '),
                ].where((String s) => s.isNotEmpty).join(' · '),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
  String withPrefix(String prefix) => isEmpty ? '' : '$prefix$this';
}
