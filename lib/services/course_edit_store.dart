/// 课表二次修改的本地覆盖层
///
/// 教务课表识别后，用户可以本地修改课程（名称/教师/地点/星期/节次/周次）
/// 或删除课程。修改以「原课程标识」为键保存在本地，刷新课表后自动叠加，
/// 不影响教务系统数据，可随时恢复默认。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';

class CourseEditStore {
  static const String _key = 'course_edits_v1';

  /// 原课程的稳定标识（学期 + 名称 + 星期 + 节次）
  static String keyOf(String? semester, Course course) =>
      '${semester ?? ''}|${course.name}|${course.weekday}|'
      '${course.startSection}|${course.endSection}';

  static Future<Map<String, dynamic>> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return {};
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  static Future<void> _save(Map<String, dynamic> edits) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(edits));
  }

  /// 把本地修改叠加到课表上
  static Future<Schedule> apply(Schedule schedule) async {
    final edits = await _load();
    if (edits.isEmpty) return schedule;
    final courses = <Course>[];
    for (final course in schedule.courses) {
      final key = keyOf(schedule.semester, course);
      final edit = edits[key];
      if (edit == null) {
        courses.add(course);
      } else if (edit is Map<String, dynamic> && edit['deleted'] == true) {
        // 用户已删除这门课，跳过
        continue;
      } else if (edit is Map<String, dynamic>) {
        courses.add(Course.fromJson(edit).copyWith(editKey: key));
      } else {
        courses.add(course);
      }
    }
    return Schedule(
      semester: schedule.semester,
      currentWeek: schedule.currentWeek,
      totalWeeks: schedule.totalWeeks,
      courses: courses,
    );
  }

  /// 保存对一门课的修改。[original] 是修改前展示的课程（可能已带 editKey）。
  static Future<void> saveEdit(
    String? semester,
    Course original,
    Course edited,
  ) async {
    final edits = await _load();
    final key = original.editKey ?? keyOf(semester, original);
    edits[key] = edited.toJson();
    await _save(edits);
  }

  /// 删除一门课（本地隐藏）
  static Future<void> deleteCourse(String? semester, Course course) async {
    final edits = await _load();
    final key = course.editKey ?? keyOf(semester, course);
    edits[key] = {'deleted': true};
    await _save(edits);
  }

  /// 恢复一门课的教务原始数据
  static Future<void> restoreCourse(String? semester, Course course) async {
    final edits = await _load();
    final key = course.editKey ?? keyOf(semester, course);
    edits.remove(key);
    await _save(edits);
  }

  /// 这门课是否已被本地修改过
  static bool isEdited(Course course) => course.editKey != null;
}
