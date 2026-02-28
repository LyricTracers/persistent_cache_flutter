import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:hive_flutter/hive_flutter.dart';

typedef CacheEncoder<T> = dynamic Function(T value);
typedef CacheDecoder<T> = T Function(dynamic json);
typedef CacheDeleteCallback = void Function(String key, String? group);

bool _hiveInitialized = false;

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
  Box<dynamic>? _cacheBox;
  Box<dynamic>? _indexBox;
  final CacheEncoder<T>? _encoder;
  final CacheDecoder<T>? _decoder;
  CacheDeleteCallback? _onDelete;
  bool _initialized = false;

  PersistentCache({
    required String cacheName,
    CacheEncoder<T>? encoder,
    CacheDecoder<T>? decoder,
    CacheDeleteCallback? onDelete,
  })  : _cacheName = cacheName,
        _encoder = encoder,
        _decoder = decoder,
        _onDelete = onDelete;

  void setOnDeleteCallback(CacheDeleteCallback? callback) {
    _onDelete = callback;
  }

  Future<void> init() async {
    if (_initialized) return;

    try {
      if (!_hiveInitialized) {
        await Hive.initFlutter();
        _hiveInitialized = true;
      }
      _cacheBox = await Hive.openBox('${_cacheName}_cache');
      _indexBox = await Hive.openBox('${_cacheName}_index');
      await _cleanExpired();
      _initialized = true;
    } catch (e) {
      _initialized = false;
      rethrow;
    }
  }

  String _getHash(String key) {
    return sha256.convert(utf8.encode(key)).toString();
  }

  Future<void> _cleanExpired() async {
    if (_indexBox == null) return;

    final keysToDelete = <String>[];

    for (final key in _indexBox!.keys) {
      final indexData = _indexBox!.get(key);
      if (indexData == null) continue;

      final indexItem = _CacheIndexItem.fromJson(
        Map<String, dynamic>.from(indexData as Map),
      );
      if (indexItem.isExpired) {
        keysToDelete.add(key as String);
      }
    }

    for (final key in keysToDelete) {
      await _deleteCacheFile(key);
    }
  }

  Future<void> _deleteCacheFile(String key) async {
    if (_cacheBox == null || _indexBox == null) return;

    try {
      final indexData = _indexBox!.get(key);
      final group = indexData != null
          ? _CacheIndexItem.fromJson(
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

  Future<void> add(
    String key,
    T value, {
    Duration? duration,
    bool permanent = false,
    String? group,
  }) async {
    await _ensureInitialized();

    final expireTime = duration != null
        ? DateTime.now().add(duration)
        : DateTime.now().add(const Duration(days: 365));

    final valueToEncode = _encoder != null ? _encoder!(value) : value;
    final valueJson = jsonEncode(valueToEncode);
    final size = valueJson.length;
    final createTime = DateTime.now();

    final indexItem = _CacheIndexItem(
      key: key,
      expireTime: expireTime,
      createTime: createTime,
      size: size,
      permanent: permanent,
      group: group,
    );

    try {
      final hash = _getHash(key);
      await _cacheBox!.put(hash, valueJson);
      await _indexBox!.put(key, indexItem.toJson());
      await _cleanExpired();
    } catch (e) {
      rethrow;
    }
  }

  Future<void> delete(String key) async {
    await _ensureInitialized();
    await _deleteCacheFile(key);
  }

  Future<T?> get(String key) async {
    await _ensureInitialized();

    final indexData = _indexBox!.get(key);
    if (indexData == null) {
      return null;
    }

    final indexItem = _CacheIndexItem.fromJson(
      Map<String, dynamic>.from(indexData as Map),
    );
    if (indexItem.isExpired) {
      await delete(key);
      return null;
    }

    try {
      final hash = _getHash(key);
      final content = _cacheBox!.get(hash) as String?;
      if (content == null) {
        await delete(key);
        return null;
      }

      final decoded = jsonDecode(content);
      return _decoder != null ? _decoder!(decoded) : decoded as T;
    } catch (e) {
      await delete(key);
      return null;
    }
  }

  Future<bool> has(String key) async {
    await _ensureInitialized();

    final indexData = _indexBox!.get(key);
    if (indexData == null) {
      return false;
    }

    final indexItem = _CacheIndexItem.fromJson(
      Map<String, dynamic>.from(indexData as Map),
    );
    if (indexItem.isExpired) {
      await delete(key);
      return false;
    }

    final hash = _getHash(key);
    return _cacheBox!.containsKey(hash);
  }

  Future<void> clear() async {
    await _ensureInitialized();

    try {
      for (final key in _indexBox!.keys) {
        final indexData = _indexBox!.get(key);
        final group = indexData != null
            ? _CacheIndexItem.fromJson(
                Map<String, dynamic>.from(indexData as Map),
              ).group
            : null;
        _onDelete?.call(key as String, group);
      }
      await _cacheBox!.clear();
      await _indexBox!.clear();
    } catch (e) {}
  }

  Future<List<String>> getKeys() async {
    await _ensureInitialized();
    await _cleanExpired();
    return _indexBox!.keys.cast<String>().toList();
  }

  Future<Map<String, T>> getAll() async {
    await _ensureInitialized();
    await _cleanExpired();
    final result = <String, T>{};

    final keys = _indexBox!.keys.toList();
    for (final key in keys) {
      final value = await get(key as String);
      if (value != null) {
        result[key] = value;
      }
    }

    return result;
  }

  int get size {
    if (_indexBox == null) return 0;
    return _indexBox!.length;
  }

  List<String> getAllKeys() {
    if (_indexBox == null) return [];
    return _indexBox!.keys.cast<String>().toList();
  }

  Future<int> getTotalSize() async {
    await _ensureInitialized();
    await _cleanExpired();
    int totalSize = 0;

    for (final key in _indexBox!.keys) {
      final indexData = _indexBox!.get(key);
      if (indexData != null) {
        final map = Map<String, dynamic>.from(indexData as Map);
        totalSize += map['size'] as int? ?? 0;
      }
    }

    return totalSize;
  }

  List<_CacheIndexItem> getAllIndexItems() {
    if (_indexBox == null) return [];

    final items = <_CacheIndexItem>[];

    for (final key in _indexBox!.keys) {
      final indexData = _indexBox!.get(key);
      if (indexData != null) {
        items.add(_CacheIndexItem.fromJson(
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

  Future<void> dispose() async {
    try {
      await _cacheBox?.close();
      await _indexBox?.close();
    } catch (e) {}
    _cacheBox = null;
    _indexBox = null;
    _initialized = false;
  }
}
