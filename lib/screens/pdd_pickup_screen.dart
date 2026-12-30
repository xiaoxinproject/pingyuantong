/// 拼多多快递取件码页面
///
/// 原理参考 HandyCode（https://github.com/xianhe51920/handycode，MIT）：
/// 在 WebView 中加载拼多多官方取件页，登录、验证、取码都由官方网页完成；
/// 官方页面的业务请求发往 api.pinduoduo.com（跨站，Cookie 被拦），
/// 通过拦截其 _app 脚本并在执行前注入同源路由脚本，把请求改走
/// m.pinduoduo.net 的 /proxy/api 同源代理，身份码与待取包裹即可正常显示。
/// 本应用不读取、不保存拼多多账号密码、验证码、Cookie 与码值。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

class PddPickupScreen extends StatefulWidget {
  const PddPickupScreen({super.key});

  @override
  State<PddPickupScreen> createState() => _PddPickupScreenState();
}

class _PddPickupScreenState extends State<PddPickupScreen> {
  static const String _entry =
      'https://m.pinduoduo.net/mdkd/package?tab=ID_CODE';
  static final RegExp _appBundlePattern = RegExp(
    r'^https://pfile\.pddpic\.com/mdkd/mdkd/_next/static/chunks/pages/_app-[0-9a-f]+\.js$',
  );

  InAppWebViewController? _controller;
  String? _sameOriginScript;
  bool _loading = true;
  bool _returnedAfterLogin = false;

  @override
  void initState() {
    super.initState();
    rootBundle.loadString('assets/pdd/pdd-same-origin.js').then((script) {
      _sameOriginScript = script;
    });
  }

  bool _isAllowed(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host == 'm.pinduoduo.net';
  }

  bool _isHomeRedirect(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.host == 'm.pinduoduo.net' &&
        (uri.path == '/' || uri.path == '/index.html');
  }

  /// 拦截官方 _app 脚本，在其执行前注入同源路由脚本
  Future<WebResourceResponse?> _intercept(
    InAppWebViewController controller,
    WebResourceRequest request,
  ) async {
    final url = request.url.toString();
    if (request.method != 'GET' || !_appBundlePattern.hasMatch(url)) {
      return null;
    }
    final script =
        _sameOriginScript ??
        await rootBundle.loadString('assets/pdd/pdd-same-origin.js');
    _sameOriginScript = script;
    try {
      final response = await Dio().get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final bundle = utf8.decode(response.data ?? const []);
      return WebResourceResponse(
        contentType: 'application/javascript',
        contentEncoding: 'UTF-8',
        data: Uint8List.fromList(utf8.encode('$script\n$bundle')),
        headers: const {
          'Cache-Control': 'no-store',
          'Access-Control-Allow-Origin': 'https://m.pinduoduo.net',
        },
        statusCode: 200,
        reasonPhrase: 'OK',
      );
    } catch (_) {
      // 拦截失败时放行原脚本，页面可能需要重新登录
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('拼多多取件码'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: () => _controller?.loadUrl(
              urlRequest: URLRequest(url: WebUri(_entry)),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: theme.colorScheme.primaryContainer.withValues(alpha: 0.55),
            child: Text(
              '官方网页登录后显示身份码与待取包裹；网页登录可能与拼多多 App 互挤，'
              '建议用小号登录并绑定收件手机号。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(_entry)),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                domStorageEnabled: true,
                thirdPartyCookiesEnabled: false,
                mixedContentMode: MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
                useWideViewPort: true,
                loadWithOverviewMode: true,
                supportZoom: false,
              ),
              onWebViewCreated: (controller) => _controller = controller,
              shouldInterceptRequest: _intercept,
              shouldOverrideUrlLoading: (controller, action) async {
                final url = action.request.url?.toString() ?? '';
                if (action.isForMainFrame && !_isAllowed(url)) {
                  // 拦截跳 App 等外部地址，留在官方网页
                  return NavigationActionPolicy.CANCEL;
                }
                return NavigationActionPolicy.ALLOW;
              },
              onLoadStart: (controller, url) {
                setState(() => _loading = true);
                final current = url?.toString() ?? '';
                // 验证后落到首页时自动返回取件页（最多一次，避免循环）
                if (_isHomeRedirect(current) && !_returnedAfterLogin) {
                  _returnedAfterLogin = true;
                  controller.stopLoading();
                  controller.loadUrl(
                    urlRequest: URLRequest(url: WebUri(_entry)),
                  );
                }
                if (current.contains('/mdkd/')) {
                  _returnedAfterLogin = false;
                }
              },
              onLoadStop: (controller, url) {
                if (mounted) setState(() => _loading = false);
              },
              onReceivedError: (controller, request, error) {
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
