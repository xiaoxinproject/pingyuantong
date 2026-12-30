import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:icarus/services/wanxiao_shower_service.dart';

void main() {
  test('SM3 标准测试向量', () {
    final String hex = sm3Hash(utf8.encode('abc'))
        .map((int b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    expect(
      hex,
      '66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0',
    );
  });
}
