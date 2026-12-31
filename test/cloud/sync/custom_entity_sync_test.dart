// v0.7 云备份：v0.6 新增本地原生实体（预算转移 / 预算排序 / 借贷记录）以及
// 预算扩展字段，通过 BeeCount Cloud 现有 sync_changes 事件日志做备份/恢复。
// 用 FakeBeeCountCloudProvider 模拟 server 接收/回放原始 change（不经过
// projection；与真实 Cloud 对未知 entity_type 的行为一致）。

import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:beecount/cloud/sync/change_tracker.dart';
import 'package:beecount/cloud/sync/entity_serializer.dart';
import 'package:beecount/cloud/sync/local_settings_sync.dart';
import 'package:beecount/cloud/sync/sync_engine.dart';
import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/loan_store.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/services/billing/merchant_category_memory.dart';
import 'package:beecount/services/transaction/reimbursement_service.dart';

import '_fakes/fake_beecount_cloud_provider.dart';

/// 把 device A 实际推给 Cloud 的 wire change 存进 device B 的“服务端”事件流。
/// 真实的非 projection entity_type 也是被原样存进 sync_changes、再由
/// /sync/pull 原样返回；fake 不做 projection，正好验证客户端原始 payload。
void _storePushed(
  FakeBeeCountCloudProvider from,
  FakeBeeCountCloudProvider to, {
  int fromBatch = 0,
}) {
  for (final batch in from.pushedBatches.skip(fromBatch)) {
    for (final wire in batch) {
      final payload = wire['payload'];
      to.pushFakeChange(
        entityType: wire['entity_type'] as String,
        entitySyncId: wire['entity_sync_id'] as String,
        ledgerId: (wire['ledger_id'] as String?) ?? '',
        action: (wire['action'] as String?) ?? 'upsert',
        payload: payload is Map
            ? Map<String, dynamic>.from(payload)
            : null,
        updatedByDeviceId: 'remote-device',
      );
    }
  }
}

List<String> _pushedTypes(FakeBeeCountCloudProvider p) => [
      for (final batch in p.pushedBatches)
        for (final wire in batch) wire['entity_type'] as String
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BeeDatabase dbA;
  late ChangeTracker trackerA;
  late LocalRepository repoA;
  late FakeBeeCountCloudProvider providerA;
  late SyncEngine engineA;
  late int ledgerA;

  Future<void> setUpDeviceA() async {
    SharedPreferences.setMockInitialValues({});
    dbA = BeeDatabase.forTesting(NativeDatabase.memory());
    trackerA = ChangeTracker(dbA);
    repoA = LocalRepository(dbA, changeTracker: trackerA);
    providerA = FakeBeeCountCloudProvider();
    engineA = SyncEngine(
      db: dbA,
      provider: providerA,
      changeTracker: trackerA,
      repo: repoA,
    );
    ledgerA = await dbA.into(dbA.ledgers).insert(LedgersCompanion.insert(
          name: '同步账本',
          currency: const Value('CNY'),
          syncId: const Value('ledger-sync-1'),
        ));
  }

  Future<({BeeDatabase db, LocalRepository repo, SyncEngine engine,
      FakeBeeCountCloudProvider provider, int ledgerId})> newDeviceB() async {
    // 清掉 A 的本地偏好（cursor / budget_order 等），模拟另一台设备。
    SharedPreferences.setMockInitialValues({});
    final dbB = BeeDatabase.forTesting(NativeDatabase.memory());
    final trackerB = ChangeTracker(dbB);
    final repoB = LocalRepository(dbB, changeTracker: trackerB);
    final providerB = FakeBeeCountCloudProvider(deviceId: 'device-b');
    final engineB = SyncEngine(
      db: dbB,
      provider: providerB,
      changeTracker: trackerB,
      repo: repoB,
    );
    final ledgerB = await dbB.into(dbB.ledgers).insert(LedgersCompanion.insert(
          name: '同步账本',
          currency: const Value('CNY'),
          syncId: const Value('ledger-sync-1'),
        ));
    return (
      db: dbB,
      repo: repoB,
      engine: engineB,
      provider: providerB,
      ledgerId: ledgerB,
    );
  }

  setUp(setUpDeviceA);
  tearDown(() async {
    await dbA.close();
  });

  test('预算转移 + 预算排序：push 原始 wire → 新设备 pull 恢复 → 删除同步',
      () async {
    final b1 = await repoA.createBudget(
        ledgerId: ledgerA, type: 'total', amount: 100);
    final b2 = await repoA.createBudget(
        ledgerId: ledgerA, type: 'total', amount: 200);
    final b1Row = await (dbA.select(dbA.budgets)
          ..where((b) => b.id.equals(b1)))
        .getSingle();
    final b2Row = await (dbA.select(dbA.budgets)
          ..where((b) => b.id.equals(b2)))
        .getSingle();
    // 排序 [b2, b1] → 记录 budget_order 变更。
    await repoA.saveBudgetOrder(ledgerA, [b2, b1]);
    final tId = await repoA.createBudgetTransfer(
      ledgerId: ledgerA,
      fromBudgetId: b1,
      toBudgetId: b2,
      amount: 30,
      periodKey: '2026-12',
      note: '调增',
    );
    await engineA.push('$ledgerA');

    expect(_pushedTypes(providerA), contains('budget_transfer'));
    expect(_pushedTypes(providerA), contains('budget_order'));
    final transferWire = providerA.pushedBatches
        .expand((b) => b)
        .firstWhere((w) => w['entity_type'] == 'budget_transfer');
    expect(transferWire['action'], 'upsert');
    final transferPayload =
        Map<String, dynamic>.from(transferWire['payload'] as Map);
    expect(transferPayload['ledgerSyncId'], 'ledger-sync-1');
    expect(transferPayload['fromBudgetId'], b1Row.syncId);
    expect(transferPayload['toBudgetId'], b2Row.syncId);
    expect(transferPayload['amount'], 30);
    expect(transferPayload['periodKey'], '2026-12');
    expect(transferPayload['note'], '调增');
    // 排序 payload 用预算 syncId，不是本机 int id。
    final orderWire = providerA.pushedBatches
        .expand((b) => b)
        .firstWhere((w) => w['entity_type'] == 'budget_order');
    final orderPayload = Map<String, dynamic>.from(orderWire['payload'] as Map);
    expect(orderPayload['ledgerSyncId'], 'ledger-sync-1');
    expect(orderPayload['budgetIds'], [b2Row.syncId, b1Row.syncId]);

    // ---- 新设备 B 首次登录：cursor=0，从事件日志恢复 ----
    final B = await newDeviceB();
    addTearDown(() async => B.db.close());
    _storePushed(providerA, B.provider);
    await B.engine.pull('');

    final budgetsB = await (B.db.select(B.db.budgets)
          ..where((b) => b.ledgerId.equals(B.ledgerId)))
        .get();
    final b1B = budgetsB.singleWhere((b) => b.syncId == b1Row.syncId);
    final b2B = budgetsB.singleWhere((b) => b.syncId == b2Row.syncId);
    final transfersB = await B.repo.getBudgetTransfers(B.ledgerId);
    expect(transfersB, hasLength(1));
    final t = transfersB.single;
    expect(t.fromBudgetId, b1B.id);
    expect(t.toBudgetId, b2B.id);
    expect(t.amount, 30);
    expect(t.periodKey, '2026-12');
    expect(t.note, '调增');
    expect(await B.repo.countBudgetTransfers(B.ledgerId), 1);
    // 预算转移净额生效：b1 有效预算 100-30=70，b2 200+30=230。
    final flowB = await B.repo.getBudgetTransferFlow(b1B.id, '2026-12');
    expect(flowB.incoming, 0);
    expect(flowB.outgoing, 30);
    final usageB =
        await B.repo.getBudgetUsage(b1B.id, DateTime(2026, 12, 28));
    expect(usageB.budget, 70);
    // 预算排序按 syncId 映射回 B 的本地 id。
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('budget_order_${B.ledgerId}'),
        ['${b2B.id}', '${b1B.id}']);

    // ---- A 删除转移 → B 增量 pull 删除 ----
    final beforeDelete = providerA.pushedBatches.length;
    await repoA.deleteBudgetTransfer(tId);
    await engineA.push('$ledgerA');
    expect(
        providerA.pushedBatches
            .skip(beforeDelete)
            .expand((b) => b)
            .where((w) =>
                w['entity_type'] == 'budget_transfer' &&
                w['action'] == 'delete'),
        hasLength(1));
    _storePushed(providerA, B.provider, fromBatch: beforeDelete);
    await B.engine.pull('');
    expect(await B.repo.getBudgetTransfers(B.ledgerId), isEmpty);
    expect(await B.repo.countBudgetTransfers(B.ledgerId), 0);
    expect((await B.repo.getBudgetUsage(b1B.id, DateTime(2026, 12, 28))).budget,
        100);
  });

  test('旧版本地数据升级后补登：无 syncId 映射的预算转移 / 预算排序也能上云',
      () async {
    final b1 = await repoA.createBudget(
        ledgerId: ledgerA, type: 'total', amount: 100);
    final b2 = await repoA.createBudget(
        ledgerId: ledgerA, type: 'total', amount: 200);
    final b1Row = await (dbA.select(dbA.budgets)
          ..where((b) => b.id.equals(b1)))
        .getSingle();
    final b2Row = await (dbA.select(dbA.budgets)
          ..where((b) => b.id.equals(b2)))
        .getSingle();
    // 模拟 v0.6 旧数据：raw 表有行，但没有 sync_entity_ids / local_changes。
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final legacyTransferId = await dbA.customInsert(
      'INSERT INTO budget_transfers '
      '(ledger_id, from_budget_id, to_budget_id, amount, period_key, note, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        Variable<int>(ledgerA),
        Variable<int>(b1),
        Variable<int>(b2),
        Variable<double>(25),
        Variable<String>('2026-12'),
        Variable<String>('旧数据'),
        Variable<int>(nowSec),
        Variable<int>(nowSec),
      ],
      updates: const {},
    );
    // 模拟 v0.6 旧排序偏好：prefs 有顺序，但没有映射/变更记录。
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('budget_order_$ledgerA', ['$b2', '$b1']);
    expect(
        await dbA.customSelect('SELECT COUNT(*) AS c FROM sync_entity_ids')
            .getSingle()
            .then((r) => (r.data['c'] as num).toInt()),
        0);

    await engineA.push('$ledgerA');

    expect(_pushedTypes(providerA), contains('budget_transfer'));
    expect(_pushedTypes(providerA), contains('budget_order'));
    // 映射已建立，重复 push 不会重复补登。
    final countAfter = providerA.pushedBatches
        .expand((b) => b)
        .where((w) => w['entity_type'] == 'budget_transfer')
        .length;
    await engineA.push('$ledgerA');
    expect(
        providerA.pushedBatches
            .expand((b) => b)
            .where((w) => w['entity_type'] == 'budget_transfer')
            .length,
        countAfter);

    final B = await newDeviceB();
    addTearDown(() async => B.db.close());
    _storePushed(providerA, B.provider);
    await B.engine.pull('');
    final transfersB = await B.repo.getBudgetTransfers(B.ledgerId);
    expect(transfersB, hasLength(1));
    expect(transfersB.single.amount, 25);
    expect(transfersB.single.note, '旧数据');
    final budgetsB = await (B.db.select(B.db.budgets)
          ..where((b) => b.ledgerId.equals(B.ledgerId)))
        .get();
    final b1B = budgetsB.singleWhere((b) => b.syncId == b1Row.syncId);
    final b2B = budgetsB.singleWhere((b) => b.syncId == b2Row.syncId);
    expect(transfersB.single.fromBudgetId, b1B.id);
    expect(transfersB.single.toBudgetId, b2B.id);
    final prefsB = await SharedPreferences.getInstance();
    expect(prefsB.getStringList('budget_order_${B.ledgerId}'),
        ['${b2B.id}', '${b1B.id}']);
    expect(legacyTransferId, greaterThan(0));
  });

  test('借贷记录：创建 / 修改 / 删除经事件日志同步到新设备', () async {
    final bankA = await repoA.createAccount(
      ledgerId: ledgerA,
      name: '招商银行',
      type: 'bank_card',
      currency: 'CNY',
      initialBalance: 5000,
    );
    await repoA.getTransferCategory();
    final storeA = LoanStore(repoA);
    final loanId = await storeA.createLoan(
      ledgerId: ledgerA,
      direction: LoanDirection.lend,
      counterparty: '张三',
      principal: 500,
      fundsAccountId: bankA,
      happenedAt: DateTime(2026, 12, 1),
      dueDate: DateTime(2027, 1, 1),
      note: '周转',
    );
    await engineA.push('$ledgerA');
    final types = _pushedTypes(providerA);
    expect(types, contains('loan_record'));
    expect(types, contains('account'));
    expect(types, contains('transaction'));
    final loanWire = providerA.pushedBatches
        .expand((b) => b)
        .firstWhere((w) => w['entity_type'] == 'loan_record');
    final loanPayload = Map<String, dynamic>.from(loanWire['payload'] as Map);
    expect(loanPayload['counterparty'], '张三');
    expect(loanPayload['principal'], 500);
    expect(loanPayload['accountId'], isNotNull);
    expect(loanPayload['loanAccountId'], isNotNull);
    expect(loanPayload['openingTransactionId'], isNotNull);

    final B = await newDeviceB();
    addTearDown(() async => B.db.close());
    _storePushed(providerA, B.provider);
    await B.engine.pull('');
    final storeB = LoanStore(B.repo);
    final loansB = await storeB.listLoans(B.ledgerId);
    expect(loansB, hasLength(1));
    final loanB = loansB.single;
    expect(loanB.counterparty, '张三');
    expect(loanB.principal, 500);
    expect(loanB.outstanding, 500);
    expect(loanB.eventCount, 1);
    expect(loanB.note, '周转');
    expect(loanB.dueDate, DateTime(2027, 1, 1));
    expect(loanB.accountName, '招商银行');
    final hiddenB = await B.repo.getAccount(loanB.loanAccountId);
    expect(hiddenB?.type, 'receivable');
    expect(hiddenB?.hidden, isTrue);
    expect(loanB.openingTransactionId, greaterThan(0));

    // 修改对方 / 到期日 / 备注。
    final beforeUpdate = providerA.pushedBatches.length;
    await storeA.updateLoanInfo(
      loan: (await storeA.getLoan(loanId))!,
      counterparty: '李四',
      dueDate: DateTime(2027, 2, 1),
      note: '更新备注',
    );
    await engineA.push('$ledgerA');
    expect(
        providerA.pushedBatches
            .skip(beforeUpdate)
            .expand((b) => b)
            .where((w) =>
                w['entity_type'] == 'loan_record' &&
                w['action'] == 'upsert'),
        isNotEmpty);
    _storePushed(providerA, B.provider, fromBatch: beforeUpdate);
    await B.engine.pull('');
    final updatedB = (await storeB.listLoans(B.ledgerId)).single;
    expect(updatedB.counterparty, '李四');
    expect(updatedB.note, '更新备注');
    expect(updatedB.dueDate, DateTime(2027, 2, 1));

    // 删除借贷：关联流水 / 隐藏往来账户 / 记录一起从 B 消失。
    final beforeDelete = providerA.pushedBatches.length;
    await storeA.deleteLoan(loanId);
    await engineA.push('$ledgerA');
    _storePushed(providerA, B.provider, fromBatch: beforeDelete);
    await B.engine.pull('');
    expect(await storeB.listLoans(B.ledgerId), isEmpty);
    expect(await B.repo.getAccount(hiddenB!.id), isNull);
  });

  test('预算扩展字段：随原始 payload 同步；快照缺键不覆盖本地；显式 null 可清空',
      () async {
    await repoA.createCategory(
      name: '提现',
      kind: 'transfer',
      icon: 'account_balance_wallet',
      sortOrder: 0,
      syncId: 'transfer-withdraw-sync',
    );
    final budgetId = await repoA.createBudgetAdvanced(
      ledgerId: ledgerA,
      type: 'total',
      amount: 300,
      name: '餐饮计划',
      startMonth: '2026-01',
      endMonth: '2026-12',
      statType: 'expense',
      minAmount: 10,
      maxAmount: 200,
      categoryIds: '["cat-a","cat-b"]',
    );
    final budgetRow = await (dbA.select(dbA.budgets)
          ..where((b) => b.id.equals(budgetId)))
        .getSingle();
    // serializer 对可空扩展字段显式带 null（清空动作也能同步）。
    final plain = budgetRow.copyWith(
      name: const Value(null),
      categoryIds: const Value(null),
    );
    final serialized = EntitySerializer.serializeBudget(plain,
        ledgerSyncId: 'ledger-sync-1');
    expect(serialized.containsKey('name'), isTrue);
    expect(serialized['name'], isNull);
    expect(serialized.containsKey('categoryIds'), isTrue);
    expect(serialized['categoryIds'], isNull);

    await engineA.push('$ledgerA');
    final B = await newDeviceB();
    addTearDown(() async => B.db.close());
    _storePushed(providerA, B.provider);
    await B.engine.pull('');
    // 转账分类（kind=transfer）也随 category 用户级变更恢复。
    final catB = await (B.db.select(B.db.categories)
          ..where((c) => c.syncId.equals('transfer-withdraw-sync')))
        .getSingleOrNull();
    expect(catB, isNotNull);
    expect(catB!.kind, 'transfer');
    expect(catB.name, '提现');
    final bB = await (B.db.select(B.db.budgets)
          ..where((b) => b.syncId.equals(budgetRow.syncId!)))
        .getSingle();
    expect(bB.name, '餐饮计划');
    expect(bB.startMonth, '2026-01');
    expect(bB.endMonth, '2026-12');
    expect(bB.statType, 'expense');
    expect(bB.minAmount, 10);
    expect(bB.maxAmount, 200);
    expect(bB.categoryIds, '["cat-a","cat-b"]');

    // 模拟 /sync/full 快照里的预算（旧 projection 只有基础字段，缺扩展键）。
    final snapshotChange = B.provider.pushFakeChange(
      entityType: 'budget',
      entitySyncId: budgetRow.syncId!,
      ledgerId: 'ledger-sync-1',
      payload: {
        'syncId': budgetRow.syncId,
        'ledgerSyncId': 'ledger-sync-1',
        'type': 'total',
        'amount': 400,
        'period': 'monthly',
        'startDay': 1,
        'enabled': true,
      },
    );
    await B.engine.pull('');
    var afterSnapshot = await (B.db.select(B.db.budgets)
          ..where((b) => b.syncId.equals(budgetRow.syncId!)))
        .getSingle();
    expect(afterSnapshot.amount, 400);
    expect(afterSnapshot.name, '餐饮计划', reason: '快照缺键应保留本地扩展字段');
    expect(afterSnapshot.startMonth, '2026-01');
    expect(afterSnapshot.endMonth, '2026-12');
    expect(afterSnapshot.minAmount, 10);
    expect(afterSnapshot.maxAmount, 200);
    expect(afterSnapshot.categoryIds, '["cat-a","cat-b"]');

    // 显式 null（另一台 Android 设备清空名称）→ 覆盖清空。
    B.provider.pushFakeChange(
      entityType: 'budget',
      entitySyncId: budgetRow.syncId!,
      ledgerId: 'ledger-sync-1',
      payload: {
        'syncId': budgetRow.syncId,
        'ledgerSyncId': 'ledger-sync-1',
        'type': 'total',
        'amount': 400,
        'period': 'monthly',
        'startDay': 1,
        'enabled': true,
        'name': null,
        'startMonth': null,
        'endMonth': null,
        'statType': 'expense',
        'minAmount': null,
        'maxAmount': null,
        'categoryIds': null,
      },
    );
    await B.engine.pull('');
    afterSnapshot = await (B.db.select(B.db.budgets)
          ..where((b) => b.syncId.equals(budgetRow.syncId!)))
        .getSingle();
    expect(afterSnapshot.name, isNull);
    expect(afterSnapshot.startMonth, isNull);
    expect(afterSnapshot.endMonth, isNull);
    expect(afterSnapshot.minAmount, isNull);
    expect(afterSnapshot.maxAmount, isNull);
    expect(afterSnapshot.categoryIds, isNull);
    expect(snapshotChange.changeId, greaterThan(0));
  });

  test('报销字段随 transaction 原始 payload 同步到新设备', () async {
    final cat = await repoA.createCategory(
        name: '医疗', kind: 'expense', syncId: 'cat-med');
    final acc = await repoA.createAccount(
      ledgerId: ledgerA,
      name: '现金',
      type: 'cash',
      currency: 'CNY',
      initialBalance: 1000,
    );
    await repoA.addTransaction(
      ledgerId: ledgerA,
      type: 'expense',
      amount: 100,
      categoryId: cat,
      accountId: acc,
      happenedAt: DateTime(2026, 12, 10, 9),
      note: '报销测试',
      reimbursementStatus: 1,
      reimbursedAmount: 20,
    );
    await engineA.push('$ledgerA');
    final wire = providerA.pushedBatches
        .expand((b) => b)
        .firstWhere((w) => w['entity_type'] == 'transaction');
    final payload = Map<String, dynamic>.from(wire['payload'] as Map);
    expect(payload['reimbursementStatus'], 1);
    expect(payload['reimbursedAmount'], 20);

    final B = await newDeviceB();
    addTearDown(() async => B.db.close());
    _storePushed(providerA, B.provider);
    await B.engine.pull('');
    final txB = await (B.db.select(B.db.transactions)
          ..where((t) => t.syncId.equals(payload['syncId'] as String)))
        .getSingle();
    expect(txB.note, '报销测试');
    expect(txB.reimbursementStatus, 1);
    expect(txB.reimbursedAmount, 20);
  });

  test('退款关联：随事件日志同步到新设备，删除退款后关联同步清除', () async {
    final cat = await repoA.createCategory(
        name: '餐饮', kind: 'expense', syncId: 'cat-food');
    final acc = await repoA.createAccount(
      ledgerId: ledgerA,
      name: '招行',
      type: 'bank_card',
      currency: 'CNY',
      initialBalance: 1000,
    );
    final originalId = await repoA.addTransaction(
      ledgerId: ledgerA,
      type: 'expense',
      amount: 100,
      categoryId: cat,
      accountId: acc,
      happenedAt: DateTime(2026, 12, 10, 9),
      note: '午饭',
    );
    final refundId = await repoA.addTransaction(
      ledgerId: ledgerA,
      type: 'income',
      amount: 30,
      categoryId: cat,
      accountId: acc,
      happenedAt: DateTime(2026, 12, 10, 12),
      note: '退款 · 午饭',
      refundOfTxId: originalId,
    );
    final originalA = (await repoA.getTransactionById(originalId))!;
    final refundA = (await repoA.getTransactionById(refundId))!;
    await engineA.push('$ledgerA');

    expect(_pushedTypes(providerA), contains('transaction_refund_link'));
    final linkWire = providerA.pushedBatches
        .expand((b) => b)
        .firstWhere((w) => w['entity_type'] == 'transaction_refund_link');
    final linkPayload = Map<String, dynamic>.from(linkWire['payload'] as Map);
    expect(linkPayload['ledgerSyncId'], 'ledger-sync-1');
    expect(linkPayload['refundTransactionSyncId'], refundA.syncId);
    expect(linkPayload['originalTransactionSyncId'], originalA.syncId);

    final B = await newDeviceB();
    addTearDown(() async => B.db.close());
    _storePushed(providerA, B.provider);
    await B.engine.pull('');

    final originalB = await (B.db.select(B.db.transactions)
          ..where((t) => t.syncId.equals(originalA.syncId!)))
        .getSingle();
    final refundB = await (B.db.select(B.db.transactions)
          ..where((t) => t.syncId.equals(refundA.syncId!)))
        .getSingle();
    expect(refundB.refundOfTxId, originalB.id);
    expect(refundB.note, '退款 · 午饭');

    // 有退款的原账单不能直接删。
    expect(
      () => repoA.deleteTransaction(originalId),
      throwsA(isA<StateError>()),
    );

    // 删除退款：新设备上的退款流水和关联一起消失/清除。
    final beforeDelete = providerA.pushedBatches.length;
    await repoA.deleteTransaction(refundId);
    await engineA.push('$ledgerA');
    expect(
      providerA.pushedBatches
          .skip(beforeDelete)
          .expand((b) => b)
          .where((w) =>
              w['entity_type'] == 'transaction_refund_link' &&
              w['action'] == 'delete'),
      isNotEmpty,
    );
    _storePushed(providerA, B.provider, fromBatch: beforeDelete);
    await B.engine.pull('');
    final refundAfter = await (B.db.select(B.db.transactions)
          ..where((t) => t.syncId.equals(refundA.syncId!)))
        .getSingleOrNull();
    expect(refundAfter, isNull);
    final linked = await (B.db.select(B.db.transactions)
          ..where((t) => t.refundOfTxId.isNotNull()))
        .get();
    expect(linked, isEmpty);
  });

  test('报销关联：跨账户报销收入随事件日志同步到新设备并保留原支出关联', () async {
    final cat = await repoA.createCategory(
        name: '出差', kind: 'expense', syncId: 'cat-travel');
    final credit = await repoA.createAccount(
      ledgerId: ledgerA,
      name: '招行信用卡',
      type: 'credit_card',
      currency: 'CNY',
      initialBalance: 0,
    );
    final wechat = await repoA.createAccount(
      ledgerId: ledgerA,
      name: '微信零钱',
      type: 'cash',
      currency: 'CNY',
      initialBalance: 0,
      syncId: 'acc-wechat',
    );
    final expenseId = await repoA.addTransaction(
      ledgerId: ledgerA,
      type: 'expense',
      amount: 100,
      categoryId: cat,
      accountId: credit,
      happenedAt: DateTime(2026, 12, 20, 9),
      note: '出差打车',
    );
    await repoA.updateTransaction(
      id: expenseId,
      type: 'expense',
      amount: 100,
      categoryId: cat,
      note: '出差打车',
      reimbursementStatus: 2,
      reimbursedAmount: 100,
    );
    await ReimbursementService.syncIncome(
        repo: repoA, expenseId: expenseId, accountId: wechat);
    final income = await repoA.getReimbursementIncomeForExpense(expenseId);
    expect(income, isNotNull);
    final originalA = (await repoA.getTransactionById(expenseId))!;
    await engineA.push('$ledgerA');

    expect(_pushedTypes(providerA), contains('transaction_reimbursement_link'));
    final linkWire = providerA.pushedBatches
        .expand((b) => b)
        .firstWhere(
            (w) => w['entity_type'] == 'transaction_reimbursement_link');
    final linkPayload = Map<String, dynamic>.from(linkWire['payload'] as Map);
    expect(linkPayload['ledgerSyncId'], 'ledger-sync-1');
    expect(linkPayload['reimbursementTransactionSyncId'], income!.syncId);
    expect(linkPayload['originalTransactionSyncId'], originalA.syncId);

    final B = await newDeviceB();
    addTearDown(() async => B.db.close());
    _storePushed(providerA, B.provider);
    await B.engine.pull('');

    final originalB = await (B.db.select(B.db.transactions)
          ..where((t) => t.syncId.equals(originalA.syncId!)))
        .getSingle();
    final incomeB = await (B.db.select(B.db.transactions)
          ..where((t) => t.syncId.equals(income.syncId!)))
        .getSingle();
    expect(incomeB.reimbursementOfTxId, originalB.id);
    expect(incomeB.type, 'income');
    expect(incomeB.amount, 100);
    expect(incomeB.excludeFromStats, isTrue);
    expect(incomeB.excludeFromBudget, isTrue);
    expect(incomeB.accountId, isNotNull);

    // 删除原支出：关联报销收入与关联记录一起同步清理。
    final beforeDelete = providerA.pushedBatches.length;
    await repoA.deleteTransaction(expenseId);
    await engineA.push('$ledgerA');
    _storePushed(providerA, B.provider, fromBatch: beforeDelete);
    await B.engine.pull('');
    final linked = await (B.db.select(B.db.transactions)
          ..where((t) => t.reimbursementOfTxId.isNotNull()))
        .get();
    expect(linked, isEmpty);
  });

  test('预算追踪配置：自定义预算与隐藏预算随事件日志同步并按 syncId 映射回本地 id',
      () async {
    final cat = await repoA.createCategory(
        name: '餐饮', kind: 'expense', syncId: 'cat-budget-track');
    final budgetId = await repoA.createBudget(
        ledgerId: ledgerA, type: 'category', amount: 800, categoryId: cat);
    final budgetRow = await (dbA.select(dbA.budgets)
          ..where((b) => b.id.equals(budgetId)))
        .getSingle();
    final prefsA = await SharedPreferences.getInstance();
    await prefsA.setString(
      'budget_track_config_$ledgerA',
      jsonEncode({
        'showDaily': false,
        'hiddenCategoryBudgetIds': [budgetId],
        'customBudgets': [
          {
            'id': 'custom-breakfast',
            'name': '早餐',
            'amount': 25.0,
            'period': 'daily',
            'categoryId': cat,
            'categoryName': '餐饮',
          }
        ],
      }),
    );
    await markBudgetTrackConfigChanged(dbA, ledgerA);
    await engineA.push('$ledgerA');

    expect(_pushedTypes(providerA), contains('budget_track_config'));
    final wire = providerA.pushedBatches
        .expand((b) => b)
        .firstWhere((w) => w['entity_type'] == 'budget_track_config');
    final payload = Map<String, dynamic>.from(wire['payload'] as Map);
    expect(payload['ledgerSyncId'], 'ledger-sync-1');
    expect(payload['showDaily'], false);
    expect(payload['hiddenCategoryBudgetSyncIds'], [budgetRow.syncId]);
    final custom = (payload['customBudgets'] as List).single as Map;
    expect(custom['id'], 'custom-breakfast');
    expect(custom['categorySyncId'], 'cat-budget-track');

    final B = await newDeviceB();
    addTearDown(() async => B.db.close());
    _storePushed(providerA, B.provider);
    await B.engine.pull('');

    final catB = await (B.db.select(B.db.categories)
          ..where((c) => c.syncId.equals('cat-budget-track')))
        .getSingle();
    final budgetB = await (B.db.select(B.db.budgets)
          ..where((b) => b.syncId.equals(budgetRow.syncId!)))
        .getSingle();
    final prefsB = await SharedPreferences.getInstance();
    final rawB = prefsB.getString('budget_track_config_${B.ledgerId}');
    expect(rawB, isNotNull);
    final configB = jsonDecode(rawB!) as Map<String, dynamic>;
    expect(configB['showDaily'], false);
    expect(configB['hiddenCategoryBudgetIds'], [budgetB.id]);
    final customB = (configB['customBudgets'] as List).single as Map;
    expect(customB['id'], 'custom-breakfast');
    expect(customB['name'], '早餐');
    expect(customB['amount'], 25);
    expect(customB['period'], 'daily');
    expect(customB['categoryId'], catB.id);
    expect(customB['categoryName'], '餐饮');
  });

  test('商家分类记忆：随事件日志同步到新设备并可直接 lookup 命中', () async {
    final cat = await repoA.createCategory(
        name: '餐饮', kind: 'expense', syncId: 'cat-merchant');
    final remembered = await MerchantCategoryMemory.remember(
      ledgerId: ledgerA,
      note: '星巴克咖啡',
      categoryId: cat,
      categoryName: '餐饮',
    );
    expect(remembered, isTrue);
    await markMerchantMemoryChanged(dbA, ledgerA);
    await engineA.push('$ledgerA');

    expect(_pushedTypes(providerA), contains('merchant_category_memory'));
    final wire = providerA.pushedBatches
        .expand((b) => b)
        .firstWhere((w) => w['entity_type'] == 'merchant_category_memory');
    final payload = Map<String, dynamic>.from(wire['payload'] as Map);
    expect(payload['ledgerSyncId'], 'ledger-sync-1');
    final entries = Map<String, dynamic>.from(payload['entries'] as Map);
    final entry = Map<String, dynamic>.from(
        entries[MerchantCategoryMemory.normalize('星巴克咖啡')] as Map);
    expect(entry['categorySyncId'], 'cat-merchant');
    expect(entry['name'], '餐饮');

    final B = await newDeviceB();
    addTearDown(() async => B.db.close());
    _storePushed(providerA, B.provider);
    await B.engine.pull('');

    final catB = await (B.db.select(B.db.categories)
          ..where((c) => c.syncId.equals('cat-merchant')))
        .getSingle();
    final hit = await MerchantCategoryMemory.lookup(
      ledgerId: B.ledgerId,
      note: '星巴克咖啡',
    );
    expect(hit, catB.id);
  });

  test('升级前已有的退款关联 / 预算追踪配置 / 商家分类记忆：首次 push 自动补登',
      () async {
    final cat = await repoA.createCategory(
        name: '餐饮', kind: 'expense', syncId: 'cat-legacy-new');
    final acc = await repoA.createAccount(
      ledgerId: ledgerA,
      name: '现金',
      type: 'cash',
      currency: 'CNY',
      initialBalance: 500,
    );
    final budgetId = await repoA.createBudget(
        ledgerId: ledgerA, type: 'category', amount: 500, categoryId: cat);
    final originalId = await repoA.addTransaction(
      ledgerId: ledgerA,
      type: 'expense',
      amount: 80,
      categoryId: cat,
      accountId: acc,
      happenedAt: DateTime(2026, 12, 11, 9),
      note: '晚饭',
    );
    final refundId = await repoA.addTransaction(
      ledgerId: ledgerA,
      type: 'income',
      amount: 20,
      categoryId: cat,
      accountId: acc,
      happenedAt: DateTime(2026, 12, 11, 10),
      note: '退款 · 晚饭',
      refundOfTxId: originalId,
    );
    // 模拟旧版本：退款关联仅有本地字段，没有 sync_entity_ids / local_changes。
    await (dbA.delete(dbA.localChanges)
          ..where((c) => c.entityType.equals('transaction_refund_link')))
        .go();
    await dbA.customStatement(
        "DELETE FROM sync_entity_ids WHERE entity_type = 'transaction_refund_link'");
    final prefsA = await SharedPreferences.getInstance();
    await prefsA.setString(
      'budget_track_config_$ledgerA',
      jsonEncode({
        'showDaily': true,
        'hiddenCategoryBudgetIds': <int>[],
        'customBudgets': [
          {
            'id': 'legacy-custom',
            'name': '零食',
            'amount': 50.0,
            'period': 'monthly',
            'categoryId': cat,
            'categoryName': '餐饮',
          }
        ],
      }),
    );
    await MerchantCategoryMemory.remember(
      ledgerId: ledgerA,
      note: '老商家',
      categoryId: cat,
      categoryName: '餐饮',
    );

    await engineA.push('$ledgerA');
    final types = _pushedTypes(providerA);
    expect(types, contains('transaction_refund_link'));
    expect(types, contains('budget_track_config'));
    expect(types, contains('merchant_category_memory'));

    // 已补登后重复 push 不会重复推。
    final countAfter = types.length;
    await engineA.push('$ledgerA');
    expect(_pushedTypes(providerA).length, countAfter);

    final B = await newDeviceB();
    addTearDown(() async => B.db.close());
    _storePushed(providerA, B.provider);
    await B.engine.pull('');
    final refundB = await (B.db.select(B.db.transactions)
          ..where((t) => t.note.equals('退款 · 晚饭')))
        .getSingle();
    final originalA = (await repoA.getTransactionById(originalId))!;
    final originalB = await (B.db.select(B.db.transactions)
          ..where((t) => t.syncId.equals(originalA.syncId!)))
        .getSingle();
    expect(refundB.id, greaterThan(0));
    expect(refundB.refundOfTxId, originalB.id);
    final catB = await (B.db.select(B.db.categories)
          ..where((c) => c.syncId.equals('cat-legacy-new')))
        .getSingle();
    expect(
      await MerchantCategoryMemory.lookup(
          ledgerId: B.ledgerId, note: '老商家'),
      catB.id,
    );
    final prefsB = await SharedPreferences.getInstance();
    final rawB = prefsB.getString('budget_track_config_${B.ledgerId}');
    expect(rawB, isNotNull);
    final customB =
        ((jsonDecode(rawB!) as Map)['customBudgets'] as List).single as Map;
    expect(customB['id'], 'legacy-custom');
    expect(customB['categoryId'], catB.id);
    expect(refundId, greaterThan(0));
    expect(budgetId, greaterThan(0));
  });
}
