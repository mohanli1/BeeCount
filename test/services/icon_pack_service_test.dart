import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/services/icon_pack_service.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

List<int> _zip(Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return ZipEncoder().encode(archive)!;
}

Map<String, dynamic> _manifest(List<Map<String, dynamic>> icons) => {
      'format': IconPackService.formatId,
      'version': IconPackService.formatVersion,
      'name': '测试图标包',
      'icons': icons,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BeeDatabase db;
  late LocalRepository repo;
  late Directory workDir;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    await db.into(db.ledgers).insert(
        LedgersCompanion.insert(name: '图标包测试', currency: const Value('CNY')));
    repo = LocalRepository(db);
    workDir = await Directory.systemTemp.createTemp('icon_pack_test_');
  });

  tearDown(() async {
    await db.close();
    if (workDir.existsSync()) await workDir.delete(recursive: true);
  });

  Future<String> writePack(
      String fileName, Map<String, dynamic> manifest, Map<String, List<int>> icons) async {
    final files = <String, List<int>>{
      IconPackService.manifestName: utf8.encode(jsonEncode(manifest)),
      ...icons,
    };
    final file = File(p.join(workDir.path, fileName));
    await file.writeAsBytes(_zip(files), flush: true);
    return file.path;
  }

  test('导出当前自定义图标 → 预览 → 应用 → 撤销 全链路', () async {
    final food = await repo.createCategory(name: '餐饮', kind: 'expense', icon: 'Utensils');
    await repo.createSubCategory(
        parentId: food, name: '早餐', kind: 'expense', icon: 'Coffee');
    final salary = await repo.createCategory(name: '工资', kind: 'income', icon: 'Wallet');

    final iconDir = Directory(p.join(workDir.path, 'custom_icons'))..createSync();
    File(p.join(iconDir.path, 'old_food.png')).writeAsBytesSync([1, 2, 3]);
    File(p.join(iconDir.path, 'old_salary.png')).writeAsBytesSync([4, 5, 6]);
    await repo.updateCategoryIcon(food,
        iconType: 'custom', icon: 'Utensils', customIconPath: 'custom_icons/old_food.png');
    await repo.updateCategoryIcon(salary,
        iconType: 'custom', icon: 'Wallet', customIconPath: 'custom_icons/old_salary.png');

    // 1. 导出
    final zipPath = p.join(workDir.path, 'export.zip');
    final exported = await IconPackService.exportPackage(
      categories: await repo.getAllCategories(),
      iconDirPath: iconDir.path,
      outputPath: zipPath,
    );
    expect(exported.count, 2);
    expect(File(zipPath).existsSync(), isTrue);

    // 2. 解析预览：只读不写数据库
    final preview = await IconPackService.parsePackage(
      zipPath: zipPath,
      categories: await repo.getAllCategories(),
      tempDir: Directory(p.join(workDir.path, 'preview')),
    );
    expect(preview.packName, startsWith('BeeCount 图标包'));
    expect(preview.items.length, 2);
    expect(preview.skipped, isEmpty);
    expect(preview.items.map((i) => i.name).toSet(), {'餐饮', '工资'});
    final beforeApply = await repo.getAllCategories();
    expect(beforeApply.firstWhere((c) => c.id == food).customIconPath,
        'custom_icons/old_food.png');

    // 3. 应用（注入保存替身，避免依赖图片压缩插件与 path_provider）
    final created = <String>[];
    var seq = 0;
    Future<String> saver(File src, int categoryId) async {
      final rel = 'custom_icons/imported_${categoryId}_${seq++}.png';
      await src.copy(p.join(iconDir.path, p.basename(rel)));
      created.add(rel);
      return rel;
    }

    final result = await IconPackService.applyPackage(
      preview: preview,
      repository: repo,
      saveIcon: saver,
      prefs: prefs,
    );
    expect(result.applied, 2);
    expect(result.failed, isEmpty);
    expect(Directory(preview.tempDirPath).existsSync(), isFalse,
        reason: '应用完成后应清理预览临时目录');

    final applied = await repo.getAllCategories();
    final foodAfter = applied.firstWhere((c) => c.id == food);
    final salaryAfter = applied.firstWhere((c) => c.id == salary);
    expect(foodAfter.iconType, 'custom');
    expect(foodAfter.icon, 'Utensils', reason: '保留原线性图标名作为兜底字段');
    expect(foodAfter.customIconPath, isNot('custom_icons/old_food.png'));
    expect(salaryAfter.iconType, 'custom');
    expect(salaryAfter.customIconPath, isNot('custom_icons/old_salary.png'));

    final last = await IconPackService.lastImport(prefs: prefs);
    expect(last?.count, 2);

    // 4. 撤销：恢复原图标字段并清理本次生成的图标文件
    final deleted = <String>[];
    final restored = await IconPackService.undoLastImport(
      repository: repo,
      prefs: prefs,
      deleteIcon: (rel) async => deleted.add(rel),
    );
    expect(restored, 2);
    expect(deleted.toSet(), created.toSet());
    final undone = await repo.getAllCategories();
    expect(undone.firstWhere((c) => c.id == food).customIconPath,
        'custom_icons/old_food.png');
    expect(undone.firstWhere((c) => c.id == salary).customIconPath,
        'custom_icons/old_salary.png');
    expect(undone.firstWhere((c) => c.id == food).iconType, 'custom');
    expect(await IconPackService.lastImport(prefs: prefs), isNull);
  });

  test('匹配规则：kind + 一级名 / kind + 父名 + 二级名，其余按原因跳过', () async {
    final food = await repo.createCategory(name: '餐饮', kind: 'expense');
    await repo.createSubCategory(parentId: food, name: '早餐', kind: 'expense');
    await repo.createCategory(name: '交通', kind: 'expense');
    await repo.createCategory(name: '购物', kind: 'expense');
    await repo.createCategory(name: '娱乐', kind: 'expense');
    await repo.createCategory(name: '餐饮', kind: 'income');

    final zipPath = await writePack(
      'match.zip',
      _manifest([
        {'kind': 'expense', 'name': '餐饮', 'file': 'icons/a.png'},
        {'kind': 'expense', 'name': '早餐', 'parent': '餐饮', 'file': 'icons/b.jpg'},
        {'kind': 'transfer', 'name': '餐饮', 'file': 'icons/a.png'},
        {'kind': 'expense', 'name': '未知', 'file': 'icons/a.png'},
        {'kind': 'expense', 'name': '早餐', 'parent': '餐饮', 'file': 'icons/c.png'},
        {'kind': 'expense', 'name': '交通', 'file': 'icons/missing.png'},
        {'kind': 'expense', 'name': '购物', 'file': '../evil.png'},
        {'kind': 'expense', 'name': '娱乐', 'file': 'icons/x.svg'},
        {'kind': 'expense', 'name': '早餐', 'parent': '午餐', 'file': 'icons/a.png'},
      ]),
      {
        'icons/a.png': [1],
        'icons/b.jpg': [2],
        'icons/c.png': [3],
        'icons/x.svg': utf8.encode('<svg/>'),
      },
    );

    final preview = await IconPackService.parsePackage(
      zipPath: zipPath,
      categories: await repo.getAllCategories(),
      tempDir: Directory(p.join(workDir.path, 'match_preview')),
    );

    expect(preview.items.map((i) => '${i.kind}:${i.parent ?? ''}:${i.name}').toList(),
        ['expense::餐饮', 'expense:餐饮:早餐']);
    final reasons = {
      for (final s in preview.skipped) '${s.parent ?? ''}/${s.name}': s.reason
    };
    expect(reasons['/餐饮'], IconPackSkipReason.categoryNotFound,
        reason: 'kind 不匹配不能跨类型套用');
    expect(reasons['/未知'], IconPackSkipReason.categoryNotFound);
    expect(reasons['餐饮/早餐'], IconPackSkipReason.duplicateCategory);
    expect(reasons['/交通'], IconPackSkipReason.fileMissing);
    expect(reasons['/购物'], IconPackSkipReason.unsafePath);
    expect(reasons['/娱乐'], IconPackSkipReason.unsupportedFormat);
    expect(reasons['午餐/早餐'], IconPackSkipReason.categoryNotFound);
    expect(preview.skipped.length, 7);
  });

  test('非法图标包被拒绝', () async {
    final categories = await repo.getAllCategories();
    Future<IconPackPreview> parseFile(String path) => IconPackService.parsePackage(
          zipPath: path,
          categories: categories,
          tempDir: Directory(p.join(workDir.path, 'invalid_preview')),
        );

    final notZip = File(p.join(workDir.path, 'notzip.zip'))..writeAsStringSync('hello');
    await expectLater(parseFile(notZip.path),
        throwsA(isA<IconPackException>().having((e) => e.message, 'message', isNotEmpty)));

    final noManifest = File(p.join(workDir.path, 'nomanifest.zip'))
      ..writeAsBytesSync(_zip({'icons/a.png': [1]}));
    await expectLater(
        parseFile(noManifest.path),
        throwsA(isA<IconPackException>().having(
            (e) => e.message, 'message', contains('manifest.json'))));

    final wrongFormat = await writePack('wrong_format.zip', {
      'format': 'other',
      'version': 1,
      'icons': [
        {'kind': 'expense', 'name': '餐饮', 'file': 'icons/a.png'}
      ],
    }, {
      'icons/a.png': [1]
    });
    await expectLater(parseFile(wrongFormat), throwsA(isA<IconPackException>()));

    final wrongVersion = await writePack('wrong_version.zip', {
      'format': IconPackService.formatId,
      'version': 2,
      'icons': [
        {'kind': 'expense', 'name': '餐饮', 'file': 'icons/a.png'}
      ],
    }, {
      'icons/a.png': [1]
    });
    await expectLater(parseFile(wrongVersion), throwsA(isA<IconPackException>()));

    final emptyIcons = await writePack('empty.zip', _manifest([]), {});
    await expectLater(parseFile(emptyIcons), throwsA(isA<IconPackException>()));

    final tooMany = await writePack(
      'too_many.zip',
      _manifest([
        for (var i = 0; i <= IconPackService.maxIconCount; i++)
          {'kind': 'expense', 'name': 'c$i', 'file': 'icons/a.png'}
      ]),
      {
        'icons/a.png': [1]
      },
    );
    await expectLater(parseFile(tooMany), throwsA(isA<IconPackException>()));
  });

  test('没有自定义图标时导出返回 0 且不写文件', () async {
    await repo.createCategory(name: '餐饮', kind: 'expense', icon: 'Utensils');
    final outPath = p.join(workDir.path, 'empty.zip');
    final result = await IconPackService.exportPackage(
      categories: await repo.getAllCategories(),
      iconDirPath: p.join(workDir.path, 'custom_icons'),
      outputPath: outPath,
    );
    expect(result.count, 0);
    expect(File(outPath).existsSync(), isFalse);
  });
}
