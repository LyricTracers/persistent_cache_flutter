import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

enum CacheStorageBackend { hive, file }

abstract class CacheStorageBackendInterface {
  Future<void> init();
  Future<void> add(String key, String value,
      {Duration? duration, bool permanent = false, String? group});
  Future<String?> get(String key);
  Future<void> delete(String key);
  Future<void> clear();
  Future<bool> has(String key);
  Future<List<String>> getKeys();
  Future<int> getTotalSize();
  Future<List<CacheIndexItem>> getAllIndexItems();
  Future<void> dispose();

  void setOnDeleteCallback(CacheDeleteCallback? callback);
}

class CacheIndexItem {
  final String key;
  final DateTime expireTime;
  final DateTime createTime;
  final int size;
  final bool permanent;
  final String? group;

  CacheIndexItem({
    required this.key,
    required this.expireTime,
    required this.createTime,
    required this.size,
    this.permanent = false,
    this.group,
  });

  bool get isExpired => permanent ? false : DateTime.now().isAfter(expireTime);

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

  factory CacheIndexItem.fromJson(Map<String, dynamic> json) {
    return CacheIndexItem(
      key: json['key'] as String,
      expireTime: DateTime.parse(json['expireTime'] as String),
      createTime: DateTime.parse(json['createTime'] as String),
      size: json['size'] as int,
      permanent: json['permanent'] as bool? ?? false,
      group: json['group'] as String?,
    );
  }
}

typedef CacheDeleteCallback = void Function(String key, String? group);

Future<Directory> getAppBaseDir() async {
  if (Platform.isAndroid) {
    final dirs = await getExternalCacheDirectories();
    return dirs!.first;
  }
  return getApplicationSupportDirectory();
}
