import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/data/repositories/local/loan_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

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

  test('借出：形成应收资产，不改变净资产、不进入收支统计', () async {
    final before = await repo.getNetWorthBreakdown();
    await store.createLoan(
      ledgerId: 1,
      direction: LoanDirection.lend,
      counterparty: '张三',
      principal: 500,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 1),
      dueDate: DateTime(2027, 1, 1),
      note: '装修周转',
    );
    final loan = (await store.listLoans(1)).single;
    expect(loan.isLend, isTrue);
    expect(loan.principal, 500);
    expect(loan.outstanding, 500);
    expect(loan.settledAmount, 0);
    expect(loan.eventCount, 1);
    expect(loan.dueDate, DateTime(2027, 1, 1));
    expect(loan.note, '装修周转');
    expect(loan.accountName, '招商银行');
    // 资金账户 -500，隐藏应收款账户 +500。
    expect(await repo.getAccountBalance(bankId), 4500);
    expect(await repo.getAccountBalance(loan.loanAccountId), 500);
    final loanAccount = await repo.getAccount(loan.loanAccountId);
    expect(loanAccount?.type, 'receivable');
    expect(loanAccount?.hidden, isTrue);
    expect(loanAccount?.name, contains('张三'));
    // 净资产不变（现金 -> 应收款），总资产也不变。
    final after = await repo.getNetWorthBreakdown();
    expect(after.netWorth, closeTo(before.netWorth, 1e-6));
    expect(after.totalAssets, closeTo(before.totalAssets, 1e-6));
    expect(after.totalLiabilities, closeTo(before.totalLiabilities, 1e-6));
    // 借贷是内部转账：不吃收入/支出/预算。
    final totals =
        await repo.monthlyTotals(ledgerId: 1, month: DateTime(2026, 12, 1));
    expect(totals.$1, 0);
    expect(totals.$2, 0);
    // 首笔流水为 transfer，且被标记为排除统计/预算。
    final events = await store.getEvents(loan);
    expect(events, hasLength(1));
    expect(events.single.type, 'transfer');
    expect(events.single.excludeFromStats, isTrue);
    expect(events.single.excludeFromBudget, isTrue);
    expect(events.single.accountId, bankId);
    expect(events.single.toAccountId, loan.loanAccountId);
    expect(events.single.id, loan.openingTransactionId);
  });

  test('借出：部分收款 → 结清，超额自动按剩余封顶', () async {
    await store.createLoan(
      ledgerId: 1,
      direction: LoanDirection.lend,
      counterparty: '张三',
      principal: 500,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 1),
    );
    var loan = (await store.listLoans(1)).single;
    await store.settleLoan(
      loan: loan,
      amount: 200,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 15),
      note: '微信收回',
    );
    loan = (await store.listLoans(1)).single;
    expect(loan.outstanding, 300);
    expect(loan.settledAmount, 200);
    expect(loan.progress, closeTo(0.4, 1e-9));
    expect(loan.eventCount, 2);
    expect(loan.isSettled, isFalse);
    expect(await repo.getAccountBalance(bankId), 4700);
    // 金额超过剩余：按剩余 300 结清，不会多扣账户。
    await store.settleLoan(
      loan: loan,
      amount: 999,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 20),
    );
    loan = (await store.listLoans(1)).single;
    expect(loan.isSettled, isTrue);
    expect(loan.outstanding, 0);
    expect(loan.settledAmount, 500);
    expect(loan.progress, 1);
    expect(loan.eventCount, 3);
    expect(await repo.getAccountBalance(bankId), 5000);
    expect(await repo.getAccountBalance(loan.loanAccountId), 0);
    // 已结清后不允许再记收款。
    await expectLater(
      store.settleLoan(
        loan: loan,
        amount: 1,
        fundsAccountId: bankId,
        happenedAt: DateTime(2026, 12, 21),
      ),
      throwsStateError,
    );
  });

  test('借入：形成负债，净额不变；还款冲减负债', () async {
    final before = await repo.getNetWorthBreakdown();
    await store.createLoan(
      ledgerId: 1,
      direction: LoanDirection.borrow,
      counterparty: '李四',
      principal: 1000,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 11, 20),
    );
    var loan = (await store.listLoans(1)).single;
    expect(loan.isBorrow, isTrue);
    expect(loan.outstanding, 1000);
    expect(await repo.getAccountBalance(bankId), 6000);
    expect(await repo.getAccountBalance(loan.loanAccountId), -1000);
    final loanAccount = await repo.getAccount(loan.loanAccountId);
    expect(loanAccount?.type, 'payable');
    expect(loanAccount?.hidden, isTrue);
    final after = await repo.getNetWorthBreakdown();
    expect(after.netWorth, closeTo(before.netWorth, 1e-6));
    expect(after.totalLiabilities, lessThan(before.totalLiabilities));
    final events = await store.getEvents(loan);
    expect(events.single.accountId, loan.loanAccountId);
    expect(events.single.toAccountId, bankId);
    // 还 400
    await store.settleLoan(
      loan: loan,
      amount: 400,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 1),
    );
    loan = (await store.listLoans(1)).single;
    expect(loan.outstanding, 600);
    expect(loan.settledAmount, 400);
    expect(await repo.getAccountBalance(bankId), 5600);
    expect(await repo.getAccountBalance(loan.loanAccountId), -600);
    // 结清
    await store.settleLoan(
      loan: loan,
      amount: 600,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 2),
    );
    loan = (await store.listLoans(1)).single;
    expect(loan.isSettled, isTrue);
    expect(await repo.getAccountBalance(bankId), 5000);
    expect(await repo.getAccountBalance(loan.loanAccountId), 0);
    final totals =
        await repo.monthlyTotals(ledgerId: 1, month: DateTime(2026, 11, 1));
    expect(totals.$1, 0);
    expect(totals.$2, 0);
  });

  test('编辑：同步隐藏账户名并更新到期日/备注；删除：级联删流水与账户', () async {
    await store.createLoan(
      ledgerId: 1,
      direction: LoanDirection.lend,
      counterparty: '张三',
      principal: 300,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 1),
      accountNamePrefix: '借出·',
    );
    var loan = (await store.listLoans(1)).single;
    await store.settleLoan(
      loan: loan,
      amount: 100,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 5),
    );
    loan = (await store.listLoans(1)).single;
    await store.updateLoanInfo(
      loan: loan,
      counterparty: '王五',
      dueDate: DateTime(2027, 2, 1),
      note: '改期',
      accountNamePrefix: '借出·',
    );
    loan = (await store.listLoans(1)).single;
    expect(loan.counterparty, '王五');
    expect(loan.dueDate, DateTime(2027, 2, 1));
    expect(loan.note, '改期');
    expect(loan.outstanding, 200);
    final account = await repo.getAccount(loan.loanAccountId);
    expect(account?.name, '借出·王五');
    expect(account?.hidden, isTrue);
    // 普通入口不能改/删借贷关联流水（防止剩余待收待还被改坏）。
    await expectLater(
        repo.deleteTransaction(loan.openingTransactionId), throwsStateError);
    await expectLater(
        repo.updateTransaction(
            id: loan.openingTransactionId, type: 'transfer', amount: 999),
        throwsStateError);
    expect((await store.listLoans(1)).single.outstanding, 200);
    // 删除级联
    final txCountBefore = (await repo.getTransactionsByLedger(1)).length;
    expect(txCountBefore, 2);
    await store.deleteLoan(loan.id);
    expect(await store.listLoans(1), isEmpty);
    expect(await repo.getAccount(loan.loanAccountId), isNull);
    expect(await repo.getTransactionsByLedger(1), isEmpty);
    expect(await repo.getAccountBalance(bankId), 5000);
    final after = await repo.getNetWorthBreakdown();
    expect(after.netWorth, closeTo(5000, 1e-6));
  });

  test('同名对方连续借贷自动生成唯一隐藏账户名', () async {
    await store.createLoan(
      ledgerId: 1,
      direction: LoanDirection.lend,
      counterparty: '张三',
      principal: 100,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 1),
    );
    await store.createLoan(
      ledgerId: 1,
      direction: LoanDirection.lend,
      counterparty: '张三',
      principal: 200,
      fundsAccountId: bankId,
      happenedAt: DateTime(2026, 12, 2),
    );
    final loans = await store.listLoans(1);
    expect(loans, hasLength(2));
    final accounts = await repo.getAllAccounts();
    final loanAccounts = accounts.where((a) => a.type == 'receivable').toList();
    expect(loanAccounts, hasLength(2));
    expect(loanAccounts.map((a) => a.name).toSet(), hasLength(2));
    expect(await repo.getAccountBalance(bankId), 4700);
    expect(loanAccounts.map((a) => a.id).toSet(), hasLength(2));
  });
}
