/// 考试安排模型（萍乡学院教务）
library;

class Exam {
  /// 考试名称（如期末考试）
  final String? examName;

  /// 课程名称
  final String courseName;

  /// 考试日期
  final String? date;

  /// 考试时间
  final String? time;

  /// 考试地点
  final String? location;

  /// 座位号
  final String? seat;

  const Exam({
    this.examName,
    required this.courseName,
    this.date,
    this.time,
    this.location,
    this.seat,
  });

  factory Exam.fromJson(Map<String, dynamic> json) {
    return Exam(
      examName: json['examName'] as String?,
      courseName: json['courseName'] as String? ?? '',
      date: json['date'] as String?,
      time: json['time'] as String?,
      location: json['location'] as String?,
      seat: json['seat'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'examName': examName,
      'courseName': courseName,
      'date': date,
      'time': time,
      'location': location,
      'seat': seat,
    };
  }
}
