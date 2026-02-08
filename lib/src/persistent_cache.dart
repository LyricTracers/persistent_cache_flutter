import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart';
import 'package:crypto/crypto.dart';

typedef CacheEncoder<T> = dynamic Function(T value);
typedef CacheDecoder<T> = T Function(dynamic json);

class CacheEntry<T> {
  final T value;
  final DateTime expireTime;
  final DateTime createTime;
  final int size;
  final bool permanent;

  CacheEntry({
    required this.value,
    required this.expireTime,
    required this.size,
    this.permanent = false,
  }) : createTime = DateTime.now();

  bool get isExpired => permanent ? false : DateTime.now().isAfter(expireTime);

  Map<String, dynamic> toJson() {
    return {
      'expireTime': expireTime.toIso8601String(),
      'createTime': createTime.toIso8601String(),
      'size': size,
      'permanent': permanent,
    };
  }

  factory CacheEntry.fromJson(Map<String, dynamic> json) {
    return CacheEntry(
      value: null as T,
      expireTime: DateTime.parse(json['expireTime'] as String),
      size: json['size'] as int,
      permanent: json['permanent'] as bool? ?? false,
    );
  }
}

class _CacheIndexItem {
  final String key;
  final DateTime expireTime;
  final DateTime createTime;
  final int size;
  final bool permanent;
  final String? group;

  _CacheIndexItem({
    required this.key,
    required this.expireTime,
    required this.createTime,
    required this.size,
    this.permanent = false,
    this.group,
  });

  Map<String, dynamic> toJson() {
    return {
      'key': key,
      'expireTime': expireTime.toIso8601String(),
      'createTime': createTime.toIso8601String(),
      'size': size,
      'permanent': permanent,
      'group': group,
    };
  }

  factory _CacheIndexItem.fromJson(Map<String, dynamic> json) {
    return _CacheIndexItem(
      key: json['key'] as String,
      expireTime: DateTime.parse(json['expireTime'] as String),
      createTime: DateTime.parse(json['createTime'] as String),
      size: json['size'] as int,
      permanent: json['permanent'] as bool? ?? false,
      group: json['group'] as String?,
    );
  }

  bool get isExpired => permanent ? false : DateTime.now().isAfter(expireTime);
}

class PersistentCache<T> {
  final String _cacheName;
  final Directory _cacheDir;
  final Map<String, _CacheIndexItem> _index = {};
  final List<_CacheIndexItem> _sortedByExpire = [];
  final CacheEncoder<T>? _encoder;
  final CacheDecoder<T>? _decoder;
  bool _initialized = false;

  PersistentCache({
    required String cacheName,
    Directory? cacheDir,
    CacheEncoder<T>? encoder,
    CacheDecoder<T>? decoder,
  })  : _cacheName = cacheName,
        _cacheDir = cacheDir ?? Directory.systemTemp,
        _encoder = encoder,
        _decoder = decoder;

  Future<void> init() async {
    if (_initialized) return;

    try {
      await _cacheDir.create(recursive: true);
      await _loadIndex();
      _sortByExpire();
      await _cleanExpired();
      _initialized = true;
    } catch (e) {
      _initialized = true;
    }
  }

  String _getCacheDirPath() {
    return join(_cacheDir.path, _cacheName);
  }

  String _getIndexPath() {
    return join(_getCacheDirPath(), 'index.json');
  }

  String _getDataFilePath(String key) {
    final hash = sha256.convert(utf8.encode(key)).toString();
    return join(_getCacheDirPath(), '$hash.dat');
  }

  Future<void> _loadIndex() async {
    final indexFile = File(_getIndexPath());
    if (!await indexFile.exists()) {
      return;
    }

    try {
      final content = await indexFile.readAsString();
      if (content.isEmpty) return;

      final json = jsonDecode(content) as List<dynamic>;
      for (final item in json) {
        final indexItem =
            _CacheIndexItem.fromJson(item as Map<String, dynamic>);
        _index[indexItem.key] = indexItem;
        _sortedByExpire.add(indexItem);
      }
    } catch (e) {
      _index.clear();
      _sortedByExpire.clear();
    }
  }

  Future<void> _saveIndex() async {
    try {
      final indexFile = File(_getIndexPath());
      final jsonList = _sortedByExpire.map((item) => item.toJson()).toList();
      final jsonString = jsonEncode(jsonList);
      await indexFile.writeAsString(jsonString);
    } catch (e) {}
  }

  void _sortByExpire() {
    _sortedByExpire.sort((a, b) {
      if (a.permanent && !b.permanent) return 1;
      if (!a.permanent && b.permanent) return -1;
      if (a.permanent && b.permanent) return 0;
      return a.expireTime.compareTo(b.expireTime);
    });
  }

  Future<void> _cleanExpired() async {
    final now = DateTime.now();
    final expiredKeys = <String>[];

    for (int i = 0; i < _sortedByExpire.length; i++) {
      final item = _sortedByExpire[i];
      if (!item.permanent && now.isAfter(item.expireTime)) {
        expiredKeys.add(item.key);
      } else {
        break;
      }
    }

    for (final key in expiredKeys) {
      await _deleteCacheFile(key);
      final indexItem = _index.remove(key);
      if (indexItem != null) {
        _sortedByExpire.remove(indexItem);
      }
    }

    if (expiredKeys.isNotEmpty) {
      await _saveIndex();
    }
  }

  Future<void> _deleteCacheFile(String key) async {
    try {
      final dataFile = File(_getDataFilePath(key));
      if (await dataFile.exists()) {
        await dataFile.delete();
      }
    } catch (e) {}
  }

  Future<void> add(
    String key,
    T value, {
    Duration? duration,
    bool permanent = false,
    String? group,
    void Function(T value, String key)? onExpire,
  }) async {
    final expireTime = duration != null
        ? DateTime.now().add(duration)
        : DateTime.now().add(const Duration(days: 365));

    final valueToEncode = _encoder != null ? _encoder!(value) : value;
    final valueJson = jsonEncode(valueToEncode);
    final size = valueJson.length;

    final entry = CacheEntry<T>(
      value: value,
      expireTime: expireTime,
      size: size,
      permanent: permanent,
    );

    final indexItem = _CacheIndexItem(
      key: key,
      expireTime: expireTime,
      createTime: entry.createTime,
      size: size,
      permanent: permanent,
      group: group,
    );

    try {
      final cacheDirPath = _getCacheDirPath();
      final cacheDir = Directory(cacheDirPath);
      if (!await cacheDir.exists()) {
        await cacheDir.create(recursive: true);
      }

      final dataFile = File(_getDataFilePath(key));
      await dataFile.writeAsString(valueJson);

      final existingIndex = _index[key];
      if (existingIndex != null) {
        _sortedByExpire.remove(existingIndex);
      }

      _index[key] = indexItem;
      _sortedByExpire.add(indexItem);
      _sortByExpire();
      await _cleanExpired();
      await _saveIndex();
    } catch (e) {
      rethrow;
    }
  }

  Future<void> delete(String key) async {
    await _deleteCacheFile(key);
    final indexItem = _index.remove(key);
    if (indexItem != null) {
      _sortedByExpire.remove(indexItem);
    }
    await _saveIndex();
  }

  Future<T?> get(String key) async {
    final indexItem = _index[key];
    if (indexItem == null) {
      return null;
    }

    if (indexItem.isExpired) {
      await delete(key);
      return null;
    }

    try {
      final dataFile = File(_getDataFilePath(key));
      if (!await dataFile.exists()) {
        await delete(key);
        return null;
      }

      final content = await dataFile.readAsString();
      final decoded = jsonDecode(content);
      return _decoder != null ? _decoder!(decoded) : decoded as T;
    } catch (e) {
      await delete(key);
      return null;
    }
  }

  Future<bool> has(String key) async {
    final indexItem = _index[key];
    if (indexItem == null) {
      return false;
    }

    if (indexItem.isExpired) {
      await delete(key);
      return false;
    }

    final dataFile = File(_getDataFilePath(key));
    return await dataFile.exists();
  }

  Future<void> clear() async {
    try {
      final cacheDir = Directory(_getCacheDirPath());
      if (await cacheDir.exists()) {
        await cacheDir.delete(recursive: true);
      }
      await cacheDir.create(recursive: true);
    } catch (e) {}
    _index.clear();
    _sortedByExpire.clear();
  }

  Future<List<String>> getKeys() async {
    await _cleanExpired();
    return _index.keys.toList();
  }

  Future<Map<String, T>> getAll() async {
    await _cleanExpired();
    final result = <String, T>{};

    for (final key in _index.keys) {
      final value = await get(key);
      if (value != null) {
        result[key] = value;
      }
    }

    return result;
  }

  int get size => _index.length;

  Future<int> getTotalSize() async {
    await _cleanExpired();
    return _sortedByExpire.fold<int>(0, (sum, item) => sum + item.size);
  }

  List<_CacheIndexItem> getAllIndexItems() {
    return List.from(_sortedByExpire);
  }

  List<String> getAllKeys() {
    return _index.keys.toList();
  }

  Future<void> dispose() async {
    await clear();
    try {
      final cacheDir = Directory(_getCacheDirPath());
      if (await cacheDir.exists()) {
        await cacheDir.delete(recursive: true);
      }
    } catch (e) {}
  }
}
