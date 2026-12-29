/// 单门课程提醒设置
///
/// 用户可以给某一门课单独开提醒，提前 N 分钟通知。
/// 以课程标识为键保存在本地，值是提前分钟数。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'course_edit_store.dart';

class CourseReminderStore {
  static const String _key = 'course_reminders_v1';

  static String keyOf(String? semester, Course course) =>
      course.editKey ?? CourseEditStore.keyOf(semester, course);

  static Future<Map<String, int>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map((k, v) => MapEntry(k, (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  static Future<void> _save(Map<String, int> reminders) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(reminders));
  }

  /// 查询一门课的提醒提前分钟数，null 表示未开启
  static Future<int?> minutesFor(String? semester, Course course) async {
    final reminders = await load();
    return reminders[keyOf(semester, course)];
  }

  static Future<void> setReminder(
    String? semester,
    Course course,
    int minutesBefore,
  ) async {
    final reminders = await load();
    reminders[keyOf(semester, course)] = minutesBefore;
    await _save(reminders);
  }

  static Future<void> removeReminder(String? semester, Course course) async {
    final reminders = await load();
    reminders.remove(keyOf(semester, course));
    await _save(reminders);
  }
}
