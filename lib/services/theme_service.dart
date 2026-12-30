/// 主题服务
/// 管理深浅模式、配色（莫奈动态取色 / 预设种子色）与
/// 材质（普通 / 磨砂 / 液态玻璃），全部持久化、即时生效。
library;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 材质档位。
enum AppMaterial {
  /// 普通：实色 Material 3。
  normal,

  /// 磨砂：半透明表面 + 背景模糊 + 柔和边框。
  frosted,

  /// 液态玻璃：更透、模糊更强、高光描边、更大圆角。
  liquidGlass,
}

extension AppMaterialX on AppMaterial {
  String get id => switch (this) {
    AppMaterial.normal => 'normal',
    AppMaterial.frosted => 'frosted',
    AppMaterial.liquidGlass => 'liquid_glass',
  };

  String get displayName => switch (this) {
    AppMaterial.normal => '普通',
    AppMaterial.frosted => '磨砂',
    AppMaterial.liquidGlass => '液态玻璃',
  };

  String get description => switch (this) {
    AppMaterial.normal => '实色表面，经典 Material 3',
    AppMaterial.frosted => '半透明毛玻璃，柔和边框',
    AppMaterial.liquidGlass => '更透更亮，高光描边与大圆角',
  };

  bool get isGlass => this != AppMaterial.normal;

  /// 背景模糊强度（导航栏等关键表面）。
  double get blurSigma => switch (this) {
    AppMaterial.normal => 0,
    AppMaterial.frosted => 12,
    AppMaterial.liquidGlass => 18,
  };

  /// 卡片圆角。
  double get cardRadius => switch (this) {
    AppMaterial.normal => 24,
    AppMaterial.frosted => 24,
    AppMaterial.liquidGlass => 30,
  };

  static AppMaterial fromId(String? id) => switch (id) {
    'frosted' => AppMaterial.frosted,
    'liquid_glass' => AppMaterial.liquidGlass,
    _ => AppMaterial.normal,
  };
}

/// 一套配色。seed 为 null 表示莫奈动态取色（跟随系统壁纸）。
class ThemePalette {
  const ThemePalette({
    required this.id,
    required this.name,
    required this.seed,
  });

  final String id;
  final String name;
  final Color? seed;

  bool get isDynamic => seed == null;
}

/// 主题服务 - 单例模式
class ThemeService extends ChangeNotifier {
  static final ThemeService _instance = ThemeService._internal();
  factory ThemeService() => _instance;
  ThemeService._internal();

  static const String _keyThemeMode = 'app_theme_mode';
  static const String _keyPalette = 'app_theme_palette';
  static const String _keyMaterial = 'app_theme_material';

  /// 全部配色：动态取色（默认）+ 8 套预设种子色。
  static const List<ThemePalette> palettes = [
    ThemePalette(id: 'dynamic', name: '莫奈动态', seed: null),
    ThemePalette(id: 'pingyuan', name: '萍苑深红', seed: Color(0xFF9E1B32)),
    ThemePalette(id: 'qingkong', name: '晴空蔚蓝', seed: Color(0xFF2E7CD6)),
    ThemePalette(id: 'qiuye', name: '秋叶暖笺', seed: Color(0xFFC96A2B)),
    ThemePalette(id: 'zhuying', name: '竹影清茗', seed: Color(0xFF3E7C4F)),
    ThemePalette(id: 'chaowu', name: '朝雾海棠', seed: Color(0xFFD96C85)),
    ThemePalette(id: 'xinghai', name: '星海深蓝', seed: Color(0xFF274690)),
    ThemePalette(id: 'putao', name: '葡萄紫', seed: Color(0xFF7B4FA6)),
    ThemePalette(id: 'jingye', name: '静夜砚黑', seed: Color(0xFF454B57)),
  ];

  ThemeMode _themeMode = ThemeMode.system;
  ThemeMode get themeMode => _themeMode;

  String _paletteId = 'dynamic';
  ThemePalette get palette => palettes.firstWhere(
    (p) => p.id == _paletteId,
    orElse: () => palettes.first,
  );

  AppMaterial _material = AppMaterial.normal;
  AppMaterial get material => _material;

  bool _initialized = false;

  /// 初始化主题设置
  Future<void> init() async {
    if (_initialized) return;

    final prefs = await SharedPreferences.getInstance();
    _themeMode = _themeModeFromString(prefs.getString(_keyThemeMode));
    final savedPalette = prefs.getString(_keyPalette);
    if (savedPalette != null && palettes.any((p) => p.id == savedPalette)) {
      _paletteId = savedPalette;
    }
    _material = AppMaterialX.fromId(prefs.getString(_keyMaterial));

    _initialized = true;
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyThemeMode, _themeModeToString(mode));
  }

  Future<void> setPalette(String id) async {
    if (_paletteId == id) return;
    if (!palettes.any((p) => p.id == id)) return;
    _paletteId = id;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyPalette, id);
  }

  Future<void> setMaterial(AppMaterial material) async {
    if (_material == material) return;
    _material = material;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyMaterial, material.id);
  }

  String get themeModeDisplayName => switch (_themeMode) {
    ThemeMode.system => '跟随系统',
    ThemeMode.light => '浅色模式',
    ThemeMode.dark => '深色模式',
  };

  /// 设置页副标题：模式 · 配色 · 材质。
  String get summaryDisplayName =>
      '$themeModeDisplayName · ${palette.name} · ${_material.displayName}';

  String _themeModeToString(ThemeMode mode) => switch (mode) {
    ThemeMode.system => 'system',
    ThemeMode.light => 'light',
    ThemeMode.dark => 'dark',
  };

  ThemeMode _themeModeFromString(String? value) => switch (value) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };
}

/// 材质参数随 ThemeData 一起下发，组件可通过
/// AppMaterialTheme.of(context) 读取当前材质。
class AppMaterialTheme extends ThemeExtension<AppMaterialTheme> {
  const AppMaterialTheme(this.material);

  final AppMaterial material;

  static AppMaterial of(BuildContext context) =>
      Theme.of(context).extension<AppMaterialTheme>()?.material ??
      AppMaterial.normal;

  @override
  AppMaterialTheme copyWith({AppMaterial? material}) =>
      AppMaterialTheme(material ?? this.material);

  @override
  AppMaterialTheme lerp(AppMaterialTheme? other, double t) =>
      t < 0.5 ? this : (other ?? this);
}

/// 玻璃材质的环境背景：主题色柔和光斑铺在所有页面之下，
/// 半透明表面透出光斑，磨砂/液态玻璃才看得出来。
/// 普通材质直接透传，不加任何装饰。
class AppMaterialBackground extends StatelessWidget {
  const AppMaterialBackground({
    super.key,
    required this.material,
    required this.child,
  });

  final AppMaterial material;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!material.isGlass) return child;
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final liquid = material == AppMaterial.liquidGlass;
    // 光斑只做环境氛围，不能压过内容：液态比磨砂浓一档，
    // 但整体压低，避免半透明卡片上文字对比度被吃掉。
    final a1 = liquid ? (dark ? 0.34 : 0.30) : (dark ? 0.24 : 0.20);
    final a2 = liquid ? (dark ? 0.27 : 0.24) : (dark ? 0.19 : 0.16);
    final a3 = liquid ? (dark ? 0.21 : 0.18) : (dark ? 0.15 : 0.12);

    Widget blob(Color color, double alpha, double size) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              color.withValues(alpha: alpha),
              color.withValues(alpha: 0),
            ],
          ),
        ),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        // 背景光斑单独成层，滚动时不跟着内容重绘。
        RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      scheme.surface,
                      Color.alphaBlend(
                        scheme.primary.withValues(alpha: dark ? 0.10 : 0.07),
                        scheme.surface,
                      ),
                      scheme.surface,
                    ],
                  ),
                ),
              ),
              Positioned(
                top: -140,
                right: -100,
                child: blob(scheme.primary, a1, 420),
              ),
              Positioned(
                top: 240,
                left: -160,
                child: blob(scheme.tertiary, a2, 460),
              ),
              Positioned(
                bottom: -160,
                right: -60,
                child: blob(scheme.secondary, a3, 440),
              ),
              if (liquid)
                // 液态玻璃的镜面高光：一道斜向的柔和亮带。
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      stops: const [0.0, 0.35, 0.55, 1.0],
                      colors: [
                        Colors.white.withValues(alpha: dark ? 0.05 : 0.16),
                        Colors.white.withValues(alpha: 0),
                        Colors.white.withValues(alpha: dark ? 0.03 : 0.08),
                        Colors.white.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        child,
      ],
    );
  }
}
