/// 通知服务
/// 处理课程提醒通知
library;

import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest.dart' as tz_data;

import '../models/models.dart';
import 'auth_storage.dart';
import 'course_reminder_store.dart';

/// 通知服务
class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  // 通知设置 keys
  static const String _keyNotificationEnabled = 'notification_enabled';
  static const String _keyNotificationMinutesBefore =
      'notification_minutes_before';

  // 默认提前分钟数
  static const int defaultMinutesBefore = 15;

  // 通知渠道
  static const String _channelId = 'course_reminder';
  static const String _channelName = '课程提醒';
  static const String _channelDescription = '课程开始前的提醒通知';

  // 活动通知渠道
  static const String _activityChannelId = 'activity_reminder';
  static const String _activityChannelName = '活动提醒';
  static const String _activityChannelDescription = '学习通活动即将结束的提醒通知';

  // 活动通知设置 keys
  static const String _keyActivityNotificationEnabled =
      'activity_notification_enabled';
  static const String _keyActivityNotificationMinutesBefore =
      'activity_notification_minutes_before';

  // 默认活动提前分钟数
  static const int defaultActivityMinutesBefore = 10;

  bool _isInitialized = false;
  static bool _tzInitialized = false;

  /// 初始化时区数据（延迟加载，减少启动内存）
  static void _initializeTimezone() {
    if (_tzInitialized) return;
    tz_data.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Shanghai'));
    _tzInitialized = true;
  }

  /// 初始化通知服务
  Future<void> initialize() async {
    if (_isInitialized) return;

    // Android 初始化设置
    const androidSettings = AndroidInitializationSettings(
      '@mipmap/ic_launcher',
    );

    // iOS 初始化设置
    const darwinSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    const initSettings = InitializationSettings(
      android: androidSettings,
      iOS: darwinSettings,
    );

    await _notifications.initialize(
      initSettings,
      onDidReceiveNotificationResponse: _onNotificationTapped,
    );

    // 创建通知渠道 (Android 8.0+)
    if (Platform.isAndroid) {
      final androidPlugin = _notifications
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _channelId,
          _channelName,
          description: _channelDescription,
          importance: Importance.high,
          playSound: true,
          enableVibration: true,
        ),
      );
      // 创建活动通知渠道
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _activityChannelId,
          _activityChannelName,
          description: _activityChannelDescription,
          importance: Importance.high,
          playSound: true,
          enableVibration: true,
        ),
      );
    }

    _isInitialized = true;
    debugPrint('通知服务初始化完成');
  }

  /// 通知点击回调（由 main 注入跳转逻辑，如图书馆过期提醒直达设置页）。
  static void Function(String? payload)? onNotificationTap;

  void _onNotificationTapped(NotificationResponse response) {
    debugPrint('通知被点击: ${response.payload}');
    onNotificationTap?.call(response.payload);
  }

  /// 冷启动时若由通知点开，返回其 payload。
  Future<String?> launchPayload() async {
    if (!_isInitialized) await initialize();
    final NotificationAppLaunchDetails? details = await _notifications
        .getNotificationAppLaunchDetails();
    if (details?.didNotificationLaunchApp ?? false) {
      return details?.notificationResponse?.payload;
    }
    return null;
  }

  /// 请求通知权限
  Future<bool> requestPermission() async {
    if (Platform.isAndroid) {
      final androidPlugin = _notifications
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      final granted = await androidPlugin?.requestNotificationsPermission();
      return granted ?? false;
    } else if (Platform.isIOS) {
      final iosPlugin = _notifications
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      final granted = await iosPlugin?.requestPermissions(
        alert: true,
        badge: true,
        sound: true,
      );
      return granted ?? false;
    }
    return false;
  }

  /// 检查通知权限
  Future<bool> checkPermission() async {
    if (Platform.isAndroid) {
      final androidPlugin = _notifications
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      return await androidPlugin?.areNotificationsEnabled() ?? false;
    }
    return true; // iOS 默认返回 true
  }

  /// 获取通知是否启用
  Future<bool> isNotificationEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyNotificationEnabled) ?? false;
  }

  /// 设置通知是否启用
  Future<void> setNotificationEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyNotificationEnabled, enabled);
  }

  /// 获取提前通知的分钟数
  Future<int> getMinutesBefore() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_keyNotificationMinutesBefore) ?? defaultMinutesBefore;
  }

  /// 设置提前通知的分钟数
  Future<void> setMinutesBefore(int minutes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyNotificationMinutesBefore, minutes);
  }

  /// 获取活动通知是否启用
  Future<bool> isActivityNotificationEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyActivityNotificationEnabled) ?? true;
  }

  /// 设置活动通知是否启用
  Future<void> setActivityNotificationEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyActivityNotificationEnabled, enabled);
  }

  /// 获取活动提前通知的分钟数
  Future<int> getActivityMinutesBefore() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_keyActivityNotificationMinutesBefore) ??
        defaultActivityMinutesBefore;
  }

  /// 设置活动提前通知的分钟数
  Future<void> setActivityMinutesBefore(int minutes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyActivityNotificationMinutesBefore, minutes);
  }

  /// 为课程安排通知
  /// [schedule] 课程表
  /// [currentWeek] 当前周次
  Future<void> scheduleCourseNotifications({
    required Schedule schedule,
    required int currentWeek,
  }) async {
    if (!_isInitialized) await initialize();
    // 延迟初始化时区数据
    _initializeTimezone();

    final isEnabled = await isNotificationEnabled();
    if (!isEnabled) {
      debugPrint('通知未启用，跳过安排通知');
      return;
    }

    final hasPermission = await checkPermission();
    if (!hasPermission) {
      debugPrint('没有通知权限，跳过安排通知');
      return;
    }

    // 取消全局课程通知（保留单门课提醒，id >= 20000）
    await _cancelByIdRange(0, 19999);

    // 获取提前通知的分钟数
    final minutesBefore = await getMinutesBefore();

    // 获取时间表
    final settings = await AuthStorage.getScheduleSettings();
    final customTimetable = await AuthStorage.getCustomTimetable();
    final sectionTimes =
        customTimetable ?? AuthStorage.generateTimetable(settings);

    final now = DateTime.now();
    final todayWeekday = now.weekday;

    // 为本周剩余的课程安排通知
    int notificationId = 0;

    for (int dayOffset = 0; dayOffset < 7; dayOffset++) {
      final targetWeekday = ((todayWeekday - 1 + dayOffset) % 7) + 1;
      final targetDate = now.add(Duration(days: dayOffset));

      // 获取该天的课程
      final courses = schedule.getCoursesForDay(currentWeek, targetWeekday);

      for (final course in courses) {
        // 获取课程开始时间
        final startTime = sectionTimes[course.startSection];
        if (startTime == null) continue;

        final timeParts = startTime.$1.split(':');
        if (timeParts.length != 2) continue;

        final hour = int.tryParse(timeParts[0]) ?? 0;
        final minute = int.tryParse(timeParts[1]) ?? 0;

        // 计算通知时间（课程开始前 N 分钟）
        var notifyTime = DateTime(
          targetDate.year,
          targetDate.month,
          targetDate.day,
          hour,
          minute,
        ).subtract(Duration(minutes: minutesBefore));

        // 如果通知时间已过，跳过
        if (notifyTime.isBefore(now)) continue;

        // 安排通知
        await _scheduleNotification(
          id: notificationId++,
          title: '课程提醒',
          body:
              '${course.name} 将在 $minutesBefore 分钟后开始\n📍 ${course.location ?? '未知地点'}',
          scheduledTime: notifyTime,
          payload: course.name,
        );

        debugPrint('已安排通知: ${course.name} at $notifyTime');
      }
    }

    debugPrint('共安排了 $notificationId 个课程通知');
  }

  Future<void> _cancelByIdRange(int minId, int maxId) async {
    final pending = await _notifications.pendingNotificationRequests();
    for (final request in pending) {
      if (request.id >= minId && request.id <= maxId) {
        await _notifications.cancel(request.id);
      }
    }
  }

  /// 为用户单独开启提醒的课程安排通知（整个学期、按周次）
  /// 需要已设置开学日期；未设置时按当前周估算第一周周一。
  Future<int> schedulePerCourseReminders({
    required Schedule schedule,
    required int currentWeek,
  }) async {
    if (!_isInitialized) await initialize();
    _initializeTimezone();

    await _cancelByIdRange(20000, 29999);

    final reminders = await CourseReminderStore.load();
    if (reminders.isEmpty) return 0;

    final hasPermission = await checkPermission();
    if (!hasPermission) {
      debugPrint('没有通知权限，跳过单门课提醒');
      return 0;
    }

    final settings = await AuthStorage.getScheduleSettings();
    final customTimetable = await AuthStorage.getCustomTimetable();
    final sectionTimes =
        customTimetable ?? AuthStorage.generateTimetable(settings);

    // 第一周周一
    final startDate = await AuthStorage.getSemesterStartDate();
    final now = DateTime.now();
    final DateTime firstMonday;
    if (startDate != null) {
      firstMonday = DateTime(
        startDate.year,
        startDate.month,
        startDate.day,
      ).subtract(Duration(days: startDate.weekday - 1));
    } else {
      final today = DateTime(now.year, now.month, now.day);
      firstMonday = today.subtract(
        Duration(days: (currentWeek - 1) * 7 + now.weekday - 1),
      );
    }

    var notificationId = 20000;
    for (final course in schedule.courses) {
      final key = CourseReminderStore.keyOf(schedule.semester, course);
      final minutesBefore = reminders[key];
      if (minutesBefore == null) continue;
      final startTime = sectionTimes[course.startSection];
      if (startTime == null) continue;
      final parts = startTime.$1.split(':');
      if (parts.length != 2) continue;
      final hour = int.tryParse(parts[0]) ?? 0;
      final minute = int.tryParse(parts[1]) ?? 0;

      for (final week in course.weeks) {
        if (notificationId >= 30000) break;
        final date = firstMonday.add(
          Duration(days: (week - 1) * 7 + course.weekday - 1),
        );
        final notifyTime = DateTime(
          date.year,
          date.month,
          date.day,
          hour,
          minute,
        ).subtract(Duration(minutes: minutesBefore));
        if (!notifyTime.isAfter(now)) continue;
        await _scheduleNotification(
          id: notificationId++,
          title: '课程提醒',
          body:
              '${course.name} 将在 $minutesBefore 分钟后开始\n📍 ${course.location ?? '未知地点'}'
              '${course.teacher != null ? ' · ${course.teacher}' : ''}',
          scheduledTime: notifyTime,
          payload: course.name,
        );
      }
    }
    debugPrint('共安排了 ${notificationId - 20000} 个单门课提醒');
    return notificationId - 20000;
  }

  /// 安排单个通知
  Future<void> _scheduleNotification({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledTime,
    String? payload,
  }) async {
    final androidDetails = AndroidNotificationDetails(
      _channelId,
      _channelName,
      channelDescription: _channelDescription,
      importance: Importance.high,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      icon: '@mipmap/ic_launcher',
      styleInformation: BigTextStyleInformation(body),
    );

    const darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    final details = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
    );

    await _notifications.zonedSchedule(
      id,
      title,
      body,
      tz.TZDateTime.from(scheduledTime, tz.local),
      details,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      payload: payload,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      matchDateTimeComponents: DateTimeComponents.dateAndTime,
    );
  }

  /// 为作业安排通知
  Future<void> scheduleWorkNotification({
    required int id,
    required String workName,
    String? courseName,
    required int hoursRemaining,
    required DateTime scheduledTime,
  }) async {
    if (!_isInitialized) await initialize();
    _initializeTimezone();

    final isEnabled = await isNotificationEnabled();
    if (!isEnabled) return;

    final hasPermission = await checkPermission();
    if (!hasPermission) return;

    final courseInfo = courseName != null ? '[$courseName] ' : '';
    final body = '$courseInfo$workName\n⏰ 距离截止还有 $hoursRemaining 小时，请尽快完成！';

    final androidDetails = AndroidNotificationDetails(
      'work_reminder',
      '作业提醒',
      channelDescription: '作业截止前的提醒通知',
      importance: Importance.high,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      icon: '@mipmap/ic_launcher',
      styleInformation: BigTextStyleInformation(body),
    );

    const darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    final details = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
    );

    await _notifications.zonedSchedule(
      id,
      '📚 作业即将截止',
      body,
      tz.TZDateTime.from(scheduledTime, tz.local),
      details,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      payload: 'work_$workName',
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      matchDateTimeComponents: DateTimeComponents.dateAndTime,
    );

    debugPrint('已安排作业通知: $workName, 时间: $scheduledTime');
  }

  /// 为活动安排即将结束通知（支持多次提醒和动态更新）
  /// [activityName] 活动名称
  /// [courseName] 课程名称
  /// [activityType] 活动类型（签到、测验等）
  /// [endTime] 结束时间
  /// [activityId] 活动唯一标识
  Future<void> scheduleActivityNotification({
    required String activityName,
    required String courseName,
    required String activityType,
    required DateTime endTime,
    String? activityId,
  }) async {
    if (!_isInitialized) await initialize();
    _initializeTimezone();

    final isEnabled = await isActivityNotificationEnabled();
    if (!isEnabled) {
      debugPrint('活动通知未启用');
      return;
    }

    final hasPermission = await checkPermission();
    if (!hasPermission) {
      debugPrint('没有通知权限');
      return;
    }

    final now = DateTime.now();

    // 如果结束时间已过，不安排通知
    if (endTime.isBefore(now)) {
      debugPrint('活动已结束: $activityName');
      return;
    }

    final totalRemainingMinutes = endTime.difference(now).inMinutes;

    // 根据剩余时间安排不同频率的通知
    final notificationTimes = <int>[];
    if (totalRemainingMinutes > 30) {
      // 超过30分钟：提前30分钟、15分钟、5分钟
      notificationTimes.addAll([30, 15, 5]);
    } else if (totalRemainingMinutes > 15) {
      // 15-30分钟：提前15分钟、5分钟
      notificationTimes.addAll([15, 5]);
    } else if (totalRemainingMinutes > 5) {
      // 5-15分钟：提前5分钟
      notificationTimes.add(5);
    } else if (totalRemainingMinutes > 0) {
      // 少于5分钟：立即通知
      await showActivityUrgentNotification(
        activityName: activityName,
        courseName: courseName,
        activityType: activityType,
        remainingMinutes: totalRemainingMinutes,
      );
      return;
    }

    // 为每个时间点安排通知
    for (final minutes in notificationTimes) {
      if (minutes >= totalRemainingMinutes) continue;

      final notifyTime = endTime.subtract(Duration(minutes: minutes));
      if (notifyTime.isBefore(now)) continue;

      // 生成唯一 ID
      final notificationId = _getActivityNotificationId(
        activityName,
        endTime,
        minutes,
      );

      final body = '[$courseName] $activityName\n⏰ 还有 $minutes 分钟结束，请尽快完成！';

      final androidDetails = AndroidNotificationDetails(
        _activityChannelId,
        _activityChannelName,
        channelDescription: _activityChannelDescription,
        importance: Importance.high,
        priority: Priority.high,
        playSound: true,
        enableVibration: true,
        icon: '@mipmap/ic_launcher',
        styleInformation: BigTextStyleInformation(body),
      );

      const darwinDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      );

      final details = NotificationDetails(
        android: androidDetails,
        iOS: darwinDetails,
      );

      // 根据活动类型选择图标
      String typeEmoji;
      switch (activityType) {
        case '签到':
          typeEmoji = '📍';
          break;
        case '测验':
        case '随堂练习':
          typeEmoji = '📝';
          break;
        case '分组任务':
          typeEmoji = '👥';
          break;
        default:
          typeEmoji = '⚡';
      }

      await _notifications.zonedSchedule(
        notificationId,
        '$typeEmoji $activityType即将结束',
        body,
        tz.TZDateTime.from(notifyTime, tz.local),
        details,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        payload: 'activity_${activityId ?? activityName}',
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
      );

      debugPrint(
        '已安排活动通知: $activityName, '
        '提前$minutes分钟, '
        '通知时间: $notifyTime',
      );
    }
  }

  /// 生成活动通知ID
  int _getActivityNotificationId(
    String activityName,
    DateTime endTime,
    int minutesBefore,
  ) {
    final key =
        'activity_${activityName}_${endTime.millisecondsSinceEpoch}_$minutesBefore';
    return key.hashCode.abs() % 100000 + 10000;
  }

  /// 为活动列表批量安排通知
  Future<void> scheduleActivitiesNotifications({
    required List<Map<String, dynamic>> activities,
  }) async {
    for (final activity in activities) {
      try {
        await scheduleActivityNotification(
          activityName: activity['name'] as String,
          courseName: activity['courseName'] as String,
          activityType: activity['type'] as String,
          endTime: activity['endTime'] as DateTime,
          activityId: activity['id'] as String?,
        );
      } catch (e) {
        debugPrint('安排活动通知失败: ${activity['name']}, $e');
      }
    }
  }

  /// 清除特定活动的所有通知
  Future<void> cancelActivityNotifications(
    String activityName,
    DateTime endTime,
  ) async {
    // 尝试清除所有可能的通知ID
    for (final minutes in [30, 15, 5]) {
      final id = _getActivityNotificationId(activityName, endTime, minutes);
      await cancelNotification(id);
    }
    debugPrint('已清除活动通知: $activityName');
  }

  /// 为活动立即显示通知（活动即将在很短时间内结束时使用）
  Future<void> showActivityUrgentNotification({
    required String activityName,
    required String courseName,
    required String activityType,
    required int remainingMinutes,
  }) async {
    if (!_isInitialized) await initialize();

    final isEnabled = await isActivityNotificationEnabled();
    if (!isEnabled) return;

    final hasPermission = await checkPermission();
    if (!hasPermission) return;

    final notificationId =
        ('urgent_$activityName').hashCode.abs() % 100000 + 110000;

    String typeEmoji;
    switch (activityType) {
      case '签到':
        typeEmoji = '📍';
        break;
      case '测验':
      case '随堂练习':
        typeEmoji = '📝';
        break;
      case '分组任务':
        typeEmoji = '👥';
        break;
      default:
        typeEmoji = '⚡';
    }

    final body =
        '[$courseName] $activityName\n⚠️ 仅剩 $remainingMinutes 分钟，请立即处理！';

    final androidDetails = AndroidNotificationDetails(
      _activityChannelId,
      _activityChannelName,
      channelDescription: _activityChannelDescription,
      importance: Importance.max,
      priority: Priority.max,
      playSound: true,
      enableVibration: true,
      icon: '@mipmap/ic_launcher',
      styleInformation: BigTextStyleInformation(body),
    );

    const darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    final details = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
    );

    await _notifications.show(
      notificationId,
      '$typeEmoji 紧急：$activityType即将结束！',
      body,
      details,
      payload: 'urgent_activity_$activityName',
    );

    debugPrint('已发送紧急活动通知: $activityName');
  }

  /// 宿舍水电低电量提醒（刷新发现剩余电量低于阈值时调用，
  /// 去重由调用方按房间+日期控制）。
  Future<void> showLowElectricityNotification({
    required String roomName,
    required String oddText,
    required double threshold,
  }) async {
    if (!_isInitialized) await initialize();
    final hasPermission = await checkPermission();
    if (!hasPermission) return;
    const androidDetails = AndroidNotificationDetails(
      'water_electricity',
      '宿舍水电',
      channelDescription: '宿舍水电低电量提醒',
      importance: Importance.high,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      icon: '@mipmap/ic_launcher',
    );
    const darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );
    const details = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
    );
    await _notifications.show(
      880002,
      '宿舍电量不足',
      '$roomName 剩余电量 $oddText 度，已低于提醒阈值 '
          '${threshold.toStringAsFixed(threshold.truncateToDouble() == threshold ? 0 : 1)} 度，请及时充值',
      details,
      payload: 'low_electricity',
    );
  }

  /// 立即显示通知（用于测试）
  Future<void> showTestNotification() async {
    if (!_isInitialized) await initialize();

    final androidDetails = AndroidNotificationDetails(
      _channelId,
      _channelName,
      channelDescription: _channelDescription,
      importance: Importance.high,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      icon: '@mipmap/ic_launcher',
    );

    const darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    final details = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
    );

    await _notifications.show(999, '测试通知', '这是一条测试通知，说明通知功能正常工作', details);
  }

  /// 取消所有通知
  Future<void> cancelAllNotifications() async {
    await _notifications.cancelAll();
    debugPrint('已取消所有通知');
  }

  /// 取消指定 ID 的通知
  Future<void> cancelNotification(int id) async {
    await _notifications.cancel(id);
  }

  /// 获取待处理的通知列表
  Future<List<PendingNotificationRequest>> getPendingNotifications() async {
    return await _notifications.pendingNotificationRequests();
  }

  /// 图书馆登录过期提醒通知 ID
  static const int libraryCookieExpiryNotificationId = 880001;

  /// 安排图书馆（我去图书馆）登录过期前 10 分钟提醒。
  /// expiresAt 为空或已过期时取消已有提醒。
  Future<void> scheduleLibraryCookieExpiryReminder(DateTime? expiresAt) async {
    if (!_isInitialized) await initialize();
    await _notifications.cancel(libraryCookieExpiryNotificationId);
    if (expiresAt == null) return;
    final DateTime remindAt = expiresAt.subtract(const Duration(minutes: 10));
    if (!remindAt.isAfter(DateTime.now())) return;
    _initializeTimezone();
    const AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
          'library_reminder',
          '图书馆提醒',
          channelDescription: '图书馆选座登录过期提醒',
          importance: Importance.high,
          priority: Priority.high,
          playSound: true,
          enableVibration: true,
          icon: '@mipmap/ic_launcher',
        );
    const DarwinNotificationDetails darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );
    const NotificationDetails details = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
    );
    await _notifications.zonedSchedule(
      libraryCookieExpiryNotificationId,
      '图书馆登录即将过期',
      '「我去图书馆」登录将在 10 分钟后过期，需要时请到设置页重新扫码登录',
      tz.TZDateTime.from(remindAt, tz.local),
      details,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      payload: 'library_cookie_expiry',
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
    );
  }

  /// 取消图书馆登录过期提醒。
  Future<void> cancelLibraryCookieExpiryReminder() async {
    await _notifications.cancel(libraryCookieExpiryNotificationId);
  }
}
