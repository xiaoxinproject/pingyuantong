/// 主导航框架
/// 底部导航栏和页面切换
library;

import 'dart:ui';

import 'package:flutter/material.dart';

import '../services/services.dart';
import 'home_screen.dart';
import 'schedule_screen.dart';
import 'study_screen.dart';
import 'grades_screen.dart';
import 'profile_screen.dart';
import 'ydxy_login_screen.dart';

/// 主导航框架
class MainShell extends StatefulWidget {
  final DataManager dataManager;
  final VoidCallback onLogout;
  final VoidCallback? onSwitchAccount;

  const MainShell({
    super.key,
    required this.dataManager,
    required this.onLogout,
    this.onSwitchAccount,
  });

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _currentIndex = 0;
  int _previousIndex = 0;
  bool _skipJwxtLogin = false;

  // 完整的导航项（包括成绩）
  static const _allNavigationItems = [
    NavigationDestination(
      icon: Icon(Icons.home_outlined),
      selectedIcon: Icon(Icons.home),
      label: '首页',
    ),
    NavigationDestination(
      icon: Icon(Icons.calendar_month_outlined),
      selectedIcon: Icon(Icons.calendar_month),
      label: '课程表',
    ),
    NavigationDestination(
      icon: Icon(Icons.menu_book_outlined),
      selectedIcon: Icon(Icons.menu_book),
      label: '学习',
    ),
    NavigationDestination(
      icon: Icon(Icons.school_outlined),
      selectedIcon: Icon(Icons.school),
      label: '成绩',
    ),
    NavigationDestination(
      icon: Icon(Icons.grid_view_outlined),
      selectedIcon: Icon(Icons.grid_view),
      label: '学校应用',
    ),
    NavigationDestination(
      icon: Icon(Icons.person_outline),
      selectedIcon: Icon(Icons.person),
      label: '我的',
    ),
  ];

  // 学习通模式的导航项（不包括成绩）
  static const _xxtNavigationItems = [
    NavigationDestination(
      icon: Icon(Icons.home_outlined),
      selectedIcon: Icon(Icons.home),
      label: '首页',
    ),
    NavigationDestination(
      icon: Icon(Icons.calendar_month_outlined),
      selectedIcon: Icon(Icons.calendar_month),
      label: '课程表',
    ),
    NavigationDestination(
      icon: Icon(Icons.menu_book_outlined),
      selectedIcon: Icon(Icons.menu_book),
      label: '学习',
    ),
    NavigationDestination(
      icon: Icon(Icons.grid_view_outlined),
      selectedIcon: Icon(Icons.grid_view),
      label: '学校应用',
    ),
    NavigationDestination(
      icon: Icon(Icons.person_outline),
      selectedIcon: Icon(Icons.person),
      label: '我的',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _loadSkipJwxtStatus();
    // 初始化数据加载
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.dataManager.initialize();
    });
  }

  Future<void> _loadSkipJwxtStatus() async {
    final skipJwxt = await AuthStorage.getSkipJwxtLogin();
    if (mounted) {
      setState(() {
        _skipJwxtLogin = skipJwxt;
        // 模式切换后 tab 数量变化，索引不能越界
        final count = skipJwxt
            ? _xxtNavigationItems.length
            : _allNavigationItems.length;
        if (_currentIndex >= count) _currentIndex = count - 1;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // 根据学习通模式选择导航项
    final navigationItems = _skipJwxtLogin
        ? _xxtNavigationItems
        : _allNavigationItems;

    return ListenableBuilder(
      listenable: widget.dataManager,
      builder: (context, child) {
        return Scaffold(
          body: AnimatedSwitcher(
            duration: const Duration(milliseconds: 320),
            reverseDuration: const Duration(milliseconds: 260),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, animation) {
              // 按切换方向做共享轴滑动 + 淡入，返回方向反向。
              final double direction =
                  _currentIndex >= _previousIndex ? 1 : -1;
              final Animation<Offset> slide = Tween<Offset>(
                begin: Offset(0.045 * direction, 0),
                end: Offset.zero,
              ).animate(animation);
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(position: slide, child: child),
              );
            },
            child: _buildPage(),
          ),
          bottomNavigationBar: _buildBottomBar(navigationItems),
        );
      },
    );
  }

  /// 底部导航：玻璃材质下半透明 + 背景模糊（只模糊这一处
  /// 关键表面，滚动性能不受影响），普通材质保持实色。
  Widget _buildBottomBar(List<NavigationDestination> items) {
    final theme = Theme.of(context);
    final material = AppMaterialTheme.of(context);
    final bar = NavigationBar(
      selectedIndex: _currentIndex,
      onDestinationSelected: (index) {
        setState(() {
          _previousIndex = _currentIndex;
          _currentIndex = index;
        });
      },
      destinations: items,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
    );
    if (!material.isGlass) return bar;
    final liquid = material == AppMaterial.liquidGlass;
    return RepaintBoundary(
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(
            sigmaX: material.blurSigma,
            sigmaY: material.blurSigma,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: liquid
                      ? Color.lerp(
                          theme.colorScheme.primary,
                          Colors.white,
                          theme.brightness == Brightness.dark ? 0.35 : 0.55,
                        )!.withValues(alpha: 0.75)
                      : theme.colorScheme.outline.withValues(alpha: 0.35),
                  width: liquid ? 1.2 : 1,
                ),
              ),
            ),
            child: bar,
          ),
        ),
      ),
    );
  }

  Widget _buildPage() {
    // 学习通模式：0=首页 1=课程表 2=学习 3=学校应用 4=我的
    // 完整模式：0=首页 1=课程表 2=学习 3=成绩 4=学校应用 5=我的
    if (_skipJwxtLogin) {
      // 学习通模式：跳过成绩页面
      switch (_currentIndex) {
        case 0:
          return HomeScreen(
            key: const ValueKey('home'),
            dataManager: widget.dataManager,
          );
        case 1:
          return ScheduleScreen(
            key: const ValueKey('schedule'),
            dataManager: widget.dataManager,
          );
        case 2:
          return const StudyScreen(key: ValueKey('study'));
        case 3:
          return const YdxyLoginScreen(key: ValueKey('ydxy'));
        case 4:
          // 学习通模式共 5 栏，「我的」是最后一栏（索引 4）；
          // 此前误写成学校应用页，导致点「我的」显示学校应用。
          return ProfileScreen(
            key: const ValueKey('profile'),
            dataManager: widget.dataManager,
            onLogout: widget.onLogout,
            onSwitchAccount: widget.onSwitchAccount,
          );
        default:
          return HomeScreen(
            key: const ValueKey('home'),
            dataManager: widget.dataManager,
          );
      }
    } else {
      // 完整模式：包含所有页面
      switch (_currentIndex) {
        case 0:
          return HomeScreen(
            key: const ValueKey('home'),
            dataManager: widget.dataManager,
          );
        case 1:
          return ScheduleScreen(
            key: const ValueKey('schedule'),
            dataManager: widget.dataManager,
          );
        case 2:
          return const StudyScreen(key: ValueKey('study'));
        case 3:
          return GradesScreen(
            key: const ValueKey('grades'),
            dataManager: widget.dataManager,
          );
        case 4:
          return const YdxyLoginScreen(key: ValueKey('ydxy'));
        case 5:
          return ProfileScreen(
            key: const ValueKey('profile'),
            dataManager: widget.dataManager,
            onLogout: widget.onLogout,
            onSwitchAccount: widget.onSwitchAccount,
          );
        default:
          return HomeScreen(
            key: const ValueKey('home'),
            dataManager: widget.dataManager,
          );
      }
    }
  }
}
