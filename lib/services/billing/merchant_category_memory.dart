import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 商家 → 分类 的本地记忆。
///
/// 用户手动给某个商家的交易改过分类后，后续同一商家的自动记账优先沿用这个
/// 分类。保存在本机 SharedPreferences（按账本），并通过自定义实体
/// `merchant_category_memory` 走云同步；不影响数据库结构。
class MerchantCategoryMemory {
  static const String _prefsKey = 'merchant_category_memory_v1';
  static final RegExp _cleanup = RegExp(r'[\s\p{P}\p{S}]+', unicode: true);
  static const Set<String> _neutralNames = {
    '其他',
    '其它',
    '杂项',
    'other',
    'others',
    'misc',
    'miscellaneous',
  };

  /// 归一化商家名：去空白/标点/符号、转小写。
  static String normalize(String? raw) {
    if (raw == null) return '';
    return raw.trim().toLowerCase().replaceAll(_cleanup, '');
  }

  static bool isNeutralName(String? name) {
    final key = normalize(name);
    if (key.isEmpty) return true;
    if (key.contains('其他') || key.contains('其它') || key.contains('杂项')) {
      return true;
    }
    return _neutralNames.contains(key);
  }

  /// 判断两个已归一化的商家名是否可视为同一商家（用于历史记录兜底）。
  static bool keysMatch(String a, String b) {
    if (a == b) return true;
    final shorter = a.length <= b.length ? a : b;
    final longer = a.length <= b.length ? b : a;
    if (shorter.length < 2 || !longer.contains(shorter)) return false;
    final asciiOnly = RegExp(r'^[a-z0-9]+$');
    if (asciiOnly.hasMatch(shorter) && asciiOnly.hasMatch(longer)) {
      return shorter.length >= 3;
    }
    return true;
  }

  static Future<Map<String, dynamic>> _load(SharedPreferences prefs) async {
    final raw = prefs.getString(_prefsKey);
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  /// 记住用户手动为 [note] 选择的分类。若选中的是「其他/杂项」等中性
  /// 分类，则清除旧记忆，避免以后继续套用错误分类。
  ///
  /// 返回 true 表示本地记忆确实发生了写入/清除（用于登记云同步变更）。
  static Future<bool> remember({
    required int ledgerId,
    required String? note,
    required int? categoryId,
    required String? categoryName,
  }) async {
    final key = normalize(note);
    if (key.isEmpty || categoryId == null || categoryId <= 0) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final data = await _load(prefs);
      final ledgerKey = ledgerId.toString();
      final ledgerMap = <String, dynamic>{};
      final existing = data[ledgerKey];
      if (existing is Map) {
        for (final entry in existing.entries) {
          ledgerMap[entry.key.toString()] = entry.value;
        }
      }
      if (isNeutralName(categoryName)) {
        ledgerMap.remove(key);
      } else {
        ledgerMap[key] = {
          'id': categoryId,
          'name': categoryName ?? '',
          'ts': DateTime.now().millisecondsSinceEpoch,
        };
      }
      data[ledgerKey] = ledgerMap;
      await prefs.setString(_prefsKey, jsonEncode(data));
      return true;
    } catch (_) {
      // 记忆失败不能影响记账落库。
      return false;
    }
  }

  /// 查找该账本下用户手动设定过的商家分类 ID。
  static Future<int?> lookup({
    required int ledgerId,
    required String? note,
  }) async {
    final key = normalize(note);
    if (key.isEmpty) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final data = await _load(prefs);
      final raw = data[ledgerId.toString()];
      if (raw is! Map) return null;
      final exact = raw[key];
      if (exact is Map && exact['id'] is num) {
        return (exact['id'] as num).toInt();
      }

      int? bestId;
      var bestLength = -1;
      var ambiguous = false;
      for (final entry in raw.entries) {
        final storedKey = entry.key.toString();
        if (storedKey.isEmpty || !keysMatch(storedKey, key)) continue;
        final value = entry.value;
        if (value is! Map || value['id'] is! num) continue;
        final id = (value['id'] as num).toInt();
        if (storedKey.length > bestLength) {
          bestLength = storedKey.length;
          bestId = id;
          ambiguous = false;
        } else if (storedKey.length == bestLength && id != bestId) {
          ambiguous = true;
        }
      }
      return ambiguous ? null : bestId;
    } catch (_) {
      return null;
    }
  }
}