/// 图书馆写操作 WebView 执行器。
///
/// 背景：原生 Dio 请求（完整 Cookie + 新版 UA/App-Version 对照
/// libseat 后）真机仍被 traceint 风控拦截（「访问行为异常」）。
/// 改走浏览器环境：在微信 UA 的 WebView 里加载 traceint 官方
/// 页面，注入登录 Cookie 完整集合，在页面同源/官方跨源环境用
/// JS fetch 调 GraphQL 写操作（预约/取消/暂留/退座/签到/常用
/// 座位/验证码）。请求头（UA/Referer/Sec-Fetch/TLS 指纹）由
/// 浏览器自然生成，不伪造。读操作仍走原生 Dio。
///
/// 是否能绕过风控须真机验证，本文件不保证。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// 官方预约页（WebView 加载目标，也是手动兜底入口）。
const String traceIntOfficialUrl = 'https://web.traceint.com/web/index.html';

/// GraphQL 端点（与原生服务一致）。
const String traceIntGraphqlUrl =
    'https://wechat.v2.traceint.com/index.php/graphql/';

/// 微信 Android UA（与官方 H5 在微信内打开时的环境一致）。
const String traceIntWechatUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/126.0.6478.122 Mobile Safari/537.36 '
    'MicroMessenger/8.0.49.2600(0x28003158) WeChat/arm64 Weixin '
    'NetType/WIFI Language/zh_CN ABI/arm64';

/// 把 "a=1; b=2" Cookie 串写入 WebView Cookie 仓库（两个域名）。
Future<void> injectTraceIntCookies(String cookie) async {
  final CookieManager manager = CookieManager.instance();
  final Map<String, String> pairs = <String, String>{};
  for (final String part in cookie.split(';')) {
    final String trimmed = part.trim();
    final int eq = trimmed.indexOf('=');
    if (eq <= 0) continue;
    pairs[trimmed.substring(0, eq).trim()] = trimmed.substring(eq + 1).trim();
  }
  for (final MapEntry<String, String> e in pairs.entries) {
    if (e.value.isEmpty) continue;
    for (final String host in <String>[
      'wechat.v2.traceint.com',
      'web.traceint.com',
    ]) {
      await manager.setCookie(
        url: WebUri('https://$host/'),
        name: e.key,
        value: e.value,
        domain: host,
        path: '/',
        isSecure: true,
      );
    }
  }
}

/// 从 WebView Cookie 仓库读回最新 Cookie 串（合并两个域名，
/// wechat 域优先），供会话刷新保存。读不到返回 null。
Future<String?> readTraceIntCookies() async {
  final CookieManager manager = CookieManager.instance();
  final Map<String, String> merged = <String, String>{};
  for (final String host in <String>[
    'web.traceint.com',
    'wechat.v2.traceint.com',
  ]) {
    try {
      final List<Cookie> cookies = await manager.getCookies(
        url: WebUri('https://$host/'),
      );
      for (final Cookie c in cookies) {
        if (c.value.toString().isNotEmpty) {
          merged[c.name] = c.value.toString();
        }
      }
    } catch (_) {
      // 单域名读失败不影响另一域名。
    }
  }
  if (!merged.containsKey('Authorization')) return null;
  return merged.entries
      .map((MapEntry<String, String> e) => '${e.key}=${e.value}')
      .join('; ');
}

/// WebView 执行失败（页面加载/JS 桥/超时），与服务器业务错误区分。
class TraceIntWebException implements Exception {
  final String message;
  const TraceIntWebException(this.message);
  @override
  String toString() => message;
}

/// 单例隐藏 WebView：Overlay 常驻（屏外布局保证 JS 运行），
/// 写操作串行执行并保持最小间隔，避免叠加高频。
class TraceIntWebExecutor {
  TraceIntWebExecutor._();
  static final TraceIntWebExecutor instance = TraceIntWebExecutor._();

  /// 由 main 注入的应用 NavigatorKey（取 Overlay）。
  static GlobalKey<NavigatorState>? navigatorKey;

  OverlayEntry? _entry;
  InAppWebViewController? _controller;
  Completer<void>? _pageReady;
  String? _loadedCookie;
  String? _currentUrl;
  Future<void> _chain = Future<void>.value();
  DateTime _lastRunAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 在 WebView 页面环境执行一次 GraphQL POST，返回
  /// (HTTP 状态码, 响应文本)。[cookie] 变化时重注入并重载页面。
  Future<({int status, String text})> postGraphql(String cookie, String body) {
    final Future<({int status, String text})> task = _chain.then((_) async {
      final Duration since = DateTime.now().difference(_lastRunAt);
      const Duration minGap = Duration(milliseconds: 900);
      if (since < minGap) {
        await Future<void>.delayed(minGap - since);
      }
      _lastRunAt = DateTime.now();
      return _postNow(cookie, body);
    });
    _chain = task.then((_) {}, onError: (_) {});
    return task;
  }

  Future<({int status, String text})> _postNow(
    String cookie,
    String body,
  ) async {
    try {
      final InAppWebViewController controller = await _ensurePage(cookie);
      final CallAsyncJavaScriptResult? result = await controller
          .callAsyncJavaScript(
            functionBody: '''
              const r = await fetch(url, {
                method: 'POST',
                credentials: 'include',
                headers: {
                  'Content-Type': 'application/json',
                  'app-version': '2.2.9'
                },
                body: body
              });
              const t = await r.text();
              return JSON.stringify({status: r.status, text: t});
            ''',
            arguments: <String, dynamic>{
              'url': traceIntGraphqlUrl,
              'body': body,
            },
          )
          .timeout(const Duration(seconds: 25));
      if (result == null || result.error != null) {
        throw TraceIntWebException('WebView 内请求失败：${result?.error ?? '无返回'}');
      }
      final Map<String, dynamic> decoded = Map<String, dynamic>.from(
        jsonDecode(result.value.toString()) as Map,
      );
      return (
        status: (decoded['status'] as num?)?.toInt() ?? 0,
        text: decoded['text']?.toString() ?? '',
      );
    } on TimeoutException {
      _dispose();
      throw const TraceIntWebException('WebView 内请求超时，请稍后重试');
    } on TraceIntWebException {
      rethrow;
    } catch (e) {
      _dispose();
      throw TraceIntWebException('WebView 内请求失败：$e');
    }
  }

  Future<InAppWebViewController> _ensurePage(String cookie) async {
    final bool cookieChanged = _loadedCookie != cookie;
    if (_controller != null && !cookieChanged && _pageReady != null) {
      await _pageReady!.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () => throw const TraceIntWebException('官方页面加载超时'),
      );
      return _controller!;
    }
    _dispose();
    final BuildContext? context = navigatorKey?.currentContext;
    final OverlayState? overlay = context == null
        ? null
        : Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) {
      throw const TraceIntWebException('应用界面未就绪，无法启动 WebView 执行');
    }
    await injectTraceIntCookies(cookie);
    final Completer<void> ready = Completer<void>();
    _pageReady = ready;
    _loadedCookie = cookie;
    final Completer<InAppWebViewController> created =
        Completer<InAppWebViewController>();
    _entry = OverlayEntry(
      builder: (BuildContext context) => Positioned(
        // 屏外但真实布局尺寸，保证页面 JS/定时器正常运行。
        left: -1000,
        top: 0,
        width: 390,
        height: 700,
        child: InAppWebView(
          initialUrlRequest: URLRequest(url: WebUri(traceIntOfficialUrl)),
          initialSettings: InAppWebViewSettings(
            userAgent: traceIntWechatUserAgent,
            javaScriptEnabled: true,
            domStorageEnabled: true,
            thirdPartyCookiesEnabled: true,
          ),
          onWebViewCreated: (InAppWebViewController controller) {
            _controller = controller;
            if (!created.isCompleted) created.complete(controller);
          },
          onLoadStop: (InAppWebViewController controller, WebUri? url) {
            _currentUrl = url?.toString();
            if (!ready.isCompleted) {
              // 页面脚本初始化稍等再发请求，更接近真人节奏。
              Future<void>.delayed(const Duration(milliseconds: 800), () {
                if (!ready.isCompleted) ready.complete();
              });
            }
          },
          onReceivedError:
              (
                InAppWebViewController controller,
                WebResourceRequest request,
                WebResourceError error,
              ) {
                if (request.isForMainFrame == true && !ready.isCompleted) {
                  ready.completeError(
                    TraceIntWebException('官方页面加载失败：${error.description}'),
                  );
                }
              },
        ),
      ),
    );
    overlay.insert(_entry!);
    final InAppWebViewController controller = await created.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        _dispose();
        throw const TraceIntWebException('WebView 启动超时');
      },
    );
    await ready.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () {
        _dispose();
        throw const TraceIntWebException('官方页面加载超时，请检查网络后重试');
      },
    );
    final String url = _currentUrl ?? '';
    if (url.contains('open.weixin.qq.com') || url.contains('oauth')) {
      _dispose();
      throw const TraceIntWebException('登录已失效，请重新扫码登录图书馆');
    }
    return controller;
  }

  void _dispose() {
    _entry?.remove();
    _entry = null;
    _controller = null;
    _pageReady = null;
    _loadedCookie = null;
    _currentUrl = null;
  }
}

/// 官方页面手动兜底：可见 WebView 打开 traceint 官方预约页
/// （注入登录 Cookie + 微信 UA），风控拦截时用户可在此手动操作。
class TraceIntOfficialPage extends StatefulWidget {
  final String cookie;
  const TraceIntOfficialPage({super.key, required this.cookie});

  @override
  State<TraceIntOfficialPage> createState() => _TraceIntOfficialPageState();
}

class _TraceIntOfficialPageState extends State<TraceIntOfficialPage> {
  bool _ready = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    injectTraceIntCookies(widget.cookie).then((_) {
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('图书馆官方预约页')),
      body: Column(
        children: <Widget>[
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: _ready
                ? InAppWebView(
                    initialUrlRequest: URLRequest(
                      url: WebUri(traceIntOfficialUrl),
                    ),
                    initialSettings: InAppWebViewSettings(
                      userAgent: traceIntWechatUserAgent,
                      javaScriptEnabled: true,
                      domStorageEnabled: true,
                      thirdPartyCookiesEnabled: true,
                    ),
                    onLoadStop: (_, _) {
                      if (mounted) setState(() => _loading = false);
                    },
                  )
                : const Center(child: CircularProgressIndicator()),
          ),
        ],
      ),
    );
  }
}
