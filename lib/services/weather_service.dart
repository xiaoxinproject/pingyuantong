/// 天气服务
/// 从天气 API 获取天气数据
library;

import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'auth_storage.dart';

/// 天气信息
class WeatherInfo {
  final String condition;
  final String description;
  final double temperature;
  final double feelsLike;
  final double minTemp;
  final double maxTemp;
  final int humidity;
  final int pressure;
  final double windSpeed;
  final int? windDegree;
  final double? windGust;
  final int visibility;
  final int clouds;
  final String icon;
  final String iconUrl;
  final String cityName;
  final DateTime? sunrise;
  final DateTime? sunset;
  final DateTime? dataTime;

  const WeatherInfo({
    required this.condition,
    required this.description,
    required this.temperature,
    required this.feelsLike,
    required this.minTemp,
    required this.maxTemp,
    required this.humidity,
    required this.pressure,
    required this.windSpeed,
    this.windDegree,
    this.windGust,
    required this.visibility,
    this.clouds = 0,
    required this.icon,
    required this.iconUrl,
    required this.cityName,
    this.sunrise,
    this.sunset,
    this.dataTime,
  });

  /// 从 API JSON 创建
  factory WeatherInfo.fromJson(Map<String, dynamic> json) {
    final data = json['data'] as Map<String, dynamic>;
    final location = data['location'] as Map<String, dynamic>;
    final current = data['current'] as Map<String, dynamic>;
    final temp = current['temperature'] as Map<String, dynamic>;
    final wind = current['wind'] as Map<String, dynamic>;

    // 解析时间戳
    DateTime? parseTimestamp(dynamic value) {
      if (value == null) return null;
      if (value is int) {
        return DateTime.fromMillisecondsSinceEpoch(value * 1000);
      }
      return null;
    }

    return WeatherInfo(
      condition: current['main'] as String? ?? '未知',
      description: current['description'] as String? ?? '未知',
      temperature: (temp['current'] as num?)?.toDouble() ?? 0.0,
      feelsLike: (temp['feels_like'] as num?)?.toDouble() ?? 0.0,
      minTemp: (temp['min'] as num?)?.toDouble() ?? 0.0,
      maxTemp: (temp['max'] as num?)?.toDouble() ?? 0.0,
      humidity: current['humidity'] as int? ?? 0,
      pressure: current['pressure'] as int? ?? 0,
      windSpeed: (wind['speed'] as num?)?.toDouble() ?? 0.0,
      windDegree: wind['degree'] as int?,
      windGust: (wind['gust'] as num?)?.toDouble(),
      visibility: current['visibility'] as int? ?? 0,
      clouds: current['clouds'] as int? ?? 0,
      icon: current['icon'] as String? ?? '01d',
      iconUrl: current['iconUrl'] as String? ?? '',
      cityName: location['cityName'] as String? ?? '未知',
      sunrise: parseTimestamp(current['sunrise']),
      sunset: parseTimestamp(current['sunset']),
      dataTime: parseTimestamp(current['dataTime']),
    );
  }

  /// 从缓存 JSON 创建
  factory WeatherInfo.fromCacheJson(Map<String, dynamic> json) {
    return WeatherInfo(
      condition: json['condition'] as String? ?? '未知',
      description: json['description'] as String? ?? '未知',
      temperature: (json['temperature'] as num?)?.toDouble() ?? 0.0,
      feelsLike: (json['feelsLike'] as num?)?.toDouble() ?? 0.0,
      minTemp: (json['minTemp'] as num?)?.toDouble() ?? 0.0,
      maxTemp: (json['maxTemp'] as num?)?.toDouble() ?? 0.0,
      humidity: json['humidity'] as int? ?? 0,
      pressure: json['pressure'] as int? ?? 0,
      windSpeed: (json['windSpeed'] as num?)?.toDouble() ?? 0.0,
      windDegree: json['windDegree'] as int?,
      windGust: (json['windGust'] as num?)?.toDouble(),
      visibility: json['visibility'] as int? ?? 0,
      clouds: json['clouds'] as int? ?? 0,
      icon: json['icon'] as String? ?? '01d',
      iconUrl: json['iconUrl'] as String? ?? '',
      cityName: json['cityName'] as String? ?? '未知',
      sunrise: json['sunrise'] != null
          ? DateTime.tryParse(json['sunrise'] as String)
          : null,
      sunset: json['sunset'] != null
          ? DateTime.tryParse(json['sunset'] as String)
          : null,
      dataTime: json['dataTime'] != null
          ? DateTime.tryParse(json['dataTime'] as String)
          : null,
    );
  }

  /// 转换为缓存 JSON
  Map<String, dynamic> toCacheJson() {
    return {
      'condition': condition,
      'description': description,
      'temperature': temperature,
      'feelsLike': feelsLike,
      'minTemp': minTemp,
      'maxTemp': maxTemp,
      'humidity': humidity,
      'pressure': pressure,
      'windSpeed': windSpeed,
      'windDegree': windDegree,
      'windGust': windGust,
      'visibility': visibility,
      'clouds': clouds,
      'icon': icon,
      'iconUrl': iconUrl,
      'cityName': cityName,
      'sunrise': sunrise?.toIso8601String(),
      'sunset': sunset?.toIso8601String(),
      'dataTime': dataTime?.toIso8601String(),
    };
  }

  /// 获取风向描述
  String get windDirection {
    if (windDegree == null) return '';
    final degree = windDegree!;
    if (degree >= 337.5 || degree < 22.5) return '北风';
    if (degree >= 22.5 && degree < 67.5) return '东北风';
    if (degree >= 67.5 && degree < 112.5) return '东风';
    if (degree >= 112.5 && degree < 157.5) return '东南风';
    if (degree >= 157.5 && degree < 202.5) return '南风';
    if (degree >= 202.5 && degree < 247.5) return '西南风';
    if (degree >= 247.5 && degree < 292.5) return '西风';
    if (degree >= 292.5 && degree < 337.5) return '西北风';
    return '';
  }

  /// 获取风力等级
  String get windLevel {
    if (windSpeed < 0.3) return '0级';
    if (windSpeed < 1.6) return '1级';
    if (windSpeed < 3.4) return '2级';
    if (windSpeed < 5.5) return '3级';
    if (windSpeed < 8.0) return '4级';
    if (windSpeed < 10.8) return '5级';
    if (windSpeed < 13.9) return '6级';
    if (windSpeed < 17.2) return '7级';
    if (windSpeed < 20.8) return '8级';
    if (windSpeed < 24.5) return '9级';
    if (windSpeed < 28.5) return '10级';
    if (windSpeed < 32.7) return '11级';
    return '12级+';
  }

  /// 获取能见度描述
  String get visibilityDesc {
    final km = visibility / 1000;
    if (km >= 10) return '${km.toStringAsFixed(0)}km (优)';
    if (km >= 5) return '${km.toStringAsFixed(1)}km (良)';
    if (km >= 1) return '${km.toStringAsFixed(1)}km (中)';
    return '${visibility}m (差)';
  }

  /// 获取天气图标 emoji
  String get iconEmoji {
    // 根据 OpenWeatherMap icon code 返回对应的 emoji
    switch (icon) {
      case '01d': // 晴天（白天）
        return '☀️';
      case '01n': // 晴天（夜间）
        return '🌙';
      case '02d': // 少云（白天）
        return '🌤️';
      case '02n': // 少云（夜间）
        return '☁️';
      case '03d': // 多云
      case '03n':
        return '☁️';
      case '04d': // 阴天
      case '04n':
        return '☁️';
      case '09d': // 阵雨
      case '09n':
        return '🌧️';
      case '10d': // 雨（白天）
        return '🌦️';
      case '10n': // 雨（夜间）
        return '🌧️';
      case '11d': // 雷雨
      case '11n':
        return '⛈️';
      case '13d': // 雪
      case '13n':
        return '🌨️';
      case '50d': // 雾
      case '50n':
        return '🌫️';
      default:
        return '🌤️';
    }
  }

  /// 默认天气数据（API 请求失败时使用）
  static WeatherInfo defaultWeather() {
    return const WeatherInfo(
      condition: 'Unknown',
      description: '暂无数据',
      temperature: 0,
      feelsLike: 0,
      minTemp: 0,
      maxTemp: 0,
      humidity: 0,
      pressure: 0,
      windSpeed: 0,
      visibility: 0,
      icon: '01d',
      iconUrl: '',
      cityName: '未知',
    );
  }
}

/// 天气服务
class WeatherService {
  // Open-Meteo 免费天气 API（无需 key）
  static const String _baseUrl = 'https://api.open-meteo.com';

  Dio? _dio;

  /// 懒加载 Dio 实例，减少内存占用
  Dio get dio {
    _dio ??= Dio(
      BaseOptions(
        baseUrl: _baseUrl,
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 10),
      ),
    );
    return _dio!;
  }

  WeatherService();

  /// 从缓存获取天气（如果有效）
  Future<WeatherInfo?> _getFromCache() async {
    try {
      final (cacheData, isValid) = await AuthStorage.getWeatherCache();
      if (cacheData != null && isValid) {
        final json = jsonDecode(cacheData) as Map<String, dynamic>;
        return WeatherInfo.fromCacheJson(json);
      }
    } catch (e) {
      print('读取天气缓存失败: $e');
    }
    return null;
  }

  /// 保存天气到缓存
  Future<void> _saveToCache(WeatherInfo weather) async {
    try {
      final json = jsonEncode(weather.toCacheJson());
      await AuthStorage.saveWeatherCache(json);
    } catch (e) {
      print('保存天气缓存失败: $e');
    }
  }

  /// 根据城市名获取天气（拼音格式）
  /// [cityPinyin] 城市拼音，如 "beijing", "changsha", "loudi"
  Future<WeatherInfo> getWeatherByCity({
    required String cityPinyin,
    bool forceRefresh = false,
  }) async {
    // 如果不是强制刷新，先尝试从缓存获取
    if (!forceRefresh) {
      final cached = await _getFromCache();
      if (cached != null) {
        print('使用天气缓存数据');
        return cached;
      }
    }

    try {
      // 先用地理编码把城市拼音换成坐标（限定中国，取第一个）
      double latitude = 27.61672; // 萍乡默认坐标
      double longitude = 113.85353;
      String cityName = cityPinyin;
      try {
        final geo = await dio.get(
          'https://geocoding-api.open-meteo.com/v1/search',
          queryParameters: {
            'name': cityPinyin,
            'count': 1,
            'language': 'zh',
            'countryCode': 'CN',
          },
        );
        final results =
            (geo.data as Map<String, dynamic>?)?['results'] as List<dynamic>?;
        if (results != null && results.isNotEmpty) {
          final first = results.first as Map<String, dynamic>;
          latitude = (first['latitude'] as num).toDouble();
          longitude = (first['longitude'] as num).toDouble();
          cityName = first['name'] as String? ?? cityPinyin;
        }
      } catch (_) {
        // 地理编码失败时用萍乡默认坐标
      }

      final response = await dio.get(
        '/v1/forecast',
        queryParameters: {
          'latitude': latitude,
          'longitude': longitude,
          'current':
              'temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,pressure_msl,wind_speed_10m,wind_direction_10m,wind_gusts_10m,cloud_cover',
          'daily': 'temperature_2m_max,temperature_2m_min,sunrise,sunset',
          'timezone': 'Asia/Shanghai',
          'forecast_days': 1,
        },
      );

      if (response.statusCode == 200 && response.data != null) {
        final json = response.data as Map<String, dynamic>;
        final current = json['current'] as Map<String, dynamic>?;
        if (current != null) {
          final daily = json['daily'] as Map<String, dynamic>? ?? {};
          double dailyNum(String key) {
            final list = daily[key] as List<dynamic>?;
            return (list != null && list.isNotEmpty)
                ? (list.first as num).toDouble()
                : 0.0;
          }

          DateTime? dailyTime(String key) {
            final list = daily[key] as List<dynamic>?;
            return (list != null && list.isNotEmpty)
                ? DateTime.tryParse(list.first.toString())
                : null;
          }

          final code = (current['weather_code'] as num?)?.toInt() ?? 0;
          final (description, icon) = _describeWeatherCode(code);
          final weather = WeatherInfo(
            condition: description,
            description: description,
            temperature: (current['temperature_2m'] as num?)?.toDouble() ?? 0.0,
            feelsLike:
                (current['apparent_temperature'] as num?)?.toDouble() ?? 0.0,
            minTemp: dailyNum('temperature_2m_min'),
            maxTemp: dailyNum('temperature_2m_max'),
            humidity: (current['relative_humidity_2m'] as num?)?.toInt() ?? 0,
            pressure: (current['pressure_msl'] as num?)?.toInt() ?? 0,
            windSpeed:
                ((current['wind_speed_10m'] as num?)?.toDouble() ?? 0.0) / 3.6,
            windDegree: (current['wind_direction_10m'] as num?)?.toInt(),
            windGust:
                ((current['wind_gusts_10m'] as num?)?.toDouble() ?? 0.0) / 3.6,
            visibility: 0,
            clouds: (current['cloud_cover'] as num?)?.toInt() ?? 0,
            icon: icon,
            iconUrl: '',
            cityName: cityName,
            sunrise: dailyTime('sunrise'),
            sunset: dailyTime('sunset'),
            dataTime: DateTime.tryParse(current['time']?.toString() ?? ''),
          );
          await _saveToCache(weather);
          return weather;
        }
      }

      print('天气 API 返回异常: ${response.data}');
      // API失败时尝试返回过期缓存
      final (cacheData, _) = await AuthStorage.getWeatherCache();
      if (cacheData != null) {
        final json = jsonDecode(cacheData) as Map<String, dynamic>;
        return WeatherInfo.fromCacheJson(json);
      }
      return WeatherInfo.defaultWeather();
    } catch (e) {
      print('获取天气失败: $e');
      // 网络失败时尝试返回过期缓存
      final (cacheData, _) = await AuthStorage.getWeatherCache();
      if (cacheData != null) {
        final json = jsonDecode(cacheData) as Map<String, dynamic>;
        return WeatherInfo.fromCacheJson(json);
      }
      return WeatherInfo.defaultWeather();
    }
  }

  /// 获取天气（使用用户保存的城市或默认城市）
  /// 如果用户没有设置城市，返回 null，提示用户先选择城市
  Future<WeatherInfo?> getWeather({bool forceRefresh = false}) async {
    // 如果不是强制刷新，先尝试从缓存获取
    if (!forceRefresh) {
      final cached = await _getFromCache();
      if (cached != null) {
        print('使用天气缓存数据');
        return cached;
      }
    }

    // 获取用户保存的城市
    final cityPinyin = await AuthStorage.getWeatherCity();

    // 如果用户没有设置城市，返回 null
    if (cityPinyin == null || cityPinyin.isEmpty) {
      return null;
    }

    return getWeatherByCity(
      cityPinyin: cityPinyin,
      forceRefresh: true, // 已经检查过缓存了
    );
  }

  /// WMO 天气代码转中文描述与图标
  (String, String) _describeWeatherCode(int code) {
    return switch (code) {
      0 => ('晴', '01d'),
      1 => ('晴间多云', '02d'),
      2 => ('多云', '03d'),
      3 => ('阴', '04d'),
      45 || 48 => ('雾', '50d'),
      51 || 53 || 55 => ('毛毛雨', '09d'),
      56 || 57 => ('冻毛毛雨', '09d'),
      61 => ('小雨', '10d'),
      63 => ('中雨', '10d'),
      65 => ('大雨', '10d'),
      66 || 67 => ('冻雨', '10d'),
      71 => ('小雪', '13d'),
      73 => ('中雪', '13d'),
      75 => ('大雪', '13d'),
      77 => ('雪粒', '13d'),
      80 || 81 || 82 => ('阵雨', '09d'),
      85 || 86 => ('阵雪', '13d'),
      95 => ('雷阵雨', '11d'),
      96 || 99 => ('雷阵雨伴冰雹', '11d'),
      _ => ('未知', '01d'),
    };
  }

  /// 检查用户是否已设置天气城市
  Future<bool> hasCity() async {
    final cityPinyin = await AuthStorage.getWeatherCity();
    return cityPinyin != null && cityPinyin.isNotEmpty;
  }

  void dispose() {
    _dio?.close();
    _dio = null;
  }
}

/// 城市数据 - 省市区三级联动（从 JSON 文件动态加载）
class ChinaRegionData {
  // 缓存解析后的数据
  static Map<String, Map<String, Map<String, String>>>? _regionData;
  static bool _isLoading = false;
  static List<Map<String, dynamic>>? _rawData;

  /// 初始化城市数据（从 assets 加载 JSON）
  static Future<void> init() async {
    if (_regionData != null || _isLoading) return;
    _isLoading = true;

    try {
      final jsonString = await rootBundle.loadString(
        'assets/china_regions.json',
      );
      final List<dynamic> jsonData = json.decode(jsonString);
      _rawData = jsonData.cast<Map<String, dynamic>>();
      _parseRegionData();
    } catch (e) {
      print('加载城市数据失败: $e');
      _regionData = {};
    } finally {
      _isLoading = false;
    }
  }

  /// 解析 JSON 数据为省市区结构
  static void _parseRegionData() {
    if (_rawData == null) return;

    _regionData = {};
    // 解析完成后会清理 _rawData 以释放内存

    for (final item in _rawData!) {
      final String adminPath = item['行政归属'] ?? '';
      final String pinyin = (item['拼音'] ?? '').toString().toLowerCase();

      if (adminPath.isEmpty || pinyin.isEmpty) continue;

      final parts = adminPath.split('/');
      if (parts.isEmpty) continue;

      String province = parts[0];
      String city = '';
      String district = '';

      // 处理直辖市特殊情况
      if (province == '北京市' ||
          province == '天津市' ||
          province == '上海市' ||
          province == '重庆市') {
        city = province;
        if (parts.length > 1) {
          district = parts[1];
        }
      } else if (province == '香港' || province == '澳门') {
        // 港澳特殊处理
        city = province;
        if (parts.length > 1) {
          district = parts[1];
        } else {
          district = province;
        }
      } else if (province == '台湾') {
        // 台湾特殊处理
        if (parts.length > 1) {
          city = parts[1];
        } else {
          city = '台北';
        }
        if (parts.length > 2) {
          district = parts[2];
        }
      } else {
        // 普通省份
        if (parts.length > 1) {
          city = parts[1];
        }
        if (parts.length > 2) {
          district = parts[2];
        }
      }

      // 跳过空值
      if (city.isEmpty) continue;

      // 初始化省份
      _regionData!.putIfAbsent(province, () => {});

      // 初始化城市
      _regionData![province]!.putIfAbsent(city, () => {});

      // 添加区县
      if (district.isNotEmpty) {
        _regionData![province]![city]![district] = pinyin;
      } else {
        // 如果没有区县，用城市名作为默认区
        _regionData![province]![city]!.putIfAbsent(city, () => pinyin);
      }
    }

    // 清理原始数据以释放内存
    _rawData = null;
  }

  /// 确保数据已加载
  static Future<void> _ensureLoaded() async {
    if (_regionData == null && !_isLoading) {
      await init();
    }
    // 等待加载完成
    while (_isLoading) {
      await Future.delayed(const Duration(milliseconds: 50));
    }
  }

  /// 获取所有省份（同步版本，需先调用 init）
  static List<String> getProvinces() {
    if (_regionData == null) return [];
    return _regionData!.keys.toList();
  }

  /// 获取所有省份（异步版本）
  static Future<List<String>> getProvincesAsync() async {
    await _ensureLoaded();
    return _regionData?.keys.toList() ?? [];
  }

  /// 获取省份下的城市
  static List<String> getCities(String province) {
    if (_regionData == null) return [];
    final provinceData = _regionData![province];
    if (provinceData == null) return [];
    return provinceData.keys.toList();
  }

  /// 获取省份下的城市（异步版本）
  static Future<List<String>> getCitiesAsync(String province) async {
    await _ensureLoaded();
    return getCities(province);
  }

  /// 获取城市下的区县
  static List<String> getDistricts(String province, String city) {
    if (_regionData == null) return [];
    final provinceData = _regionData![province];
    if (provinceData == null) return [];
    final cityData = provinceData[city];
    if (cityData == null) return [];
    return cityData.keys.toList();
  }

  /// 获取城市下的区县（异步版本）
  static Future<List<String>> getDistrictsAsync(
    String province,
    String city,
  ) async {
    await _ensureLoaded();
    return getDistricts(province, city);
  }

  /// 获取区县的拼音
  static String? getPinyin(String province, String city, String? district) {
    if (_regionData == null) return null;
    final provinceData = _regionData![province];
    if (provinceData == null) return null;
    final cityData = provinceData[city];
    if (cityData == null) return null;

    if (district != null &&
        district.isNotEmpty &&
        cityData.containsKey(district)) {
      return cityData[district];
    }
    // 如果没有选择区县，返回城市的第一个区的拼音（通常是市区）
    if (cityData.isNotEmpty) {
      return cityData.values.first;
    }
    return null;
  }

  /// 获取区县的拼音（异步版本）
  static Future<String?> getPinyinAsync(
    String province,
    String city,
    String? district,
  ) async {
    await _ensureLoaded();
    return getPinyin(province, city, district);
  }

  /// 检查数据是否已加载
  static bool get isLoaded => _regionData != null;
}
