// v49：优惠金额的云同步回归。
// - 入库/编辑带 discountAmount 后，change tracker 登记 transaction_relation；
// - serializeTxRelationV45 的 payload 带 `discount`；
// - applyTxRelationV45 把对端 discount 写回本地流水，action=delete 清空优惠。
import 'package:drift/drift.dart' show Value, OrderingTerm;
import 'package:drift/native.dart';
import 'package:flutter_cloud_sync/flutter_cloud_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:beecount/cloud/sync/change_tracker.dart';
import 'package:beecount/cloud/sync/custom_sync_types.dart';
import 'package:beecount/cloud/sync/local_settings_sync.dart';
import 'package:beecount/cloud/sync/sync_engine.dart';
import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';

import '_fakes/fake_beecount_cloud_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late BeeDatabase db;
  late ChangeTracker tracker;
  late LocalRepository repo;
  late SyncEngine sync;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    tracker = ChangeTracker(db);
    repo = LocalRepository(db, changeTracker: tracker);
    sync = SyncEngine(
        db: db,
        provider: FakeBeeCountCloudProvider(),
        changeTracker: tracker,
        repo: repo);
    await db.into(db.ledgers).insert(LedgersCompanion.insert(
        name: 'A', currency: const Value('CNY'), syncId: const Value('ledger-a')));
  });

  tearDown(() => db.close());

  Future<List<LocalChange>> relationChanges() => (db.select(db.localChanges)
        ..where((c) => c.entityType.equals(kTxRelationSyncEntity))
        ..orderBy([(c) => OrderingTerm.asc(c.id)]))
      .get();

  test('新建带优惠：discountAmount 落库，登记 transaction_relation 且序列化带 discount',
      () async {
    final id = await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 19,
      happenedAt: DateTime(2026, 12, 27, 12),
      discountAmount: 1,
    );
    final tx = (await repo.getTransactionById(id))!;
    expect(tx.amount, 19);
    expect(tx.discountAmount, 1);
    expect(tx.syncId, isNotNull);

    // 记录保存后登记 transaction_relation（与 recording_save 保存后调用一致）。
    await markTxRelationChanged(db, tx);
    final changes = await relationChanges();
    expect(changes.length, 1);
    expect(changes.single.entitySyncId, tx.syncId);
    expect(changes.single.ledgerId, 1);
    expect(changes.single.action, 'upsert');

    final payload = await sync.serializeTxRelationV45(id);
    expect(payload['txSyncId'], tx.syncId);
    expect(payload['discount'], 1.0);
  });

  test('无优惠流水：serialize 的 discount 为 null，不误写 0', () async {
    final id = await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 19,
      happenedAt: DateTime(2026, 12, 27, 12),
    );
    final payload = await sync.serializeTxRelationV45(id);
    expect(payload['discount'], isNull);
  });

  test('编辑清空优惠 clearDiscountAmount=true → 库内 NULL，序列化为 null', () async {
    final id = await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 19,
      happenedAt: DateTime(2026, 12, 27, 12),
      discountAmount: 1,
    );
    await repo.updateTransaction(
      id: id,
      type: 'expense',
      amount: 19,
      clearDiscountAmount: true,
      discountAmount: null,
    );
    expect((await repo.getTransactionById(id))!.discountAmount, isNull);
    final payload = await sync.serializeTxRelationV45(id);
    expect(payload['discount'], isNull);
  });

  test('编辑保留/修改优惠：discountAmount 更新且未清空', () async {
    final id = await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 19,
      happenedAt: DateTime(2026, 12, 27, 12),
      discountAmount: 1,
    );
    await repo.updateTransaction(
        id: id, type: 'expense', amount: 19, discountAmount: 2.5);
    final tx = (await repo.getTransactionById(id))!;
    expect(tx.discountAmount, 2.5);
    expect(tx.amount, 19);
    expect((await sync.serializeTxRelationV45(id))['discount'], 2.5);
  });

  test('applyTxRelationV45：对端 discount 写回本地，delete 事件清空优惠', () async {
    final id = await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 19,
      happenedAt: DateTime(2026, 12, 27, 12),
      syncId: 'tx-remote',
    );
    expect((await repo.getTransactionById(id))!.discountAmount, isNull);

    await sync.applyTxRelationV45(const BeeCountCloudSyncChange(
      changeId: 1,
      ledgerId: 'ledger-a',
      entityType: kTxRelationSyncEntity,
      entitySyncId: 'tx-remote',
      action: 'upsert',
      payload: {'discount': 2.5, 'relationKind': null},
    ));
    var tx = (await repo.getTransactionById(id))!;
    expect(tx.discountAmount, 2.5);
    expect(tx.amount, 19);

    await sync.applyTxRelationV45(const BeeCountCloudSyncChange(
      changeId: 2,
      ledgerId: 'ledger-a',
      entityType: kTxRelationSyncEntity,
      entitySyncId: 'tx-remote',
      action: 'delete',
    ));
    tx = (await repo.getTransactionById(id))!;
    expect(tx.discountAmount, isNull);
    expect(tx.amount, 19);
  });
}
