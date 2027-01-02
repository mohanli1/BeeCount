import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/db.dart' show Category;
import '../data/repositories/category_repository.dart';
import '../utils/app_localizations_resolver.dart';
import 'system/logger_service.dart';

/// 图标包：批量导入 / 导出分类图标（只替换图标，不改分类树与账本数据）。
///
/// 包格式（zip）：
/// ```
/// manifest.json
/// icons/xxx.png
/// ```
/// manifest.json：
/// ```json
/// {
///   "format": "beecount-icon-pack",
///   "version": 1,
///   "name": "我的图标包",
///   "icons": [
///     {"kind": "expense", "name": "餐饮", "parent": null, "file": "icons/food.png"},
///     {"kind": "expense", "name": "早餐", "parent": "餐饮", "file": "icons/breakfast.png"}
///   ]
/// }
/// ```
/// 匹配规则：一级分类按 `kind + name`，二级分类按 `kind + parent + name`；
/// 忽略首尾空白与英文大小写。匹配不到的分类留在 skipped 里由 UI 展示。
class IconPackService {
  static const String _tag = 'IconPackService';

  static const String manifestName = 'manifest.json';
  static const String formatId = 'beecount-icon-pack';
  static const int formatVersion = 1;

  /// 图标包上限：防止异常压缩包造成内存/存储问题。
  static const int maxArchiveBytes = 50 * 1024 * 1024;
  static const int maxManifestBytes = 256 * 1024;
  static const int maxIconCount = 500;
  static const int maxIconBytes = 5 * 1024 * 1024;
  static const int maxTotalIconBytes = 40 * 1024 * 1024;

  static const List<String> allowedIconExtensions = [
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
  ];

  /// 上次导入的撤销快照（只保留最近一次导入）。
  static const String lastImportPrefsKey = 'iconPackLastImportV1';

  static const Set<String> _validKinds = {'expense', 'income', 'transfer'};

  /// 解析图标包并生成预览：只读不写数据库。
  ///
  /// 匹配到的图标会解到 [tempDir] 下供预览、导入使用；调用方负责清理该目录
  /// （[applyPackage] 成功后也会尽力清理）。
  static Future<IconPackPreview> parsePackage({
    required String zipPath,
    required List<Category> categories,
    required Directory tempDir,
  }) async {
    final file = File(zipPath);
    if (!file.existsSync()) {
      throw IconPackException(
          resolveAppLocalizations(null).iconPackFileMissing);
    }
    final size = await file.length();
    if (size > maxArchiveBytes) {
      throw IconPackException(resolveAppLocalizations(null).iconPackTooLarge);
    }

    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(await file.readAsBytes());
    } catch (e) {
      logger.warning(_tag, 'decode zip failed: $e');
      throw IconPackException(
          resolveAppLocalizations(null).iconPackInvalidFile);
    }

    final manifest = archive.findFile(manifestName);
    if (manifest == null || !manifest.isFile) {
      throw IconPackException(
          resolveAppLocalizations(null).iconPackMissingManifest);
    }
    final manifestBytes = _contentBytes(manifest);
    if (manifestBytes == null || manifestBytes.length > maxManifestBytes) {
      throw IconPackException(
          resolveAppLocalizations(null).iconPackInvalidFile);
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(manifestBytes));
    } catch (e) {
      logger.warning(_tag, 'decode manifest failed: $e');
      throw IconPackException(
          resolveAppLocalizations(null).iconPackInvalidFile);
    }
    if (decoded is! Map) {
      throw IconPackException(
          resolveAppLocalizations(null).iconPackInvalidFile);
    }
    final meta = Map<String, dynamic>.from(decoded);
    if (meta['format'] != formatId) {
      throw IconPackException(
          resolveAppLocalizations(null).iconPackInvalidFile);
    }
    final version = meta['version'];
    if (version is! int || version < 1 || version > formatVersion) {
      throw IconPackException(
          resolveAppLocalizations(null).iconPackUnsupportedVersion);
    }
    final rawIcons = meta['icons'];
    if (rawIcons is! List || rawIcons.isEmpty) {
      throw IconPackException(
          resolveAppLocalizations(null).iconPackNoIcons);
    }
    if (rawIcons.length > maxIconCount) {
      throw IconPackException(resolveAppLocalizations(null).iconPackTooLarge);
    }

    final packName = (meta['name'] ?? '').toString().trim();

    // 分类索引：一级 kind|name；二级 kind|parentName|name。
    final byId = {for (final c in categories) c.id: c};
    final level1 = <String, Category>{};
    final level2 = <String, Category>{};
    for (final c in categories) {
      final name = _norm(c.name);
      if (c.level == 2 && c.parentId != null && byId.containsKey(c.parentId)) {
        final parent = _norm(byId[c.parentId]!.name);
        level2['${c.kind}|$parent|$name'] = c;
      } else {
        level1['${c.kind}|$name'] = c;
      }
    }

    if (!tempDir.existsSync()) {
      await tempDir.create(recursive: true);
    }

    final items = <IconPackPreviewItem>[];
    final skipped = <IconPackSkipped>[];
    final seenCategoryIds = <int>{};
    var totalBytes = 0;
    var tempIndex = 0;

    for (final raw in rawIcons) {
      if (raw is! Map) continue;
      final m = Map<String, dynamic>.from(raw);
      final kind = (m['kind'] ?? 'expense').toString().trim().toLowerCase();
      final name = (m['name'] ?? '').toString().trim();
      final parentRaw = (m['parent'] ?? m['parent_name'])?.toString().trim();
      final parent =
          (parentRaw == null || parentRaw.isEmpty) ? null : parentRaw;
      final rawFile = (m['file'] ?? '').toString().trim();
      final fileInZip = _normalizeEntryName(rawFile);

      void skip(IconPackSkipReason reason) => skipped.add(IconPackSkipped(
          kind: kind, name: name, parent: parent, file: rawFile, reason: reason));

      if (name.isEmpty || fileInZip == null) {
        skip(fileInZip == null && rawFile.isNotEmpty
            ? IconPackSkipReason.unsafePath
            : IconPackSkipReason.categoryNotFound);
        continue;
      }
      if (!_validKinds.contains(kind)) {
        skip(IconPackSkipReason.categoryNotFound);
        continue;
      }

      final category = parent == null
          ? level1['$kind|${_norm(name)}']
          : level2['$kind|${_norm(parent)}|${_norm(name)}'];
      if (category == null) {
        skip(IconPackSkipReason.categoryNotFound);
        continue;
      }
      if (!seenCategoryIds.add(category.id)) {
        skip(IconPackSkipReason.duplicateCategory);
        continue;
      }

      final entry = archive.findFile(fileInZip);
      final bytes = entry == null || !entry.isFile ? null : _contentBytes(entry);
      if (bytes == null) {
        skip(IconPackSkipReason.fileMissing);
        continue;
      }
      final ext = p.posix.extension(fileInZip).toLowerCase();
      if (!allowedIconExtensions.contains(ext)) {
        skip(IconPackSkipReason.unsupportedFormat);
        continue;
      }
      if (bytes.length > maxIconBytes) {
        skip(IconPackSkipReason.fileTooLarge);
        continue;
      }
      totalBytes += bytes.length;
      if (totalBytes > maxTotalIconBytes) {
        throw IconPackException(resolveAppLocalizations(null).iconPackTooLarge);
      }

      final tempFile = File(p.join(tempDir.path, 'item_${tempIndex++}$ext'));
      await tempFile.writeAsBytes(bytes, flush: true);
      items.add(IconPackPreviewItem(
        categoryId: category.id,
        kind: category.kind,
        name: category.name,
        parent: parent == null ? null : byId[category.parentId]?.name,
        file: rawFile,
        tempFilePath: tempFile.path,
      ));
    }

    logger.info(_tag,
        'parsed pack="$packName" matched=${items.length} skipped=${skipped.length}');
    return IconPackPreview(
      packName: packName,
      items: items,
      skipped: skipped,
      tempDirPath: tempDir.path,
    );
  }

  /// 导入前先写入可撤销快照，再逐项保存图标并更新分类图标字段。
  ///
  /// [saveIcon] 默认由调用方传入 `CustomIconService().saveCustomIcon`，
  /// 返回 `custom_icons/xxx.png` 相对路径；测试可注入替身。
  static Future<IconPackApplyResult> applyPackage({
    required IconPackPreview preview,
    required CategoryRepository repository,
    required IconPackIconSaver saveIcon,
    SharedPreferences? prefs,
  }) async {
    final prefsInstance = prefs ?? await SharedPreferences.getInstance();
    final categories = await repository.getAllCategories();
    final byId = {for (final c in categories) c.id: c};

    // 1. 快照：先落盘，保证任何中途失败都能撤销回导入前状态。
    final before = <Map<String, dynamic>>[];
    for (final item in preview.items) {
      final c = byId[item.categoryId];
      if (c == null) continue;
      before.add({
        'id': c.id,
        'iconType': c.iconType,
        'icon': c.icon,
        'customIconPath': c.customIconPath,
        'communityIconId': c.communityIconId,
      });
    }
    await prefsInstance.setString(
        lastImportPrefsKey,
        jsonEncode({
          'created_at': DateTime.now().toIso8601String(),
          'items': before,
          'created_icons': <String>[],
        }));

    // 2. 逐个保存图标并更新分类。
    final created = <String>[];
    final failed = <String>[];
    var applied = 0;
    for (final item in preview.items) {
      final c = byId[item.categoryId];
      if (c == null) {
        failed.add(item.name);
        continue;
      }
      try {
        final relativePath =
            await saveIcon(File(item.tempFilePath), item.categoryId);
        created.add(relativePath);
        await repository.updateCategoryIcon(
          item.categoryId,
          iconType: 'custom',
          icon: c.icon,
          customIconPath: relativePath,
          communityIconId: null,
        );
        applied++;
      } catch (e, st) {
        logger.error(_tag, 'apply icon failed: ${item.kind}/${item.name}', e, st);
        failed.add(item.name);
      }
    }

    // 3. 补记本次创建的图标文件，撤销时一并清理。
    await prefsInstance.setString(
        lastImportPrefsKey,
        jsonEncode({
          'created_at': DateTime.now().toIso8601String(),
          'items': before,
          'created_icons': created,
        }));

    await _cleanupDir(preview.tempDirPath);
    logger.info(_tag, 'applied=$applied failed=${failed.length}');
    return IconPackApplyResult(applied: applied, failed: failed);
  }

  /// 最近一次导入的快照信息；没有可撤销记录时返回 null。
  static Future<IconPackLastImport?> lastImport({
    SharedPreferences? prefs,
  }) async {
    final prefsInstance = prefs ?? await SharedPreferences.getInstance();
    final raw = prefsInstance.getString(lastImportPrefsKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! Map) return null;
      final items = data['items'];
      if (items is! List || items.isEmpty) return null;
      final createdAt = DateTime.tryParse((data['created_at'] ?? '').toString());
      return IconPackLastImport(count: items.length, createdAt: createdAt);
    } catch (_) {
      return null;
    }
  }

  /// 撤销最近一次导入：恢复分类图标字段并删除本次导入生成的图标文件。
  ///
  /// 返回恢复的分类数量；没有快照时返回 0。
  static Future<int> undoLastImport({
    required CategoryRepository repository,
    SharedPreferences? prefs,
    Future<void> Function(String relativePath)? deleteIcon,
  }) async {
    final prefsInstance = prefs ?? await SharedPreferences.getInstance();
    final raw = prefsInstance.getString(lastImportPrefsKey);
    if (raw == null || raw.isEmpty) return 0;

    final Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return 0;
      data = Map<String, dynamic>.from(decoded);
    } catch (_) {
      await prefsInstance.remove(lastImportPrefsKey);
      return 0;
    }

    final items = data['items'];
    if (items is! List) {
      await prefsInstance.remove(lastImportPrefsKey);
      return 0;
    }

    var restored = 0;
    for (final rawItem in items) {
      if (rawItem is! Map) continue;
      final item = Map<String, dynamic>.from(rawItem);
      final id = item['id'];
      if (id is! int) continue;
      try {
        await repository.updateCategoryIcon(
          id,
          iconType: (item['iconType'] ?? 'material').toString(),
          icon: item['icon'] as String?,
          customIconPath: item['customIconPath'] as String?,
          communityIconId: item['communityIconId'] as String?,
        );
        restored++;
      } catch (e, st) {
        logger.error(_tag, 'restore icon failed: id=$id', e, st);
      }
    }

    final created = data['created_icons'];
    if (created is List && deleteIcon != null) {
      for (final path in created) {
        if (path is! String || path.isEmpty) continue;
        try {
          await deleteIcon(path);
        } catch (e) {
          logger.warning(_tag, 'delete created icon failed: $path ($e)');
        }
      }
    }

    await prefsInstance.remove(lastImportPrefsKey);
    logger.info(_tag, 'undo restored=$restored');
    return restored;
  }

  /// 导出当前自定义图标为图标包。
  ///
  /// 只导出 `iconType == custom` 且文件存在的分类；没有可导出的图标时返回
  /// `count == 0` 且不写文件。
  static Future<IconPackExportResult> exportPackage({
    required List<Category> categories,
    required String iconDirPath,
    required String outputPath,
    String? filterKind,
    String? packName,
  }) async {
    final byId = {for (final c in categories) c.id: c};
    final archive = Archive();
    final entries = <Map<String, dynamic>>[];
    var index = 0;

    for (final c in categories) {
      if (filterKind != null && c.kind != filterKind) continue;
      if (c.iconType != 'custom') continue;
      final rel = c.customIconPath;
      if (rel == null || rel.isEmpty) continue;
      final source = File(p.join(iconDirPath, p.basename(rel)));
      if (!source.existsSync()) continue;
      final ext = p.extension(rel).toLowerCase();
      if (!allowedIconExtensions.contains(ext)) continue;
      final bytes = await source.readAsBytes();
      if (bytes.length > maxIconBytes) continue;

      index++;
      final safeName = _safeFileToken(c.name);
      final archiveName =
          'icons/${index.toString().padLeft(2, '0')}_${c.kind}_$safeName$ext';
      archive.addFile(ArchiveFile(archiveName, bytes.length, bytes));
      final parentName = c.parentId != null ? byId[c.parentId]?.name : null;
      entries.add({
        'kind': c.kind,
        'name': c.name,
        'parent': parentName,
        'file': archiveName,
      });
    }

    if (entries.isEmpty) {
      return const IconPackExportResult(count: 0, outputPath: '');
    }

    final manifest = const JsonEncoder.withIndent('  ').convert({
      'format': formatId,
      'version': formatVersion,
      'name': packName ??
          'BeeCount 图标包 ${DateTime.now().toIso8601String().split('T').first}',
      'exported_at': DateTime.now().toIso8601String(),
      'icons': entries,
    });
    final manifestBytes = utf8.encode(manifest);
    archive.addFile(
        ArchiveFile(manifestName, manifestBytes.length, manifestBytes));

    final zipData = ZipEncoder().encode(archive);
    if (zipData == null) {
      throw IconPackException(
          resolveAppLocalizations(null).iconPackExportFailed);
    }
    final out = File(outputPath);
    if (!out.parent.existsSync()) {
      await out.parent.create(recursive: true);
    }
    await out.writeAsBytes(zipData, flush: true);
    logger.info(_tag, 'exported ${entries.length} icons -> $outputPath');
    return IconPackExportResult(count: entries.length, outputPath: outputPath);
  }

  static List<int>? _contentBytes(ArchiveFile file) {
    final content = file.content;
    if (content is List<int>) return content;
    if (content is List) return content.cast<int>();
    return null;
  }

  static String _norm(String value) => value.trim().toLowerCase();

  /// 规范化包内路径：拒绝绝对路径、反斜杠越界和 `..` 段，仅接受包内相对路径。
  static String? _normalizeEntryName(String raw) {
    if (raw.isEmpty) return null;
    var name = raw.replaceAll('\\', '/');
    while (name.startsWith('./')) {
      name = name.substring(2);
    }
    if (name.startsWith('/') || name.contains(':')) return null;
    final segments = name.split('/');
    if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) return null;
    return segments.join('/');
  }

  static String _safeFileToken(String name) {
    final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_').trim();
    return cleaned.isEmpty ? 'icon' : cleaned;
  }

  static Future<void> _cleanupDir(String dirPath) async {
    try {
      final dir = Directory(dirPath);
      if (dir.existsSync()) await dir.delete(recursive: true);
    } catch (e) {
      logger.warning(_tag, 'cleanup temp dir failed: $dirPath ($e)');
    }
  }
}

/// 保存图标回调：输入临时文件与分类 id，返回 `custom_icons/xxx.png` 相对路径。
typedef IconPackIconSaver = Future<String> Function(
    File sourceFile, int categoryId);

class IconPackException implements Exception {
  final String message;
  const IconPackException(this.message);

  @override
  String toString() => message;
}

enum IconPackSkipReason {
  categoryNotFound,
  fileMissing,
  fileTooLarge,
  unsupportedFormat,
  unsafePath,
  duplicateCategory,
}

class IconPackPreviewItem {
  final int categoryId;
  final String kind;
  final String name;
  final String? parent;
  final String file;
  final String tempFilePath;

  const IconPackPreviewItem({
    required this.categoryId,
    required this.kind,
    required this.name,
    required this.parent,
    required this.file,
    required this.tempFilePath,
  });
}

class IconPackSkipped {
  final String kind;
  final String name;
  final String? parent;
  final String file;
  final IconPackSkipReason reason;

  const IconPackSkipped({
    required this.kind,
    required this.name,
    required this.parent,
    required this.file,
    required this.reason,
  });
}

class IconPackPreview {
  final String packName;
  final List<IconPackPreviewItem> items;
  final List<IconPackSkipped> skipped;
  final String tempDirPath;

  const IconPackPreview({
    required this.packName,
    required this.items,
    required this.skipped,
    required this.tempDirPath,
  });

  bool get isEmpty => items.isEmpty;
}

class IconPackApplyResult {
  final int applied;
  final List<String> failed;

  const IconPackApplyResult({required this.applied, required this.failed});
}

class IconPackExportResult {
  final int count;
  final String outputPath;

  const IconPackExportResult({required this.count, required this.outputPath});
}

class IconPackLastImport {
  final int count;
  final DateTime? createdAt;

  const IconPackLastImport({required this.count, required this.createdAt});
}
