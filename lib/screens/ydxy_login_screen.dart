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
        (session == null ||
            session.userId != config.username ||
            session.rawUserJson.isEmpty)) {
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

  Future<void> _loadHome(
    YdxySession session, {
    bool allowRelogin = true,
  }) async {
    await Future.wait([
      _loadTodos(session),
      _loadApps(session),
      _loadModules(session),
      _loadLibraryNum(session),
    ]);
    if (!mounted) return;
    // 只有应用中心（allList）判定会话失效、或老会话缺登录原文时
    // 才自动重新登录：allList 能拉到数据说明鉴权至少部分通了，
    // 待办/首页模块/借阅数等次要接口失败只在各自区块报错，
    // 不触发整页「登录已失效」横幅。手动刷新会再次允许重登。
    final needRelogin = _appState.dead || session.rawUserJson.isEmpty;
    if (needRelogin && allowRelogin) {
      final config = _accountManager.activeAccount?.ydxy;
      if (config != null && config.password.isNotEmpty) {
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
                        ] else if (_session!.rawUserJson.isEmpty) ...[
                          // 应用中心能拉到但老会话缺登录原文：H5 入口
                          // 拼不了登录态，提示补填密码重新登录，
                          // 不误报「登录已失效/被挤下线」。
                          const SizedBox(height: 16),
                          _buildRawJsonHintCard(theme),
                        ],
                        const SizedBox(height: 16),
                        _buildTodoSection(theme),
                        if (_modules.isNotEmpty || _moduleState.error != null) ...[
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
    final message = _reloginError ??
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

  /// 老会话缺登录原文时的提示卡（非失效报警）。
  Widget _buildRawJsonHintCard(ThemeData theme) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.info_outline,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _reloginError ??
                        '当前是旧版本保存的登录会话，应用列表可以正常拉取，'
                            '但打开报修、意见通等 H5 入口需要重新登录补齐登录态。'
                            '账号管理里没有保存 I萍院 密码，请去补填后再回到本页，'
                            '或退出后重新登录。',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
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
    final session = _session;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _YdxyWebScreen(
          title: entry.name,
          // H5 入口拼加密 user_parm（意见通 JS 证实的机制）
          url: session == null
              ? entry.url
              : _service.h5UrlWithUserParm(entry.url, session),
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
