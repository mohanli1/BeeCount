import 'dart:async';

import 'package:beecount/data/db.dart';
import 'package:beecount/providers/database_providers.dart';
import 'package:beecount/providers/sync_providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_cloud_sync/flutter_cloud_sync.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// H-6：启动迁移必须等云配置（changeTracker 开关）就绪后再执行，
/// 否则迁移生成的收款/补贴流水不会进入 local_changes 同步队列。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('H-6：appInit 等云配置就绪后再迁移，迁移写入进 local_changes', () async {
    SharedPreferences.setMockInitialValues({});
    final db = BeeDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final ledgerId = await db.into(db.ledgers).insert(LedgersCompanion.insert(
        name: 'H6', syncId: const Value('h6-ledger')));
    await db.into(db.accounts).insert(AccountsCompanion.insert(
        ledgerId: ledgerId, name: '微信', currency: const Value('CNY')));
    // 旧数据：已报销（无到账收入），迁移会建单 + 收款 + 结清。
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          ledgerId: ledgerId,
          type: 'expense',
          amount: 100,
          happenedAt: Value(DateTime(2026, 12, 1)),
          note: const Value('旧已报销'),
          reimbursementStatus: const Value(2),
          reimbursedAmount: const Value(100),
          syncId: const Value('h6-legacy-tx'),
        ));

    final configCompleter = Completer<CloudServiceConfig>();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      activeCloudConfigProvider.overrideWith((ref) => configCompleter.future),
    ]);
    addTearDown(container.dispose);

    var initDone = false;
    final initFuture =
        container.read(appInitProvider.future).then((_) => initDone = true);

    // 云配置尚未就绪：迁移不能先跑（否则 changeTracker=null 丢掉同步记录）。
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(initDone, isFalse);
    expect(await db.select(db.reimbursementSlips).get(), isEmpty);

    // 云配置就绪（BeeCount Cloud 有效）→ 继续启动，迁移在 tracker 生效后执行。
    configCompleter.complete(CloudServiceConfig(
      type: CloudBackendType.beecountCloud,
      name: 'BeeCount Cloud',
      beecountCloudBaseUrl: 'https://cloud.example',
    ));
    await initFuture;
    expect(initDone, isTrue);

    expect((await db.select(db.reimbursementSlips).get()).length, 1);
    final hasReceipt = (await db.select(db.transactions).get())
        .any((t) => t.relationKind == 'slip_receipt');
    expect(hasReceipt, isTrue);

    final changes = await db.select(db.localChanges).get();
    final created = changes.where((c) =>
        c.entityType == 'transaction' && c.action == 'create');
    // 迁移生成的收款流水必须有 create 变更记录（修复前为 0 条）。
    expect(created, isNotEmpty);
  });

  test('H-6：云配置读取失败时不阻断启动，按未开启同步继续', () async {
    SharedPreferences.setMockInitialValues({});
    final db = BeeDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      activeCloudConfigProvider
          .overrideWith((ref) => Future<CloudServiceConfig>.error(StateError('boom'))),
    ]);
    addTearDown(container.dispose);
    await container.read(appInitProvider.future).timeout(const Duration(seconds: 5));
  });
}
