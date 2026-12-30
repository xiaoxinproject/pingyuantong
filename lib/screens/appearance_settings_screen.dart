/// 外观设置页：深浅模式、配色（莫奈动态 + 预设种子色）、
/// 材质（普通 / 磨砂 / 液态玻璃）。点选即时生效并持久化。
library;

import 'dart:ui';

import 'package:flutter/material.dart';

import '../services/services.dart';

class AppearanceSettingsScreen extends StatelessWidget {
  const AppearanceSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final themeService = ThemeService();
    return ListenableBuilder(
      listenable: themeService,
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        return Scaffold(
          appBar: AppBar(title: const Text('外观与主题')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              _buildPreview(theme, themeService),
              const SizedBox(height: 24),
              _sectionTitle(theme, '深浅模式'),
              const SizedBox(height: 10),
              SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.system,
                    icon: Icon(Icons.brightness_auto_outlined),
                    label: Text('跟随系统'),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    icon: Icon(Icons.light_mode_outlined),
                    label: Text('浅色'),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    icon: Icon(Icons.dark_mode_outlined),
                    label: Text('深色'),
                  ),
                ],
                selected: {themeService.themeMode},
                onSelectionChanged: (s) => themeService.setThemeMode(s.first),
                showSelectedIcon: false,
              ),
              const SizedBox(height: 24),
              _sectionTitle(theme, '配色'),
              const SizedBox(height: 4),
              Text(
                '莫奈动态跟随系统壁纸取色；预设配色在浅色与深色下都会生效。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  mainAxisExtent: 104,
                ),
                itemCount: ThemeService.palettes.length,
                itemBuilder: (context, i) => _buildPaletteTile(
                  theme,
                  themeService,
                  ThemeService.palettes[i],
                ),
              ),
              const SizedBox(height: 24),
              _sectionTitle(theme, '材质'),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final m in AppMaterial.values) ...[
                    Expanded(child: _buildMaterialCard(theme, themeService, m)),
                    if (m != AppMaterial.values.last) const SizedBox(width: 10),
                  ],
                ],
              ),
              const SizedBox(height: 16),
              Text(
                '磨砂与液态玻璃会让导航栏、卡片和弹窗变半透明，'
                '透出背景的环境光；液态玻璃更透、描边带高光。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _sectionTitle(ThemeData theme, String text) {
    return Text(
      text,
      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    );
  }

  /// 顶部实时预览：当前配色光斑 + 当前材质的玻璃卡。
  Widget _buildPreview(ThemeData theme, ThemeService service) {
    final scheme = theme.colorScheme;
    final material = service.material;
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: Container(
        height: 132,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.primary.withValues(alpha: 0.85),
              scheme.tertiary.withValues(alpha: 0.75),
              scheme.secondary.withValues(alpha: 0.85),
            ],
          ),
        ),
        padding: const EdgeInsets.all(16),
        child: Align(
          alignment: Alignment.centerLeft,
          child: _glassBox(
            material: material,
            scheme: scheme,
            radius: material.cardRadius,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '萍苑通',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  service.summaryDisplayName,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 按材质渲染一块表面：普通实色、磨砂半透明模糊、
  /// 液态玻璃更透 + 高光描边。设置页预览专用小面积模糊。
  Widget _glassBox({
    required AppMaterial material,
    required ColorScheme scheme,
    required double radius,
    required EdgeInsets padding,
    required Widget child,
  }) {
    final dark = scheme.brightness == Brightness.dark;
    final (alpha, sigma, borderColor, borderWidth) = switch (material) {
      AppMaterial.normal => (1.0, 0.0, Colors.transparent, 0.0),
      AppMaterial.frosted => (
        dark ? 0.86 : 0.88,
        10.0,
        scheme.outline.withValues(alpha: 0.35),
        1.0,
      ),
      AppMaterial.liquidGlass => (
        dark ? 0.72 : 0.76,
        18.0,
        Colors.white.withValues(alpha: dark ? 0.45 : 0.8),
        1.2,
      ),
    };
    final box = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: alpha),
        borderRadius: BorderRadius.circular(radius),
        border: borderWidth > 0
            ? Border.all(color: borderColor, width: borderWidth)
            : null,
      ),
      child: child,
    );
    if (!material.isGlass) return box;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: box,
      ),
    );
  }

  Widget _buildPaletteTile(
    ThemeData theme,
    ThemeService service,
    ThemePalette palette,
  ) {
    final scheme = theme.colorScheme;
    final selected = service.palette.id == palette.id;
    // 预设色用其种子色生成预览；动态取色用当前主题色拼渐变。
    final seed = palette.seed;
    final preview = seed == null
        ? null
        : ColorScheme.fromSeed(seedColor: seed, brightness: scheme.brightness);
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () => service.setPalette(palette.id),
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected
                ? scheme.primary
                : scheme.outline.withValues(alpha: 0.25),
            width: selected ? 2 : 1,
          ),
        ),
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: seed == null
                        ? LinearGradient(
                            colors: [
                              scheme.primary,
                              scheme.tertiary,
                              scheme.secondary,
                            ],
                          )
                        : LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              preview!.primaryContainer,
                              preview.primary,
                            ],
                          ),
                  ),
                  child: seed == null
                      ? Icon(
                          Icons.auto_awesome,
                          size: 20,
                          color: scheme.onPrimary,
                        )
                      : null,
                ),
                if (selected)
                  Positioned(
                    right: -4,
                    bottom: -4,
                    child: Container(
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        shape: BoxShape.circle,
                        border: Border.all(color: scheme.surface, width: 2),
                      ),
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Icons.check,
                        size: 12,
                        color: scheme.onPrimary,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              palette.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? scheme.primary : scheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMaterialCard(
    ThemeData theme,
    ThemeService service,
    AppMaterial material,
  ) {
    final scheme = theme.colorScheme;
    final selected = service.material == material;
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () => service.setMaterial(material),
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected
                ? scheme.primary
                : scheme.outline.withValues(alpha: 0.25),
            width: selected ? 2 : 1,
          ),
        ),
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 迷你预览：彩色底 + 该材质的表面块。
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Container(
                height: 64,
                width: double.infinity,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      scheme.primary.withValues(alpha: 0.9),
                      scheme.tertiary.withValues(alpha: 0.85),
                    ],
                  ),
                ),
                padding: const EdgeInsets.all(10),
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: _glassBox(
                    material: material,
                    scheme: scheme,
                    radius: material == AppMaterial.liquidGlass ? 16 : 12,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          width: 26,
                          height: 6,
                          decoration: BoxDecoration(
                            color: scheme.onSurface.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    material.displayName,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? scheme.primary : scheme.onSurface,
                    ),
                  ),
                ),
                if (selected)
                  Icon(Icons.check_circle, size: 18, color: scheme.primary),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              material.description,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontSize: 11,
                height: 1.3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
