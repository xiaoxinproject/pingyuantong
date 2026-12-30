/// 学校应用页面：只展示 8 个入口（意见通、维修申报、智慧学工、
/// 事务中心、心理健康平台、教务系统、移动迎新、一卡通），按
/// I萍院 原生分类分组。待办/用户信息/首页模块等区块已按小新
/// 要求删除；未配置 I萍院 账号时只显示去账号管理配置的引导。
/// I萍院 账号本身在账号管理里配置，与本页功能入口分开。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../models/account.dart';
import '../services/account_manager.dart';
import '../services/ydxy_service.dart';
import 'account_manage_screen.dart';

class YdxyLoginScreen extends StatefulWidget {
  const YdxyLoginScreen({super.key});

  @override
  State<YdxyLoginScreen> createState() => _YdxyLoginScreenState();
}

class _YdxyLoginScreenState extends State<YdxyLoginScreen> {
  final YdxyService _service = YdxyService();
  final AccountManager _accountManager = AccountManager();

  /// 自动重登单飞守卫：并发失效时只重登一次，
  /// 防多次 login 互相覆盖会话（aesKey/onlyCode 不一致）。
  Future<void>? _reloginInFlight;

  YdxySession? _session;
  bool _loading = true;
  bool _appsLoading = false;
  bool _sessionDead = false;
  String? _error;
  List<YdxyAppEntry> _apps = YdxyService.curatedAppEntries(const []);

  /// 入口 SVG 图标（assets/icons/school/，统一 48 viewBox、
  /// Google Material 实心字形、单色无底色）。颜色不写死在
  /// SVG 里，渲染时用主题色染色：底 primaryContainer、
  /// 字形 onPrimaryContainer，跟随莫奈动态取色与深浅色，
  /// 与整个应用主题保持一致。赣青二课入口待抓包打通后
  /// 加入 curated 列表，图标先备好。
  static const Map<String, String> _iconAssets = {
    '教务系统': 'assets/icons/school/jiaowu.svg',
    '移动迎新': 'assets/icons/school/yingxin.svg',
    '智慧学工': 'assets/icons/school/xuegong.svg',
    '心理健康平台': 'assets/icons/school/xinli.svg',
    '事务中心': 'assets/icons/school/shiwu.svg',
    '赣青二课': 'assets/icons/school/ganqing.svg',
    '一卡通': 'assets/icons/school/yikatong.svg',
    '维修申报': 'assets/icons/school/weixiu.svg',
    '意见通': 'assets/icons/school/yijian.svg',
  };

  @override
  void initState() {
    super.initState();
    _init();
  }

  /// 与账号管理同步：会话必须属于当前账号的 I萍院 配置，
  /// 否则视为未配置并清除旧会话，防多账号切换串号；
  /// 旧版单独登录的会话仅在学号与当前账号一致时迁移。
  Future<void> _init() async {
    await _accountManager.init();
    var session = await _service.loadSession();
    final active = _accountManager.activeAccount;
    var config = active?.ydxy;

    if (session != null && config == null && active != null) {
      if (session.userId == active.username) {
        config = YdxyAccount(
          username: session.userId,
          password: '',
          displayName: session.name.isEmpty ? null : session.name,
        );
        await _accountManager.updateYdxy(active.id, config);
      } else {
        // 旧会话不属于当前账号：清除，防串号
        await _service.logout();
        session = null;
      }
    }

    if (config != null &&
        session != null &&
        session.userId != config.username) {
      // 会话与当前账号配置不一致（切换账号后残留）：清除
      await _service.logout();
      session = null;
    }

    if (config != null && config.password.isNotEmpty && session == null) {
      final result = await _service.login(config.username, config.password);
      if (result is YdxyLoginSuccess) {
        session = result.session;
      } else if (result is YdxyLoginFailure) {
        _error = result.code.isEmpty
            ? '自动登录失败：${result.message}'
            : '自动登录失败：[${result.code}] ${result.message}';
      }
    }

    if (!mounted) return;
    setState(() {
      _session = session;
      _loading = false;
      _sessionDead = false;
    });
    if (session != null) _loadApps(session);
  }

  /// 拉 allList 仅为匹配 8 入口原始字段并检测会话失效；
  /// 页面不展示任何列表以外的内容。
  Future<void> _loadApps(
    YdxySession session, {
    bool allowRelogin = true,
  }) async {
    if (mounted) setState(() => _appsLoading = true);
    final result = await _service.callEncrypted(session, '/api/app/allList');
    if (!mounted) return;
    setState(() {
      _appsLoading = false;
      _sessionDead = result.sessionDead;
      _apps = YdxyService.curatedAppEntries(
        result.ok ? YdxyService.parseAppEntries(result.data) : const [],
      );
    });
    if (result.sessionDead && allowRelogin) {
      await _relogin();
    }
  }

  Future<void> _relogin() async {
    if (_reloginInFlight != null) {
      await _reloginInFlight;
      return;
    }
    final config = _accountManager.activeAccount?.ydxy;
    if (config == null || config.password.isEmpty) return;
    final future = () async {
      final result = await _service.login(config.username, config.password);
      if (!mounted) return;
      if (result is YdxyLoginSuccess) {
        setState(() {
          _session = result.session;
          _error = null;
        });
        await _loadApps(result.session, allowRelogin: false);
      } else if (result is YdxyLoginFailure) {
        setState(() {
          _error = result.code.isEmpty
              ? '自动重新登录失败：${result.message}'
              : '自动重新登录失败：[${result.code}] ${result.message}';
        });
      }
    }();
    _reloginInFlight = future;
    try {
      await future;
    } finally {
      if (identical(_reloginInFlight, future)) _reloginInFlight = null;
    }
  }

  Future<void> _openAccountManage() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            const AccountManageScreen(openYdxyConfigForActive: true),
      ),
    );
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
      _init();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('学校应用'),
        actions: [
          if (_session != null)
            IconButton(
              icon: _appsLoading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
              tooltip: '刷新',
              onPressed: _appsLoading ? null : () => _loadApps(_session!),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _session == null
          ? _buildGuide(theme)
          : RefreshIndicator(
              onRefresh: () => _loadApps(_session!),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  if (_sessionDead) _buildDeadGuide(theme),
                  ..._buildGroups(theme),
                ],
              ),
            ),
    );
  }

  /// 未配置/未登录引导：学校应用页除 8 入口外唯一允许的内容。
  Widget _buildGuide(ThemeData theme) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          elevation: 0,
          color: theme.colorScheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('尚未配置 I萍院 账号', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                Text(
                  _error ??
                      '配置后这里会展示意见通、维修申报、一卡通等'
                          '学校应用入口。I萍院 账号在账号管理里配置，'
                          '与教务、学习通账号并行。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: _error != null
                        ? theme.colorScheme.error
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _openAccountManage,
                  icon: const Icon(Icons.manage_accounts_outlined),
                  label: const Text('去账号管理配置 I萍院 账号'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 会话失效且无法自动重登时的引导（替代入口展示前的提示）。
  Widget _buildDeadGuide(ThemeData theme) {
    final config = _accountManager.activeAccount?.ydxy;
    final hasPassword = config != null && config.password.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card(
        elevation: 0,
        color: theme.colorScheme.errorContainer.withValues(alpha: 0.5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _error ??
                    (hasPassword
                        ? 'I萍院 登录已失效，自动重新登录未恢复，'
                              '可下拉刷新重试。'
                        : 'I萍院 登录已失效，且账号管理里没有保存密码，'
                              '请补填后回到本页。'),
              ),
              if (!hasPassword) ...[
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _openAccountManage,
                  child: const Text('去账号管理补填密码'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildGroups(ThemeData theme) {
    final groups = <String, List<YdxyAppEntry>>{};
    for (final entry in _apps) {
      groups.putIfAbsent(entry.group, () => []).add(entry);
    }
    final widgets = <Widget>[];
    for (final group in groups.entries) {
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 12),
          child: Text(
            group.key,
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
      widgets.add(
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          // 固定行高：所有分类、所有格子大小高度一致对齐
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 4,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            mainAxisExtent: 104,
          ),
          itemCount: group.value.length,
          itemBuilder: (context, index) =>
              _buildAppTile(theme, group.value[index]),
        ),
      );
    }
    return widgets;
  }

  Widget _buildAppTile(ThemeData theme, YdxyAppEntry entry) {
    final asset = _iconAssets[entry.name];
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _openApp(entry),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.start,
        children: [
          const SizedBox(height: 6),
          // 图标容器同尺寸：56x56。底色与字形都取主题色
          // （primaryContainer / onPrimaryContainer），与
          // Material 3 动态取色、深浅色模式保持一致。
          SizedBox(
            width: 56,
            height: 56,
            child: asset != null
                ? Container(
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    padding: const EdgeInsets.all(11),
                    child: SvgPicture.asset(
                      asset,
                      colorFilter: ColorFilter.mode(
                        theme.colorScheme.onPrimaryContainer,
                        BlendMode.srcIn,
                      ),
                    ),
                  )
                : _appFallbackIcon(theme, entry),
          ),
          const SizedBox(height: 6),
          // 名称区固定高度：单行/两行（心理健康平台）不撑高格子
          SizedBox(
            height: 32,
            child: Text(
              entry.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(height: 1.25),
            ),
          ),
        ],
      ),
    );
  }

  Widget _appFallbackIcon(ThemeData theme, YdxyAppEntry entry) {
    return Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      alignment: Alignment.center,
      child: Text(
        entry.name.isEmpty ? '?' : entry.name.substring(0, 1),
        style: theme.textTheme.titleMedium?.copyWith(
          color: theme.colorScheme.onPrimaryContainer,
        ),
      ),
    );
  }

  void _openApp(YdxyAppEntry entry) {
    final session = _session;
    final target = _service.openTarget(entry, session);
    if (target == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${entry.name}暂未打通打开方式')));
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _YdxyWebScreen(
          title: entry.name,
          entry: entry,
          url: target.url,
          kind: target.kind,
          // CAS 跳转需带 ydxy 鉴权头/cookie（HAR 实测原生行为）
          headers: target.needsAuthHeaders && session != null
              ? _service.webAuthHeaders(session)
              : const {},
          cookieValues: target.needsAuthHeaders && session != null
              ? {
                  'accessToken': _service.webAuthHeaders(
                    session,
                  )['access-token']!,
                  'uniqueCode': session.onlyCode,
                }
              : const {},
        ),
      ),
    );
  }
}

/// 原始数据查看页：解密后的 JSON 原文，供真机反馈排查结构。
class _RawDataScreen extends StatelessWidget {
  final String title;
  final String summary;
  final String rawText;

  const _RawDataScreen({
    required this.title,
    required this.summary,
    required this.rawText,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy_outlined),
            tooltip: '复制',
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(
                  text: [
                    if (summary.isNotEmpty) '结构摘要：$summary',
                    rawText,
                  ].join('\n\n'),
                ),
              );
              if (context.mounted) {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(const SnackBar(content: Text('已复制原始数据')));
              }
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (summary.isNotEmpty) ...[
            Text('结构摘要：$summary', style: theme.textTheme.bodyMedium),
            const SizedBox(height: 12),
          ],
          SelectableText(
            rawText.isEmpty ? '（空）' : rawText,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ],
      ),
    );
  }
}

/// 应用中心 H5 通用 WebView 页。
///
/// 登录态经 URL 的加密 user_parm 传入（见
/// YdxyService.h5UrlWithUserParm）；UA 追加 I萍院 原生标识
/// （抓包实测 lyAppName/lyAppVersion/lySource）。
class _YdxyWebScreen extends StatefulWidget {
  final String title;
  final String url;
  final YdxyAppEntry? entry;

  /// 打开方式分类（CAS单点登录/H5·CAS跳板/直开），错误页标注。
  final String kind;

  /// CAS 跳转初始请求需带的 ydxy 鉴权头（HAR 实测）。
  final Map<String, String> headers;

  /// 注入 ybg 域名的 cookie（accessToken/uniqueCode，HAR 实测
  /// 原生 WebView 同样携带），重定向后仍可被服务器读取。
  final Map<String, String> cookieValues;

  const _YdxyWebScreen({
    required this.title,
    required this.url,
    this.entry,
    this.kind = '',
    this.headers = const {},
    this.cookieValues = const {},
  });

  @override
  State<_YdxyWebScreen> createState() => _YdxyWebScreenState();
}

class _YdxyWebScreenState extends State<_YdxyWebScreen> {
  InAppWebViewController? _controller;
  bool _loading = true;
  String? _loadError;

  /// 一卡通页才有「学校代码探测」（找完美校园 customercode），
  /// 其他学校应用不加。
  bool get _isEcard =>
      widget.title.trim() == '一卡通' || widget.entry?.name.trim() == '一卡通';

  /// 本次打开经过的跳转轨迹（已脱敏：域名+路径+参数名，
  /// 仅学校标识类参数保留值）。
  final List<String> _navTrail = <String>[];

  static const Set<String> _allowedParamKeys = <String>{
    'customercode',
    'customerid',
    'customer_id',
    'schoolcode',
    'xxdm',
    'flag',
  };

  @override
  void initState() {
    super.initState();
    _recordNav(widget.url);
  }

  /// 只展示 URL 的主机+路径，不展示 query（H5 拼参含登录态密文）。
  String get _displayUrl {
    final uri = Uri.tryParse(widget.url);
    if (uri == null) return widget.url;
    return '${uri.scheme}://${uri.host}'
        '${uri.hasPort ? ':${uri.port}' : ''}${uri.path}';
  }

  String _sanitizeParams(Map<String, List<String>> params) {
    return params.entries
        .map((entry) {
          if (_allowedParamKeys.contains(entry.key.toLowerCase()) &&
              entry.value.isNotEmpty) {
            final value = entry.value.first;
            return '${entry.key}='
                '${value.length > 80 ? value.substring(0, 80) : value}';
          }
          return entry.key;
        })
        .join('&');
  }

  /// URL 脱敏：只留域名+路径+参数名，学校标识类参数
  /// （customercode/customerId/flag 等）保留值，其余参数值
  /// 一律不显示（ticket/token/code 等登录票据不外泄）。
  String _sanitizeUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) return '（无法解析的地址）';
    final buffer = StringBuffer(
      '${uri.scheme}://${uri.host}'
      '${uri.hasPort ? ':${uri.port}' : ''}${uri.path}',
    );
    if (uri.queryParametersAll.isNotEmpty) {
      buffer.write('?${_sanitizeParams(uri.queryParametersAll)}');
    }
    if (uri.fragment.isNotEmpty) {
      if (uri.fragment.contains('=')) {
        buffer.write(
          '#${_sanitizeParams(Uri.splitQueryString(uri.fragment).map((key, value) => MapEntry(key, <String>[value])))}',
        );
      } else {
        buffer.write('#…');
      }
    }
    return buffer.toString();
  }

  void _recordNav(String? raw) {
    if (!_isEcard || raw == null || raw.isEmpty) return;
    final sanitized = _sanitizeUrl(raw);
    if (_navTrail.isEmpty || _navTrail.last != sanitized) {
      _navTrail.add(sanitized);
      if (_navTrail.length > 30) _navTrail.removeAt(0);
    }
  }

  /// 文本脱敏：敏感参数赋值一律打码（customercode/schoolCode
  /// 不受影响，\bcode 匹配不到它们内部的 code）。
  String _maskSensitive(String text) {
    return text.replaceAllMapped(
      RegExp(
        r'\b(ticket|access[-_]?token|encrycode|castgc|openid|session\w*|auth\w*|sign|token|code)\s*[:=]\s*"?[^\s"&,;]+',
        caseSensitive: false,
      ),
      (match) => '${match.group(1)}=***',
    );
  }

  static const String _probeJs = r'''
(function () {
  var allowed = /^(customercode|customerid|customer_id|schoolcode|xxdm|flag)$/i;
  var target = /(customercode|customerId|customer_id|schoolCode|xxdm|flag)/i;
  var out = { href: location.href, title: document.title || '',
              matches: [], storage: [], cookies: [], resources: [] };
  function add(arr, s) {
    if (s && arr.indexOf(s) < 0 && arr.length < 40) arr.push(s);
  }
  function extract(text, src) {
    if (!text) return;
    var re = /(customercode|customerId|customer_id|schoolCode|xxdm|flag)["'\s]*[:=]["'\s]*([A-Za-z0-9_\-\.]{1,80})/gi;
    var m;
    while ((m = re.exec(text)) !== null) {
      add(out.matches, src + ' ' + m[1] + '=' + m[2]);
    }
  }
  extract(location.href, 'URL');
  function scanStorage(store, label) {
    try {
      for (var i = 0; i < store.length; i++) {
        var k = store.key(i);
        var v = store.getItem(k) || '';
        if (target.test(k) || target.test(v)) {
          if (allowed.test(k)) {
            add(out.storage, label + ' ' + k + '=' + v.slice(0, 80));
          } else {
            add(out.storage, label + ' ' + k + '（值已打码，长度' + v.length + '）');
            extract(v, label + '[' + k + ']');
          }
        }
      }
    } catch (e) { add(out.storage, label + ' 读取失败'); }
  }
  scanStorage(localStorage, 'localStorage');
  scanStorage(sessionStorage, 'sessionStorage');
  try {
    var cs = document.cookie ? document.cookie.split(';') : [];
    for (var i = 0; i < cs.length; i++) {
      var p = cs[i].trim();
      var eq = p.indexOf('=');
      var name = eq > 0 ? p.slice(0, eq) : p;
      var val = eq > 0 ? p.slice(eq + 1) : '';
      if (target.test(name)) {
        add(out.cookies, allowed.test(name)
          ? 'cookie ' + name + '=' + val.slice(0, 80)
          : 'cookie ' + name + '（值已打码）');
      }
      extract(p, 'cookie');
    }
  } catch (e) {}
  try {
    var rs = performance.getEntriesByType('resource');
    for (var i = 0; i < rs.length; i++) {
      add(out.resources, rs[i].name);
      extract(rs[i].name, '资源请求');
    }
  } catch (e) {}
  try { extract(document.documentElement.outerHTML, 'HTML'); } catch (e) {}
  return JSON.stringify(out);
})()
''';

  /// 一卡通学校代码探测：注入 JS 收集页面内与
  /// customercode/customerId/flag 等学校标识相关的片段，
  /// 结果严格脱敏后弹窗展示，可复制发回排查。
  Future<void> _probeSchoolCode() async {
    final controller = _controller;
    Map<String, dynamic> data = <String, dynamic>{};
    String? probeError;
    if (controller == null) {
      probeError = 'WebView 尚未就绪';
    } else {
      try {
        final dynamic result = await controller.evaluateJavascript(
          source: _probeJs,
        );
        if (result is String && result.isNotEmpty) {
          final dynamic decoded = jsonDecode(result);
          if (decoded is Map) data = Map<String, dynamic>.from(decoded);
        } else if (result is Map) {
          data = Map<String, dynamic>.from(result);
        }
      } catch (e) {
        probeError = '页面内探测失败：$e';
      }
    }
    if (!mounted) return;

    List<String> linesOf(String key) {
      final dynamic value = data[key];
      if (value is List) {
        return value.map((e) => _maskSensitive(e.toString())).toList();
      }
      return const <String>[];
    }

    final String href = data['href']?.toString() ?? '';
    final List<String> matches = linesOf('matches');
    final List<String> storage = linesOf('storage');
    final List<String> cookies = linesOf('cookies');
    // 资源请求只保留脱敏后的域名+路径+参数名，优先展示带
    // 学校标识参数或完美校园域名的。
    final List<String> resources = <String>[];
    final dynamic rawResources = data['resources'];
    if (rawResources is List) {
      final List<String> sanitized = rawResources
          .map((e) => _sanitizeUrl(e.toString()))
          .toSet()
          .toList();
      bool interesting(String s) =>
          _allowedParamKeys.any(
            (k) => s.toLowerCase().contains(k),
          ) ||
          s.contains('17wanxiao') ||
          s.contains('wanmei');
      resources.addAll(sanitized.where(interesting).take(30));
      if (resources.isEmpty) resources.addAll(sanitized.take(15));
    }

    final StringBuffer report = StringBuffer()
      ..writeln('一卡通学校代码探测（已脱敏）')
      ..writeln(
        '当前页面：${href.isEmpty ? (_navTrail.isEmpty ? '未知' : _navTrail.last) : _sanitizeUrl(href)}',
      )
      ..writeln()
      ..writeln('跳转轨迹（域名+路径+参数名）：');
    if (_navTrail.isEmpty) {
      report.writeln('（无记录）');
    } else {
      for (int i = 0; i < _navTrail.length; i++) {
        report.writeln('${i + 1}. ${_navTrail[i]}');
      }
    }
    report
      ..writeln()
      ..writeln('学校标识匹配（customercode/customerId/flag 等）：');
    if (matches.isEmpty) {
      report.writeln('未找到');
    } else {
      for (final line in matches) {
        report.writeln('- $line');
      }
    }
    if (storage.isNotEmpty) {
      report.writeln('\nlocalStorage/sessionStorage 相关项：');
      for (final line in storage) {
        report.writeln('- $line');
      }
    }
    if (cookies.isNotEmpty) {
      report.writeln('\ncookie 相关项：');
      for (final line in cookies) {
        report.writeln('- $line');
      }
    }
    if (resources.isNotEmpty) {
      report.writeln('\n页面资源请求（域名+路径+参数名）：');
      for (final line in resources) {
        report.writeln('- $line');
      }
    }
    if (probeError != null) {
      report.writeln('\n$probeError');
    }
    report.writeln(
      '\n说明：ticket/code/token 等登录票据已打码或只显示参数名，'
      '可放心截图发回。',
    );
    final String text = report.toString().trim();

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('学校代码探测'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(
              text,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (dialogContext.mounted) {
                ScaffoldMessenger.of(
                  dialogContext,
                ).showSnackBar(const SnackBar(content: Text('已复制探测结果')));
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
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (_isEcard)
            IconButton(
              icon: const Icon(Icons.manage_search_outlined),
              tooltip: '学校代码探测',
              onPressed: _probeSchoolCode,
            ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: () => _controller?.reload(),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (widget.entry?.isIntranet ?? false)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              color: Theme.of(
                context,
              ).colorScheme.errorContainer.withValues(alpha: 0.5),
              child: const Text('内网限定，校外可能打不开'),
            ),
          Expanded(
            child: Stack(
              children: [
                InAppWebView(
                  // 需注入 cookie 时延迟到 onWebViewCreated 先写
                  // cookie 再加载，避免首请求缺 cookie 被 CAS 拒绝
                  initialUrlRequest: widget.cookieValues.isEmpty
                      ? URLRequest(
                          url: WebUri(widget.url),
                          headers: widget.headers.isEmpty
                              ? null
                              : widget.headers,
                        )
                      : null,
                  initialSettings: InAppWebViewSettings(
                    userAgent:
                        'Mozilla/5.0 (Linux; Android 13; Mobile) '
                        'AppleWebKit/537.36 (KHTML, like Gecko) '
                        'Chrome/120.0.0.0 Mobile Safari/537.36 '
                        'lyAppName/I萍院 lyAppVersion/3.2.0_67 lySource/lyydxy',
                    javaScriptEnabled: true,
                    domStorageEnabled: true,
                    mixedContentMode:
                        MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
                    useWideViewPort: true,
                    loadWithOverviewMode: true,
                  ),
                  onWebViewCreated: (controller) async {
                    _controller = controller;
                    if (widget.cookieValues.isNotEmpty) {
                      final cookieManager = CookieManager.instance();
                      for (final cookie in widget.cookieValues.entries) {
                        await cookieManager.setCookie(
                          url: WebUri('http://ybg.pxc.jx.cn:8080/'),
                          name: cookie.key,
                          value: cookie.value,
                          domain: 'ybg.pxc.jx.cn',
                          path: '/',
                        );
                      }
                      await controller.loadUrl(
                        urlRequest: URLRequest(
                          url: WebUri(widget.url),
                          headers: widget.headers.isEmpty
                              ? null
                              : widget.headers,
                        ),
                      );
                    }
                  },
                  shouldOverrideUrlLoading: _isEcard
                      ? (controller, action) async {
                          _recordNav(action.request.url?.toString());
                          return NavigationActionPolicy.ALLOW;
                        }
                      : null,
                  onUpdateVisitedHistory: (_, url, _) {
                    _recordNav(url?.toString());
                  },
                  onLoadStart: (_, url) {
                    _recordNav(url?.toString());
                    if (mounted) {
                      setState(() {
                        _loading = true;
                        _loadError = null;
                      });
                    }
                  },
                  onLoadStop: (_, url) {
                    _recordNav(url?.toString());
                    if (mounted) setState(() => _loading = false);
                  },
                  onReceivedError: (_, request, error) {
                    if (mounted && request.isForMainFrame == true) {
                      setState(() {
                        _loading = false;
                        _loadError =
                            '页面加载失败：${error.description}'
                            '（${error.type}）';
                      });
                    }
                  },
                  onReceivedHttpError: (_, request, response) {
                    if (mounted &&
                        request.isForMainFrame == true &&
                        (response.statusCode ?? 0) >= 400) {
                      setState(() {
                        _loading = false;
                        _loadError = '服务器返回 HTTP ${response.statusCode}';
                      });
                    }
                  },
                ),
                if (_loadError != null)
                  Positioned.fill(
                    child: ColoredBox(
                      color: Theme.of(context).colorScheme.surface,
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Icon(
                              Icons.cloud_off_outlined,
                              size: 48,
                              color: Theme.of(context).colorScheme.error,
                            ),
                            const SizedBox(height: 16),
                            SelectableText(
                              '$_loadError\n打开方式：${widget.kind}\n地址：$_displayUrl'
                              '${(widget.entry?.isIntranet ?? false) ? '\n内网限定，校外可能打不开' : ''}',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 16),
                            FilledButton(
                              onPressed: () {
                                setState(() => _loadError = null);
                                _controller?.reload();
                              },
                              child: const Text('重试'),
                            ),
                            if (_isEcard) ...[
                              const SizedBox(height: 8),
                              OutlinedButton(
                                onPressed: _probeSchoolCode,
                                child: const Text('学校代码探测'),
                              ),
                            ],
                            if (widget.entry != null) ...[
                              const SizedBox(height: 8),
                              OutlinedButton(
                                onPressed: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => _RawDataScreen(
                                      title: '${widget.entry!.name} · 原始数据',
                                      summary:
                                          '打开失败，地址：$_displayUrl\n'
                                          '以下为该条目全部字段，截图反馈'
                                          '即可确认链接字段。',
                                      rawText: const JsonEncoder.withIndent(
                                        '  ',
                                      ).convert(widget.entry!.raw),
                                    ),
                                  ),
                                ),
                                child: const Text('查看条目全部字段'),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
