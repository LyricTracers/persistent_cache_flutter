import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'cache_storage_backend.dart';

class FileCacheBackend implements CacheStorageBackendInterface {
  final String _cacheName;
  final Directory? _customCacheDir;
  Directory? _cacheDir;
  Directory? _indexDir;
  CacheDeleteCallback? _onDelete;
  bool _initialized = false;
  DateTime? _lastCleanTime;
  static const Duration _cleanInterval = Duration(minutes: 5);

  FileCacheBackend({
    required String cacheName,
    Directory? customCacheDir,
  })  : _cacheName = cacheName,
        _customCacheDir = customCacheDir;

  @override
  void setOnDeleteCallback(CacheDeleteCallback? callback) {
    _onDelete = callback;
  }

  String _getHash(String key) {
    return sha256.convert(utf8.encode(key)).toString();
  }

  File _getDataFile(String hash) {
    return File('${_cacheDir!.path}/$hash.json');
  }

  File _getIndexFile(String key) {
    final hash = _getHash(key);
    return File('${_indexDir!.path}/$hash.json');
  }

  Future<void> _cleanExpired() async {
    if (_indexDir == null) return;

    final now = DateTime.now();
    if (_lastCleanTime != null &&
        now.difference(_lastCleanTime!) < _cleanInterval) {
      return;
    }
    _lastCleanTime = now;

    final keysToDelete = <String>[];

    await for (final entity in _indexDir!.list()) {
      if (entity is File && entity.path.endsWith('.json')) {
        try {
          final content = await entity.readAsString();
          final json = jsonDecode(content) as Map<String, dynamic>;
          final indexItem = CacheIndexItem.fromJson(json);
          if (indexItem.isExpired) {
            keysToDelete.add(indexItem.key);
          }
        } catch (e) {}
      }
    }

    for (final key in keysToDelete) {
      await delete(key);
    }
  }

  Future<void> _ensureInitialized() async {
    if (!_initialized) {
      await init();
    }
  }

  @override
  Future<void> init() async {
    if (_initialized) return;

    try {
      if (_customCacheDir != null) {
        _cacheDir = Directory('${_customCacheDir!.path}/$_cacheName/data');
        _indexDir = Directory('${_customCacheDir!.path}/$_cacheName/index');
      } else {
        final appDir = await getApplicationDocumentsDirectory();
        _cacheDir =
            Directory('${appDir.path}/persistent_cache/$_cacheName/data');
        _indexDir =
            Directory('${appDir.path}/persistent_cache/$_cacheName/index');
      }

      if (!await _cacheDir!.exists()) {
        await _cacheDir!.create(recursive: true);
      }
      if (!await _indexDir!.exists()) {
        await _indexDir!.create(recursive: true);
      }

      await _cleanExpired();
      _initialized = true;
    } catch (e) {
      _initialized = false;
      rethrow;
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
      final dataFile = _getDataFile(hash);
      final indexFile = _getIndexFile(key);

      await dataFile.writeAsString(value);
      await indexFile.writeAsString(
        JsonEncoder.withIndent('  ').convert(indexItem.toJson()),
      );

      await _cleanExpired();
    } catch (e) {
      rethrow;
    }
  }

  @override
  Future<String?> get(String key) async {
    await _ensureInitialized();

    final indexFile = _getIndexFile(key);
    if (!await indexFile.exists()) {
      return null;
    }

    try {
      final indexContent = await indexFile.readAsString();
      final indexItem = CacheIndexItem.fromJson(
        jsonDecode(indexContent) as Map<String, dynamic>,
      );

      if (indexItem.isExpired) {
        await delete(key);
        return null;
      }

      final hash = _getHash(key);
      final dataFile = _getDataFile(hash);

      if (!await dataFile.exists()) {
        await delete(key);
        return null;
      }

      return await dataFile.readAsString();
    } catch (e) {
      await delete(key);
      return null;
    }
  }

  @override
  Future<void> delete(String key) async {
    await _ensureInitialized();

    try {
      final indexFile = _getIndexFile(key);
      String? group;

      if (await indexFile.exists()) {
        try {
          final content = await indexFile.readAsString();
          final indexItem = CacheIndexItem.fromJson(
            jsonDecode(content) as Map<String, dynamic>,
          );
          group = indexItem.group;
        } catch (e) {}
        await indexFile.delete();
      }

      final hash = _getHash(key);
      final dataFile = _getDataFile(hash);
      if (await dataFile.exists()) {
        await dataFile.delete();
      }

      _onDelete?.call(key, group);
    } catch (e) {}
  }

  @override
  Future<bool> has(String key) async {
    await _ensureInitialized();

    final indexFile = _getIndexFile(key);
    if (!await indexFile.exists()) {
      return false;
    }

    try {
      final content = await indexFile.readAsString();
      final indexItem = CacheIndexItem.fromJson(
        jsonDecode(content) as Map<String, dynamic>,
      );

      if (indexItem.isExpired) {
        await delete(key);
        return false;
      }

      final hash = _getHash(key);
      final dataFile = _getDataFile(hash);
      return dataFile.exists();
    } catch (e) {
      return false;
    }
  }

  @override
  Future<void> clear() async {
    await _ensureInitialized();

    try {
      await for (final entity in _indexDir!.list()) {
        if (entity is File && entity.path.endsWith('.json')) {
          try {
            final content = await entity.readAsString();
            final indexItem = CacheIndexItem.fromJson(
              jsonDecode(content) as Map<String, dynamic>,
            );
            _onDelete?.call(indexItem.key, indexItem.group);
          } catch (e) {}
        }
      }

      await for (final entity in _cacheDir!.list()) {
        if (entity is File) {
          await entity.delete();
        }
      }

      await for (final entity in _indexDir!.list()) {
        if (entity is File) {
          await entity.delete();
        }
      }
    } catch (e) {}
  }

  @override
  Future<List<String>> getKeys() async {
    await _ensureInitialized();
    await _cleanExpired();

    final keys = <String>[];

    await for (final entity in _indexDir!.list()) {
      if (entity is File && entity.path.endsWith('.json')) {
        try {
          final content = await entity.readAsString();
          final indexItem = CacheIndexItem.fromJson(
            jsonDecode(content) as Map<String, dynamic>,
          );
          if (!indexItem.isExpired) {
            keys.add(indexItem.key);
          }
        } catch (e) {}
      }
    }

    return keys;
  }

  @override
  Future<int> getTotalSize() async {
    await _ensureInitialized();
    await _cleanExpired();
    int totalSize = 0;

    await for (final entity in _indexDir!.list()) {
      if (entity is File && entity.path.endsWith('.json')) {
        try {
          final content = await entity.readAsString();
          final indexItem = CacheIndexItem.fromJson(
            jsonDecode(content) as Map<String, dynamic>,
          );
          if (!indexItem.isExpired) {
            totalSize += indexItem.size;
          }
        } catch (e) {}
      }
    }

    return totalSize;
  }

  @override
  Future<List<CacheIndexItem>> getAllIndexItems() async {
    await _ensureInitialized();
    await _cleanExpired();

    if (_indexDir == null) return [];

    final items = <CacheIndexItem>[];

    await for (final entity in _indexDir!.list()) {
      if (entity is File && entity.path.endsWith('.json')) {
        try {
          final content = await entity.readAsString();
          final indexItem = CacheIndexItem.fromJson(
            jsonDecode(content) as Map<String, dynamic>,
          );
          if (!indexItem.isExpired) {
            items.add(indexItem);
          }
        } catch (e) {}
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

  @override
  Future<void> dispose() async {
    _cacheDir = null;
    _indexDir = null;
    _initialized = false;
    _lastCleanTime = null;
  }
}
