import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/pages/budget/budget_list_helpers.dart';
import 'package:beecount/providers/budget_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// v0.6 预算转移数据口径：净额只影响所选锚定月的有效预算，不修改初始金额；
/// 预算列表「生效期间」过滤与重复预算期数进度。
void main() {
  late BeeDatabase db;
  late LocalRepository repo;
  late int parent, child, total, category;
  late DateTime month, anchor, nextAnchor;

  setUp(() async {
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
    await db.customStatement(
        "INSERT INTO ledgers(id,name,currency,month_start_day) VALUES(1,'预算测试','CNY',8)");
    parent = await repo.createCategory(
        name: '餐饮', kind: 'expense', icon: 'restaurant');
    child = await repo.createSubCategory(
        name: '午餐', kind: 'expense', parentId: parent);
    total = await repo.createBudget(
        ledgerId: 1, type: 'total', amount: 200, startDay: 1);
    category = await repo.createBudget(
        ledgerId: 1, type: 'category', categoryId: parent, amount: 100);
    final now = DateTime.now();
    month = DateTime(now.year, now.month);
    anchor = budgetAnchorDate(month);
    nextAnchor = budgetAnchorDate(DateTime(now.year, now.month + 1));
    final secs = anchor.add(const Duration(hours: 12)).millisecondsSinceEpoch ~/ 1000;
    await db.customStatement(
        "INSERT INTO transactions(ledger_id,type,amount,native_amount,category_id,happened_at,exclude_from_budget) VALUES(1,'expense',30,NULL,$child,$secs,0)");
  });

  tearDown(() async => db.close());

  test('无预算转入/转出按期间净额调整有效预算，不修改初始金额，也不影响其它月份', () async {
    final base = await repo.getBudgetUsage(category, anchor);
    expect(base.used, 30);
    expect(base.budget, 100);

    final t1 = await repo.createBudgetTransfer(
        ledgerId: 1,
        toBudgetId: category,
        amount: 20,
        periodKey: budgetMonthKey(month),
        note: '加餐');
    final afterIn = await repo.getBudgetUsage(category, anchor);
    expect(afterIn.budget, 120);
    expect(afterIn.remaining, 90);
    expect(afterIn.rate, closeTo(30 / 120, 1e-9));
    expect((await repo.getBudgetUsage(total, anchor)).budget, 200);
    expect((await repo.getBudgetTransferFlow(category, budgetMonthKey(month))).incoming, 20);
    expect((await repo.getBudgetTransferFlow(category, budgetMonthKey(month))).outgoing, 0);

    // 从分类预算转出 30 到总预算：分类 120-30=90，总预算 200+30=230。
    final t2 = await repo.createBudgetTransfer(
        ledgerId: 1,
        fromBudgetId: category,
        toBudgetId: total,
        amount: 30,
        periodKey: budgetMonthKey(month));
    final afterOut = await repo.getBudgetUsage(category, anchor);
    expect(afterOut.budget, 90);
    expect((await repo.getBudgetUsage(total, anchor)).budget, 230);
    final flow = await repo.getBudgetTransferFlow(category, budgetMonthKey(month));
    expect(flow.incoming, 20);
    expect(flow.outgoing, 30);
    // 初始 budgets 行金额没被改。
    final raw = await repo.getAllBudgets(1);
    expect(raw.singleWhere((b) => b.id == category).amount, 100);
    expect(raw.singleWhere((b) => b.id == total).amount, 200);

    // 其它锚定月不受这笔转移影响。
    final next = await repo.getBudgetUsage(category, nextAnchor);
    expect(next.budget, 100);
    expect(next.used, 0);

    // 预算概览（列表同源）也按有效预算显示。
    final overview = await repo.getBudgetOverview(1, anchor);
    final catUsage =
        overview.categoryBudgets.singleWhere((c) => c.budgetId == category);
    expect(catUsage.usage.budget, 90);

    // 条数 / 列表 / 期间筛选 / 删除。
    expect(await repo.countBudgetTransfers(1), 2);
    expect(await repo.getBudgetTransfers(1), hasLength(2));
    expect(
        await repo.getBudgetTransfers(1, periodKey: budgetMonthKey(month)),
        hasLength(2));
    expect(
        await repo.getBudgetTransfers(1,
            periodKey: budgetMonthKey(DateTime(month.year, month.month + 1))),
        isEmpty);

    await repo.deleteBudgetTransfer(t1);
    expect(await repo.countBudgetTransfers(1), 1);
    expect((await repo.getBudgetUsage(category, anchor)).budget, 70);
    await repo.deleteBudgetTransfer(t2);
    expect(await repo.countBudgetTransfers(1), 0);
    expect((await repo.getBudgetUsage(category, anchor)).budget, 100);
    expect((await repo.getBudgetUsage(total, anchor)).budget, 200);
  });

  test('删除预算时一并清理相关预算转移，另一侧有效预算随之还原', () async {
    await repo.createBudgetTransfer(
        ledgerId: 1,
        fromBudgetId: category,
        toBudgetId: total,
        amount: 30,
        periodKey: budgetMonthKey(month));
    expect(await repo.countBudgetTransfers(1), 1);
    expect((await repo.getBudgetUsage(total, anchor)).budget, 230);
    await repo.deleteBudget(category);
    expect(await repo.countBudgetTransfers(1), 0);
    expect((await repo.getBudgetUsage(total, anchor)).budget, 200);
    expect(
        (await repo.getBudgetTransferFlow(total, budgetMonthKey(month)))
            .incoming,
        0);
  });

  test('转出不会把有效预算变成负数（仓库下限为 0）', () async {
    await repo.createBudgetTransfer(
        ledgerId: 1,
        fromBudgetId: category,
        toBudgetId: total,
        amount: 500,
        periodKey: budgetMonthKey(month));
    final usage = await repo.getBudgetUsage(category, anchor);
    expect(usage.budget, 0);
    expect(usage.rate, 0);
  });

  test('生效预算过滤：仅启用且 startMonth/endMonth 覆盖锚定月的预算进入列表', () async {
    final range = await repo.createBudget(
        ledgerId: 1,
        type: 'category',
        categoryId: child,
        amount: 60);
    await db.customStatement(
        "UPDATE budgets SET start_month = ?, end_month = ? WHERE id = ?",
        ['2020-01', '2020-02', range]);
    final disabled = await repo.createBudget(
        ledgerId: 1, type: 'total', amount: 10);
    await db.customStatement('UPDATE budgets SET enabled = 0 WHERE id = ?', [disabled]);

    final active = await repo.getActiveBudgetsForMonth(1, anchor);
    expect(active.map((b) => b.id).toSet(), {total, category});
    expect(active.any((b) => b.id == range), isFalse);
    expect(active.any((b) => b.id == disabled), isFalse);
    expect(await repo.getBudgetUsage(range, anchor), isNotNull);
  });

  test('重复预算期数进度：同签名按 startMonth 排期，非重复为 1/1', () async {
    final extra = await repo.createBudget(
        ledgerId: 1, type: 'total', amount: 200, startDay: 1);
    final third = await repo.createBudget(
        ledgerId: 1, type: 'total', amount: 200, startDay: 1);
    // 同签名的重复预算行按 startMonth 升序排期（null 视为 '' 排最前）。
    await db.customStatement(
        "UPDATE budgets SET start_month='2026-01' WHERE id=?", [extra]);
    await db.customStatement(
        "UPDATE budgets SET start_month='2026-02' WHERE id=?", [third]);
    final all = await repo.getAllBudgets(1);
    final p1 = budgetPeriodProgress(all, all.singleWhere((b) => b.id == total));
    final p2 = budgetPeriodProgress(all, all.singleWhere((b) => b.id == extra));
    final p3 = budgetPeriodProgress(all, all.singleWhere((b) => b.id == third));
    expect((p1.index, p1.total), (1, 3));
    expect((p2.index, p2.total), (2, 3));
    expect((p3.index, p3.total), (3, 3));
    final catP = budgetPeriodProgress(all, all.singleWhere((b) => b.id == category));
    expect((catP.index, catP.total), (1, 1));
  });
}
