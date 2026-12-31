import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/services/transaction/reimbursement_service.dart';
import 'package:beecount/utils/reimbursement_amounts.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('跨账户报销：信用卡支出报销到微信，生成关联报销收入并联动修改/取消', () async {
    final db = BeeDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LocalRepository(db);
    final ledger = await db.into(db.ledgers).insert(LedgersCompanion.insert(
          name: '报销测试',
          currency: const Value('CNY'),
        ));
    final credit = await db.into(db.accounts).insert(AccountsCompanion.insert(
        ledgerId: ledger, name: '招商银行信用卡'));
    final wechat = await db.into(db.accounts).insert(
        AccountsCompanion.insert(ledgerId: ledger, name: '微信零钱'));

    final expenseId = await repo.addTransaction(
      ledgerId: ledger,
      type: 'expense',
      amount: 100,
      accountId: credit,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '出差打车',
    );
    await repo.updateTransaction(
      id: expenseId,
      type: 'expense',
      amount: 100,
      note: '出差打车',
      reimbursementStatus: 2,
      reimbursedAmount: 100,
    );
    await ReimbursementService.syncIncome(
        repo: repo, expenseId: expenseId, accountId: wechat);

    var income = await repo.getReimbursementIncomeForExpense(expenseId);
    expect(income, isNotNull);
    expect(income!.type, 'income');
    expect(income.accountId, wechat);
    expect(income.amount, 100);
    expect(income.excludeFromStats, isTrue);
    expect(income.excludeFromBudget, isTrue);
    expect(income.reimbursementOfTxId, expenseId);
    expect(income.note, contains('出差打车'));

    // 修改实收金额：同一笔报销收入同步更新，不重复生成。
    await repo.updateTransaction(
      id: expenseId,
      type: 'expense',
      amount: 100,
      note: '出差打车',
      reimbursementStatus: 2,
      reimbursedAmount: 80,
    );
    await ReimbursementService.syncIncome(
        repo: repo, expenseId: expenseId, accountId: wechat);
    income = await repo.getReimbursementIncomeForExpense(expenseId);
    expect(income!.amount, 80);

    // 取消报销：关联报销收入自动删除。
    await repo.updateTransaction(
      id: expenseId,
      type: 'expense',
      amount: 100,
      note: '出差打车',
      reimbursementStatus: 1,
      reimbursedAmount: 0,
    );
    await ReimbursementService.syncIncome(
        repo: repo, expenseId: expenseId, accountId: wechat);
    expect(await repo.getReimbursementIncomeForExpense(expenseId), isNull);

    // 再次完成报销后直接删除原支出：关联报销收入一起删除，避免孤儿流水。
    await repo.updateTransaction(
      id: expenseId,
      type: 'expense',
      amount: 100,
      note: '出差打车',
      reimbursementStatus: 2,
      reimbursedAmount: 100,
    );
    await ReimbursementService.syncIncome(
        repo: repo, expenseId: expenseId, accountId: wechat);
    final linked = await repo.getReimbursementIncomeForExpense(expenseId);
    expect(linked, isNotNull);
    await repo.deleteTransaction(expenseId);
    expect(await repo.getTransactionById(linked!.id), isNull);
  });

  test('v45 超额报销与到账日期：到账收入按实收、个人支出为负、日期可改', () async {
    final db = BeeDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LocalRepository(db);
    final ledger = await db.into(db.ledgers).insert(LedgersCompanion.insert(
          name: '超额报销测试',
          currency: const Value('CNY'),
        ));
    final credit = await db.into(db.accounts).insert(AccountsCompanion.insert(
        ledgerId: ledger, name: '招商银行信用卡'));
    final wechat = await db.into(db.accounts).insert(
        AccountsCompanion.insert(ledgerId: ledger, name: '微信零钱'));

    final expenseId = await repo.addTransaction(
      ledgerId: ledger,
      type: 'expense',
      amount: 100,
      accountId: credit,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '差旅包干',
    );
    await repo.updateTransaction(
      id: expenseId,
      type: 'expense',
      amount: 100,
      note: '差旅包干',
      reimbursementStatus: 2,
      reimbursedAmount: 120,
    );
    final arrived = DateTime(2026, 12, 1, 10);
    await ReimbursementService.syncIncome(
      repo: repo,
      expenseId: expenseId,
      accountId: wechat,
      happenedAt: arrived,
    );

    var income = await repo.getReimbursementIncomeForExpense(expenseId);
    expect(income, isNotNull);
    expect(income!.amount, 120, reason: '实收超原额不应被封顶');
    expect(income.accountId, wechat);
    expect(income.happenedAt, arrived, reason: '到账日期应使用用户所选日期');

    final expense = (await repo.getTransactionById(expenseId))!;
    expect(personalExpenseAmount(expense), -20, reason: '超额部分体现为净收益');

    // 修改到账日期：关联收入日期同步更新，金额不变。
    final newDate = DateTime(2026, 11, 15, 8);
    await ReimbursementService.syncIncome(
      repo: repo,
      expenseId: expenseId,
      accountId: wechat,
      happenedAt: newDate,
    );
    income = await repo.getReimbursementIncomeForExpense(expenseId);
    expect(income!.happenedAt, newDate);
    expect(income.amount, 120);
  });

  test('报销到账流水不允许从普通编辑/删除入口单独修改', () async {
    final db = BeeDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LocalRepository(db);
    final ledger = await db.into(db.ledgers).insert(LedgersCompanion.insert(
          name: '报销保护',
          currency: const Value('CNY'),
        ));
    final account = await db.into(db.accounts).insert(
        AccountsCompanion.insert(ledgerId: ledger, name: '微信零钱'));
    final expenseId = await repo.addTransaction(
      ledgerId: ledger,
      type: 'expense',
      amount: 50,
      accountId: account,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '午餐',
    );
    await repo.updateTransaction(
      id: expenseId,
      type: 'expense',
      amount: 50,
      reimbursementStatus: 2,
      reimbursedAmount: 50,
    );
    await ReimbursementService.syncIncome(
        repo: repo, expenseId: expenseId, accountId: account);
    final income = await repo.getReimbursementIncomeForExpense(expenseId);
    expect(income, isNotNull);
    await expectLater(
      repo.deleteTransaction(income!.id),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      repo.updateTransaction(
          id: income.id, type: 'income', amount: 10),
      throwsA(isA<StateError>()),
    );
  });
}