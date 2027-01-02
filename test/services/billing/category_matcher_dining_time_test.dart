// 餐饮时段纯本地分类（不依赖提示词）。
//
// 锁死:
// - 时段边界：05:00-08:29 早餐｜08:30-15:59 午餐｜16:00-21:29 晚餐｜21:30-04:59 夜宵
// - AI 落餐饮一级或通用子类（美食/餐厅）时，按发生时间改判餐次
// - 已落 早餐/午餐/晚餐/夜宵 时按时间重算
// - 咖啡/奶茶/饮品/买菜/外卖平台等具体子类保持原样
// - 无时间、非餐饮、同餐次多候选、无对应子类时返回 null（不猜）

import 'package:flutter_test/flutter_test.dart';

import 'package:beecount/data/db.dart';
import 'package:beecount/services/billing/category_matcher.dart';

Category _cat(int id, String name, {int? parentId, int level = 2}) => Category(
      id: id,
      name: name,
      kind: 'expense',
      sortOrder: id,
      parentId: parentId,
      level: level,
      iconType: 'material',
    );

void main() {
  final dining = _cat(1, '餐饮', level: 1);
  late List<Category> all;
  setUp(() {
    all = [
      dining,
      _cat(2, '早餐', parentId: 1),
      _cat(3, '午餐', parentId: 1),
      _cat(4, '晚餐', parentId: 1),
      _cat(5, '美团外卖', parentId: 1),
      _cat(6, '餐厅', parentId: 1),
      _cat(7, '美食', parentId: 1),
    ];
  });

  Category? match(Category? resolved, DateTime? at) =>
      CategoryMatcher.matchDiningMealByTime(
        categories: all,
        resolved: resolved,
        occurredAt: at,
      );

  test('时段边界：早餐到 08:29，08:30 起为午餐', () {
    expect(match(dining, DateTime(2026, 1, 2, 5, 0))?.name, '早餐');
    expect(match(dining, DateTime(2026, 1, 2, 8, 29))?.name, '早餐');
    expect(match(dining, DateTime(2026, 1, 2, 8, 30))?.name, '午餐');
    expect(match(dining, DateTime(2026, 1, 2, 12, 20, 50))?.name, '午餐');
    expect(match(dining, DateTime(2026, 1, 2, 15, 59))?.name, '午餐');
    expect(match(dining, DateTime(2026, 1, 2, 16, 0))?.name, '晚餐');
    expect(match(dining, DateTime(2026, 1, 2, 21, 29))?.name, '晚餐');
  });

  test('夜宵子类存在时 21:30-04:59 落夜宵', () {
    all.add(_cat(8, '夜宵', parentId: 1));
    expect(match(dining, DateTime(2026, 1, 2, 21, 30))?.name, '夜宵');
    expect(match(dining, DateTime(2026, 1, 2, 23, 30))?.name, '夜宵');
    expect(match(dining, DateTime(2026, 1, 2, 0, 10))?.name, '夜宵');
    expect(match(dining, DateTime(2026, 1, 2, 4, 59))?.name, '夜宵');
    expect(match(dining, DateTime(2026, 1, 2, 5, 0))?.name, '早餐');
  });

  test('没有夜宵子类：21:30 之后兜底晚餐，凌晨不猜', () {
    expect(match(dining, DateTime(2026, 1, 2, 21, 30))?.name, '晚餐');
    expect(match(dining, DateTime(2026, 1, 2, 22, 0))?.name, '晚餐');
    expect(match(dining, DateTime(2026, 1, 2, 1, 0)), isNull);
    expect(match(dining, DateTime(2026, 1, 2, 4, 59)), isNull);
  });

  test('AI 落餐饮通用子类（美食/餐厅）也按时段改判', () {
    expect(match(all[6], DateTime(2026, 1, 2, 8, 30))?.name, '午餐');
    expect(match(all[5], DateTime(2026, 1, 2, 19, 0))?.name, '晚餐');
  });

  test('AI 已落餐次子类时按时间重算', () {
    expect(match(all[2], DateTime(2026, 1, 2, 8, 30))?.name, '午餐');
    expect(match(all[3], DateTime(2026, 1, 2, 7, 30))?.name, '早餐');
  });

  test('咖啡/奶茶/买菜/外卖平台等具体子类保持原样', () {
    all.addAll([
      _cat(9, '咖啡', parentId: 1),
      _cat(10, '奶茶饮品', parentId: 1),
      _cat(11, '买菜', parentId: 1),
      _cat(12, '外卖', parentId: 1),
    ]);
    expect(match(all[4], DateTime(2026, 1, 2, 8, 30)), isNull);
    expect(match(all.last, DateTime(2026, 1, 2, 12, 0)), isNull);
    expect(match(all[8], DateTime(2026, 1, 2, 12, 0)), isNull);
    expect(match(all[9], DateTime(2026, 1, 2, 12, 0)), isNull);
    expect(match(all[10], DateTime(2026, 1, 2, 12, 0)), isNull);
  });

  test('没有发生时间不猜', () {
    expect(match(dining, null), isNull);
  });

  test('同餐段有多个候选时不猜，保留父类', () {
    all = [
      _cat(1, '餐饮', level: 1),
      _cat(20, '工作午餐', parentId: 1),
      _cat(21, '周末午餐', parentId: 1),
    ];
    expect(match(dining, DateTime(2026, 1, 2, 12, 0)), isNull);
  });

  test('非餐饮父类不参与时段改判', () {
    final shopping = _cat(30, '购物', level: 1);
    all = [shopping, _cat(31, '午餐', parentId: 30)];
    expect(match(shopping, DateTime(2026, 1, 2, 12, 0)), isNull);
  });
}
