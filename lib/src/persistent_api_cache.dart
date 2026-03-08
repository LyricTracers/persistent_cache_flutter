import 'dart:async';
import 'dart:io';

import 'cache_storage_backend.dart';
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
  final int statusCode;
  final bool permanent;

  CachedResponse({
    required this.data,
    required this.timestamp,
    required this.statusCode,
    this.permanent = false,
  });

  Map<String, dynamic> toJson() {
    return {
      'data': data,
      'timestamp': timestamp.toIso8601String(),
      'statusCode': statusCode,
      'permanent': permanent,
    };
  }

  factory CachedResponse.fromJson(Map<String, dynamic> json) {
    final data = json['data'];
    final T typedData = data is T ? data : data as T;
    return CachedResponse<T>(
      data: typedData,
      timestamp: DateTime.parse(json['timestamp'] as String),
      statusCode: json['statusCode'] as int,
      permanent: json['permanent'] as bool? ?? false,
    );
  }
}

class PersistentApiCache<T> {
  final PersistentCache<CachedResponse<T>> _cache;
  final CacheOptions _options;
  final CacheStats _stats = CacheStats();

  PersistentApiCache(
    String cacheName, {
    CacheOptions? options,
    CacheStorageBackend backend = CacheStorageBackend.hive,
    Directory? customCacheDir,
  })  : _options = options ?? const CacheOptions(),
        _cache = PersistentCache<CachedResponse<T>>(
          cacheName: cacheName,
          backend: backend,
          customCacheDir: customCacheDir,
          encoder: (value) => value.toJson(),
          decoder: (json) => CachedResponse<T>.fromJson(
            Map<String, dynamic>.from(json as Map),
          ),
        );

  CacheOptions get options => _options;
  CacheStats get stats => _stats;

  bool get enabled => _options.enabled;

  Future<void> init() async {
    await _cache.init();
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
    final cachedResponse = CachedResponse<T>(
      data: data,
      timestamp: DateTime.now(),
      statusCode: statusCode,
      permanent: permanent,
    );

    await _cache.add(
      key,
      cachedResponse,
      duration: cacheDuration,
      permanent: permanent,
      group: group,
    );
  }

  Future<void> delete(String key) async {
    await _cache.delete(key);
  }

  Future<void> clear() async {
    await _cache.clear();
  }

  Future<void> clearGroup(String group) async {
    await _cache.clearGroup(group);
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

  Future<int> get size async {
    return await _cache.size;
  }

  Future<int> getTotalSize() async {
    return await _cache.getTotalSize();
  }

  List<String> getCacheKeysInGroup(String group) {
    return _cache.getCacheKeysInGroup(group);
  }

  List<String> getAllGroupKeys() {
    return _cache.getAllGroupKeys();
  }

  String? getGroupKeyByCacheKey(String cacheKey) {
    return _cache.getGroupKeyByCacheKey(cacheKey);
  }

  Future<Map<String, T>> getGroupDataByCacheKey(String cacheKey) async {
    final all = await _cache.getGroupDataByCacheKey(cacheKey);
    return all.map((key, value) => MapEntry(key, value.data));
  }

  Future<void> dispose() async {
    await _cache.dispose();
  }
}
