import 'dart:async';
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

  const CacheOptions({
    this.defaultDuration = const Duration(minutes: 5),
    this.enabled = true,
  });
}

class CachedResponse<T> {
  final T data;
  final DateTime timestamp;
  final DateTime expireTime;
  final int statusCode;
  final bool permanent;

  CachedResponse({
    required this.data,
    required this.timestamp,
    required this.expireTime,
    required this.statusCode,
    this.permanent = false,
  });

  bool get isExpired {
    return permanent ? false : DateTime.now().isAfter(expireTime);
  }

  Map<String, dynamic> toJson() {
    return {
      'data': data,
      'timestamp': timestamp.toIso8601String(),
      'expireTime': expireTime.toIso8601String(),
      'statusCode': statusCode,
      'permanent': permanent,
    };
  }

  factory CachedResponse.fromJson(Map<String, dynamic> json) {
    return CachedResponse<T>(
      data: json['data'] as T,
      timestamp: DateTime.parse(json['timestamp'] as String),
      expireTime: DateTime.parse(json['expireTime'] as String),
      statusCode: json['statusCode'] as int,
      permanent: json['permanent'] as bool? ?? false,
    );
  }
}

class PersistentApiCache<T> {
  final PersistentCache<CachedResponse<T>> _cache;
  final CacheOptions _options;
  final CacheStats _stats = CacheStats();
  final Map<String, Set<String>> _groups = {};
  final Map<String, String?> _keyToGroup = {};

  PersistentApiCache(
    String cacheName, {
    CacheOptions? options,
  })  : _options = options ?? const CacheOptions(),
        _cache = PersistentCache<CachedResponse<T>>(
          cacheName: cacheName,
          encoder: (value) => value.toJson(),
          decoder: (json) =>
              CachedResponse<T>.fromJson(json as Map<String, dynamic>),
        );

  CacheOptions get options => _options;
  CacheStats get stats => _stats;
  Future<int> get size => _cache.size;

  bool get enabled => _options.enabled;

  Future<void> init() async {
    await _cache.init();
    await _restoreGroups();
  }

  Future<void> _restoreGroups() async {
    _groups.clear();
    _keyToGroup.clear();
    final indexItems = _cache.getAllIndexItems();
    for (final item in indexItems) {
      if (item.group != null) {
        _groups.putIfAbsent(item.group!, () => <String>{});
        _groups[item.group!]!.add(item.key);
        _keyToGroup[item.key] = item.group;
      }
    }
  }

  Future<T?> get(String key) async {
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
    final expireTime = permanent
        ? DateTime.now().add(const Duration(days: 365))
        : DateTime.now().add(cacheDuration);
    final cachedResponse = CachedResponse<T>(
      data: data,
      timestamp: DateTime.now(),
      expireTime: expireTime,
      statusCode: statusCode,
      permanent: permanent,
    );

    final oldGroup = _keyToGroup[key];
    final isNewKey = oldGroup == null;

    await _cache.add(
      key,
      cachedResponse,
      duration: cacheDuration,
      permanent: permanent,
      group: group,
      onExpire: isNewKey
          ? (value, k) {
              final group = _keyToGroup[k];
              if (group != null) {
                _groups[group]?.remove(k);
                _keyToGroup.remove(k);
              }
            }
          : null,
    );

    if (group != null) {
      _groups.putIfAbsent(group, () => <String>{});
      _groups[group]!.add(key);
      _keyToGroup[key] = group;
    }

    if (oldGroup != null && oldGroup != group) {
      _groups[oldGroup]?.remove(key);
    }
  }

  Future<void> delete(String key) async {
    await _cache.delete(key);
  }

  Future<void> clearGroup(String group) async {
    final keys = _groups[group];
    if (keys != null) {
      for (final key in keys) {
        await _cache.delete(key);
      }
      _groups.remove(group);
    }
  }

  Future<void> clear() async {
    await _cache.clear();
    _groups.clear();
    _keyToGroup.clear();
  }

  void resetStats() {
    _stats.reset();
  }

  Future<List<String>> getKeys() async {
    return await _cache.getKeys();
  }

  Future<Map<String, T>> getAll() async {
    final all = await _cache.getAll();
    return Map.fromEntries(
        all.entries.map((e) => MapEntry(e.key, e.value.data)));
  }

  Future<bool> has(String key) async {
    return await _cache.has(key);
  }

  List<String> getCacheKeysInGroup(String group) {
    return _groups[group]?.toList() ?? [];
  }

  List<String> getAllGroupKeys() {
    return _groups.keys.toList();
  }

  String? getGroupKeyByCacheKey(String cacheKey) {
    return _keyToGroup[cacheKey];
  }

  Future<Map<String, T>> getGroupDataByCacheKey(String cacheKey) async {
    final group = getGroupKeyByCacheKey(cacheKey);
    if (group == null) {
      return {};
    }

    final keys = _groups[group] ?? <String>{};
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
    _groups.clear();
    _keyToGroup.clear();
    await _cache.dispose();
  }
}
