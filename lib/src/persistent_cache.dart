import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'cache_storage_backend.dart';
import 'file_cache_backend.dart';
import 'hive_cache_backend.dart';

typedef CacheEncoder<T> = dynamic Function(T value);
typedef CacheDecoder<T> = T Function(dynamic json);

class PersistentCache<T> {
  final String _cacheName;
  final CacheStorageBackend _backend;
  final Directory? _customCacheDir;
  final CacheEncoder<T>? _encoder;
  final CacheDecoder<T>? _decoder;
  final Map<String, Set<String>> _groups = {};
  final Map<String, String?> _keyToGroup = {};

  PersistentCache({
    required String cacheName,
    CacheStorageBackend? backend,
    Directory? customCacheDir,
    CacheEncoder<T>? encoder,
    CacheDecoder<T>? decoder,
    CacheDeleteCallback? onDelete,
  })  : _cacheName = cacheName,
        _backend = backend ?? CacheStorageBackend.hive,
        _customCacheDir = customCacheDir,
        _encoder = encoder,
        _decoder = decoder;

  CacheStorageBackendInterface? _storageBackend;

  void setOnDeleteCallback(CacheDeleteCallback? callback) {
    _storageBackend?.setOnDeleteCallback(callback);
  }

  Future<void> init() async {
    await _storageBackend?.dispose();
    _storageBackend = switch (_backend) {
      CacheStorageBackend.hive => HiveCacheBackend(
          cacheName: _cacheName,
          customCacheDir: _customCacheDir,
        ),
      CacheStorageBackend.file => FileCacheBackend(
          cacheName: _cacheName,
          customCacheDir: _customCacheDir,
        ),
    };

    await _storageBackend!.init();
    _storageBackend!.setOnDeleteCallback((key, group) {
      if (group != null) {
        _groups[group]?.remove(key);
      }
      _keyToGroup.remove(key);
    });
    await _restoreGroups();
  }

  Future<void> _restoreGroups() async {
    _groups.clear();
    _keyToGroup.clear();
    final indexItems = await _storageBackend!.getAllIndexItems();
    for (final item in indexItems) {
      if (!item.isExpired && item.group != null) {
        _groups.putIfAbsent(item.group!, () => <String>{});
        _groups[item.group!]!.add(item.key);
        _keyToGroup[item.key] = item.group;
      }
    }
  }

  Future<void> _ensureInitialized() async {
    if (_storageBackend == null) {
      await init();
    }
  }

  Future<void> add(
    String key,
    T value, {
    Duration? duration,
    bool permanent = false,
    String? group,
  }) async {
    await _ensureInitialized();

    final valueToEncode = _encoder != null ? _encoder!(value) : value;
    final valueJson = jsonEncode(valueToEncode);

    await _storageBackend!.add(
      key,
      valueJson,
      duration: duration,
      permanent: permanent,
      group: group,
    );

    final oldGroup = _keyToGroup[key];

    if (oldGroup != null && oldGroup != group) {
      _groups[oldGroup]?.remove(key);
      _keyToGroup.remove(key);
    }

    if (group != null) {
      _groups.putIfAbsent(group, () => <String>{});
      _groups[group]!.add(key);
      _keyToGroup[key] = group;
    }
  }

  Future<T?> get(String key) async {
    await _ensureInitialized();

    final content = await _storageBackend!.get(key);
    if (content == null) {
      return null;
    }

    try {
      final decoded = jsonDecode(content);
      return _decoder != null ? _decoder!(decoded) : decoded as T;
    } catch (e) {
      await delete(key);
      return null;
    }
  }

  Future<void> delete(String key) async {
    await _ensureInitialized();
    await _storageBackend!.delete(key);
  }

  Future<bool> has(String key) async {
    await _ensureInitialized();
    return await _storageBackend!.has(key);
  }

  Future<void> clear() async {
    await _ensureInitialized();
    await _storageBackend!.clear();
    _groups.clear();
    _keyToGroup.clear();
  }

  Future<List<String>> getKeys() async {
    await _ensureInitialized();
    return await _storageBackend!.getKeys();
  }

  Future<Map<String, T>> getAll() async {
    await _ensureInitialized();
    final result = <String, T>{};

    final keys = await _storageBackend!.getKeys();
    for (final key in keys) {
      final value = await get(key);
      if (value != null) {
        result[key] = value;
      }
    }

    return result;
  }

  Future<int> getTotalSize() async {
    await _ensureInitialized();
    return await _storageBackend!.getTotalSize();
  }

  Future<int> get size async {
    await _ensureInitialized();
    return (await _storageBackend!.getKeys()).length;
  }

  Future<List<CacheIndexItem>> getAllIndexItems() async {
    if (_storageBackend == null) return [];
    return await _storageBackend!.getAllIndexItems();
  }

  List<String> getCacheKeysInGroup(String group) {
    if (_storageBackend == null) return [];
    return _groups[group]?.toList() ?? [];
  }

  List<String> getAllGroupKeys() {
    if (_storageBackend == null) return [];
    return _groups.keys.toList();
  }

  Future<void> clearGroup(String group) async {
    final keys = _groups[group]?.toList() ?? [];
    for (final key in keys) {
      await delete(key);
    }
    _groups.remove(group);
  }

  String? getGroupKeyByCacheKey(String cacheKey) {
    return _keyToGroup[cacheKey];
  }

  Future<Map<String, T>> getGroupDataByCacheKey(String cacheKey) async {
    final group = getGroupKeyByCacheKey(cacheKey);
    if (group == null) {
      return {};
    }

    final keys = _groups[group]?.toList() ?? <String>[];
    final result = <String, T>{};

    for (final key in keys) {
      final entry = await get(key);
      if (entry != null) {
        result[key] = entry;
      }
    }

    return result;
  }

  Future<void> dispose() async {
    _groups.clear();
    _keyToGroup.clear();
    await _storageBackend?.dispose();
    _storageBackend = null;
  }
}
