import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/services/transaction/reimburse_flow.dart';
import 'package:beecount/services/transaction/reimbursement_service.dart';
import 'package:beecount/services/transaction/relation_service.dart';
import 'package:beecount/utils/reimbursement_amounts.dart';
import 'package:beecount/utils/transaction_link_labels.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<
      ({
        BeeDatabase db,
        LocalRepository repo,
        int ledger,
        int card,
        int wechat,
      })> setup() async {
    SharedPreferences.setMockInitialValues({});
    final db = BeeDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LocalRepository(db);
    final ledger = await db.into(db.ledgers).insert(LedgersCompanion.insert(
          name: '报销统一测试',
          currency: const Value('CNY'),
        ));
    final card = await db.into(db.accounts).insert(AccountsCompanion.insert(
        ledgerId: ledger, name: '招商银行信用卡'));
    final wechat = await db.into(db.accounts).insert(
        AccountsCompanion.insert(ledgerId: ledger, name: '微信零钱'));
    return (db: db, repo: repo, ledger: ledger, card: card, wechat: wechat);
  }

  test('记账页选「报销中」→ 自动建未结清报销单并绑定，支出不计收支', () async {
    final s = await setup();
    final txId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 100,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '出差打车',
    );
    await ReimburseFlow.applyFromEditor(s.repo, txId: txId, status: 1);

    final tx = (await s.repo.getTransactionById(txId))!;
    expect(tx.slipId, isNotNull);
    expect(tx.excludeFromStats, isTrue);
    expect(tx.excludeFromBudget, isTrue);
    expect(personalExpenseAmount(tx), 0);
    final slip = (await SlipService.get(s.repo, tx.slipId!))!;
    expect(slip.status, SlipStatus.open);
    expect(slip.name, '出差打车');
    final sum = await SlipService.summary(s.repo, slip.id);
    expect(sum.expenses.map((e) => e.id), [txId]);
    expect(sum.receipts, isEmpty);

    // 改为不报销：解绑并清理空单据。
    await ReimburseFlow.applyFromEditor(s.repo, txId: txId, status: 0);
    final after = (await s.repo.getTransactionById(txId))!;
    expect(after.slipId, isNull);
    expect(after.excludeFromStats, isFalse);
    expect(await SlipService.get(s.repo, slip.id), isNull);
  });

  test('已报销：收款进指定账户，结清无差额；超额生成补贴收入', () async {
    final s = await setup();
    final txId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 100,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '差旅',
    );
    await ReimburseFlow.applyFromEditor(
      s.repo,
      txId: txId,
      status: 2,
      received: 120,
      accountId: s.wechat,
      date: DateTime(2026, 12, 22, 10),
    );
    final tx = (await s.repo.getTransactionById(txId))!;
    final slip = (await SlipService.get(s.repo, tx.slipId!))!;
    expect(slip.status, SlipStatus.settled);
    final sum = await SlipService.summary(s.repo, slip.id);
    // v0.9.26：报销收款只留支出本金（不计收支），多收部分拆成「报销补贴」进同一账户。
    expect(sum.receipts.single.amount, 100);
    expect(sum.receipts.single.accountId, s.wechat);
    expect(sum.receipts.single.excludeFromStats, isTrue);
    expect(sum.receipts.single.relationKind, TxRelationKind.slipReceipt);
    expect(sum.settles.single.amount, 20);
    expect(sum.settles.single.type, 'income');
    expect(sum.settles.single.excludeFromStats, isFalse);
    expect(sum.settles.single.accountId, s.wechat);
    // 账户总到账 = 实际收到的 120（本金 100 + 补贴 20），不会变成 140。
    expect(sum.receiptTotal + sum.settles.single.amount, 120);
    expect(await s.repo.getAccountBalance(s.wechat), 120);
    expect(await s.repo.getAccountBalance(s.card), -100);

    // 净统计：支出 100（不计）+ 收款 120（不计）+ 补贴收入 20（计入）= 净收益 20。
    final all = await s.repo.getTransactionsByLedger(s.ledger);
    final countedExpense = all
        .where((t) => t.type == 'expense' && !t.excludeFromStats)
        .fold<double>(0, (p, t) => p + t.amount.abs());
    final countedIncome = all
        .where((t) => t.type == 'income' && !t.excludeFromStats)
        .fold<double>(0, (p, t) => p + t.amount.abs());
    expect(countedExpense, 0);
    expect(countedIncome, 20);

    // 已结清后不能再改回不报销；V0.9.24：已结清支出/收款流水可直接删，
    // 但会连同整张报销单（收款、结清流水、单据）一起删掉。
    await expectLater(
      ReimburseFlow.applyFromEditor(s.repo, txId: txId, status: 0),
      throwsA(isA<StateError>()),
    );
    await s.repo.deleteTransaction(txId);
    expect(await s.repo.getTransactionById(txId), isNull);
    expect(await SlipService.get(s.repo, slip.id), isNull);
    expect(await s.repo.getTransactionsByLedger(s.ledger), isEmpty);
  });

  test('少报销：结清自动生成「报销坏账」支出，口径与旧净额一致', () async {
    final s = await setup();
    final txId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 100,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '住宿',
    );
    await ReimburseFlow.applyFromEditor(
      s.repo,
      txId: txId,
      status: 2,
      received: 80,
      accountId: s.wechat,
      date: DateTime(2026, 12, 21),
    );
    final tx = (await s.repo.getTransactionById(txId))!;
    final sum = await SlipService.summary(s.repo, tx.slipId!);
    expect(sum.settles.single.type, 'expense');
    expect(sum.settles.single.amount, 20);
    expect(sum.settles.single.excludeFromStats, isFalse);
    expect(sum.settles.single.excludeFromBudget, isFalse);
    // v0.9.25：坏账差额也不挂账户，避免账户被重复扣钱。
    expect(sum.settles.single.accountId, isNull);
    expect(await s.repo.getAccountBalance(s.wechat), 80);
    expect(await s.repo.getAccountBalance(s.card), -100);
  });

  test('自愈：历史已结清单据的差额流水迁移到「收款本金 + 补贴进账户」', () async {
    final s = await setup();
    final txId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 1,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 26, 16),
      note: '学习',
    );
    await ReimburseFlow.applyFromEditor(
      s.repo,
      txId: txId,
      status: 2,
      received: 2,
      accountId: s.wechat,
      date: DateTime(2026, 12, 26, 16),
    );
    final slipId = (await s.repo.getTransactionById(txId))!.slipId!;
    var sum = await SlipService.summary(s.repo, slipId);
    final receiptId = sum.receipts.single.id;
    final settleId = sum.settles.single.id;
    expect(sum.receipts.single.amount, 1);
    expect(sum.settles.single.accountId, s.wechat);
    expect(await s.repo.getAccountBalance(s.wechat), 2);

    // 场景 A（v0.9.25 数据）：补贴没挂账户，收款记了全额 2 → 余额 2 但补贴显示无账户。
    await (s.db.update(s.db.transactions)..where((t) => t.id.equals(receiptId)))
        .write(const TransactionsCompanion(
            amount: Value<double>(2), nativeAmount: Value<double?>(2)));
    await (s.db.update(s.db.transactions)..where((t) => t.id.equals(settleId)))
        .write(const TransactionsCompanion(accountId: Value<int?>(null)));
    expect(await s.repo.getAccountBalance(s.wechat), 2);
    // 一次性迁移：首跑后已打标记，后续启动不再扫表。重置标记模拟下一次升级首启。
    SharedPreferences.setMockInitialValues({});
    await ReimburseFlow.migrateLegacy(s.repo);
    sum = await SlipService.summary(s.repo, slipId);
    expect(sum.receipts.single.amount, 1);
    expect(sum.settles.single.accountId, s.wechat);
    expect(await s.repo.getAccountBalance(s.wechat), 2);

    // 场景 B（v0.9.20~24 数据）：收款记全额 2 且补贴也挂微信 → 余额虚增为 3。
    await (s.db.update(s.db.transactions)..where((t) => t.id.equals(receiptId)))
        .write(const TransactionsCompanion(
            amount: Value<double>(2), nativeAmount: Value<double?>(2)));
    expect(await s.repo.getAccountBalance(s.wechat), 3);
    SharedPreferences.setMockInitialValues({});
    await ReimburseFlow.migrateLegacy(s.repo);
    sum = await SlipService.summary(s.repo, slipId);
    expect(sum.receipts.single.amount, 1);
    expect(sum.settles.single.amount, 1);
    expect(sum.settles.single.accountId, s.wechat);
    expect(await s.repo.getAccountBalance(s.wechat), 2);
    // 幂等：再跑一次余额与金额不变。
    await ReimburseFlow.migrateLegacy(s.repo);
    expect(await s.repo.getAccountBalance(s.wechat), 2);
    expect((await s.repo.getTransactionById(receiptId))!.amount, 1);
  });

  test('迁移：旧报销中 → 未结清单；旧已报销（有到账收入）→ 收编为收款并结清', () async {
    final s = await setup();
    // 旧数据 1：报销中
    final pendingId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 60,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 10),
      note: '旧报销中',
      reimbursementStatus: 1,
    );
    // 旧数据 2：已报销（全额，带旧报销到账收入）
    final doneId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 100,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 11),
      note: '旧已报销',
      reimbursementStatus: 2,
      reimbursedAmount: 100,
    );
    await ReimbursementService.syncIncome(
        repo: s.repo, expenseId: doneId, accountId: s.wechat);
    final legacyIncome =
        (await s.repo.getReimbursementIncomeForExpense(doneId))!;
    // 旧数据 3：已报销但报销金额为 0（历史异常数据，旧口径按全额个人支出）
    final zeroId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 40,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 12),
      note: '旧零实收',
      reimbursementStatus: 2,
      reimbursedAmount: 0,
    );

    final n = await ReimburseFlow.migrateLegacy(s.repo);
    expect(n, 3);

    // 1) 报销中
    final p = (await s.repo.getTransactionById(pendingId))!;
    expect(p.slipId, isNotNull);
    expect(p.reimbursementStatus, 0);
    expect(p.excludeFromStats, isTrue);
    expect((await SlipService.get(s.repo, p.slipId!))!.status, SlipStatus.open);

    // 2) 已报销：原到账收入被收编，不重复生成
    final dn = (await s.repo.getTransactionById(doneId))!;
    final doneSlip = (await SlipService.get(s.repo, dn.slipId!))!;
    expect(doneSlip.status, SlipStatus.settled);
    final sum = await SlipService.summary(s.repo, doneSlip.id);
    expect(sum.expenses.single.id, doneId);
    expect(sum.receipts.single.id, legacyIncome.id);
    expect(sum.receipts.single.slipId, doneSlip.id);
    expect(sum.receipts.single.relationKind, TxRelationKind.slipReceipt);
    expect(sum.settles, isEmpty);

    // 3) 零实收：无收款，结清生成全额坏账支出（旧口径 personalExpense=40 一致）
    final zn = (await s.repo.getTransactionById(zeroId))!;
    final zeroSlip = (await SlipService.get(s.repo, zn.slipId!))!;
    expect(zeroSlip.status, SlipStatus.settled);
    final zeroSum = await SlipService.summary(s.repo, zeroSlip.id);
    expect(zeroSum.receipts, isEmpty);
    expect(zeroSum.settles.single.type, 'expense');
    expect(zeroSum.settles.single.amount, 40);

    // 幂等：再跑一次不产生任何新数据
    expect(await ReimburseFlow.migrateLegacy(s.repo), 0);
    final all = await s.repo.getTransactionsByLedger(s.ledger);
    expect(all.where((t) => t.relationKind == TxRelationKind.slipReceipt).length, 1);
    expect(all.where((t) => t.relationKind == TxRelationKind.slipSettle).length, 1);
  });

  test('删除报销收款流水：整张报销单一起删，单据内支出解绑保留', () async {
    final s = await setup();
    final txId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 100,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '打车',
    );
    await ReimburseFlow.applyFromEditor(s.repo, txId: txId, status: 1);
    final slipId = (await s.repo.getTransactionById(txId))!.slipId!;
    final receiptId = await SlipService.addReceipt(s.repo, slipId,
        amount: 60, accountId: s.wechat, date: DateTime(2026, 12, 21));

    await s.repo.deleteTransaction(receiptId);

    expect(await SlipService.get(s.repo, slipId), isNull);
    expect(await s.repo.getTransactionById(receiptId), isNull);
    final expense = (await s.repo.getTransactionById(txId))!;
    expect(expense.slipId, isNull);
    expect(expense.relationKind, isNull);
    // 删单后支出恢复计入收支/预算，不能成为“隐形支出”。
    expect(expense.excludeFromStats, isFalse);
    expect(expense.excludeFromBudget, isFalse);
    final left = await s.repo.getTransactionsByLedger(s.ledger);
    expect(left.map((t) => t.id), [txId]);
  });

  test('删除报销单：多笔绑定支出全部恢复计入收支/预算', () async {
    final s = await setup();
    final txA = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 100,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '机票',
    );
    final txB = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 50,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 12),
      note: '酒店',
    );
    await ReimburseFlow.applyFromEditor(s.repo, txId: txA, status: 1);
    final slipId = (await s.repo.getTransactionById(txA))!.slipId!;
    await SlipService.bindExpense(s.repo, slipId, txB);

    await SlipService.delete(s.repo, slipId);

    for (final id in [txA, txB]) {
      final tx = (await s.repo.getTransactionById(id))!;
      expect(tx.slipId, isNull);
      expect(tx.excludeFromStats, isFalse);
      expect(tx.excludeFromBudget, isFalse);
    }
  });

  test('删除报销单内支出：连带删收款、结清流水与单据', () async {
    final s = await setup();
    final txId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 100,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '住宿',
    );
    await ReimburseFlow.applyFromEditor(
      s.repo,
      txId: txId,
      status: 2,
      received: 80,
      accountId: s.wechat,
      date: DateTime(2026, 12, 21),
    );
    final slipId = (await s.repo.getTransactionById(txId))!.slipId!;
    expect((await SlipService.summary(s.repo, slipId)).receipts, isNotEmpty);

    await s.repo.deleteTransaction(txId);

    expect(await SlipService.get(s.repo, slipId), isNull);
    expect(await s.repo.getTransactionById(txId), isNull);
    expect(await s.repo.getTransactionsByLedger(s.ledger), isEmpty);
  });

  test('标签：支出「账户 → 报销/已结清」、收款「报销 → 账户 + 已报 X」、补贴「报销补贴」', () async {
    final s = await setup();
    final txId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 10,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 26, 16),
      note: '水果',
    );
    await ReimburseFlow.applyFromEditor(
      s.repo,
      txId: txId,
      status: 2,
      received: 15,
      accountId: s.wechat,
      date: DateTime(2026, 12, 26, 16),
    );
    final slipId = (await s.repo.getTransactionById(txId))!.slipId!;
    final all = await s.repo.getTransactionsByLedger(s.ledger);
    final slipTxs = all.where((t) => t.slipId == slipId).toList();
    final accounts = {
      for (final a in await s.repo.getAllAccounts()) a.id: a.name
    };
    final labels = buildSlipLinkLabels(
      slipTxs: slipTxs,
      slipStatuses: {slipId: SlipStatus.settled},
      accountNames: accounts,
    );
    // 支出：花呗（测试里是 招商银行信用卡）→ 报销 + 已结清
    expect(labels[txId], ['招商银行信用卡 → 报销', '已结清']);
    final sum = await SlipService.summary(s.repo, slipId);
    // 报销收款（本金 10）：报销 → 微信零钱 + 已报 15（本金 10 + 补贴 5）
    expect(labels[sum.receipts.single.id],
        ['报销 → 微信零钱', '已报 15']);
    // 补贴 5：报销补贴
    expect(labels[sum.settles.single.id], ['报销补贴']);

    // 未结清单只有支出标签文案为「报销中」，未迁移旧数据走旧标签兜底。
    final openLabels = buildSlipLinkLabels(
      slipTxs: slipTxs,
      slipStatuses: {slipId: SlipStatus.open},
      accountNames: accounts,
    );
    expect(openLabels[txId], ['招商银行信用卡 → 报销', '报销中']);
  });

  test('H-5：已结清报销单内的支出禁止改金额，收款与补贴不被回抽', () async {
    final s = await setup();
    final txId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 100,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '差旅',
    );
    await ReimburseFlow.applyFromEditor(
      s.repo,
      txId: txId,
      status: 2,
      received: 120,
      accountId: s.wechat,
      date: DateTime(2026, 12, 21),
    );
    final slipId = (await s.repo.getTransactionById(txId))!.slipId!;
    var sum = await SlipService.summary(s.repo, slipId);
    expect(sum.receipts.single.amount, 100);
    expect(sum.settles.single.amount, 20);
    expect(await s.repo.getAccountBalance(s.wechat), 120);

    // 从普通编辑入口改已结清单内的支出 → 必须被拦截。
    await expectLater(
      s.repo.updateTransaction(
        id: txId,
        type: 'expense',
        amount: 90,
        accountId: s.card,
        happenedAt: DateTime(2026, 12, 20, 9),
        note: '差旅',
      ),
      throwsA(isA<StateError>()),
    );
    // 模拟两次冷启动（清标记让重平衡真的跑）：金额未被改，回抽不触发。
    SharedPreferences.setMockInitialValues({});
    await ReimburseFlow.migrateLegacy(s.repo);
    SharedPreferences.setMockInitialValues({});
    await ReimburseFlow.migrateLegacy(s.repo);
    sum = await SlipService.summary(s.repo, slipId);
    expect((await s.repo.getTransactionById(txId))!.amount, 100);
    expect(sum.receipts.single.amount, 100);
    expect(sum.settles.single.amount, 20);
    expect(await s.repo.getAccountBalance(s.wechat), 120);
  });

  test('H-5：启动重平衡只跑一次；差额与补贴不吻合时不回抽', () async {
    final s = await setup();
    final txId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 100,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '差旅',
    );
    await ReimburseFlow.applyFromEditor(
      s.repo,
      txId: txId,
      status: 2,
      received: 120,
      accountId: s.wechat,
      date: DateTime(2026, 12, 21),
    );
    final slipId = (await s.repo.getTransactionById(txId))!.slipId!;
    var sum = await SlipService.summary(s.repo, slipId);
    final receiptId = sum.receipts.single.id;

    // 退回历史脏数据：收款记了全额 120（多收 20 未回抽）。
    await (s.db.update(s.db.transactions)..where((t) => t.id.equals(receiptId)))
        .write(const TransactionsCompanion(
            amount: Value<double>(120), nativeAmount: Value<double?>(120)));
    expect(await s.repo.getAccountBalance(s.wechat), 140);

    // 首次启动：over=20 与补贴 20 吻合 → 回抽成 100，账户回到 120。
    await ReimburseFlow.migrateLegacy(s.repo);
    expect((await s.repo.getTransactionById(receiptId))!.amount, 100);
    expect(await s.repo.getAccountBalance(s.wechat), 120);

    // 再次脏化后不重置标记 → 重平衡已跑过，不再扫描/回抽。
    await (s.db.update(s.db.transactions)..where((t) => t.id.equals(receiptId)))
        .write(const TransactionsCompanion(
            amount: Value<double>(120), nativeAmount: Value<double?>(120)));
    await ReimburseFlow.migrateLegacy(s.repo);
    expect((await s.repo.getTransactionById(receiptId))!.amount, 120);

    // 差额与补贴不吻合（支出被改成 90，over=30，补贴 20）→ 不回抽。
    SharedPreferences.setMockInitialValues({});
    await (s.db.update(s.db.transactions)..where((t) => t.id.equals(txId)))
        .write(const TransactionsCompanion(
            amount: Value<double>(90), nativeAmount: Value<double?>(90)));
    await ReimburseFlow.migrateLegacy(s.repo);
    sum = await SlipService.summary(s.repo, slipId);
    expect(sum.receipts.single.amount, 120);
    expect(sum.settles.single.amount, 20);
  });

  test('H-3：多币种报销单按本位币汇总，USD 支出 + CNY 等值收款不算多收', () async {
    final s = await setup();
    final usd = await s.db.into(s.db.accounts).insert(AccountsCompanion.insert(
        ledgerId: s.ledger, name: '美元卡', currency: const Value('USD')));
    final expId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 10,
      accountId: usd,
      currencyCode: 'USD',
      nativeAmount: 70,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '海外消费',
    );
    final slipId = await SlipService.create(s.repo, s.ledger, '多币种');
    await SlipService.bindExpense(s.repo, slipId, expId);
    await SlipService.addReceipt(s.repo, slipId,
        amount: 70, accountId: s.wechat, date: DateTime(2026, 12, 21));
    final sum = await SlipService.summary(s.repo, slipId);
    expect(sum.expenseTotal, closeTo(70, 1e-6));
    expect(sum.receiptTotal, closeTo(70, 1e-6));
    expect(sum.diff, closeTo(0, 1e-6));
    final settleId = await SlipService.settle(s.repo, slipId);
    expect(settleId, isNull); // 不应生成虚假的 60 元补贴
    expect(await s.repo.getAccountBalance(s.wechat), closeTo(70, 1e-6));
    expect(await s.repo.getAccountBalance(usd), closeTo(-10, 1e-6));
  });

  test('H-3：外币收款多收/少收按本位币折算补贴与坏账', () async {
    final s = await setup();
    final usd = await s.db.into(s.db.accounts).insert(AccountsCompanion.insert(
        ledgerId: s.ledger, name: '美元卡', currency: const Value('USD')));

    // 多收：CNY 支出 70，USD 收款 14（折 98）→ 补贴 28 CNY = 4 USD，收款回抽到 10 USD。
    final exp1 = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 70,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '多收',
    );
    final slip1 = await SlipService.create(s.repo, s.ledger, '多收');
    await SlipService.bindExpense(s.repo, slip1, exp1);
    final rec1 = await SlipService.addReceipt(s.repo, slip1,
        amount: 14, accountId: usd, date: DateTime(2026, 12, 21));
    await (s.db.update(s.db.transactions)..where((t) => t.id.equals(rec1))).write(
      const TransactionsCompanion(
          currencyCode: Value('USD'), nativeAmount: Value<double?>(98)),
    );
    final settle1 = await SlipService.settle(s.repo, slip1);
    expect(settle1, isNotNull);
    final subsidy = (await s.repo.getTransactionById(settle1!))!;
    expect(subsidy.nativeAmount, closeTo(28, 1e-6));
    expect(subsidy.amount, closeTo(4, 1e-6));
    expect(subsidy.currencyCode, 'USD');
    final rec1After = (await s.repo.getTransactionById(rec1))!;
    expect(rec1After.amount, closeTo(10, 1e-6));
    expect(rec1After.nativeAmount, closeTo(70, 1e-6));
    expect(await s.repo.getAccountBalance(usd), closeTo(14, 1e-6));

    // 少收：CNY 支出 70，USD 收款 8（折 56）→ 坏账 14 CNY，不挂账户。
    final exp2 = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 70,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '少收',
    );
    final slip2 = await SlipService.create(s.repo, s.ledger, '少收');
    await SlipService.bindExpense(s.repo, slip2, exp2);
    final rec2 = await SlipService.addReceipt(s.repo, slip2,
        amount: 8, accountId: usd, date: DateTime(2026, 12, 21));
    await (s.db.update(s.db.transactions)..where((t) => t.id.equals(rec2))).write(
      const TransactionsCompanion(
          currencyCode: Value('USD'), nativeAmount: Value<double?>(56)),
    );
    final settle2 = await SlipService.settle(s.repo, slip2);
    expect(settle2, isNotNull);
    final badDebt = (await s.repo.getTransactionById(settle2!))!;
    expect(badDebt.type, 'expense');
    expect(badDebt.amount, closeTo(14, 1e-6));
    expect(badDebt.currencyCode, 'CNY');
    expect(badDebt.accountId, isNull);
    expect(await s.repo.getAccountBalance(usd), closeTo(22, 1e-6));
  });

  test('H-3：外币支出无账户时「已报销」默认收款按本位币记，不生成虚假坏账', () async {
    final s = await setup();
    final expId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 10,
      currencyCode: 'USD',
      nativeAmount: 70,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '海外消费',
    );
    await ReimburseFlow.applyFromEditor(s.repo, txId: expId, status: 2);
    final tx = (await s.repo.getTransactionById(expId))!;
    expect(tx.slipId, isNotNull);
    final sum = await SlipService.summary(s.repo, tx.slipId!);
    expect(sum.expenseTotal, closeTo(70, 1e-6));
    expect(sum.receiptTotal, closeTo(70, 1e-6));
    expect(sum.diff, closeTo(0, 1e-6));
    expect(sum.settles, isEmpty);
    expect(sum.receipts.single.amount, closeTo(70, 1e-6));
    expect(sum.receipts.single.currencyCode, 'CNY');
  });

  test('H-3：编辑页未手填实收传 0（而非原币 total），外币支出仍按本位币全额收款', () async {
    final s = await setup();
    final expId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 10,
      currencyCode: 'USD',
      nativeAmount: 70,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '海外消费',
    );
    // 旧实现 UI 传 total.abs()=10（原币）→ 被当成 10 CNY 实收，生成 60 坏账。
    await ReimburseFlow.applyFromEditor(s.repo, txId: expId, status: 2, received: 0);
    final tx = (await s.repo.getTransactionById(expId))!;
    final sum = await SlipService.summary(s.repo, tx.slipId!);
    expect(sum.receipts.single.amount, closeTo(70, 1e-6));
    expect(sum.diff, closeTo(0, 1e-6));
    expect(sum.settles, isEmpty);
  });

  test('H-5 收窄：已结清支出仅改备注/日期放行；改金额或换账户仍拦', () async {
    final s = await setup();
    final txId = await s.repo.addTransaction(
      ledgerId: s.ledger,
      type: 'expense',
      amount: 100,
      accountId: s.card,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '差旅',
    );
    await ReimburseFlow.applyFromEditor(
      s.repo,
      txId: txId,
      status: 2,
      received: 100,
      accountId: s.wechat,
      date: DateTime(2026, 12, 21),
    );
    // 仅改备注/日期 → 放行（编辑页保存时会回填 currencyCode/nativeAmount 原值）
    await s.repo.updateTransaction(
      id: txId,
      type: 'expense',
      amount: 100,
      accountId: Value(s.card),
      happenedAt: DateTime(2026, 12, 22, 10),
      note: '差旅-改备注',
      currencyCode: 'CNY',
      nativeAmount: 100,
    );
    final after = (await s.repo.getTransactionById(txId))!;
    expect(after.note, '差旅-改备注');
    expect(after.amount, 100);

    // 改金额仍拦
    await expectLater(
      s.repo.updateTransaction(
        id: txId,
        type: 'expense',
        amount: 90,
        accountId: Value(s.card),
        happenedAt: DateTime(2026, 12, 22, 10),
        note: '差旅-改备注',
      ),
      throwsA(isA<StateError>()),
    );
    // 换账户仍拦
    await expectLater(
      s.repo.updateTransaction(
        id: txId,
        type: 'expense',
        amount: 100,
        accountId: Value(s.wechat),
        happenedAt: DateTime(2026, 12, 22, 10),
        note: '差旅-改备注',
      ),
      throwsA(isA<StateError>()),
    );
    // 改币种仍拦
    await expectLater(
      s.repo.updateTransaction(
        id: txId,
        type: 'expense',
        amount: 100,
        accountId: Value(s.card),
        happenedAt: DateTime(2026, 12, 22, 10),
        note: '差旅-改备注',
        currencyCode: 'USD',
        nativeAmount: 700,
      ),
      throwsA(isA<StateError>()),
    );
    // 取消「不计入收支/预算」仍拦：否则支出全额回统计、收款/补贴仍在 → 重复计
    await expectLater(
      s.repo.updateTransaction(
        id: txId,
        type: 'expense',
        amount: 100,
        accountId: Value(s.card),
        happenedAt: DateTime(2026, 12, 22, 10),
        note: '差旅-改备注',
        excludeFromStats: false,
      ),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      s.repo.updateTransaction(
        id: txId,
        type: 'expense',
        amount: 100,
        accountId: Value(s.card),
        happenedAt: DateTime(2026, 12, 22, 10),
        note: '差旅-改备注',
        excludeFromBudget: false,
      ),
      throwsA(isA<StateError>()),
    );
  });
}
