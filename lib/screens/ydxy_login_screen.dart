/// I萍院（移动校园）页面。
///
/// 未登录时输入学号与 I萍院 密码直连学校移动校园服务器登录；
/// 登录后展示统一待办、应用中心（allList）、首页模块与图书馆
/// 借阅数。接口返回结构未完全摸清，解析采用灵活提取，并保留
/// 「原始数据」查看入口供真机反馈排查。密码只用于本次登录
/// 请求，不保存；会话只存本机，退出即清除。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../models/account.dart';
import '../services/account_manager.dart';
import '../services/ydxy_service.dart';
import 'account_manage_screen.dart';

class YdxyLoginScreen extends StatefulWidget {
  const YdxyLoginScreen({super.key});

  @override
  State<YdxyLoginScreen> createState() => _YdxyLoginScreenState();
}

class _SectionState {
  bool loading = false;
  String? error;
  bool dead = false;
  String rawText = '';
  String summary = '';
}

class _YdxyLoginScreenState extends State<YdxyLoginScreen> {
  final YdxyService _service = YdxyService();
  final AccountManager _accountManager = AccountManager();
  bool _autoReloginTried = false;
  final TextEditingController _userIdController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  YdxySession? _session;
  bool _loading = true;
  bool _loggingIn = false;
  bool _obscurePassword = true;
  String? _error;

  final _todoState = _SectionState();
  final _appState = _SectionState();
  final _moduleState = _SectionState();
  List<YdxyTodoEntry> _todos = const [];
  List<YdxyAppEntry> _apps = const [];
  List<YdxyAppEntry> _modules = const [];
  int? _libraryNum;

  @override
  void initState() {
    super.initState();
    _init();
  }

  /// 与账号管理同步：当前账号配了 I萍院 就用其凭据自动登录；
  /// 旧版单独登录的会话迁移为当前账号的 I萍院 配置。
  Future<void> _init() async {
    await _accountManager.init();
    var session = await _service.loadSession();
    final active = _accountManager.activeAccount;
    var config = active?.ydxy;

    if (session != null && config == null && active != null) {
      config = YdxyAccount(
        username: session.userId,
        password: '',
        displayName: session.name.isEmpty ? null : session.name,
      );
      await _accountManager.updateYdxy(active.id, config);
    }

    if (config != null &&
        config.password.isNotEmpty &&
        (session == null || session.userId != config.username)) {
      final result = await _service.login(config.username, config.password);
      if (result is YdxyLoginSuccess) {
        session = result.session;
      } else {
        session = null;
        if (result is YdxyLoginFailure && mounted) {
          _error = result.code.isEmpty
              ? '自动登录失败：${result.message}'
              : '自动登录失败：[${result.code}] ${result.message}';
        }
      }
    }

    if (!mounted) return;
    setState(() {
      _session = session;
      _loading = false;
      final username = session?.userId ?? config?.username ?? '';
      if (username.isNotEmpty) _userIdController.text = username;
    });
    if (session != null) _loadHome(session);
  }

  @override
  void dispose() {
    _userIdController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    final userId = _userIdController.text.trim();
    final password = _passwordController.text;
    if (userId.isEmpty || password.isEmpty) {
      setState(() => _error = '请输入学号和密码');
      return;
    }
    setState(() {
      _loggingIn = true;
      _error = null;
    });
    final result = await _service.login(userId, password);
    if (!mounted) return;
    setState(() {
      _loggingIn = false;
      switch (result) {
        case YdxyLoginSuccess(:final session):
          _session = session;
          _passwordController.clear();
        case YdxyLoginFailure(:final message, :final code):
          _error = code.isEmpty ? message : '[$code] $message';
      }
    });
    final session = _session;
    if (session != null && result is YdxyLoginSuccess) {
      // 同步到账号管理：当前账号的 I萍院 配置
      final active = _accountManager.activeAccount;
      if (active != null) {
        await _accountManager.updateYdxy(
          active.id,
          YdxyAccount(
            username: userId,
            password: password,
            displayName: session.name.isEmpty ? null : session.name,
          ),
        );
      }
      _loadHome(session);
    }
  }

  Future<void> _logout() async {
    await _service.logout();
    final active = _accountManager.activeAccount;
    if (active != null && active.hasYdxy) {
      await _accountManager.updateYdxy(active.id, null);
    }
    if (!mounted) return;
    setState(() {
      _session = null;
      _error = null;
      _todos = const [];
      _apps = const [];
      _modules = const [];
      _libraryNum = null;
    });
  }

  Future<void> _loadHome(YdxySession session) async {
    await Future.wait([
      _loadTodos(session),
      _loadApps(session),
      _loadModules(session),
      _loadLibraryNum(session),
    ]);
    // 会话失效且账号管理里存了密码：自动重登一次再刷新
    if (_sessionDead && !_autoReloginTried) {
      _autoReloginTried = true;
      final config = _accountManager.activeAccount?.ydxy;
      if (config != null && config.password.isNotEmpty) {
        final result = await _service.login(config.username, config.password);
        if (result is YdxyLoginSuccess && mounted) {
          setState(() => _session = result.session);
          await _loadHome(result.session);
        }
      }
    }
  }

  Future<void> _loadTodos(YdxySession session) async {
    setState(() {
      _todoState.loading = true;
      _todoState.error = null;
    });
    final result = await _service.fetchTodos(session);
    if (!mounted) return;
    setState(() {
      _todoState.loading = false;
      _todoState.rawText = result.rawText;
      _todoState.dead = result.sessionDead;
      _todoState.summary = YdxyService.summarizeStructure(result.data);
      if (result.ok) {
        _todos = YdxyService.parseTodoEntries(result.data);
      } else {
        _todoState.error = result.errorText;
      }
    });
  }

  Future<void> _loadApps(YdxySession session) async {
    setState(() {
      _appState.loading = true;
      _appState.error = null;
    });
    final result = await _service.callEncrypted(session, '/api/app/allList');
    if (!mounted) return;
    setState(() {
      _appState.loading = false;
      _appState.rawText = result.rawText;
      _appState.dead = result.sessionDead;
      _appState.summary = YdxyService.summarizeStructure(result.data);
      if (result.ok) {
        _apps = YdxyService.parseAppEntries(result.data);
      } else {
        _appState.error = result.errorText;
      }
    });
  }

  Future<void> _loadModules(YdxySession session) async {
    setState(() {
      _moduleState.loading = true;
      _moduleState.error = null;
    });
    final result = await _service.callEncrypted(
      session,
      '/api/homepageModule/getList',
      method: 'POST',
      bodyJson: const {},
    );
    if (!mounted) return;
    setState(() {
      _moduleState.loading = false;
      _moduleState.rawText = result.rawText;
      _moduleState.dead = result.sessionDead;
      _moduleState.summary = YdxyService.summarizeStructure(result.data);
      if (result.ok) {
        _modules = YdxyService.parseAppEntries(result.data);
      } else {
        _moduleState.error = result.errorText;
      }
    });
  }

  Future<void> _loadLibraryNum(YdxySession session) async {
    final result = await _service.callEncrypted(
      session,
      '/api/my/getLibraryNum',
      method: 'POST',
      bodyJson: const {},
    );
    if (!mounted || !result.ok) return;
    setState(() => _libraryNum = YdxyService.extractNumber(result.data));
  }

  bool get _sessionDead =>
      _todoState.dead || _appState.dead || _moduleState.dead;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('学校应用'),
        actions: [
          if (_session != null)
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: '刷新',
              onPressed: () => _loadHome(_session!),
            ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: theme.colorScheme.primaryContainer.withValues(alpha: 0.4),
            child: Text(
              '移动校园：用 I萍院 账号直连学校服务器，'
              '密码不保存，会话只存本机。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _session == null
                ? ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      _buildGuideCard(theme),
                      const SizedBox(height: 16),
                      _buildLoginCard(theme),
                    ],
                  )
                : RefreshIndicator(
                    onRefresh: () => _loadHome(_session!),
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        _buildSessionCard(theme, _session!),
                        if (_sessionDead) ...[
                          const SizedBox(height: 16),
                          _buildSessionDeadCard(theme),
                        ],
                        const SizedBox(height: 16),
                        _buildTodoSection(theme),
                        if (_modules.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          _buildAppSection(
                            theme,
                            title: '首页模块',
                            entries: _modules,
                            state: _moduleState,
                          ),
                        ],
                        const SizedBox(height: 16),
                        _buildAppSection(
                          theme,
                          title: '应用中心',
                          entries: _apps,
                          state: _appState,
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _sectionCard(
    ThemeData theme, {
    required String title,
    required _SectionState state,
    required Widget child,
  }) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(title, style: theme.textTheme.titleMedium),
                ),
                if (state.loading)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                if (state.rawText.isNotEmpty)
                  TextButton(
                    onPressed: () => _openRaw(title, state),
                    child: const Text('原始数据'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (state.error != null)
              Text(
                state.error!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              )
            else
              child,
          ],
        ),
      ),
    );
  }

  void _openRaw(String title, _SectionState state) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _RawDataScreen(
          title: '$title · 原始数据',
          summary: state.summary,
          rawText: state.rawText,
        ),
      ),
    );
  }

  Widget _buildSessionDeadCard(ThemeData theme) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.errorContainer.withValues(alpha: 0.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(Icons.lock_clock_outlined, color: theme.colorScheme.error),
            const SizedBox(width: 8),
            const Expanded(child: Text('登录已失效，请重新登录')),
            FilledButton(onPressed: _logout, child: const Text('重新登录')),
          ],
        ),
      ),
    );
  }

  Widget _buildTodoSection(ThemeData theme) {
    return _sectionCard(
      theme,
      title: '统一待办',
      state: _todoState,
      child: _todos.isEmpty
          ? Text(
              _todoState.loading ? '加载中…' : '暂无待办',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          : Column(
              children: [
                for (final todo in _todos)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.task_alt_outlined),
                    title: Text(todo.title),
                    subtitle:
                        [
                          if (todo.source.isNotEmpty) todo.source,
                          if (todo.time.isNotEmpty) todo.time,
                        ].join(' · ').isEmpty
                        ? null
                        : Text(
                            [
                              if (todo.source.isNotEmpty) todo.source,
                              if (todo.time.isNotEmpty) todo.time,
                            ].join(' · '),
                          ),
                    onLongPress: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => _RawDataScreen(
                          title: '待办 · 原始数据',
                          summary: '',
                          rawText: const JsonEncoder.withIndent(
                            '  ',
                          ).convert(todo.raw),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _buildAppSection(
    ThemeData theme, {
    required String title,
    required List<YdxyAppEntry> entries,
    required _SectionState state,
  }) {
    if (entries.isEmpty) {
      return _sectionCard(
        theme,
        title: title,
        state: state,
        child: Text(
          state.loading
              ? '加载中…'
              : '未能解析出应用条目。\n结构：${state.summary}\n'
                    '点右上角「原始数据」截图反馈即可继续适配。',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final groups = <String, List<YdxyAppEntry>>{};
    for (final entry in entries) {
      groups.putIfAbsent(entry.group, () => []).add(entry);
    }
    return _sectionCard(
      theme,
      title: '$title（${entries.length}）',
      state: state,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final group in groups.entries) ...[
            if (group.key.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 4),
                child: Text(
                  group.key,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 4,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 0.78,
              ),
              itemCount: group.value.length,
              itemBuilder: (context, index) =>
                  _buildAppTile(theme, group.value[index]),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAppTile(ThemeData theme, YdxyAppEntry entry) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _openApp(entry),
      onLongPress: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => _RawDataScreen(
            title: '${entry.name} · 原始数据',
            summary: '',
            rawText: const JsonEncoder.withIndent('  ').convert(entry.raw),
          ),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (entry.icon.isNotEmpty)
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.network(
                entry.icon,
                width: 44,
                height: 44,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => _appFallbackIcon(theme, entry),
              ),
            )
          else
            _appFallbackIcon(theme, entry),
          const SizedBox(height: 6),
          Text(
            entry.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _appFallbackIcon(ThemeData theme, YdxyAppEntry entry) {
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(10),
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
    if (!entry.hasWebUrl) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            entry.url.isEmpty
                ? '「${entry.name}」没有网页链接，可能是原生功能，暂无法打开'
                : '「${entry.name}」链接不是网页地址：${entry.url}',
          ),
        ),
      );
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _YdxyWebScreen(title: entry.name, url: entry.url),
      ),
    );
  }

  Widget _buildSessionCard(ThemeData theme, YdxySession session) {
    final rows = <(String, String)>[
      ('姓名', session.name),
      ('学号', session.userId),
      ('班级', session.className),
      ('院系', session.department),
      ('专业', session.professionName),
      ('年级', session.grade),
      ('学校', session.schoolName),
      if (_libraryNum != null) ('图书馆借阅', '$_libraryNum 本'),
    ].where((row) => row.$2.isNotEmpty).toList();

    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.check_circle_outline,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text('已登录', style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 12),
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 80,
                      child: Text(
                        row.$1,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(row.$2, style: theme.textTheme.bodyMedium),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _loggingIn ? null : _logout,
              icon: const Icon(Icons.logout),
              label: const Text('退出登录'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGuideCard(ThemeData theme) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('尚未登录 I萍院', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              '登录后这里会展示报修、意见通等全部学校应用入口和统一待办。'
              '可以去账号管理添加 I萍院 账号（与教务、学习通并行），'
              '也可以直接在下方登录，登录后会自动同步到账号管理。',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const AccountManageScreen(),
                  ),
                );
                if (mounted) {
                  setState(() => _loading = true);
                  _init();
                }
              },
              icon: const Icon(Icons.manage_accounts_outlined),
              label: const Text('去账号管理添加'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoginCard(ThemeData theme) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('登录', style: theme.textTheme.titleMedium),
            const SizedBox(height: 16),
            TextField(
              controller: _userIdController,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: '学号',
                prefixIcon: Icon(Icons.badge_outlined),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passwordController,
              obscureText: _obscurePassword,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _loggingIn ? null : _login(),
              decoration: InputDecoration(
                labelText: 'I萍院 密码',
                prefixIcon: const Icon(Icons.lock_outline),
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _loggingIn ? null : _login,
              child: _loggingIn
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('登录'),
            ),
          ],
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
              await Clipboard.setData(ClipboardData(text: rawText));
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
class _YdxyWebScreen extends StatefulWidget {
  final String title;
  final String url;

  const _YdxyWebScreen({required this.title, required this.url});

  @override
  State<_YdxyWebScreen> createState() => _YdxyWebScreenState();
}

class _YdxyWebScreenState extends State<_YdxyWebScreen> {
  InAppWebViewController? _controller;
  bool _loading = true;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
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
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(widget.url)),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                domStorageEnabled: true,
                mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
                useWideViewPort: true,
                loadWithOverviewMode: true,
              ),
              onWebViewCreated: (controller) => _controller = controller,
              onLoadStart: (_, _) {
                if (mounted) setState(() => _loading = true);
              },
              onLoadStop: (_, _) {
                if (mounted) setState(() => _loading = false);
              },
              onReceivedError: (_, request, _) {
                if (mounted && request.isForMainFrame == true) {
                  setState(() => _loading = false);
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}
