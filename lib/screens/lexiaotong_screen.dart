/// 乐校通热水页面。
///
/// 功能入口在首页「图书馆选座」卡片下方；账号配置在设置页
/// 「乐校通账号」（只管登录/退出/记住密码），两者分开。
/// 开阀方式按 deviceVer 判定（4G 机服务器下发、蓝牙机 BLE），
/// 判定不确定时可手动选，默认蓝牙。协议参考开源项目
/// wjhwjhnb/dorm-hotwater（MIT），见 lexiaotong_service.dart。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../services/lexiaotong_ble.dart';
import '../services/lexiaotong_service.dart';

String _maskMobile(String mobile) {
  if (mobile.length < 7) return mobile;
  return '${mobile.substring(0, 3)}****${mobile.substring(mobile.length - 4)}';
}

String _maskMachineId(String id) {
  if (id.length <= 8) return id;
  return '${id.substring(0, 4)}****${id.substring(id.length - 4)}';
}

String _durationText(int openedAtMs) {
  final int seconds =
      (DateTime.now().millisecondsSinceEpoch - openedAtMs) ~/ 1000;
  if (seconds < 60) return '$seconds 秒';
  final int minutes = seconds ~/ 60;
  if (minutes < 60) return '$minutes 分 ${seconds % 60} 秒';
  return '${minutes ~/ 60} 小时 ${minutes % 60} 分';
}

/// 首页图书馆选座卡片下方的乐校通热水卡片。
class LexiaotongHomeCard extends StatefulWidget {
  const LexiaotongHomeCard({super.key});

  @override
  State<LexiaotongHomeCard> createState() => _LexiaotongHomeCardState();
}

class _LexiaotongHomeCardState extends State<LexiaotongHomeCard> {
  final LexiaotongService _service = LexiaotongService();
  LexiaotongConfig? _config;
  String? _statusText;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final LexiaotongConfig config = await _service.loadConfig();
    if (!mounted) return;
    setState(() {
      _config = config;
      _loading = config.isLoggedIn && config.hasDevice;
      _statusText = null;
    });
    if (!config.isLoggedIn || !config.hasDevice) return;
    try {
      final LexiaotongMachine? machine =
          await _service.refreshMachineStatus(config);
      if (!mounted) return;
      setState(() {
        _statusText = machine?.statusText;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _open() async {
    final LexiaotongConfig? config = _config;
    if (config == null || !config.isLoggedIn) {
      // 未配置账号：引导去设置里的乐校通账号配置。
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (BuildContext context) =>
              const LexiaotongAccountScreen(),
        ),
      );
    } else {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (BuildContext context) => const LexiaotongScreen(),
        ),
      );
    }
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final LexiaotongConfig? config = _config;

    String subtitle;
    if (config == null) {
      subtitle = '正在加载…';
    } else if (!config.isLoggedIn) {
      subtitle = '未配置账号，点此去设置里登录';
    } else if (!config.hasDevice) {
      subtitle = '已登录，点此选择宿舍设备';
    } else if (config.hasOpenRecord) {
      subtitle =
          '${config.machineName} · 使用中，已开阀 ${_durationText(config.openedAtMs!)}';
    } else if (_loading) {
      subtitle = '${config.machineName} · 正在查询状态…';
    } else if (_statusText != null) {
      subtitle = '${config.machineName} · $_statusText';
    } else {
      subtitle = '${config.machineName} · 点此开/关阀';
    }

    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ListTile(
        leading: Icon(Icons.water_drop_outlined, color: colorScheme.primary),
        title: const Text('乐校通热水'),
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

/// 登录面板（手机号 + 密码 + 图片验证码手动输入，不做 OCR；
/// 密码默认不保存，勾选「记住密码」才存本机仅用于预填）。
class _LoginPanel extends StatefulWidget {
  final LexiaotongService service;
  final LexiaotongConfig config;
  final VoidCallback onLoggedIn;
  const _LoginPanel({
    required this.service,
    required this.config,
    required this.onLoggedIn,
  });

  @override
  State<_LoginPanel> createState() => _LoginPanelState();
}

class _LoginPanelState extends State<_LoginPanel> {
  late final TextEditingController _mobile;
  late final TextEditingController _password;
  final TextEditingController _captcha = TextEditingController();
  bool _remember = false;
  bool _busy = false;
  Uint8List? _captchaImage;
  String? _error;

  @override
  void initState() {
    super.initState();
    _mobile = TextEditingController(text: widget.config.mobile);
    _remember = widget.config.rememberPassword;
    _password = TextEditingController(
      text: _remember ? widget.config.savedPassword : '',
    );
    if (_mobile.text.length == 11) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _fetchCaptcha());
    }
  }

  @override
  void dispose() {
    _mobile.dispose();
    _password.dispose();
    _captcha.dispose();
    super.dispose();
  }

  Future<void> _fetchCaptcha() async {
    final String mobile = _mobile.text.trim();
    if (mobile.length != 11) {
      setState(() => _error = '请先输入 11 位手机号，再获取验证码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final Uint8List image =
          await widget.service.fetchCaptcha(widget.config, mobile);
      if (!mounted) return;
      setState(() {
        _captchaImage = image;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _busy = false;
      });
    }
  }

  Future<void> _login() async {
    final String mobile = _mobile.text.trim();
    final String password = _password.text;
    final String code = _captcha.text.trim();
    if (mobile.length != 11 || password.isEmpty || code.isEmpty) {
      setState(() => _error = '手机号、密码、验证码都要填');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // 只提交一次：密码错误会消耗尝试次数，绝不自动重试。
      await widget.service.login(
        widget.config,
        mobile: mobile,
        password: password,
        captchaCode: code,
        rememberPassword: _remember,
      );
      if (!mounted) return;
      widget.onLoggedIn();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _busy = false;
        _captcha.clear();
      });
      // 验证码大概率已失效，刷新一张（不消耗密码尝试次数）。
      _fetchCaptcha();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        TextField(
          controller: _mobile,
          keyboardType: TextInputType.phone,
          maxLength: 11,
          decoration: const InputDecoration(
            labelText: '乐校通手机号',
            border: OutlineInputBorder(),
            counterText: '',
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _password,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: '乐校通密码',
            border: OutlineInputBorder(),
            helperText: '密码错误次数有限，请一次输对；不要把密码发给任何人',
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _captcha,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '图片验证码',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 12),
            if (_captchaImage != null)
              GestureDetector(
                onTap: _busy ? null : _fetchCaptcha,
                child: Image.memory(
                  _captchaImage!,
                  height: 52,
                  width: 110,
                  fit: BoxFit.contain,
                ),
              ),
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: '换一张验证码',
              onPressed: _busy ? null : _fetchCaptcha,
            ),
          ],
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _remember,
          onChanged: (bool? v) => setState(() => _remember = v ?? false),
          title: const Text('记住密码（仅存本机，用于预填；验证码仍需手动输入）'),
        ),
        if (_error != null) ...<Widget>[
          Text(_error!, style: TextStyle(color: colorScheme.error)),
          const SizedBox(height: 12),
        ],
        FilledButton(
          onPressed: _busy ? null : _login,
          child: Text(_busy ? '处理中…' : '登录乐校通'),
        ),
      ],
    );
  }
}

/// 设置页「乐校通账号」：只管登录/退出/记住密码，配置跟随当前萍苑通账号。
class LexiaotongAccountScreen extends StatefulWidget {
  const LexiaotongAccountScreen({super.key});

  @override
  State<LexiaotongAccountScreen> createState() =>
      _LexiaotongAccountScreenState();
}

class _LexiaotongAccountScreenState extends State<LexiaotongAccountScreen> {
  final LexiaotongService _service = LexiaotongService();
  LexiaotongConfig? _config;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final LexiaotongConfig config = await _service.loadConfig();
    if (mounted) setState(() => _config = config);
  }

  @override
  Widget build(BuildContext context) {
    final LexiaotongConfig? config = _config;
    return Scaffold(
      appBar: AppBar(title: const Text('乐校通账号')),
      body: config == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: <Widget>[
                Text(
                  '配置跟随当前萍苑通账号，切换账号互不串号。'
                  '功能入口在首页「乐校通热水」卡片。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 16),
                if (config.isLoggedIn) ...<Widget>[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.check_circle_outline),
                    title: Text('已登录 ${_maskMobile(config.mobile)}'),
                    subtitle: Text(
                      config.hasDevice
                          ? '常用设备：${config.machineName}（${config.machineAddress}）'
                          : '尚未选择常用设备，去首页卡片里选',
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () async {
                      await _service.logout(config);
                      if (mounted) setState(() {});
                    },
                    child: const Text('退出乐校通登录'),
                  ),
                  const SizedBox(height: 24),
                  const Text('重新登录（会话失效时）'),
                  const SizedBox(height: 12),
                ],
                _LoginPanel(
                  service: _service,
                  config: config,
                  onLoggedIn: () {
                    setState(() {});
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('乐校通登录成功')),
                    );
                  },
                ),
              ],
            ),
    );
  }
}

/// 乐校通热水主页面：常用设备、状态、开/关阀、选设备、诊断。
class LexiaotongScreen extends StatefulWidget {
  const LexiaotongScreen({super.key});

  @override
  State<LexiaotongScreen> createState() => _LexiaotongScreenState();
}

class _LexiaotongScreenState extends State<LexiaotongScreen>
    with WidgetsBindingObserver {
  final LexiaotongService _service = LexiaotongService();
  late final LexiaotongBle _ble = LexiaotongBle(_service);
  LexiaotongConfig? _config;
  String? _machineStatus;
  String? _valveStatus;
  String? _error;
  bool _busy = false;
  String _progress = '';
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && (_config?.hasOpenRecord ?? false)) setState(() {});
    });
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 回到前台自动刷新：微信端操作后切回来同步状态。
    if (state == AppLifecycleState.resumed) _refreshStatus();
  }

  Future<void> _load() async {
    final LexiaotongConfig config = await _service.loadConfig();
    if (!mounted) return;
    setState(() => _config = config);
    _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    final LexiaotongConfig? config = _config;
    if (config == null || !config.isLoggedIn || !config.hasDevice || _busy) {
      return;
    }
    try {
      final LexiaotongMachine? machine =
          await _service.refreshMachineStatus(config);
      String? valveStatus;
      if (config.communicationVal.isNotEmpty) {
        valveStatus = await _service.fetchValveStatus(config);
      }
      if (!mounted) return;
      setState(() {
        _machineStatus = machine?.statusText;
        _valveStatus = valveStatus;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  Future<ScanResult?> _chooseBleDevice(List<ScanResult> candidates) {
    return showDialog<ScanResult>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('选择水控器'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: candidates.length,
            itemBuilder: (BuildContext context, int index) {
              final ScanResult r = candidates[index];
              final String mac = r.device.remoteId.str.toUpperCase();
              final String name = r.advertisementData.advName.isNotEmpty
                  ? r.advertisementData.advName
                  : r.device.platformName;
              return ListTile(
                title: Text(name.isEmpty ? '未知设备' : name),
                subtitle: Text(
                  'MAC 后四位 ${mac.replaceAll(':', '').substring(mac.replaceAll(':', '').length - 4)} · 信号 ${r.rssi} dBm',
                ),
                onTap: () => Navigator.pop(context, r),
              );
            },
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  Future<void> _openValve() async {
    final LexiaotongConfig config = _config!;
    final bool ble = config.effectiveOpenMode == 'ble';
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('确认开阀'),
        content: Text(
          '将通过${ble ? '蓝牙' : '服务器'}打开「${config.machineName}」的热水阀，'
          '用水会按乐校通正常计费扣费。确认吗？',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认开阀'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _progress = ble ? '准备蓝牙开阀…' : '正在开阀…';
    });
    try {
      if (ble) {
        await _ble.openValveBle(
          config,
          onProgress: (String stage) {
            if (mounted) setState(() => _progress = stage);
          },
          chooseDevice: _chooseBleDevice,
        );
      } else {
        await _service.openValve(config);
      }
      if (!mounted) return;
      _snack('开阀成功，水可以用了');
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = '';
        });
        _refreshStatus();
      }
    }
  }

  Future<void> _closeValve() async {
    final LexiaotongConfig config = _config!;
    final bool ble = config.effectiveOpenMode == 'ble';
    if (!ble && config.communicationVal.isEmpty) {
      final bool? go = await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: const Text('本地没有开阀记录'),
          content: const Text(
            '这台设备可能是在微信端开的阀。服务器关阀需要开阀时下发的凭证，'
            '本地没有，可能关不掉，需要回微信端结算。仍要尝试关阀吗？',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('去微信端结算'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('仍尝试关阀'),
            ),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _progress = ble ? '准备蓝牙关阀…' : '正在关阀…';
    });
    try {
      if (ble) {
        await _ble.closeValveBle(
          config,
          onProgress: (String stage) {
            if (mounted) setState(() => _progress = stage);
          },
          chooseDevice: _chooseBleDevice,
        );
      } else {
        await _service.closeValve(config);
      }
      if (!mounted) return;
      _snack('关阀成功，已结算');
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = '';
        });
        _refreshStatus();
      }
    }
  }

  Future<void> _selectDevice() async {
    final LexiaotongConfig config = _config!;
    final bool? changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
        builder: (BuildContext context) =>
            _SelectDeviceScreen(service: _service, config: config),
      ),
    );
    if (changed == true && mounted) {
      setState(() {
        _machineStatus = null;
        _valveStatus = null;
        _error = null;
      });
      _refreshStatus();
    }
  }

  void _showDiagnostics() {
    final LexiaotongConfig config = _config!;
    final String bleMacTail = config.bleMac.isEmpty
        ? '未绑定'
        : config.bleMac
            .replaceAll(':', '')
            .substring(config.bleMac.replaceAll(':', '').length - 4);
    showDialog<void>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('诊断信息'),
        content: SingleChildScrollView(
          child: SelectableText(
            '学校：${config.schoolName.isEmpty ? '未知' : config.schoolName}\n'
            '账号：${_maskMobile(config.mobile)}\n'
            '设备：${config.machineName}（${config.machineAddress}）\n'
            'machineId：${_maskMachineId(config.machineId)}\n'
            'deviceVer：${config.deviceVer.isEmpty ? '未知' : config.deviceVer}\n'
            '设备类型判定：${config.deviceTypeText}\n'
            '开阀方式：${config.effectiveOpenMode == 'ble' ? '蓝牙' : '服务器'}'
            '${config.openMode.isEmpty ? '（自动）' : '（手动选择）'}\n'
            '蓝牙设备：${config.bleName.isEmpty ? '未知' : config.bleName}'
            '（MAC 后四位 $bleMacTail）\n'
            '业务域名：${config.baseUrl.isEmpty ? '未知' : config.baseUrl}\n'
            '最近接口：${config.lastAction} '
            'Code=${config.lastCode ?? '-'} ${config.lastMessage}\n'
            '最近蓝牙：${config.lastBleResult.isEmpty ? '无' : config.lastBleResult}',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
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
    final LexiaotongConfig? config = _config;
    return Scaffold(
      appBar: AppBar(
        title: const Text('乐校通热水'),
        actions: <Widget>[
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新状态',
            onPressed: _busy ? null : _refreshStatus,
          ),
          IconButton(
            icon: const Icon(Icons.info_outline),
            tooltip: '诊断信息',
            onPressed: config == null ? null : _showDiagnostics,
          ),
        ],
      ),
      body: config == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: <Widget>[
                if (!config.isLoggedIn) ...<Widget>[
                  const Text('尚未登录乐校通。账号配置在设置页「乐校通账号」，也可以直接在这里登录：'),
                  const SizedBox(height: 16),
                  _LoginPanel(
                    service: _service,
                    config: config,
                    onLoggedIn: () {
                      setState(() {});
                      _snack('乐校通登录成功');
                    },
                  ),
                ] else if (!config.hasDevice) ...<Widget>[
                  Text('已登录 ${_maskMobile(config.mobile)}，还没有常用设备。'),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _busy ? null : _selectDevice,
                    child: const Text('选择宿舍设备'),
                  ),
                ] else ...<Widget>[
                  Card(
                    elevation: 0,
                    color: colorScheme.surfaceContainerLow,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: ListTile(
                      leading: Icon(
                        Icons.water_drop_outlined,
                        color: colorScheme.primary,
                      ),
                      title: Text(config.machineName),
                      subtitle: Text(
                        '${config.machineAddress}\n'
                        '${config.deviceTypeText} · '
                        '${config.effectiveOpenMode == 'ble' ? '蓝牙开阀' : '服务器开阀'}',
                      ),
                      isThreeLine: true,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    config.hasOpenRecord
                        ? '状态：使用中（本机开阀，已开 ${_durationText(config.openedAtMs!)}）'
                        : '状态：${_valveStatus ?? _machineStatus ?? '未知，点右上角刷新'}',
                    style: theme.textTheme.titleMedium,
                  ),
                  if (_machineStatus != null &&
                      _machineStatus!.contains('使用') &&
                      !config.hasOpenRecord) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      '设备显示使用中，但本地没有开阀记录（可能是在微信端开的）。'
                      '蓝牙关阀可直接尝试；服务器关阀可能需回微信端结算。',
                      style: TextStyle(color: colorScheme.error),
                    ),
                  ],
                  const SizedBox(height: 16),
                  SegmentedButton<String>(
                    segments: const <ButtonSegment<String>>[
                      ButtonSegment<String>(
                        value: '',
                        label: Text('自动判定'),
                      ),
                      ButtonSegment<String>(
                        value: 'ble',
                        label: Text('蓝牙开阀'),
                      ),
                      ButtonSegment<String>(
                        value: 'server',
                        label: Text('服务器开阀'),
                      ),
                    ],
                    selected: <String>{config.openMode},
                    onSelectionChanged: _busy
                        ? null
                        : (Set<String> selection) async {
                            config.openMode = selection.first;
                            await _service.saveConfig(config);
                            if (mounted) setState(() {});
                          },
                  ),
                  const SizedBox(height: 20),
                  if (_busy) ...<Widget>[
                    const LinearProgressIndicator(),
                    const SizedBox(height: 8),
                    Text(_progress),
                    const SizedBox(height: 16),
                  ],
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _busy ? null : _openValve,
                          icon: const Icon(Icons.water_drop),
                          label: const Text('开阀'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : _closeValve,
                          icon: const Icon(Icons.water_drop_outlined),
                          label: const Text('关阀结算'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: _busy ? null : _selectDevice,
                    child: const Text('更换常用设备'),
                  ),
                ],
                if (_error != null) ...<Widget>[
                  const SizedBox(height: 16),
                  Text(_error!, style: TextStyle(color: colorScheme.error)),
                  if (_error!.contains('Code=-44')) ...<Widget>[
                    const SizedBox(height: 8),
                    const Text('会话已失效，请到设置页「乐校通账号」重新登录（验证码需手动输入）。'),
                  ],
                ],
                const SizedBox(height: 24),
                TextButton(
                  onPressed: config == null ? null : _showDiagnostics,
                  child: const Text('原始数据 / 诊断'),
                ),
              ],
            ),
    );
  }
}

/// 选设备：学校 → 区域/楼栋/楼层逐级 → 宿舍（可搜索、重名全列）
/// → 设备列表 → 保存为常用设备。
class _SelectDeviceScreen extends StatefulWidget {
  final LexiaotongService service;
  final LexiaotongConfig config;
  const _SelectDeviceScreen({required this.service, required this.config});

  @override
  State<_SelectDeviceScreen> createState() => _SelectDeviceScreenState();
}

class _SelectDeviceScreenState extends State<_SelectDeviceScreen> {
  bool _loading = true;
  bool _busy = false;
  String? _error;
  List<LexiaotongSchool> _schools = const <LexiaotongSchool>[];
  LexiaotongSchool? _school;
  List<LexiaotongArea> _areaRoots = const <LexiaotongArea>[];
  final List<LexiaotongArea> _areaStack = <LexiaotongArea>[];
  List<LexiaotongRoom>? _rooms;
  String _roomQuery = '';
  LexiaotongRoom? _room;
  List<LexiaotongMachine>? _machines;

  @override
  void initState() {
    super.initState();
    _loadSchools();
  }

  Future<void> _loadSchools() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final List<LexiaotongSchool> schools =
          await widget.service.fetchSchools(widget.config);
      if (!mounted) return;
      setState(() {
        _schools = schools;
        _loading = false;
      });
      if (schools.length == 1) _pickSchool(schools.first);
      if (schools.isEmpty) {
        setState(
          () => _error =
              '服务器没有返回学校列表。请返回上一页打开「原始数据 / 诊断」，'
              '把诊断信息截图发回排查（诊断里有最近一次接口结果）',
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _pickSchool(LexiaotongSchool school) async {
    setState(() {
      _school = school;
      _loading = true;
      _error = null;
      _areaStack.clear();
      _rooms = null;
      _room = null;
      _machines = null;
    });
    try {
      String investorId = school.investorId;
      if (investorId.isEmpty) {
        investorId =
            await widget.service.fetchInvestorId(widget.config, school.schoolId);
      }
      widget.config.schoolId = school.schoolId;
      widget.config.schoolName = school.schoolName;
      widget.config.investorId = investorId;
      await widget.service.saveConfig(widget.config);
      final List<LexiaotongArea> areas =
          await widget.service.fetchAreas(widget.config, school.schoolId);
      if (!mounted) return;
      setState(() {
        _areaRoots = areas;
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

  List<LexiaotongArea> get _currentAreas =>
      _areaStack.isEmpty ? _areaRoots : _areaStack.last.children;

  Future<void> _pickArea(LexiaotongArea area) async {
    if (!area.isLeaf) {
      setState(() => _areaStack.add(area));
      return;
    }
    await _loadRooms(area.id);
  }

  Future<void> _loadRooms(String floorId) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final List<LexiaotongRoom> rooms =
          await widget.service.fetchRooms(widget.config, floorId);
      if (!mounted) return;
      setState(() {
        _rooms = rooms;
        _roomQuery = '';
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

  /// 全校搜房号：逐层扫描全部宿舍，重名全部列出不做过滤。
  Future<void> _searchAllRooms() async {
    final List<LexiaotongArea> leaves = <LexiaotongArea>[];
    void walk(List<LexiaotongArea> nodes) {
      for (final LexiaotongArea node in nodes) {
        if (node.isLeaf) {
          leaves.add(node);
        } else {
          walk(node.children);
        }
      }
    }

    walk(_areaRoots);
    setState(() {
      _busy = true;
      _error = null;
    });
    final List<LexiaotongRoom> all = <LexiaotongRoom>[];
    try {
      for (final LexiaotongArea leaf in leaves) {
        all.addAll(await widget.service.fetchRooms(widget.config, leaf.id));
      }
      if (!mounted) return;
      setState(() {
        _rooms = all;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _busy = false;
      });
    }
  }

  Future<void> _pickRoom(LexiaotongRoom room) async {
    setState(() {
      _room = room;
      _loading = true;
      _error = null;
      _machines = null;
    });
    try {
      final List<LexiaotongMachine> machines =
          await widget.service.fetchMachines(
        widget.config,
        schoolId: widget.config.schoolId,
        investorId: widget.config.investorId,
        siteId: room.siteId,
        siteFlag: room.siteFlag,
      );
      if (!mounted) return;
      setState(() {
        _machines = machines;
        _loading = false;
      });
      if (machines.isEmpty) {
        setState(() => _error = '这个宿舍下没有返回设备');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _pickMachine(LexiaotongMachine machine) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final String deviceVer =
          await widget.service.enrichDeviceVer(widget.config, machine);
      final LexiaotongConfig config = widget.config;
      config.machineId = machine.machineId;
      config.machineName = machine.machineName.isNotEmpty
          ? machine.machineName
          : (_room?.name ?? '热水设备');
      config.machineAddress = machine.addressMsg.isNotEmpty
          ? machine.addressMsg
          : (_room?.address ?? '');
      config.deviceVer = deviceVer;
      config.siteId = _room?.siteId ?? '';
      config.siteFlag = _room?.siteFlag ?? 0;
      // 换设备后旧的开阀记录/蓝牙绑定不再适用。
      config.communicationVal = '';
      config.openedAtMs = null;
      config.modeValue = 0;
      config.bleMac = machine.mac.toUpperCase();
      config.bleName = '';
      await widget.service.saveConfig(config);
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final List<Widget> children = <Widget>[];

    if (_error != null) {
      children.add(
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(_error!, style: TextStyle(color: colorScheme.error)),
        ),
      );
    }
    if (_loading || _busy) {
      children.add(
        const Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    } else if (_machines != null) {
      children.add(
        ListTile(
          title: Text(_room?.address ?? '选择设备'),
          subtitle: const Text('点选一台保存为常用设备'),
          trailing: TextButton(
            onPressed: () => setState(() {
              _machines = null;
              _room = null;
            }),
            child: const Text('返回宿舍'),
          ),
        ),
      );
      for (final LexiaotongMachine machine in _machines!) {
        children.add(
          ListTile(
            leading: const Icon(Icons.water_drop_outlined),
            title: Text(machine.machineName),
            subtitle: Text(
              '${machine.addressMsg}\n状态：${machine.statusText}'
              '${machine.deviceVer.isNotEmpty ? ' · deviceVer ${machine.deviceVer}' : ''}',
            ),
            isThreeLine: true,
            onTap: () => _pickMachine(machine),
          ),
        );
      }
    } else if (_rooms != null) {
      final List<LexiaotongRoom> filtered = _roomQuery.isEmpty
          ? _rooms!
          : _rooms!
              .where(
                (LexiaotongRoom r) =>
                    r.name.contains(_roomQuery) ||
                    r.address.contains(_roomQuery),
              )
              .toList();
      children.add(
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            decoration: InputDecoration(
              labelText: '搜索房号（共 ${_rooms!.length} 间，重名全部列出）',
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.search),
            ),
            onChanged: (String v) => setState(() => _roomQuery = v.trim()),
          ),
        ),
      );
      for (final LexiaotongRoom room in filtered) {
        children.add(
          ListTile(
            leading: const Icon(Icons.meeting_room_outlined),
            title: Text(room.name),
            subtitle: Text(room.address),
            onTap: () => _pickRoom(room),
          ),
        );
      }
    } else if (_school == null) {
      children.add(const ListTile(title: Text('选择学校')));
      for (final LexiaotongSchool school in _schools) {
        children.add(
          ListTile(
            leading: const Icon(Icons.school_outlined),
            title: Text(
              school.schoolName.isEmpty ? school.schoolId : school.schoolName,
            ),
            onTap: () => _pickSchool(school),
          ),
        );
      }
    } else {
      children.add(
        ListTile(
          title: Text(
            _areaStack.isEmpty
                ? (_school!.schoolName.isEmpty
                    ? '选择区域/楼栋'
                    : _school!.schoolName)
                : _areaStack.map((LexiaotongArea a) => a.name).join(' / '),
          ),
          subtitle: const Text('逐级选择区域、楼栋、楼层'),
          trailing: _areaStack.isEmpty
              ? null
              : TextButton(
                  onPressed: () => setState(() => _areaStack.removeLast()),
                  child: const Text('上一级'),
                ),
        ),
      );
      children.add(
        ListTile(
          leading: const Icon(Icons.search),
          title: const Text('全校搜房号'),
          subtitle: const Text('扫描全部楼层宿舍后按房号搜索（重名全列）'),
          onTap: _searchAllRooms,
        ),
      );
      for (final LexiaotongArea area in _currentAreas) {
        children.add(
          ListTile(
            leading: Icon(
              area.isLeaf
                  ? Icons.meeting_room_outlined
                  : Icons.apartment_outlined,
            ),
            title: Text(area.name),
            trailing: area.isLeaf
                ? null
                : const Icon(Icons.chevron_right_rounded),
            onTap: () => _pickArea(area),
          ),
        );
      }
    }

    return Scaffold(
      appBar: AppBar(title: const Text('选择宿舍设备')),
      body: ListView(children: children),
    );
  }
}
