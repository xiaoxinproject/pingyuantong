/// 学校应用页面：只展示 9 个入口（意见通、维修申报、智慧学工、
/// 事务中心、赣青二课、心理健康平台、教务系统、移动迎新、一卡通），按
/// I萍院 原生分类分组。待办/用户信息/首页模块等区块已按小新
/// 要求删除；未配置 I萍院 账号时只显示去账号管理配置的引导。
/// I萍院 账号本身在账号管理里配置，与本页功能入口分开。
library;

import 'dart:collection';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../models/account.dart';
import '../services/account_manager.dart';
import '../services/ydxy_service.dart';
import 'account_manage_screen.dart';

/// 打开官方一卡通页面（缴费跳转版入口，供宿舍水电「去缴费」
/// 复用）：走与学校应用一卡通相同的 CAS 单点登录进 ecardh5
/// 首页，不猜 ecardFunc 缴费深链参数，缴费在官方页面内完成。
/// 未配置 I萍院 账号时引导去账号管理配置；会话缺失但已配置
/// 时先自动登录一次。
Future<void> openEcardPage(
  BuildContext context, {
  String title = '一卡通',

  /// 登录落地 ecardh5 首页后自动跳转的地址（如校园卡充值页）。
  String? afterLoginUrl,

  /// 自动点「用水消费」进入用水服务页并捕获水卡 token
  /// （完美校园水卡登录同步用，token 只回传给调用方存本机）。
  void Function(String token)? onShowerToken,
}) async {
  final YdxyService service = YdxyService();
  final AccountManager accountManager = AccountManager();
  await accountManager.init();
  final active = accountManager.activeAccount;
  final config = active?.ydxy;
  YdxySession? session = await service.loadSession();
  if (session != null && config != null && session.userId != config.username) {
    await service.logout();
    session = null;
  }
  if (session == null && config != null && config.password.isNotEmpty) {
    final result = await service.login(config.username, config.password);
    if (result is YdxyLoginSuccess) session = result.session;
  }
  if (!context.mounted) return;
  if (session == null) {
    final bool? goConfig = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('需要先配置 I萍院 账号'),
        content: const Text(
          '去缴费要经 I萍院 单点登录打开官方一卡通页面，'
          '请先在账号管理里配置当前账号的 I萍院 登录。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('去配置'),
          ),
        ],
      ),
    );
    if (goConfig == true && context.mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) =>
              const AccountManageScreen(openYdxyConfigForActive: true),
        ),
      );
    }
    return;
  }
  final YdxyAppEntry entry = YdxyService.curatedAppEntries(
    const <YdxyAppEntry>[],
  ).firstWhere((YdxyAppEntry e) => e.name == '一卡通');
  final YdxySession activeSession = session;
  final YdxyOpenTarget? target = service.openTarget(entry, activeSession);
  if (target == null || !context.mounted) return;
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => _YdxyWebScreen(
        title: title,
        afterLoginUrl: afterLoginUrl,
        onShowerToken: onShowerToken,
        entry: entry,
        url: target.url,
        kind: target.kind,
        headers: target.needsAuthHeaders
            ? service.webAuthHeaders(activeSession)
            : const <String, String>{},
        cookieValues: target.needsAuthHeaders
            ? <String, String>{
                'accessToken': service.webAuthHeaders(
                  activeSession,
                )['access-token']!,
                'uniqueCode': activeSession.onlyCode,
              }
            : const <String, String>{},
      ),
    ),
  );
}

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
  /// 与整个应用主题保持一致。赣青二课为校外官方
  /// H5 直开（gqhw.jxmediacenter.com）。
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

  /// 拉 allList 仅为匹配 9 入口原始字段并检测会话失效；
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

  /// 未配置/未登录引导：学校应用页除 9 入口外唯一允许的内容。
  Widget _buildGuide(ThemeData theme) {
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

  /// 登录落地后自动跳转（如校园卡充值页）。
  final String? afterLoginUrl;

  /// 水卡登录同步：捕获 ncap token 后回调（只存本机）。
  final void Function(String token)? onShowerToken;

  const _YdxyWebScreen({
    required this.title,
    required this.url,
    this.entry,
    this.kind = '',
    this.headers = const {},
    this.cookieValues = const {},
    this.afterLoginUrl,
    this.onShowerToken,
  });

  @override
  State<_YdxyWebScreen> createState() => _YdxyWebScreenState();
}

class _YdxyWebScreenState extends State<_YdxyWebScreen> {
  InAppWebViewController? _controller;
  bool _loading = true;
  String? _loadError;
  bool _afterLoginDone = false;
  bool _showerTokenDone = false;

  /// 一卡通探测：跳转轨迹（凭证值已打码）。
  final List<String> _navTrail = <String>[];

  bool get _isEcard => true; // 探测覆盖全部 WebView 页：洗浴/云缴费等子页均可抓

  static bool _sensitiveKey(String key) {
    final String k = key.toLowerCase();
    if (k.contains('customer')) return false;
    return k.contains('token') ||
        k.contains('ticket') ||
        k.contains('session') ||
        k.contains('auth') ||
        k.contains('password') ||
        k.contains('secret') ||
        k.contains('sign') ||
        k == 'code' ||
        k.endsWith('_code') ||
        k.contains('parm') ||
        k.contains('key');
  }

  /// URL 脱敏：保留域名/路径/参数名，凭证类参数值打码，
  /// customerCode 等非敏感短值保留。
  static String maskUrl(String raw) {
    final Uri? uri = Uri.tryParse(raw);
    if (uri == null) return raw.length > 80 ? '${raw.substring(0, 80)}…' : raw;
    final StringBuffer out = StringBuffer(
      '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}${uri.path}',
    );
    if (uri.queryParameters.isNotEmpty) {
      final List<String> parts = <String>[];
      uri.queryParameters.forEach((String k, String v) {
        if (_sensitiveKey(k) || v.length > 32) {
          parts.add('$k=***(${v.length})');
        } else {
          parts.add('$k=$v');
        }
      });
      out.write('?${parts.join('&')}');
    }
    return out.toString();
  }

  void _recordNav(String? url) {
    if (!_isEcard || url == null || url.isEmpty) return;
    final String masked = maskUrl(url);
    if (_navTrail.isEmpty || _navTrail.last != masked) {
      _navTrail.add(masked);
      if (_navTrail.length > 60) _navTrail.removeAt(0);
    }
  }

  /// 注入 JS 钩子：记录 fetch/XHR 的方法与 URL（Dart 侧打码）。
  static const String _probeHookJs = r'''
(function(){
  if (window.__pxuProbeInstalled) return;
  window.__pxuProbeInstalled = true;
  window.__pxuProbeReqs = window.__pxuProbeReqs || [];
  function rec(m,u){ try{ window.__pxuProbeReqs.push({method:m,url:String(u)}); if(window.__pxuProbeReqs.length>200) window.__pxuProbeReqs.shift(); }catch(e){} }
  var of = window.fetch;
  if (of) { window.fetch = function(input, init){ try{ rec((init&&init.method)||(input&&input.method)||'GET', (input&&input.url)||input); }catch(e){} return of.apply(this, arguments); }; }
  var oo = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function(m,u){ try{ rec(m,u); }catch(e){} return oo.apply(this, arguments); };
})();
''';

  Future<void> _runProbe() async {
    final InAppWebViewController? controller = _controller;
    if (controller == null) return;
    await controller.evaluateJavascript(source: _probeHookJs);
    final Object? result = await controller.evaluateJavascript(
      source: r'''
(function(){
  function dumpStorage(store){
    var out = {};
    try {
      for (var i=0;i<store.length;i++){
        var k = store.key(i); var v = store.getItem(k) || '';
        out[k] = v.length > 400 ? v.substring(0,400) + '…(' + v.length + ')' : v;
      }
    } catch(e) { out['__error'] = String(e); }
    return out;
  }
  var links = [];
  try {
    document.querySelectorAll('a[href]').forEach(function(a){ links.push(a.href); });
  } catch(e) {}
  var resources = [];
  try {
    performance.getEntriesByType('resource').forEach(function(r){
      resources.push(r.initiatorType + ' ' + r.name);
    });
  } catch(e) {}
  return JSON.stringify({
    title: document.title,
    url: location.href,
    localStorage: dumpStorage(localStorage),
    sessionStorage: dumpStorage(sessionStorage),
    cookieKeys: document.cookie ? document.cookie.split(';').map(function(c){ return c.split('=')[0].trim(); }) : [],
    links: links.slice(0,60),
    requests: (window.__pxuProbeReqs || []).slice(-120),
    resources: resources.slice(-120)
  });
})()
''',
    );
    final StringBuffer report = StringBuffer()
      ..writeln('【一卡通探测 · 完美校园水卡接口摸底】')
      ..writeln('凭证类值已打码，可放心截图/复制反馈。')
      ..writeln()
      ..writeln('== 跳转轨迹 ==');
    if (_navTrail.isEmpty) {
      report.writeln('（无记录，刷新页面后再探测）');
    } else {
      for (int i = 0; i < _navTrail.length; i++) {
        report.writeln('${i + 1}. ${_navTrail[i]}');
      }
    }
    try {
      final Map<String, dynamic> data =
          jsonDecode(result.toString()) as Map<String, dynamic>;
      report
        ..writeln()
        ..writeln('== 当前页面 ==')
        ..writeln('标题: ${data['title']}')
        ..writeln('URL: ${maskUrl(data['url']?.toString() ?? '')}');
      void dumpStore(String label, Object? store) {
        report
          ..writeln()
          ..writeln('== $label ==');
        if (store is Map && store.isNotEmpty) {
          store.forEach((Object? k, Object? v) {
            final String key = k.toString();
            final String value = v.toString();
            if (_sensitiveKey(key) || value.length > 120) {
              report.writeln('$key = ***(长${value.length})');
              // JSON 值只列字段名，帮定位设备/账号字段。
              try {
                final Object? parsed = jsonDecode(value);
                if (parsed is Map) {
                  report.writeln('  字段: ${parsed.keys.join(', ')}');
                  parsed.forEach((Object? fk, Object? fv) {
                    final String fks = fk.toString();
                    if (!_sensitiveKey(fks) &&
                        fv.toString().length <= 40) {
                      report.writeln('  $fks = $fv');
                    }
                  });
                }
              } catch (_) {}
            } else {
              report.writeln('$key = $value');
            }
          });
        } else {
          report.writeln('（空）');
        }
      }

      dumpStore('localStorage', data['localStorage']);
      dumpStore('sessionStorage', data['sessionStorage']);
      report
        ..writeln()
        ..writeln('== Cookie 键名 ==')
        ..writeln((data['cookieKeys'] as List<dynamic>? ?? <dynamic>[])
            .join(', '));
      final List<dynamic> requests =
          data['requests'] as List<dynamic>? ?? <dynamic>[];
      report
        ..writeln()
        ..writeln('== 接口请求（fetch/XHR 钩子，操作页面后再探测更全）==');
      if (requests.isEmpty) {
        report.writeln('（暂无，点一点用水消费/常用设备/消费记录后再探测）');
      }
      final Set<String> seenReq = <String>{};
      for (final dynamic r in requests) {
        if (r is Map) {
          final String line =
              '${r['method']} ${maskUrl(r['url']?.toString() ?? '')}';
          if (seenReq.add(line)) report.writeln(line);
        }
      }
      final List<dynamic> resources =
          data['resources'] as List<dynamic>? ?? <dynamic>[];
      report
        ..writeln()
        ..writeln('== 页面资源/接口线索 ==');
      final Set<String> seenRes = <String>{};
      for (final dynamic r in resources) {
        final String raw = r.toString();
        final int sp = raw.indexOf(' ');
        final String line = sp > 0
            ? '${raw.substring(0, sp)} ${maskUrl(raw.substring(sp + 1))}'
            : maskUrl(raw);
        if (seenRes.add(line)) report.writeln(line);
      }
      final List<dynamic> links = data['links'] as List<dynamic>? ?? <dynamic>[];
      if (links.isNotEmpty) {
        report
          ..writeln()
          ..writeln('== 页面链接 ==');
        final Set<String> seenLink = <String>{};
        for (final dynamic l in links) {
          final String line = maskUrl(l.toString());
          if (seenLink.add(line)) report.writeln(line);
        }
      }
    } catch (e) {
      report.writeln('\n页面数据读取失败: $e');
    }
    if (!mounted) return;
    final String text = report.toString();
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('页面探测结果'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(
              text,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (dialogContext.mounted) {
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  const SnackBar(content: Text('已复制探测结果')),
                );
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

  /// 完美校园水卡登录同步 / 充值直达：
  /// - 落地 ecardh5 首页后：有 afterLoginUrl 则跳转（如充值页）；
  ///   水卡同步则自动点「用水消费」进入 ncap 用水服务页；
  /// - 到达 ncap 页后读 localStorage cloud-water-user-token
  ///   （或 jwt cookie）回调，token 只存本机不外传。
  Future<void> _handleShowerSync(
    InAppWebViewController controller,
    WebUri? url,
  ) async {
    final String host = url?.host ?? '';
    if (host == 'ncap.pxu.edu.cn' &&
        widget.onShowerToken != null &&
        !_showerTokenDone) {
      await Future<void>.delayed(const Duration(milliseconds: 800));
      String token = '';
      try {
        final Object? value = await controller.evaluateJavascript(
          source:
              "localStorage.getItem('cloud-water-user-token') || ''",
        );
        token = value?.toString().replaceAll('"', '') ?? '';
      } catch (_) {}
      if (token.isEmpty) {
        try {
          final List<Cookie> cookies = await CookieManager.instance()
              .getCookies(url: WebUri('https://ncap.pxu.edu.cn/'));
          for (final Cookie cookie in cookies) {
            if (cookie.name == 'jwt') token = cookie.value.toString();
          }
        } catch (_) {}
      }
      if (token.isNotEmpty && !_showerTokenDone) {
        _showerTokenDone = true;
        widget.onShowerToken!(token);
      }
      return;
    }
    if (host != 'ecardh5.17wanxiao.com' || _afterLoginDone) return;
    if (widget.afterLoginUrl != null) {
      _afterLoginDone = true;
      await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(widget.afterLoginUrl!)),
      );
    } else if (widget.onShowerToken != null) {
      // 自动点「用水消费」；点不到就留给用户手动点，探测按钮仍可用。
      await Future<void>.delayed(const Duration(milliseconds: 600));
      try {
        await controller.evaluateJavascript(
          source: r'''
(function(){
  var els = document.querySelectorAll('*');
  for (var i=0;i<els.length;i++){
    if (els[i].children.length===0 &&
        (els[i].textContent||'').trim()==='用水消费'){
      var el = els[i];
      for (var j=0;j<4 && el;j++){ el.click(); el = el.parentElement; }
      return 'clicked';
    }
  }
  return 'notfound';
})()
''',
        );
      } catch (_) {}
    }
  }

  /// 只展示 URL 的主机+路径，不展示 query（H5 拼参含登录态密文）。
  String get _displayUrl {
    final uri = Uri.tryParse(widget.url);
    if (uri == null) return widget.url;
    return '${uri.scheme}://${uri.host}'
        '${uri.hasPort ? ':${uri.port}' : ''}${uri.path}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (_isEcard)
            IconButton(
              icon: const Icon(Icons.radar_outlined),
              tooltip: '页面探测（抓包）',
              onPressed: _runProbe,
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
                  initialUserScripts: _isEcard
                      ? UnmodifiableListView<UserScript>(<UserScript>[
                          UserScript(
                            source: _probeHookJs,
                            injectionTime:
                                UserScriptInjectionTime.AT_DOCUMENT_START,
                          ),
                        ])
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
                  onLoadStart: (_, url) {
                    _recordNav(url?.toString());
                    if (mounted) {
                      setState(() {
                        _loading = true;
                        _loadError = null;
                      });
                    }
                  },
                  onLoadStop: (controller, url) async {
                    _recordNav(url?.toString());
                    if (_isEcard) {
                      await controller.evaluateJavascript(
                        source: _probeHookJs,
                      );
                    }
                    if (mounted) setState(() => _loading = false);
                    await _handleShowerSync(controller, url);
                  },
                  onUpdateVisitedHistory: (_, url, _) {
                    _recordNav(url?.toString());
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
