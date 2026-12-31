import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';
import 'package:drift/drift.dart' show Value;

import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/utils/reimbursement_amounts.dart';

void main() {
  late BeeDatabase db;
  late LocalRepository repo;

  setUp(() {
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
  });

  tearDown(() async => db.close());

  Future<int> seedLedger() {
    return db.into(db.ledgers).insert(LedgersCompanion.insert(
          name: '报销测试',
          monthStartDay: const Value(1),
        ));
  }

  test('个人支出与垫付待报销计算口径', () {
    Transaction tx(double amount,
            {String type = 'expense',
            int? status,
            double? reimbursed,
            double? native}) =>
        Transaction(
            id: 1,
            ledgerId: 1,
            type: type,
            amount: amount,
            happenedAt: DateTime(2026, 6, 1),
            excludeFromStats: false,
            excludeFromBudget: false,
            reimbursementStatus: status,
            reimbursedAmount: reimbursed,
            nativeAmount: native);
    expect(personalExpenseAmount(tx(100)), 100);
    expect(advancePendingAmount(tx(100)), 0);
    expect(personalExpenseAmount(tx(100, status: 1)), 0);
    expect(advancePendingAmount(tx(100, status: 1)), 100);
    expect(personalExpenseAmount(tx(100, status: 2, reimbursed: 60)), 40);
    // v45 允许超额报销：实收 150 > 原额 100 → 个人支出 -50（净收益）。
    expect(personalExpenseAmount(tx(100, status: 2, reimbursed: 150)), -50);
    expect(advancePendingAmount(tx(100, status: 2, reimbursed: 60)), 0);
    expect(personalExpenseAmount(tx(80, type: 'income', status: 1)), 80);
    expect(personalExpenseAmount(tx(100, status: 1, native: 88)), 0);
    expect(advancePendingAmount(tx(100, status: 1, native: 88)), 88);
  });

  test('月收支/分类统计按报销净额，垫付单独汇总', () async {
    final lid = await seedLedger();
    final cat =
        await repo.createCategory(name: '餐饮', kind: 'expense', icon: 'coffee');
    Future<void> add(double amount,
            {String type = 'expense',
            int status = 0,
            double reimbursed = 0}) =>
        repo.addTransaction(
            ledgerId: lid,
            type: type,
            amount: amount,
            categoryId: type == 'expense' ? cat : null,
            happenedAt: DateTime(2026, 6, 15),
            reimbursementStatus: status,
            reimbursedAmount: reimbursed);
    await add(100);
    await add(200, status: 1);
    await add(300, status: 2, reimbursed: 120);
    await add(50, type: 'income');

    final (income, expense) = await repo.monthlyTotals(
        ledgerId: lid, month: DateTime(2026, 6, 1));
    expect(income, 50);
    expect(expense, 280);
    expect(
        await repo.advancePendingInMonth(
            ledgerId: lid, month: DateTime(2026, 6, 1)),
        200);

    final cats = await repo.totalsByCategory(
        ledgerId: lid,
        type: 'expense',
        start: DateTime(2026, 6, 1),
        end: DateTime(2026, 7, 1));
    expect(cats.single.total, 280);
    final days = await repo.totalsByDay(
        ledgerId: lid,
        type: 'expense',
        start: DateTime(2026, 6, 1),
        end: DateTime(2026, 7, 1));
    expect(days.fold<double>(0, (sum, e) => sum + e.total), 280);
  });
}
