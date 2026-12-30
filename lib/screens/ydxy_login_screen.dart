/// I萍院（移动校园）页面。
///
/// 未登录时输入学号与 I萍院 密码直连学校移动校园服务器登录；
/// 登录后展示统一待办、应用中心（allList）、首页模块与图书馆
/// 借阅数。接口返回结构未完全摸清，解析采用灵活提取，并保留
/// 「原始数据」查看入口供真机反馈排查。密码与教务/学习通一致
/// 只存本机账号管理用于自动登录；会话只存本机，退出即清除。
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
  String code = '';
  bool dead = false;
  String rawText = '';
  String debugText = '';
  String summary = '';
}

class _YdxyLoginScreenState extends State<YdxyLoginScreen> {
  final YdxyService _service = YdxyService();
  final AccountManager _accountManager = AccountManager();
  String? _reloginError;

  /// 自动重登单飞守卫：并发刷新/多接口失效时只重登一次，
  /// 防多次 login 互相覆盖会话（aesKey/onlyCode 不一致）。
  Future<void>? _reloginInFlight;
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
  String? _oneCardBalance;

  /// 应用中心搜索词（allList 全量 164 条，靠搜索快速定位）。
  String _appQuery = '';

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
      _oneCardBalance = null;
    });
  }

  Future<void> _loadHome(
    YdxySession session, {
    bool allowRelogin = true,
  }) async {
    await Future.wait([
      _loadTodos(session),
      _loadApps(session),
      _loadModules(session),
      _loadLibraryNum(session),
      _loadOneCardBalance(session),
    ]);
    if (!mounted) return;
    // 只有应用中心（allList）判定会话失效、或老会话缺登录原文时
    // 才自动重新登录：allList 能拉到数据说明鉴权至少部分通了，
    // 待办/首页模块/借阅数等次要接口失败只在各自区块报错，
    // 不触发整页「登录已失效」横幅。手动刷新会再次允许重登。
    final needRelogin = _appState.dead;
    if (needRelogin && allowRelogin) {
      if (_reloginInFlight != null) {
        await _reloginInFlight;
        return;
      }
      final config = _accountManager.activeAccount?.ydxy;
      if (config != null && config.password.isNotEmpty) {
        final future = () async {
          final result = await _service.login(config.username, config.password);
          if (!mounted) return;
          if (result is YdxyLoginSuccess) {
            setState(() {
              _session = result.session;
              _reloginError = null;
            });
            await _loadHome(result.session, allowRelogin: false);
          } else if (result is YdxyLoginFailure) {
            setState(() {
              _reloginError = result.code.isEmpty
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
      _todoState.debugText = result.debugText;
      _todoState.code = result.code;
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
      _appState.debugText = result.debugText;
      _appState.code = result.code;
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
      _moduleState.debugText = result.debugText;
      _moduleState.code = result.code;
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

  Future<void> _loadOneCardBalance(YdxySession session) async {
    final result = await _service.callEncrypted(
      session,
      '/api/my/getOneCardBalance',
      method: 'POST',
      bodyJson: const {},
    );
    if (!mounted || !result.ok) return;
    setState(
      () => _oneCardBalance = YdxyService.extractBalance(result.data),
    );
  }

  /// 整页「登录已失效」横幅只看应用中心：allList 是本页主接口，
  /// 它通了就说明会话可用，次要接口失败不整页报警。
  bool get _sessionDead => _appState.dead;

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
              '账号密码只存本机。',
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
                        if (_modules.isNotEmpty ||
                            _moduleState.error != null) ...[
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
                          showSearch: true,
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
                if (state.rawText.isNotEmpty || state.debugText.isNotEmpty)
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
          debugText: state.debugText,
        ),
      ),
    );
  }

  Future<void> _openAccountManage() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AccountManageScreen()),
    );
    if (mounted) {
      setState(() {
        _loading = true;
        _reloginError = null;
      });
      _init();
    }
  }

  Widget _buildSessionDeadCard(ThemeData theme) {
    final config = _accountManager.activeAccount?.ydxy;
    final hasPassword = config != null && config.password.isNotEmpty;
    final message =
        _reloginError ??
        (hasPassword
            ? '应用中心接口返回登录失效，自动重新登录后仍未恢复。'
                  '可点右上角刷新重试，或退出后重新登录。'
            : '应用中心接口返回登录失效，且账号管理里没有保存 I萍院 '
                  '密码，无法自动重新登录。请去账号管理补填 I萍院 '
                  '密码，再回到本页即可自动恢复。');
    return Card(
      elevation: 0,
      color: theme.colorScheme.errorContainer.withValues(alpha: 0.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.lock_clock_outlined, color: theme.colorScheme.error),
                const SizedBox(width: 8),
                Expanded(child: Text(message)),
              ],
            ),
            const SizedBox(height: 12),
            if (hasPassword)
              FilledButton(onPressed: _logout, child: const Text('退出后重新登录'))
            else
              FilledButton(
                onPressed: _openAccountManage,
                child: const Text('去账号管理补填密码'),
              ),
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
    bool showSearch = false,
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
    final query = showSearch ? _appQuery.trim() : '';
    final visible = query.isEmpty
        ? entries
        : entries
              .where(
                (entry) =>
                    entry.name.contains(query) ||
                    entry.group.contains(query) ||
                    entry.description.contains(query),
              )
              .toList();
    final groups = <String, List<YdxyAppEntry>>{};
    for (final entry in visible) {
      groups.putIfAbsent(entry.group, () => []).add(entry);
    }
    final linkCount = entries
        .where((entry) => _service.openTarget(entry, _session) != null)
        .length;
    return _sectionCard(
      theme,
      title: '$title（${entries.length}）',
      state: state,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '共 ${entries.length} 个 · $linkCount 个可打开链接 · '
            '${entries.length - linkCount} 个未识别链接（点按看全部字段）',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (showSearch) ...[
            const SizedBox(height: 8),
            TextField(
              decoration: const InputDecoration(
                hintText: '搜索应用，如 维修申报 / 意见通 / 一卡通',
                prefixIcon: Icon(Icons.search),
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (value) => setState(() => _appQuery = value),
            ),
          ],
          if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                '没有匹配「$query」的应用',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          for (final group in groups.entries) ...[
            if (group.key.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 4),
                child: Text(
                  '${group.key}（${group.value.length}）',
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
                childAspectRatio: 0.72,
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
          if (entry.isIntranet ||
              _service.openTarget(entry, _session) == null)
            Text(
              entry.isIntranet ? '内网限定' : '无链接',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.error,
              ),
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
    final session = _session;
    final target = _service.openTarget(entry, session);
    if (target == null) {
      // 没识别出网页链接：直接展示该条目全部字段键值，方便
      // 截图反馈链接/打开方式到底在哪个字段（长按同效）。
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => _RawDataScreen(
            title: '${entry.name} · 原始数据',
            summary:
                '未识别到网页链接（可能是原生功能，或链接字段未适配）。'
                '以下为该条目全部字段，截图反馈即可继续适配。'
                '${entry.description.isEmpty ? '' : '\n描述：${entry.description}'}',
            rawText: const JsonEncoder.withIndent('  ').convert(entry.raw),
          ),
        ),
      );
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
      if (_oneCardBalance != null) ('一卡通余额', '$_oneCardBalance 元'),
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
              onPressed: _openAccountManage,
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

  /// 非敏感请求调试信息（head 字段取值、响应 code/msg 等）。
  final String debugText;

  const _RawDataScreen({
    required this.title,
    required this.summary,
    required this.rawText,
    this.debugText = '',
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
                    if (debugText.isNotEmpty) debugText,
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
          if (debugText.isNotEmpty) ...[
            SelectableText(debugText, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 12),
          ],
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
                mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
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
                  onLoadStart: (_, _) {
                    if (mounted) {
                      setState(() {
                        _loading = true;
                        _loadError = null;
                      });
                    }
                  },
                  onLoadStop: (_, _) {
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
                            if (widget.entry != null) ...[
                              const SizedBox(height: 8),
                              OutlinedButton(
                                onPressed: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => _RawDataScreen(
                                      title:
                                          '${widget.entry!.name} · 原始数据',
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
