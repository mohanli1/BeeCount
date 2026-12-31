import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/data/repositories/local/loan_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// v45：借入借出补齐（利息 / 手续费 / 追加本金 / 坏账核销）与预算扩展
/// （账户过滤 / 上期结余结转）的数据口径回归。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late BeeDatabase db;
  late LocalRepository repo;
  late LoanStore store;
  late int bankId;

  setUp(() async {
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
    await db.customStatement(
        "INSERT INTO ledgers (id, name, currency) VALUES (1, '日常', 'CNY')");
    bankId = await repo.createAccount(
      ledgerId: 1,
      name: '招商银行',
      type: 'bank_card',
      currency: 'CNY',
      initialBalance: 5000,
    );
    await repo.getTransferCategory();
    store = LoanStore(repo);
  });

  tearDown(() async => db.close());

  test('收款同时登记利息与手续费：本金结清，利息入收入、手续费入支出', () async {
    await store.createLoan(
      ledgerId: 1,
      direction: LoanDirection.lend,
      counterparty: '张三',
      principal: 500,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 1),
    );
    final loan = (await store.listLoans(1)).single;

    await store.settleLoan(
      loan: loan,
      amount: 500,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 10),
      interest: 30,
      fee: 5,
    );

    final after = (await store.listLoans(1)).single;
    expect(after.outstanding, closeTo(0, 1e-6));
    expect(after.isSettled, isTrue);
    expect(after.interestTotal, closeTo(30, 1e-6));
    expect(after.feeTotal, closeTo(5, 1e-6));
    expect(after.badDebt, 0);
    // 5000 - 500 + 500 + 30 - 5 = 5025
    expect(await repo.getAccountBalance(bankId), closeTo(5025, 1e-6));
    final totals =
        await repo.monthlyTotals(ledgerId: 1, month: DateTime(2026, 12, 1));
    expect(totals.$1, closeTo(30, 1e-6)); // 收入 = 利息
    expect(totals.$2, closeTo(5, 1e-6)); // 支出 = 手续费
  });

  test('追加本金累加 principal 并重新产生待收；坏账核销清零并记支出', () async {
    await store.createLoan(
      ledgerId: 1,
      direction: LoanDirection.lend,
      counterparty: '李四',
      principal: 200,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 1),
    );
    var loan = (await store.listLoans(1)).single;
    await store.appendPrincipal(
      loan: loan,
      amount: 300,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 2),
    );
    loan = (await store.listLoans(1)).single;
    expect(loan.principal, closeTo(500, 1e-6));
    expect(loan.outstanding, closeTo(500, 1e-6));
    expect(await repo.getAccountBalance(bankId), closeTo(4500, 1e-6));

    await store.writeOffBadDebt(loan: loan, happenedAt: DateTime(2026, 12, 20));
    final done = (await store.listLoans(1)).single;
    expect(done.outstanding, closeTo(0, 1e-6));
    expect(done.isSettled, isTrue);
    expect(done.badDebt, closeTo(500, 1e-6));
    expect(await repo.getAccountBalance(done.loanAccountId),
        closeTo(0, 1e-6));
    expect(await repo.getAccountBalance(bankId), closeTo(4500, 1e-6));
    final totals =
        await repo.monthlyTotals(ledgerId: 1, month: DateTime(2026, 12, 1));
    expect(totals.$2, closeTo(500, 1e-6));
  });

  test('借入债务豁免：记为收入并结清应付', () async {
    await store.createLoan(
      ledgerId: 1,
      direction: LoanDirection.borrow,
      counterparty: '王五',
      principal: 400,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 1),
    );
    final loan = (await store.listLoans(1)).single;
    expect(loan.isBorrow, isTrue);
    await store.writeOffBadDebt(loan: loan, happenedAt: DateTime(2026, 12, 15));
    final done = (await store.listLoans(1)).single;
    expect(done.isSettled, isTrue);
    expect(done.outstanding, closeTo(0, 1e-6));
    final totals =
        await repo.monthlyTotals(ledgerId: 1, month: DateTime(2026, 12, 1));
    expect(totals.$1, closeTo(400, 1e-6));
  });

  test('预算按账户过滤 + 上期结余结转', () async {
    final bank2 = await repo.createAccount(
      ledgerId: 1,
      name: '现金',
      type: 'cash',
      currency: 'CNY',
      initialBalance: 1000,
    );
    final cat = await repo.createCategory(
        name: '餐饮', kind: 'expense', icon: 'restaurant');
    await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 30,
      categoryId: cat,
      accountId: bankId,
      happenedAt: DateTime(2026, 11, 10),
    );
    await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 40,
      categoryId: cat,
      accountId: bank2,
      happenedAt: DateTime(2026, 11, 11),
    );
    await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 20,
      categoryId: cat,
      accountId: bankId,
      happenedAt: DateTime(2026, 12, 5),
    );
    final bId = await repo.createBudgetAdvanced(
      ledgerId: 1,
      type: 'category',
      categoryId: cat,
      amount: 100,
      startMonth: '2026-11',
      endMonth: '2026-12',
      accountIds: '$bankId',
      carryOver: true,
    );
    // 11 月：仅统计招商银行 -> 已用 30，剩余 70 结转到 12 月。
    final nov = await repo.getBudgetUsage(bId, DateTime(2026, 11, 15));
    expect(nov.used, closeTo(30, 1e-6));
    expect(nov.budget, closeTo(100, 1e-6));
    // 12 月：有效预算 = 100 + 70 = 170；已用 20。
    final dec = await repo.getBudgetUsage(bId, DateTime(2026, 12, 15));
    expect(dec.used, closeTo(20, 1e-6));
    expect(dec.budget, closeTo(170, 1e-6));
  });
}
