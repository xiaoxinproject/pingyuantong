import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'services/services.dart';
import 'services/library_keep_alive.dart';
import 'services/traceint_web_executor.dart';
import 'screens/screens.dart';
import 'screens/wanxiao_water_screen.dart' show openWanxiaoApp;
import 'models/account.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 图书馆写操作 WebView 执行器取 Overlay 用。
  TraceIntWebExecutor.navigatorKey = IcarusApp.navigatorKey;

  // 初始化版本信息
  await UpdateService.initVersionInfo();

  // 注意：不再在启动时自动清理 APK，避免清理用户刚下载但还未安装的更新包
  // APK 会在用户点击安装后自动清理，或在应用更新成功后清理旧版本

  // 初始化主题服务
  await ThemeService().init();

  // 初始化账号管理器
  await AccountManager().init();

  // 初始化小组件服务
  await WidgetService.initialize();

  // 延迟初始化通知服务（减少启动时间和内存占用）
  // 通知服务会在首次使用时自动初始化

  // 设置系统UI样式
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
  );
  // 启用边缘到边缘显示
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const IcarusApp());

  // 图书馆登录保活（默认开，设置页可关）+ 过期提醒点击直达设置页。
  NotificationService.onNotificationTap = (String? payload) {
    if (payload == 'low_electricity') {
      final BuildContext? ctx = IcarusApp.navigatorKey.currentContext;
      if (ctx != null) openWanxiaoApp(ctx);
    }
    if (payload == 'library_cookie_expiry') {
      IcarusApp.navigatorKey.currentState?.push(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => const LibrarySettingsScreen(),
        ),
      );
    }
  };
  LibraryKeepAlive.instance.start();
  NotificationService().launchPayload().then((String? payload) {
    if (payload == 'low_electricity') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final BuildContext? ctx = IcarusApp.navigatorKey.currentContext;
        if (ctx != null) openWanxiaoApp(ctx);
      });
    }
    if (payload == 'library_cookie_expiry') {
      // 等首帧后跳转，避免 Navigator 未就绪。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        IcarusApp.navigatorKey.currentState?.push(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => const LibrarySettingsScreen(),
          ),
        );
      });
    }
  });
}

/// 萍苑通应用主入口
class IcarusApp extends StatefulWidget {
  const IcarusApp({super.key});

  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  @override
  State<IcarusApp> createState() => _IcarusAppState();
}

class _IcarusAppState extends State<IcarusApp> {
  // 默认种子色 - 当系统不支持动态取色时使用
  static const Color _defaultSeedColor = Color(0xFF6366F1);

  final ThemeService _themeService = ThemeService();

  @override
  void initState() {
    super.initState();
    _themeService.addListener(_onThemeChanged);
  }

  @override
  void dispose() {
    _themeService.removeListener(_onThemeChanged);
    super.dispose();
  }

  void _onThemeChanged() {
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // 使用 DynamicColorBuilder 支持莫奈取色
    return DynamicColorBuilder(
      builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
        // 选了预设配色时用种子色生成并覆盖动态取色；
        // 莫奈动态时优先系统动态颜色，否则默认种子色。
        final seed = _themeService.palette.seed;
        ColorScheme schemeFor(ColorScheme? dynamic, Brightness brightness) {
          if (seed != null) {
            return ColorScheme.fromSeed(
              seedColor: seed,
              brightness: brightness,
            );
          }
          return dynamic ??
              ColorScheme.fromSeed(
                seedColor: _defaultSeedColor,
                brightness: brightness,
              );
        }

        final lightColorScheme = schemeFor(lightDynamic, Brightness.light);
        final darkColorScheme = schemeFor(darkDynamic, Brightness.dark);

        return MaterialApp(
          navigatorKey: IcarusApp.navigatorKey,
          title: '萍苑通',
          debugShowCheckedModeBanner: false,
          // 本地化配置 - 支持中文
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: _buildTheme(lightColorScheme),
          darkTheme: _buildTheme(darkColorScheme),
          themeMode: _themeService.themeMode,
          // 玻璃材质的环境光斑背景铺在所有页面之下，
          // 半透明表面透出光斑才有磨砂/液态玻璃感。
          builder: (context, child) => AppMaterialBackground(
            material: _themeService.material,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const AppNavigator(),
        );
      },
    );
  }

  /// 玻璃材质下把表面色降透明度：全 App 显式用
  /// surface / surfaceContainer* 的卡片、弹窗、导航栏
  /// 都会自动变半透明，不用逐个组件改。文字色不动，
  /// 保证对比度。液态玻璃比磨砂透得多，拉开三档差距。
  ColorScheme _materialScheme(ColorScheme scheme, AppMaterial material) {
    if (!material.isGlass) return scheme;
    final liquid = material == AppMaterial.liquidGlass;
    Color a(Color c, double frosted, double liquidAlpha) =>
        c.withValues(alpha: liquid ? liquidAlpha : frosted);
    // 透明度设下限保证文字对比度：磨砂轻透、液态更透但
    // 不糊字；局部再叠 withValues 的色块也不会跌破可读线。
    return scheme.copyWith(
      surface: a(scheme.surface, 0.92, 0.82),
      surfaceContainerLowest: a(scheme.surfaceContainerLowest, 0.86, 0.74),
      surfaceContainerLow: a(scheme.surfaceContainerLow, 0.88, 0.78),
      surfaceContainer: a(scheme.surfaceContainer, 0.90, 0.80),
      surfaceContainerHigh: a(scheme.surfaceContainerHigh, 0.93, 0.85),
      surfaceContainerHighest: a(scheme.surfaceContainerHighest, 0.95, 0.88),
      primaryContainer: a(scheme.primaryContainer, 0.90, 0.82),
      secondaryContainer: a(scheme.secondaryContainer, 0.90, 0.82),
      tertiaryContainer: a(scheme.tertiaryContainer, 0.90, 0.82),
      errorContainer: a(scheme.errorContainer, 0.90, 0.82),
    );
  }

  /// 构建主题（支持动态 ColorScheme 与三档材质）
  ThemeData _buildTheme(ColorScheme rawScheme) {
    final material = _themeService.material;
    final colorScheme = _materialScheme(rawScheme, material);
    final glass = material.isGlass;
    final liquid = material == AppMaterial.liquidGlass;
    // 玻璃边框：磨砂柔和描边，液态玻璃高光描边更亮更粗。
    final glassSide = glass
        ? BorderSide(
            color: liquid
                ? Color.lerp(
                    colorScheme.primary,
                    Colors.white,
                    colorScheme.brightness == Brightness.dark ? 0.35 : 0.55,
                  )!.withValues(alpha: 0.75)
                : colorScheme.outline.withValues(alpha: 0.35),
            width: liquid ? 1.2 : 1,
          )
        : BorderSide.none;
    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      extensions: [AppMaterialTheme(material)],
      // 玻璃材质下脚手架透明，露出环境光斑背景。
      scaffoldBackgroundColor: glass ? Colors.transparent : null,
      // 全局页面过渡动画 - Material You 推荐的动画
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        },
      ),
      // 现代化卡片
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(material.cardRadius),
          side: glassSide,
        ),
        color: colorScheme.surfaceContainerLowest,
        surfaceTintColor: Colors.transparent,
      ),
      // FAB 样式
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        elevation: 2,
        highlightElevation: 4,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      // 现代化按钮
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 18),
          textStyle: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.5,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 18),
          side: BorderSide(color: colorScheme.outline.withValues(alpha: 0.5)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        ),
      ),
      // 现代化 AppBar
      appBarTheme: AppBarTheme(
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
        // 玻璃材质下 AppBar 半透明，透出环境光斑。
        backgroundColor: glass ? colorScheme.surface : Colors.transparent,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: colorScheme.onSurface,
          fontSize: 20,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.5,
        ),
        iconTheme: IconThemeData(color: colorScheme.onSurface),
      ),
      // 现代化输入框
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colorScheme.surfaceContainerHighest,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colorScheme.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colorScheme.error, width: 1),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 20,
          vertical: 18,
        ),
      ),
      // 现代化底部导航
      navigationBarTheme: NavigationBarThemeData(
        elevation: 0,
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: glass
            ? colorScheme.primaryContainer.withValues(
                alpha: liquid ? 0.72 : 0.85,
              )
            : colorScheme.primaryContainer,
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(liquid ? 20 : 16),
          side: glassSide,
        ),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        height: 80,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: colorScheme.primary,
            );
          }
          return TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: colorScheme.onSurfaceVariant,
          );
        }),
      ),
      // 现代化底部弹窗
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colorScheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          side: glassSide,
        ),
        dragHandleColor: colorScheme.outline.withValues(alpha: 0.4),
        dragHandleSize: const Size(40, 4),
        showDragHandle: true,
      ),
      // 现代化对话框
      dialogTheme: DialogThemeData(
        elevation: 0,
        backgroundColor: colorScheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(liquid ? 32 : 28),
          side: glassSide,
        ),
      ),
      // 现代化 Snackbar
      snackBarTheme: SnackBarThemeData(
        backgroundColor: colorScheme.inverseSurface,
        contentTextStyle: TextStyle(color: colorScheme.onInverseSurface),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        elevation: 0,
      ),
      // 列表项
      listTileTheme: ListTileThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      ),
      // 分割线
      dividerTheme: DividerThemeData(
        color: colorScheme.outline.withValues(alpha: 0.1),
        thickness: 1,
        space: 1,
      ),
      // 扩展面板
      expansionTileTheme: ExpansionTileThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        collapsedShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
      ),
      // Chip 样式
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(liquid ? 16 : 12),
          side: glassSide,
        ),
        side: glassSide,
        backgroundColor: colorScheme.surfaceContainerLow,
        selectedColor: colorScheme.primaryContainer,
        disabledColor: colorScheme.surfaceContainerHighest,
        labelStyle: TextStyle(color: colorScheme.onSurface),
        secondaryLabelStyle: TextStyle(color: colorScheme.onPrimaryContainer),
      ),
      // 分段控件：选中态用 primaryContainer，玻璃下也一眼可辨。
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? colorScheme.primaryContainer
                : colorScheme.surfaceContainerLow,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? colorScheme.onPrimaryContainer
                : colorScheme.onSurface,
          ),
          side: WidgetStatePropertyAll(
            glass
                ? glassSide
                : BorderSide(
                    color: colorScheme.outline.withValues(alpha: 0.4),
                  ),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(liquid ? 18 : 14),
            ),
          ),
        ),
      ),
      // 选项卡（TabBar）：玻璃下指示器为半透明高光胶囊，
      // 未选中标签弱化，整条与背景材质一致。
      tabBarTheme: TabBarThemeData(
        indicator: BoxDecoration(
          color: glass
              ? colorScheme.primaryContainer.withValues(
                  alpha: liquid ? 0.72 : 0.85,
                )
              : colorScheme.primaryContainer,
          borderRadius: BorderRadius.circular(liquid ? 18 : 14),
          border: glass
              ? Border.fromBorderSide(glassSide)
              : null,
        ),
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: Colors.transparent,
        labelColor: colorScheme.onPrimaryContainer,
        unselectedLabelColor: colorScheme.onSurfaceVariant,
        labelStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
      toggleButtonsTheme: ToggleButtonsThemeData(
        borderRadius: BorderRadius.circular(liquid ? 18 : 14),
        borderColor: glass
            ? glassSide.color
            : colorScheme.outline.withValues(alpha: 0.4),
        selectedBorderColor: glass
            ? glassSide.color
            : colorScheme.outline.withValues(alpha: 0.4),
        fillColor: glass
            ? colorScheme.primaryContainer.withValues(
                alpha: liquid ? 0.72 : 0.85,
              )
            : colorScheme.primaryContainer,
        selectedColor: colorScheme.onPrimaryContainer,
        color: colorScheme.onSurface,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colorScheme.onPrimary
              : colorScheme.outline,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colorScheme.primary
              : colorScheme.surfaceContainerHighest,
        ),
      ),
    );
  }
}

/// 应用导航器 - 处理登录状态
class AppNavigator extends StatefulWidget {
  const AppNavigator({super.key});

  @override
  State<AppNavigator> createState() => _AppNavigatorState();
}

class _AppNavigatorState extends State<AppNavigator>
    with SingleTickerProviderStateMixin {
  // 教务系统服务实例
  late final JwxtService _jwxtService;
  // 数据管理器
  DataManager? _dataManager;

  bool _isLoggedIn = false;
  bool _isLoading = true;
  String? _loadingMessage;
  String? _loginErrorMessage; // 登录失败的错误消息（传递给登录页面）

  // 静默登录失败最大次数
  static const int _maxSilentLoginFailures = 10;

  // 是否有保存的凭据（用于无感登录）
  // ignore: unused_field
  bool _hasCredentials = false;

  // 加载动画控制器
  late AnimationController _loadingAnimationController;
  late Animation<double> _pulseAnimation;
  late Animation<double> _fadeAnimation;

  @override
  void initState() {
    super.initState();
    _jwxtService = JwxtService(baseUrl: 'https://jw.pxu.edu.cn');

    // 初始化动画
    _loadingAnimationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);

    _pulseAnimation = Tween<double>(begin: 1.0, end: 1.15).animate(
      CurvedAnimation(
        parent: _loadingAnimationController,
        curve: Curves.easeInOut,
      ),
    );

    _fadeAnimation = Tween<double>(begin: 0.6, end: 1.0).animate(
      CurvedAnimation(
        parent: _loadingAnimationController,
        curve: Curves.easeInOut,
      ),
    );

    // 设置自动重登回调
    _jwxtService.setAutoReloginCallback(_performAutoRelogin);

    _tryAutoLogin();
  }

  /// 执行无感自动重登（Cookie 失效时调用）
  Future<bool> _performAutoRelogin() async {
    try {
      // 从 AccountManager 获取当前活跃账号
      final accountManager = AccountManager();
      final activeAccount = accountManager.activeAccount;

      if (activeAccount == null) {
        debugPrint('无保存的账号，无法自动重登');
        return false;
      }

      debugPrint('正在执行无感自动重登...');
      final result = await _jwxtService.autoLogin(
        username: activeAccount.username,
        password: activeAccount.password,
      );

      if (result is LoginSuccess) {
        debugPrint('无感自动重登教务系统成功');
        // 重置失败计数
        await AuthStorage.resetSilentLoginFailCount();

        // 如果有学习通账号，同时重新登录学习通
        if (activeAccount.xuexitong != null) {
          final xxtSuccess = await XxtService().login(
            activeAccount.xuexitong!.username,
            activeAccount.xuexitong!.password,
          );
          if (xxtSuccess) {
            debugPrint('无感重登学习通成功');
          } else {
            debugPrint('无感重登学习通失败，但继续使用教务系统');
          }
        }

        return true;
      } else {
        debugPrint('无感自动重登失败');
        // 增加失败计数
        final failCount = await AuthStorage.incrementSilentLoginFailCount();
        debugPrint('静默登录失败次数: $failCount');

        // 如果失败次数达到上限，返回登录页面
        if (failCount >= _maxSilentLoginFailures) {
          debugPrint('静默登录失败次数达到上限，返回登录页面');
          if (mounted) {
            setState(() {
              _isLoggedIn = false;
              _loginErrorMessage = '登录凭证已失效，请重新登录';
            });
          }
        }
        return false;
      }
    } catch (e) {
      debugPrint('无感自动重登异常: $e');
      // 增加失败计数
      final failCount = await AuthStorage.incrementSilentLoginFailCount();
      if (failCount >= _maxSilentLoginFailures && mounted) {
        setState(() {
          _isLoggedIn = false;
          _loginErrorMessage = '登录凭证已失效，请重新登录';
        });
      }
      return false;
    }
  }

  /// 尝试自动登录
  Future<void> _tryAutoLogin() async {
    setState(() {
      _isLoading = true;
      _loadingMessage = '正在检查登录状态...';
    });

    try {
      // 检查是否选择仅使用学习通功能
      final skipJwxtLogin = await AuthStorage.getSkipJwxtLogin();
      if (skipJwxtLogin) {
        // 跳过教务系统登录,直接进入应用
        // 创建一个占位的DataManager以支持MainShell的基本功能
        _initDataManager();

        if (mounted) {
          setState(() {
            _isLoggedIn = true;
            _isLoading = false;
          });
        }
        return;
      }

      // 从 AccountManager 获取当前活跃账号
      final accountManager = AccountManager();
      final activeAccount = accountManager.activeAccount;

      if (activeAccount != null) {
        // 有活跃账号，直接进入主页（无感登录）
        // Cookie 失效时会通过 _performAutoRelogin 在后台自动处理
        _hasCredentials = true;
        _initDataManager();

        // 启用延迟刷新模式，先加载缓存数据，10秒后再从网络刷新
        _dataManager?.initialize(delayedRefresh: true);

        if (mounted) {
          setState(() {
            _isLoggedIn = true;
            _isLoading = false;
          });
        }

        // 在后台静默执行登录以获取/刷新 Cookie
        _performSilentLogin(
          activeAccount.username,
          activeAccount.password,
          activeAccount.xuexitong,
        );
        return;
      }
    } catch (e) {
      debugPrint('检查账号失败: $e');
    }

    // 没有活跃账号，显示登录页面
    if (mounted) {
      setState(() {
        _isLoading = false;
      });
    }
  }

  /// 后台静默登录（不影响前端显示）
  Future<void> _performSilentLogin(
    String username,
    String password,
    XuexitongAccount? xuexitong,
  ) async {
    try {
      debugPrint('正在后台静默登录教务系统...');
      final result = await _jwxtService.autoLogin(
        username: username,
        password: password,
      );

      if (result is LoginSuccess) {
        debugPrint('后台静默登录教务系统成功');
        await AuthStorage.resetSilentLoginFailCount();

        // 如果有学习通账号，同时登录学习通
        if (xuexitong != null) {
          debugPrint('正在后台静默登录学习通...');
          final xxtSuccess = await XxtService().login(
            xuexitong.username,
            xuexitong.password,
          );
          if (xxtSuccess) {
            debugPrint('后台静默登录学习通成功');
          } else {
            debugPrint('后台静默登录学习通失败');
          }
        }
      } else {
        debugPrint('后台静默登录教务系统失败');
        final failCount = await AuthStorage.incrementSilentLoginFailCount();
        debugPrint('静默登录失败次数: $failCount');

        // 达到失败上限，返回登录页面
        if (failCount >= _maxSilentLoginFailures && mounted) {
          setState(() {
            _isLoggedIn = false;
            _loginErrorMessage = '登录凭证已失效，请重新登录';
          });
        }
      }
    } catch (e) {
      debugPrint('后台静默登录异常: $e');
      final failCount = await AuthStorage.incrementSilentLoginFailCount();
      if (failCount >= _maxSilentLoginFailures && mounted) {
        setState(() {
          _isLoggedIn = false;
          _loginErrorMessage = '登录凭证已失效，请重新登录';
        });
      }
    }
  }

  /// 初始化数据管理器
  void _initDataManager() {
    _dataManager?.dispose();
    _dataManager = DataManager(jwxtService: _jwxtService);
  }

  @override
  void dispose() {
    _loadingAnimationController.dispose();
    _dataManager?.dispose();
    _jwxtService.setAutoReloginCallback(null); // 清除回调
    _jwxtService.dispose();
    super.dispose();
  }

  void _onLoginSuccess() {
    _initDataManager();
    // 重置失败计数和错误消息
    AuthStorage.resetSilentLoginFailCount();
    setState(() {
      _isLoggedIn = true;
      _loginErrorMessage = null;
    });
  }

  /// 切换账号（使用存储的账号密码自动登录）
  Future<void> _onSwitchAccount() async {
    // 显示加载状态
    setState(() {
      _isLoading = true;
      _loadingMessage = '正在切换账号...';
    });

    // 1. 完全清除所有服务状态
    _jwxtService.clearSession(); // 清除教务系统会话
    XxtService().clearSession(); // 清除学习通会话
    XxtSignService().clearSession(); // 清除学习通签到会话，防串号
    await YdxyService().logout(); // 清除 I萍院 会话，新账号进学校应用时按其配置自动登录

    // 2. 清除数据管理器
    _dataManager?.dispose();
    _dataManager = null;

    // 3. 清除所有数据缓存
    await AuthStorage.clearAllDataCache();

    // 4. 获取当前活跃账号
    final accountManager = AccountManager();
    final activeAccount = accountManager.activeAccount;

    if (activeAccount == null) {
      // 没有活跃账号，跳转到登录页面
      setState(() {
        _isLoading = false;
        _isLoggedIn = false;
        _loginErrorMessage = null;
      });
      return;
    }

    try {
      // 5. 使用新账号登录教务系统
      setState(() {
        _loadingMessage = '正在登录教务系统...';
      });

      final result = await _jwxtService.autoLogin(
        username: activeAccount.username,
        password: activeAccount.password,
      );

      if (result is! LoginSuccess) {
        debugPrint('账号切换：教务系统登录失败');
        if (mounted) {
          setState(() {
            _isLoading = false;
            _isLoggedIn = false;
            _loginErrorMessage = '教务系统登录失败，请检查账号密码';
          });
        }
        return;
      }

      debugPrint('账号切换：教务系统登录成功');
      await AuthStorage.resetSilentLoginFailCount();

      // 6. 更新账号管理器中的显示名称（如果获取到了用户名）
      if (_jwxtService.currentUser?.name != null) {
        await accountManager.updateDisplayName(
          activeAccount.id,
          _jwxtService.currentUser!.name,
        );
      }

      // 7. 如果有学习通账号，登录学习通
      if (activeAccount.xuexitong != null) {
        setState(() {
          _loadingMessage = '正在登录学习通...';
        });

        final xxtSuccess = await XxtService().login(
          activeAccount.xuexitong!.username,
          activeAccount.xuexitong!.password,
        );

        if (xxtSuccess) {
          debugPrint('账号切换：学习通登录成功');
        } else {
          debugPrint('账号切换：学习通登录失败，但继续使用教务系统');
        }
      }

      // 8. 重新初始化数据管理器
      _initDataManager();
      await _dataManager?.initialize(delayedRefresh: false);

      if (mounted) {
        setState(() {
          _isLoggedIn = true;
          _isLoading = false;
          _loginErrorMessage = null;
        });
      }
    } catch (e) {
      debugPrint('账号切换异常: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isLoggedIn = false;
          _loginErrorMessage = '登录失败: $e';
        });
      }
    }
  }

  void _onLogout() async {
    await _jwxtService.logout();
    await AuthStorage.clearCredentials();
    await AuthStorage.clearAllDataCache(); // 清除所有数据缓存
    await AuthStorage.resetSilentLoginFailCount(); // 重置失败计数
    await AuthStorage.setSkipJwxtLogin(false); // 清除跳过登录标志
    XxtService().clearSession(); // 清除学习通登录状态
    XxtSignService().clearSession(); // 清除学习通签到会话
    await YdxyService().logout(); // 清除 I萍院 会话
    _dataManager?.dispose();
    _dataManager = null;
    setState(() {
      _isLoggedIn = false;
      _loginErrorMessage = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    // 显示加载中
    if (_isLoading) {
      return Scaffold(
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                colorScheme.primary.withValues(alpha: 0.1),
                colorScheme.surface,
                colorScheme.secondary.withValues(alpha: 0.05),
              ],
            ),
          ),
          child: SafeArea(
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // 动画 Logo
                  AnimatedBuilder(
                    animation: _loadingAnimationController,
                    builder: (context, child) {
                      return Transform.scale(
                        scale: _pulseAnimation.value,
                        child: Opacity(
                          opacity: _fadeAnimation.value,
                          child: Container(
                            padding: const EdgeInsets.all(28),
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  colorScheme.primary,
                                  colorScheme.tertiary,
                                ],
                              ),
                              borderRadius: BorderRadius.circular(36),
                              boxShadow: [
                                BoxShadow(
                                  color: colorScheme.primary.withValues(
                                    alpha: 0.4,
                                  ),
                                  blurRadius: 30,
                                  spreadRadius: 5,
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.school_rounded,
                              size: 56,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 32),
                  Text(
                    '萍苑通',
                    style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: colorScheme.onSurface,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer.withValues(
                        alpha: 0.5,
                      ),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '校园服务聚合平台',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(height: 48),
                  SizedBox(
                    width: 32,
                    height: 32,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      color: colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 20),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: Text(
                      _loadingMessage ?? '加载中...',
                      key: ValueKey(_loadingMessage),
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    // 根据登录状态显示不同页面
    if (_isLoggedIn && _dataManager != null) {
      return MainShell(
        dataManager: _dataManager!,
        onLogout: _onLogout,
        onSwitchAccount: _onSwitchAccount,
      );
    } else {
      return LoginScreen(
        jwxtService: _jwxtService,
        onLoginSuccess: _onLoginSuccess,
        errorMessage: _loginErrorMessage,
      );
    }
  }
}
