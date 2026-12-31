import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';
import 'package:drift/drift.dart' show Value;

import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';

void main() {
  late BeeDatabase db;
  late LocalRepository repo;

  setUp(() {
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
  });

  tearDown(() async => db.close());

  Future<int> seedLedger({int monthStartDay = 1}) {
    return db.into(db.ledgers).insert(LedgersCompanion.insert(
          name: '预算增强测试',
          monthStartDay: Value(monthStartDay),
        ));
  }

  test('预算期间区间只在起止月内生效，旧预算无区间则长期生效', () async {
    final lid = await seedLedger();
    final id = await repo.createBudgetAdvanced(
        ledgerId: lid,
        type: 'total',
        amount: 1000,
        startMonth: '2026-06',
        endMonth: '2026-08');
    expect(await repo.getTotalBudgetForMonth(lid, DateTime(2026, 5, 20)), isNull);
    expect((await repo.getTotalBudgetForMonth(lid, DateTime(2026, 6, 1)))?.id,
        id);
    expect((await repo.getTotalBudgetForMonth(lid, DateTime(2026, 8, 31)))?.id,
        id);
    expect(await repo.getTotalBudgetForMonth(lid, DateTime(2026, 9, 1)), isNull);

    final legacyLid = await seedLedger();
    final legacyId =
        await repo.createBudget(ledgerId: legacyLid, type: 'total', amount: 500);
    expect(
        (await repo.getTotalBudgetForMonth(legacyLid, DateTime(2030, 1, 1)))?.id,
        legacyId);
  });

  test('多分类含子类、交易金额区间与报销净额共同参与预算用量', () async {
    final lid = await seedLedger();
    final parent =
        await repo.createCategory(name: '餐饮', kind: 'expense', icon: 'coffee');
    final child = await repo.createSubCategory(
        name: '午餐', kind: 'expense', parentId: parent);
    final other =
        await repo.createCategory(name: '交通', kind: 'expense', icon: 'bus');
    final bid = await repo.createBudgetAdvanced(
        ledgerId: lid,
        type: 'category',
        categoryId: parent,
        categoryIds: '$parent,$other',
        amount: 500,
        startMonth: '2026-06',
        endMonth: '2026-08',
        statType: 'expense',
        minAmount: 30,
        maxAmount: 120);

    Future<void> add(double amount, int categoryId,
            {int status = 0, double reimbursed = 0}) =>
        repo.addTransaction(
            ledgerId: lid,
            type: 'expense',
            amount: amount,
            categoryId: categoryId,
            happenedAt: DateTime(2026, 6, 15),
            reimbursementStatus: status,
            reimbursedAmount: reimbursed);

    await add(100, parent); // 计入 100
    await add(50, child); // 子类计入 50
    await add(200, other); // 超过上限 120，排除
    await add(80, other); // 计入 80
    await add(20, parent); // 低于下限 30，排除
    await add(70, parent, status: 1); // 报销中按净额 0
    await add(100, parent, status: 2, reimbursed: 60); // 已报销净额 40

    final usage = await repo.getBudgetUsage(bid, DateTime(2026, 6, 15));
    expect(usage.used, 270);
    expect(usage.budget, 500);
  });

  test('统计类型为收入时只统计收入交易，未见区间按不限', () async {
    final lid = await seedLedger();
    final salary =
        await repo.createCategory(name: '工资', kind: 'income', icon: 'salary');
    final side =
        await repo.createCategory(name: '副业', kind: 'income', icon: 'award');
    final bid = await repo.createBudgetAdvanced(
        ledgerId: lid,
        type: 'category',
        categoryId: salary,
        categoryIds: '$salary',
        amount: 1000,
        startMonth: '2026-06',
        endMonth: '2026-06',
        statType: 'income');
    await repo.addTransaction(
        ledgerId: lid,
        type: 'income',
        amount: 200,
        categoryId: salary,
        happenedAt: DateTime(2026, 6, 5));
    await repo.addTransaction(
        ledgerId: lid,
        type: 'income',
        amount: 50,
        categoryId: side,
        happenedAt: DateTime(2026, 6, 6));
    await repo.addTransaction(
        ledgerId: lid,
        type: 'expense',
        amount: 300,
        categoryId: salary,
        happenedAt: DateTime(2026, 6, 7));
    final usage = await repo.getBudgetUsage(bid, DateTime(2026, 6, 15));
    expect(usage.used, 200);

    final totalIncomeId = await repo.createBudgetAdvanced(
        ledgerId: lid,
        type: 'total',
        amount: 5000,
        startMonth: '2026-06',
        endMonth: '2026-06',
        statType: 'income');
    expect(
        (await repo.getBudgetUsage(totalIncomeId, DateTime(2026, 6, 15))).used,
        250);
  });

  test('删除总预算只级联同期间分类预算，其它期间分类预算保留', () async {
    final lid = await seedLedger();
    final cat =
        await repo.createCategory(name: '餐饮', kind: 'expense', icon: 'coffee');
    final totalId = await repo.createBudgetAdvanced(
        ledgerId: lid,
        type: 'total',
        amount: 1000,
        startMonth: '2026-06',
        endMonth: '2026-08');
    final samePeriodId = await repo.createBudgetAdvanced(
        ledgerId: lid,
        type: 'category',
        categoryId: cat,
        categoryIds: '$cat',
        amount: 200,
        startMonth: '2026-06',
        endMonth: '2026-08');
    final otherPeriodId = await repo.createBudgetAdvanced(
        ledgerId: lid,
        type: 'category',
        categoryId: cat,
        categoryIds: '$cat',
        amount: 300,
        startMonth: '2026-09',
        endMonth: '2026-10');

    await repo.deleteBudget(totalId);
    final ids = (await repo.getAllBudgets(lid)).map((b) => b.id).toList();
    expect(ids, [otherPeriodId]);
    expect(ids, isNot(contains(samePeriodId)));
  });

  test('分类预算改为总预算时清除分类覆盖并重置金额区间', () async {
    final lid = await seedLedger();
    final parent =
        await repo.createCategory(name: '餐饮', kind: 'expense', icon: 'coffee');
    final other =
        await repo.createCategory(name: '交通', kind: 'expense', icon: 'bus');
    final bid = await repo.createBudgetAdvanced(
        ledgerId: lid,
        type: 'category',
        categoryId: parent,
        categoryIds: '$parent',
        amount: 500,
        startMonth: '2026-06',
        endMonth: '2026-06',
        minAmount: 30,
        maxAmount: 120);
    await repo.updateBudgetAdvanced(bid,
        type: 'total',
        categoryId: null,
        setCategoryId: true,
        categoryIds: '',
        setRange: true,
        minAmount: null,
        maxAmount: null,
        statType: 'expense');
    final updated =
        (await repo.getAllBudgets(lid)).firstWhere((b) => b.id == bid);
    expect(updated.type, 'total');
    expect(updated.categoryId, isNull);
    expect(updated.categoryIds, '');
    expect(updated.minAmount, isNull);
    expect(updated.maxAmount, isNull);

    await repo.addTransaction(
        ledgerId: lid,
        type: 'expense',
        amount: 100,
        categoryId: parent,
        happenedAt: DateTime(2026, 6, 8));
    await repo.addTransaction(
        ledgerId: lid,
        type: 'expense',
        amount: 40,
        categoryId: other,
        happenedAt: DateTime(2026, 6, 9));
    final usage = await repo.getBudgetUsage(bid, DateTime(2026, 6, 15));
    expect(usage.used, 140);
  });

  test('概览使用自定义预算名称并透传多分类列表', () async {
    final lid = await seedLedger();
    final parent =
        await repo.createCategory(name: '餐饮', kind: 'expense', icon: 'coffee');
    final other =
        await repo.createCategory(name: '交通', kind: 'expense', icon: 'bus');
    final now = DateTime.now();
    final monthKey =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';
    await repo.createBudgetAdvanced(
        ledgerId: lid,
        type: 'total',
        amount: 1000,
        name: '年度总控',
        startMonth: monthKey,
        endMonth: monthKey);
    final namedId = await repo.createBudgetAdvanced(
        ledgerId: lid,
        type: 'category',
        categoryId: parent,
        categoryIds: '$parent,$other',
        amount: 300,
        name: '餐饮交通',
        startMonth: monthKey,
        endMonth: monthKey);
    final plainId = await repo.createBudgetAdvanced(
        ledgerId: lid,
        type: 'category',
        categoryId: other,
        categoryIds: '$other',
        amount: 200,
        startMonth: monthKey,
        endMonth: monthKey);

    final overview = await repo.getBudgetOverview(lid, now);
    expect(overview.totalBudget!.name, '年度总控');
    final usages = overview.categoryBudgets;
    expect(usages.length, 2);
    final named = usages.firstWhere((u) => u.budgetId == namedId);
    expect(named.categoryName, '餐饮交通');
    expect(named.categories!.map((c) => c.id), [parent, other]);
    expect(named.usage.name, '餐饮交通');
    final plain = usages.firstWhere((u) => u.budgetId == plainId);
    expect(plain.categoryName, '交通');
    expect(plain.categories!.single.id, other);
  });
}
