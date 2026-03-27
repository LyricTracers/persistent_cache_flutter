import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'cache_storage_backend.dart';

class HiveCacheBackend implements CacheStorageBackendInterface {
  final String _cacheName;
  Directory? _customCacheDir;
  LazyBox<dynamic>? _cacheBox;
  LazyBox<dynamic>? _indexBox;
  CacheDeleteCallback? _onDelete;
  bool _initialized = false;
  bool _hiveInitialized = false;
  DateTime? _lastCleanTime;
  static const Duration _cleanInterval = Duration(minutes: 5);

  HiveCacheBackend({
    required String cacheName,
    Directory? customCacheDir,
  })  : _cacheName = cacheName,
        _customCacheDir = customCacheDir;

  @override
  void setOnDeleteCallback(CacheDeleteCallback? callback) {
    _onDelete = callback;
  }

  @override
  Future<void> init() async {
    if (_initialized) return;

    try {
      if (_customCacheDir == null) {
        _customCacheDir = await getAppBaseDir();
      }

      final hiveDir = Directory('${_customCacheDir!.path}/$_cacheName/hive');
      if (!await hiveDir.exists()) {
        await hiveDir.create(recursive: true);
      }

      if (!_hiveInitialized) {
        Hive.init(hiveDir.path);
        _hiveInitialized = true;
      }
      _cacheBox = await Hive.openLazyBox('cache');
      _indexBox = await Hive.openLazyBox('index');
      await _cleanExpired();
      _initialized = true;
    } catch (e) {
      if (e.toString().contains('lock failed')) {
        final lockFile =
            File('${_customCacheDir!.path}/$_cacheName/hive/cache.lock');
        if (await lockFile.exists()) {
          await lockFile.delete();
        }
        try {
          _cacheBox = await Hive.openLazyBox('cache');
          _indexBox = await Hive.openLazyBox('index');
          await _cleanExpired();
          _initialized = true;
        } catch (retryError) {
          _initialized = false;
          rethrow;
        }
      } else {
        _initialized = false;
        rethrow;
      }
    }
  }

  @override
  Future<void> dispose() async {
    try {
      await _cacheBox?.close();
      await _indexBox?.close();
    } catch (e) {}
    _cacheBox = null;
    _indexBox = null;
    _initialized = false;
    _hiveInitialized = false;
    _lastCleanTime = null;
  }

  String _getHash(String key) {
    return sha256.convert(utf8.encode(key)).toString();
  }

  Future<void> _cleanExpired() async {
    if (_indexBox == null) return;

    final now = DateTime.now();
    if (_lastCleanTime != null &&
        now.difference(_lastCleanTime!) < _cleanInterval) {
      return;
    }
    _lastCleanTime = now;

    final keysToDelete = <String>[];

    for (final key in _indexBox!.keys) {
      final indexData = await _indexBox!.get(key);
      if (indexData == null) continue;

      final indexItem = CacheIndexItem.fromJson(
        Map<String, dynamic>.from(indexData as Map),
      );
      if (indexItem.isExpired) {
        keysToDelete.add(key as String);
      }
    }

    for (final key in keysToDelete) {
      await delete(key);
    }
  }

  Future<void> _deleteCacheFile(String key) async {
    if (_cacheBox == null || _indexBox == null) return;

    try {
      final indexData = await _indexBox!.get(key);
      final group = indexData != null
          ? CacheIndexItem.fromJson(
              Map<String, dynamic>.from(indexData as Map),
            ).group
          : null;

      final hash = _getHash(key);
      await _cacheBox!.delete(hash);
      await _indexBox!.delete(key);

      _onDelete?.call(key, group);
    } catch (e) {}
  }

  Future<void> _ensureInitialized() async {
    if (!_initialized) {
      await init();
    }
  }

  @override
  Future<void> add(
    String key,
    String value, {
    Duration? duration,
    bool permanent = false,
    String? group,
  }) async {
    await _ensureInitialized();

    final expireTime = duration != null
        ? DateTime.now().add(duration)
        : DateTime.now().add(const Duration(days: 365));

    final size = value.length;
    final createTime = DateTime.now();

    final indexItem = CacheIndexItem(
      key: key,
      expireTime: expireTime,
      createTime: createTime,
      size: size,
      permanent: permanent,
      group: group,
    );

    try {
      final hash = _getHash(key);
      await _cacheBox!.put(hash, value);
      await _indexBox!.put(key, indexItem.toJson());
      await _cleanExpired();
    } catch (e) {
      rethrow;
    }
  }

  @override
  Future<String?> get(String key) async {
    await _ensureInitialized();

    final indexData = await _indexBox!.get(key);
    if (indexData == null) {
      return null;
    }

    final indexItem = CacheIndexItem.fromJson(
      Map<String, dynamic>.from(indexData as Map),
    );
    if (indexItem.isExpired) {
      await delete(key);
      return null;
    }

    try {
      final hash = _getHash(key);
      final content = await _cacheBox!.get(hash) as String?;
      if (content == null) {
        await delete(key);
        return null;
      }
      return content;
    } catch (e) {
      await delete(key);
      return null;
    }
  }

  @override
  Future<void> delete(String key) async {
    await _ensureInitialized();
    await _deleteCacheFile(key);
  }

  @override
  Future<bool> has(String key) async {
    await _ensureInitialized();

    final indexData = await _indexBox!.get(key);
    if (indexData == null) {
      return false;
    }

    final indexItem = CacheIndexItem.fromJson(
      Map<String, dynamic>.from(indexData as Map),
    );
    if (indexItem.isExpired) {
      await delete(key);
      return false;
    }

    final hash = _getHash(key);
    return _cacheBox!.containsKey(hash);
  }

  @override
  Future<void> clear() async {
    await _ensureInitialized();

    try {
      for (final key in _indexBox!.keys) {
        final indexData = await _indexBox!.get(key);
        final group = indexData != null
            ? CacheIndexItem.fromJson(
                Map<String, dynamic>.from(indexData as Map),
              ).group
            : null;
        _onDelete?.call(key as String, group);
      }
      await _cacheBox!.clear();
      await _indexBox!.clear();
    } catch (e) {}
  }

  @override
  Future<List<String>> getKeys() async {
    await _ensureInitialized();
    await _cleanExpired();
    return _indexBox!.keys.cast<String>().toList();
  }

  @override
  Future<int> getTotalSize() async {
    await _ensureInitialized();
    await _cleanExpired();
    int totalSize = 0;

    for (final key in _indexBox!.keys) {
      final indexData = await _indexBox!.get(key);
      if (indexData != null) {
        final map = Map<String, dynamic>.from(indexData as Map);
        totalSize += map['size'] as int? ?? 0;
      }
    }

    return totalSize;
  }

  @override
  Future<List<CacheIndexItem>> getAllIndexItems() async {
    if (_indexBox == null) return [];

    final items = <CacheIndexItem>[];

    for (final key in _indexBox!.keys) {
      final indexData = await _indexBox!.get(key);
      if (indexData != null) {
        items.add(CacheIndexItem.fromJson(
          Map<String, dynamic>.from(indexData as Map),
        ));
      }
    }

    items.sort((a, b) {
      if (a.permanent && !b.permanent) return -1;
      if (!a.permanent && b.permanent) return 1;
      if (a.permanent && b.permanent) return 0;
      return a.expireTime.compareTo(b.expireTime);
    });

    return items;
  }
}
