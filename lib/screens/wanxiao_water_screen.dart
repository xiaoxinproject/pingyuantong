/// 宿舍水电页面（完美校园智能水电，只查询不充值）。
///
/// 首页卡片在图书馆选座与乐校通热水之间；账号/学校代码/
/// 低电量阈值配置在设置页「宿舍水电」。接口见
/// wanxiao_water_service.dart。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/notification_service.dart';
import '../services/wanxiao_water_service.dart';
import 'ydxy_login_screen.dart' show openEcardPage;

String _fmtNum(double v) =>
    v.truncateToDouble() == v ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

String _fmtTime(int? ms) {
  if (ms == null) return '';
  final DateTime t = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.month}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}


/// 房间简名：「主分区（1-16、19、20栋）_20#公寓_3层_308」→「20栋 308」。
/// 解析不出栋号或房间号时回退原名。
String shortRoomName(String name) {
  if (name.isEmpty) return name;
  String? building;
  // 优先「20#公寓 / 20号公寓 / 20号楼」，其次「_20栋」，最后任意「20栋」取最后一个。
  for (final RegExp re in <RegExp>[
    RegExp(r'(\d+)\s*[#号]\s*(?:公寓|宿舍|楼)'),
    RegExp(r'[_\-\s](\d+)\s*栋'),
  ]) {
    final RegExpMatch? m = re.firstMatch(name);
    if (m != null) { building = m.group(1); break; }
  }
  if (building == null) {
    final List<RegExpMatch> all = RegExp(r'(\d+)\s*栋').allMatches(name).toList();
    if (all.isNotEmpty) building = all.last.group(1);
  }
  String? room;
  final RegExpMatch? roomMatch =
      RegExp(r'(\d{3,4})\s*(?:室|寝)?\s*$').firstMatch(name.trim());
  if (roomMatch != null) room = roomMatch.group(1);
  if (building != null && room != null) return '$building栋 $room';
  if (room != null && name.length > 12) return '$room 室';
  return name;
}

/// 去缴费：直接打开完美校园 App；没装则回退官方一卡通网页。
Future<void> openWanxiaoApp(BuildContext context) async {
  const String pkg = 'com.newcapec.mobile.ncp';
  for (final Uri uri in <Uri>[
    Uri.parse('android-app://$pkg'),
    Uri.parse('intent://#Intent;package=$pkg;'
        'action=android.intent.action.MAIN;'
        'category=android.intent.category.LAUNCHER;end'),
  ]) {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {}
  }
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(content: Text('未检测到完美校园 App，改打开一卡通网页缴费')),
  );
  await openEcardPage(context);
}

/// 首页「宿舍水电」卡片（图书馆选座与乐校通热水之间）。
class WanxiaoWaterHomeCard extends StatefulWidget {
  const WanxiaoWaterHomeCard({super.key});

  @override
  State<WanxiaoWaterHomeCard> createState() => _WanxiaoWaterHomeCardState();
}

class _WanxiaoWaterHomeCardState extends State<WanxiaoWaterHomeCard> {
  final WanxiaoWaterService _service = WanxiaoWaterService();
  WanxiaoWaterConfig? _config;
  bool _low = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final WanxiaoWaterConfig config = await _service.loadConfig();
    bool low = false;
    if (config.cachedMetersJson.isNotEmpty) {
      try {
        final List<dynamic> list =
            jsonDecode(config.cachedMetersJson) as List<dynamic>;
        for (final dynamic item in list) {
          if (item is Map) {
            final WanxiaoMeter meter = WanxiaoMeter.fromJson(
              Map<String, dynamic>.from(item),
            );
            final double? odd = meter.oddValue;
            if (meter.typeLabel != '水' &&
                odd != null &&
                odd < config.lowThreshold) {
              low = true;
            }
          }
        }
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _config = config;
      _low = low;
    });
  }

  Future<void> _open() async {
    final WanxiaoWaterConfig? config = _config;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            (config == null || !config.isConfigured)
            ? const WanxiaoWaterSettingsScreen()
            : const WanxiaoWaterScreen(),
      ),
    );
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final WanxiaoWaterConfig? config = _config;

    String subtitle;
    if (config == null) {
      subtitle = '正在加载…';
    } else if (!config.isConfigured) {
      subtitle = '未配置账号，点此去设置';
    } else if (config.cachedSummary.isNotEmpty) {
      subtitle =
          '${config.selectedRoomName.isEmpty ? '' : '${shortRoomName(config.selectedRoomName)} · '}'
          '${config.cachedSummary}'
          '${_low ? ' · 电量不足请充值' : ''}'
          '${config.cachedAtMs == null ? '' : '（${_fmtTime(config.cachedAtMs)}）'}';
    } else {
      subtitle = '点此查询绑定房间水电';
    }

    return Card(
      elevation: 0,
      color: _low
          ? colorScheme.errorContainer.withValues(alpha: 0.55)
          : colorScheme.surfaceContainerLow,
      child: ListTile(
        leading: Icon(
          Icons.bolt_outlined,
          color: _low ? colorScheme.error : colorScheme.primary,
        ),
        title: const Text('宿舍水电'),
        subtitle: Text(
          subtitle,
          style: theme.textTheme.bodySmall?.copyWith(
            color: _low ? colorScheme.error : colorScheme.onSurfaceVariant,
            fontWeight: _low ? FontWeight.w600 : null,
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

/// 设置页「宿舍水电」配置：账号、学校代码、低电量阈值。
class WanxiaoWaterSettingsScreen extends StatefulWidget {
  const WanxiaoWaterSettingsScreen({super.key});

  @override
  State<WanxiaoWaterSettingsScreen> createState() =>
      _WanxiaoWaterSettingsScreenState();
}

class _WanxiaoWaterSettingsScreenState
    extends State<WanxiaoWaterSettingsScreen> {
  final WanxiaoWaterService _service = WanxiaoWaterService();
  final TextEditingController _accountController = TextEditingController();
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _thresholdController = TextEditingController();
  WanxiaoWaterConfig? _config;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final WanxiaoWaterConfig config = await _service.loadConfig();
    if (!mounted) return;
    setState(() {
      _config = config;
      _accountController.text = config.account;
      _codeController.text = config.customerCode;
      _thresholdController.text = _fmtNum(config.lowThreshold);
    });
  }

  @override
  void dispose() {
    _accountController.dispose();
    _codeController.dispose();
    _thresholdController.dispose();
    super.dispose();
  }

  Future<void> _save({bool openDetail = false}) async {
    final WanxiaoWaterConfig? config = _config;
    if (config == null || _saving) return;
    setState(() => _saving = true);
    config.account = _accountController.text.trim();
    config.customerCode = _codeController.text.trim().isEmpty
        ? '2468'
        : _codeController.text.trim();
    config.lowThreshold =
        double.tryParse(_thresholdController.text.trim()) ?? 10;
    await _service.saveConfig(config);
    if (!mounted) return;
    setState(() => _saving = false);
    if (openDetail) {
      await Navigator.pushReplacement(
        context,
        MaterialPageRoute<void>(
          builder: (BuildContext context) => const WanxiaoWaterScreen(),
        ),
      );
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('宿舍水电配置已保存')));
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('宿舍水电')),
      body: _config == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: <Widget>[
                TextField(
                  controller: _accountController,
                  keyboardType: TextInputType.text,
                  decoration: const InputDecoration(
                    labelText: '查询账号',
                    hintText: '默认当前教务账号学号',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '默认用当前萍苑通教务账号的学号查询。部分学校完美校园'
                  '账号是 outid（一般为身份证号），学号查不到绑定房间时'
                  '可改填 outid；输入只保存在本机，不会上传。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _codeController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '学校代码 customercode',
                    hintText: '萍乡学院 2468',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _thresholdController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: '低电量提醒阈值（度）',
                    hintText: '默认 10',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '刷新发现剩余电量低于阈值时，首页卡片和详情页会醒目'
                  '提示并发本地通知（同一房间每天最多提醒一次）。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _saving ? null : () => _save(),
                  child: const Text('保存'),
                ),
                const SizedBox(height: 10),
                OutlinedButton(
                  onPressed: _saving ? null : () => _save(openDetail: true),
                  child: const Text('保存并查询水电'),
                ),
              ],
            ),
    );
  }
}

/// 宿舍水电详情：绑定房间、表读数、日报用量。
class WanxiaoWaterScreen extends StatefulWidget {
  const WanxiaoWaterScreen({super.key});

  @override
  State<WanxiaoWaterScreen> createState() => _WanxiaoWaterScreenState();
}

class _WanxiaoWaterScreenState extends State<WanxiaoWaterScreen> {
  final WanxiaoWaterService _service = WanxiaoWaterService();
  WanxiaoWaterConfig? _config;
  List<WanxiaoRoom> _rooms = const <WanxiaoRoom>[];
  WanxiaoRoom? _selected;
  List<WanxiaoMeter> _meters = const <WanxiaoMeter>[];
  List<WanxiaoDailyRecord> _daily = const <WanxiaoDailyRecord>[];
  bool _loading = true;
  bool _fromCache = false;
  String? _error;
  String _raw = '';
  int _dailyDays = 7;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final WanxiaoWaterConfig config = await _service.loadConfig();
    _config = config;
    if (!config.isConfigured) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '还没有配置查询账号，请先到设置页「宿舍水电」填写。';
      });
      return;
    }
    try {
      final WanxiaoQueryResult result = await _service.fetchBoundRooms(config);
      _raw = result.rawBindRoom;
      if (result.rooms.isEmpty) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _rooms = const <WanxiaoRoom>[];
          _selected = null;
          _meters = const <WanxiaoMeter>[];
          _error =
              '该账号没有绑定房间。若学号查不到，可到设置页把账号'
              '改填完美校园 outid（一般为身份证号）再试。';
        });
        return;
      }
      WanxiaoRoom selected = result.rooms.first;
      for (final WanxiaoRoom room in result.rooms) {
        if (room.roomVerify == config.selectedRoomVerify) selected = room;
      }
      if (!mounted) return;
      setState(() {
        _rooms = result.rooms;
        _selected = selected;
        _meters = selected.meters;
        _fromCache = false;
      });
      await _loadDetail(config, selected, result.rawBindRoom);
    } catch (e) {
      // 接口失败时显示缓存和更新时间。
      final bool hasCache = _applyCache(config);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = hasCache
            ? '查询失败，显示上次缓存（${_fmtTime(config.cachedAtMs)}）：$e'
            : '查询失败：$e';
      });
    }
  }

  bool _applyCache(WanxiaoWaterConfig config) {
    bool has = false;
    try {
      if (config.cachedMetersJson.isNotEmpty) {
        final List<dynamic> list =
            jsonDecode(config.cachedMetersJson) as List<dynamic>;
        _meters = list
            .whereType<Map<dynamic, dynamic>>()
            .map(
              (Map<dynamic, dynamic> m) =>
                  WanxiaoMeter.fromJson(Map<String, dynamic>.from(m)),
            )
            .toList();
        has = _meters.isNotEmpty;
      }
      if (config.cachedDailyJson.isNotEmpty) {
        final List<dynamic> list =
            jsonDecode(config.cachedDailyJson) as List<dynamic>;
        _daily = list
            .whereType<Map<dynamic, dynamic>>()
            .map(
              (Map<dynamic, dynamic> m) =>
                  WanxiaoDailyRecord.fromJson(Map<String, dynamic>.from(m)),
            )
            .toList();
      }
      if (config.selectedRoomName.isNotEmpty) {
        _selected = WanxiaoRoom(
          name: config.selectedRoomName,
          roomVerify: config.selectedRoomVerify,
          meters: _meters,
        );
        _rooms = <WanxiaoRoom>[_selected!];
      }
    } catch (_) {}
    _fromCache = has;
    return has;
  }

  Future<void> _loadDetail(
    WanxiaoWaterConfig config,
    WanxiaoRoom room,
    String rawBind,
  ) async {
    List<WanxiaoMeter> meters = room.meters;
    String raw = rawBind;
    String? detailError;
    // getbindroom 已带 detaillist 时仍补调 h5 首页拿 todayuse 等；
    // 失败不阻断，继续用绑定明细。
    try {
      final WanxiaoRoomDetail detail = await _service.fetchRoomDetail(
        config,
        room.roomVerify,
      );
      if (detail.meters.isNotEmpty) meters = detail.meters;
      raw = '$rawBind\n\n--- h5_getstuindexpage ---\n${detail.raw}';
    } catch (e) {
      detailError = '详情接口失败，已显示绑定房间明细：$e';
    }
    List<WanxiaoDailyRecord> daily = _daily;
    try {
      daily = await _service.fetchDaily(config, room.roomVerify);
    } catch (_) {
      // 日报失败静默降级，保留已有/缓存日报。
      if (daily.isEmpty) _applyCacheDaily(config);
      daily = _daily;
    }
    // 记住默认房间 + 写缓存。
    config.selectedRoomVerify = room.roomVerify;
    config.selectedRoomName = room.name;
    config.cachedSummary = WanxiaoWaterService.summaryOf(meters);
    config.cachedAtMs = DateTime.now().millisecondsSinceEpoch;
    config.cachedMetersJson = jsonEncode(
      meters.map((WanxiaoMeter m) => m.toJson()).toList(),
    );
    if (daily.isNotEmpty) {
      config.cachedDailyJson = jsonEncode(
        daily.map((WanxiaoDailyRecord d) => d.toJson()).toList(),
      );
    }
    await _service.saveConfig(config);
    await _maybeLowAlert(config, room, meters);
    if (!mounted) return;
    setState(() {
      _meters = meters;
      _daily = daily;
      _raw = raw;
      _loading = false;
      _error = detailError;
      _fromCache = false;
    });
  }

  void _applyCacheDaily(WanxiaoWaterConfig config) {
    try {
      if (config.cachedDailyJson.isEmpty) return;
      final List<dynamic> list =
          jsonDecode(config.cachedDailyJson) as List<dynamic>;
      _daily = list
          .whereType<Map<dynamic, dynamic>>()
          .map(
            (Map<dynamic, dynamic> m) =>
                WanxiaoDailyRecord.fromJson(Map<String, dynamic>.from(m)),
          )
          .toList();
    } catch (_) {}
  }

  Future<void> _maybeLowAlert(
    WanxiaoWaterConfig config,
    WanxiaoRoom room,
    List<WanxiaoMeter> meters,
  ) async {
    for (final WanxiaoMeter meter in meters) {
      if (meter.typeLabel == '水') continue;
      final double? odd = meter.oddValue;
      if (odd == null || odd >= config.lowThreshold) continue;
      final DateTime now = DateTime.now();
      final String key =
          '${room.roomVerify}_${now.year}-${now.month}-${now.day}';
      if (config.lastLowAlertKey == key) return;
      config.lastLowAlertKey = key;
      await _service.saveConfig(config);
      await NotificationService().showLowElectricityNotification(
        roomName: shortRoomName(room.name),
        oddText: meter.odd,
        threshold: config.lowThreshold,
      );
      return;
    }
  }

  Future<void> _selectRoom(WanxiaoRoom room) async {
    final WanxiaoWaterConfig? config = _config;
    if (config == null || room.roomVerify == _selected?.roomVerify) return;
    setState(() {
      _selected = room;
      _meters = room.meters;
      _loading = true;
      _error = null;
    });
    await _loadDetail(config, room, _raw);
  }

  bool get _isLow {
    final WanxiaoWaterConfig? config = _config;
    if (config == null) return false;
    for (final WanxiaoMeter meter in _meters) {
      if (meter.typeLabel == '水') continue;
      final double? odd = meter.oddValue;
      if (odd != null && odd < config.lowThreshold) return true;
    }
    return false;
  }

  /// 今日用电：日报有今日记录用日报；否则用当前累计读数
  /// 减昨日日报累计读数估算（标注估算）。
  (double?, bool) get _todayUse {
    final DateTime now = DateTime.now();
    String fmt(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
    final String today = fmt(now);
    for (final WanxiaoDailyRecord d in _daily) {
      if (d.date == today) return (d.dayUse, false);
    }
    // h5 todayuse 优先。
    for (final WanxiaoMeter meter in _meters) {
      if (meter.typeLabel == '水') continue;
      final double? v = double.tryParse(meter.todayUse);
      if (v != null) return (v, false);
    }
    final String yesterday = fmt(now.subtract(const Duration(days: 1)));
    double? yesterdaySum;
    for (final WanxiaoDailyRecord d in _daily) {
      if (d.date == yesterday) yesterdaySum = d.sumUse;
    }
    if (yesterdaySum != null) {
      for (final WanxiaoMeter meter in _meters) {
        if (meter.typeLabel == '水') continue;
        final double? use = meter.useValue;
        if (use != null && use >= yesterdaySum) {
          return (use - yesterdaySum, true);
        }
      }
    }
    return (null, false);
  }

  double get _monthUse {
    final DateTime now = DateTime.now();
    final String prefix = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    double sum = 0;
    for (final WanxiaoDailyRecord d in _daily) {
      if (d.date.startsWith(prefix)) sum += d.dayUse;
    }
    final (double? today, bool estimated) = _todayUse;
    final String todayStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    if (estimated && today != null && todayStr.startsWith(prefix)) {
      sum += today;
    }
    return sum;
  }

  void _showRaw() {
    showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('原始数据（账号已打码）'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(
              _raw.isEmpty ? '暂无数据，先刷新一次。' : _raw,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: _raw));
              if (dialogContext.mounted) {
                ScaffoldMessenger.of(
                  dialogContext,
                ).showSnackBar(const SnackBar(content: Text('已复制原始数据')));
              }
            },
            child: const Text('复制'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('宿舍水电'),
        actions: <Widget>[
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: '宿舍水电设置',
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (BuildContext context) =>
                      const WanxiaoWaterSettingsScreen(),
                ),
              );
              if (mounted) _refresh();
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: _loading ? null : _refresh,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            if (_loading) const LinearProgressIndicator(minHeight: 2),
            if (_error != null) ...<Widget>[
              Card(
                elevation: 0,
                color: colorScheme.errorContainer.withValues(alpha: 0.5),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: SelectableText(_error!),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (_isLow) ...<Widget>[
              Card(
                elevation: 0,
                color: colorScheme.errorContainer,
                child: ListTile(
                  leading: Icon(
                    Icons.warning_amber_rounded,
                    color: colorScheme.error,
                  ),
                  title: const Text('电量不足，请及时充值'),
                  subtitle: Text(
                    '剩余电量已低于阈值 '
                    '${_fmtNum(_config?.lowThreshold ?? 10)} 度',
                  ),
                  trailing: FilledButton(
                    onPressed: () => openWanxiaoApp(context),
                    child: const Text('去缴费'),
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (_rooms.length > 1) ...<Widget>[
              Text('绑定房间', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _rooms
                    .map(
                      (WanxiaoRoom room) => ChoiceChip(
                        label: Text(shortRoomName(room.name)),
                        selected: room.roomVerify == _selected?.roomVerify,
                        onSelected: (_) => _selectRoom(room),
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: 16),
            ] else if (_selected != null) ...<Widget>[
              Text(
                shortRoomName(_selected!.name),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (_fromCache || _config?.cachedAtMs != null)
                Text(
                  '${_fromCache ? '缓存数据 · ' : ''}'
                  '更新于 ${_fmtTime(_config?.cachedAtMs)}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              const SizedBox(height: 12),
            ],
            if (_meters.isEmpty && !_loading && _error == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Text('暂无水电数据，下拉刷新试试。', textAlign: TextAlign.center),
              ),
            for (final WanxiaoMeter meter in _meters) ...<Widget>[
              _meterCard(theme, colorScheme, meter),
              const SizedBox(height: 12),
            ],
            if (_daily.isNotEmpty) ...<Widget>[
              _dailyCard(theme, colorScheme),
              const SizedBox(height: 12),
            ],
            FilledButton.icon(
              onPressed: () => openWanxiaoApp(context),
              icon: const Icon(Icons.payment_outlined),
              label: const Text('去缴费'),
            ),
            const SizedBox(height: 6),
            Text(
              '跳转完美校园 App 缴费；未安装时改打开官方一卡通网页。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            // 原始数据仅调试构建显示，正式版不展示。
            if (kDebugMode) ...<Widget>[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _showRaw,
                icon: const Icon(Icons.data_object_outlined),
                label: const Text('原始数据'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _meterCard(
    ThemeData theme,
    ColorScheme colorScheme,
    WanxiaoMeter meter,
  ) {
    final bool abnormal = meter.status == '0';
    final bool isWater = meter.typeLabel == '水';
    final String unit = isWater ? '吨' : '度';
    final String oddLabel = meter.typeLabel.isEmpty
        ? '剩余量'
        : isWater
        ? '剩余水量'
        : '剩余电量';
    final double? oddValue = meter.oddValue;
    final bool negative = oddValue != null && oddValue < 0;
    final List<(String, String)> rows = <(String, String)>[
      if (meter.todayUse.isNotEmpty) ('今日用量', '${meter.todayUse} $unit'),
      if (meter.use.isNotEmpty) ('累计读数', '${meter.use} $unit'),
      if (meter.sumBuy.isNotEmpty) ('累计购入', '${meter.sumBuy} $unit'),
      if (meter.status.isNotEmpty)
        (
          '运行状态',
          abnormal
              ? '异常/欠费'
              : meter.status == '1'
              ? '正常'
              : meter.status,
        ),
    ];
    return Card(
      elevation: 0,
      color: abnormal
          ? colorScheme.errorContainer.withValues(alpha: 0.5)
          : colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  isWater
                      ? Icons.water_drop_outlined
                      : Icons.bolt_outlined,
                  color: abnormal ? colorScheme.error : colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    meter.typeLabel.isEmpty ? meter.title : meter.typeLabel,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (meter.deviceName.isNotEmpty)
                  Text(
                    meter.deviceName,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            if (meter.odd.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: <Widget>[
                  Text(
                    oddLabel,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    meter.odd,
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: negative || abnormal
                          ? colorScheme.error
                          : colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    unit,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (negative)
                Text(
                  '服务器返回负数，可能为欠费/预存口径，请以完美校园为准。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.error,
                  ),
                ),
            ],
            if (rows.isNotEmpty) ...<Widget>[
              const Divider(height: 20),
              for (final (String label, String value) in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      Text(
                        label,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        value,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _dailyCard(ThemeData theme, ColorScheme colorScheme) {
    final List<WanxiaoDailyRecord> shown = _daily.length <= _dailyDays
        ? _daily
        : _daily.sublist(_daily.length - _dailyDays);
    final double maxUse = shown.fold<double>(
      0,
      (double m, WanxiaoDailyRecord d) => d.dayUse > m ? d.dayUse : m,
    );
    final (double? today, bool estimated) = _todayUse;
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
                Expanded(
                  child: Text('每日用电', style: theme.textTheme.titleMedium),
                ),
                ChoiceChip(
                  label: const Text('近7天'),
                  selected: _dailyDays == 7,
                  onSelected: (_) => setState(() => _dailyDays = 7),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('近30天'),
                  selected: _dailyDays == 30,
                  onSelected: (_) => setState(() => _dailyDays = 30),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '今日用电 ${today == null ? '--' : '${_fmtNum(today)} 度'}'
              '${estimated ? '（估算，日报未结算）' : ''}'
              ' · 本月累计 ${_fmtNum(_monthUse)} 度',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 14),
            // 柱状图（近7天全显，近30天横向滚动）
            SizedBox(
              height: 132,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                reverse: true,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: shown.map((WanxiaoDailyRecord d) {
                    final double h = maxUse <= 0
                        ? 4
                        : 8 + 84 * (d.dayUse / maxUse);
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: <Widget>[
                          Text(
                            _fmtNum(d.dayUse),
                            style: theme.textTheme.labelSmall,
                          ),
                          const SizedBox(height: 4),
                          Container(
                            width: 22,
                            height: h,
                            decoration: BoxDecoration(
                              color: colorScheme.primary.withValues(
                                alpha: 0.75,
                              ),
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(6),
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            d.date.substring(5),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
