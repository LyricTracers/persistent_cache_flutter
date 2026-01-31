import 'dart:async';
import 'dart:io';
import 'persistent_cache.dart';

class CacheStats {
  int callCount = 0;
  int hitCount = 0;
  int missCount = 0;
  String? lastCacheHit;
  String? lastCacheMiss;

  double get hitRate {
    if (callCount == 0) return 0.0;
    return hitCount / callCount;
  }

  void recordHit(String key) {
    hitCount++;
    callCount++;
    lastCacheHit = key;
  }

  void recordMiss(String key) {
    missCount++;
    callCount++;
    lastCacheMiss = key;
  }

  void reset() {
    callCount = 0;
    hitCount = 0;
    missCount = 0;
    lastCacheHit = null;
    lastCacheMiss = null;
  }

  Map<String, dynamic> toJson() {
    return {
      'callCount': callCount,
      'hitCount': hitCount,
      'missCount': missCount,
      'hitRate': hitRate,
      'lastCacheHit': lastCacheHit,
      'lastCacheMiss': lastCacheMiss,
    };
  }
}

class CacheOptions {
  final Duration defaultDuration;
  final bool enabled;
  final bool trackPerformance;
  final List<int> includeStatusCodes;
  final List<int> excludeStatusCodes;

  const CacheOptions({
    this.defaultDuration = const Duration(minutes: 5),
    this.enabled = true,
    this.trackPerformance = false,
    this.includeStatusCodes = const [200],
    this.excludeStatusCodes = const [],
  });
}

class CachedResponse<T> {
  final T data;
  final DateTime timestamp;
  final int statusCode;
  final bool permanent;
  final String? group;

  CachedResponse({
    required this.data,
    required this.timestamp,
    required this.statusCode,
    this.permanent = false,
    this.group,
  });

  bool get isExpired {
    return false;
  }

  Map<String, dynamic> toJson() {
    return {
      'data': data,
      'timestamp': timestamp.toIso8601String(),
      'statusCode': statusCode,
      'permanent': permanent,
      'group': group,
    };
  }

  factory CachedResponse.fromJson(Map<String, dynamic> json) {
    return CachedResponse<T>(
      data: json['data'] as T,
      timestamp: DateTime.parse(json['timestamp'] as String),
      statusCode: json['statusCode'] as int,
      permanent: json['permanent'] as bool? ?? false,
      group: json['group'] as String?,
    );
  }
}

class PersistentApiCache<T> {
  final PersistentCache<CachedResponse<T>> _cache;
  final CacheOptions _options;
  final CacheStats _stats = CacheStats();
  final Map<String, List<String>> _groups = {};

  PersistentApiCache(
    String cacheName, {
    CacheOptions? options,
    Directory? cacheDir,
  })  : _options = options ?? const CacheOptions(),
        _cache = PersistentCache<CachedResponse<T>>(
          cacheName: cacheName,
          cacheDir: cacheDir,
          encoder: (value) => value.toJson(),
          decoder: (json) =>
              CachedResponse<T>.fromJson(json as Map<String, dynamic>),
        );

  CacheOptions get options => _options;
  CacheStats get stats => _stats;
  int get size => _cache.size;

  bool get enabled => _options.enabled;

  Future<void> init() async {
    await _cache.init();
    await _restoreGroups();
  }

  Future<void> _restoreGroups() async {
    _groups.clear();
    final all = await _cache.getAll();
    for (final entry in all.entries) {
      final cachedResponse = entry.value;
      if (cachedResponse.group != null) {
        _groups.putIfAbsent(cachedResponse.group!, () => []);
        if (!_groups[cachedResponse.group]!.contains(entry.key)) {
          _groups[cachedResponse.group]!.add(entry.key);
        }
      }
    }
  }

  Future<T?> get(
    String key, {
    Duration? duration,
    String? group,
  }) async {
    if (!enabled) {
      return null;
    }

    final entry = await _cache.get(key);
    if (entry == null) {
      _stats.recordMiss(key);
      return null;
    }

    _stats.recordHit(key);
    return entry.data;
  }

  Future<void> set(
    String key,
    T data, {
    Duration? duration,
    bool permanent = false,
    String? group,
    int statusCode = 200,
  }) async {
    if (!enabled) {
      return;
    }

    final cacheDuration = duration ?? _options.defaultDuration;
    final cachedResponse = CachedResponse<T>(
      data: data,
      timestamp: DateTime.now(),
      statusCode: statusCode,
      permanent: permanent,
      group: group,
    );

    await _cache.add(
      key,
      cachedResponse,
      duration: cacheDuration,
      permanent: permanent,
      onExpire: (value, k) {
        if (group != null) {
          _groups[group]?.remove(k);
        }
      },
    );

    if (group != null) {
      _groups.putIfAbsent(group, () => []);
      if (!_groups[group]!.contains(key)) {
        _groups[group]!.add(key);
      }
    }

    final oldGroup = getGroupKeyByCacheKey(key);
    if (oldGroup != null && oldGroup != group) {
      _groups[oldGroup]?.remove(key);
    }
  }

  Future<void> delete(String key) async {
    await _cache.delete(key);
    for (final group in _groups.values.toList()) {
      group.remove(key);
    }
  }

  Future<void> clearGroup(String group) async {
    final keys = _groups[group];
    if (keys != null) {
      for (final key in keys.toList()) {
        await _cache.delete(key);
      }
      _groups.remove(group);
    }
  }

  Future<void> clear() async {
    await _cache.clear();
    _groups.clear();
  }

  void resetStats() {
    _stats.reset();
  }

  Future<List<String>> getKeys() async {
    return await _cache.getKeys();
  }

  Future<Map<String, T>> getAll() async {
    final all = await _cache.getAll();
    return all.map((key, value) => MapEntry(key, value.data));
  }

  Future<bool> has(String key) async {
    return await _cache.has(key);
  }

  List<String> getGroupKeys(String group) {
    return _groups[group] ?? [];
  }

  String? getGroupKeyByCacheKey(String cacheKey) {
    for (final entry in _groups.entries) {
      if (entry.value.contains(cacheKey)) {
        return entry.key;
      }
    }
    return null;
  }

  Future<Map<String, T>> getGroupDataByCacheKey(String cacheKey) async {
    final group = getGroupKeyByCacheKey(cacheKey);
    if (group == null) {
      return {};
    }

    final keys = _groups[group] ?? [];
    final result = <String, T>{};

    for (final key in keys) {
      final entry = await _cache.get(key);
      if (entry != null) {
        result[key] = entry.data;
      }
    }

    return result;
  }

  Future<void> dispose() async {
    await _cache.dispose();
  }
}
