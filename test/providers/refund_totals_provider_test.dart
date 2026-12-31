import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/providers/database_providers.dart';
import 'package:beecount/providers/refund_providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('账本退款汇总按原账单累计，供流水列表显示退款标记', () async {
    final db = BeeDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LocalRepository(db);
    final ledger = await db.into(db.ledgers).insert(LedgersCompanion.insert(
          name: '退款测试',
          currency: const Value('CNY'),
        ));
    final original = await repo.addTransaction(
      ledgerId: ledger,
      type: 'expense',
      amount: 100,
      accountId: null,
      happenedAt: DateTime(2026, 12, 10, 9),
      note: '午饭',
    );
    await repo.addTransaction(
      ledgerId: ledger,
      type: 'income',
      amount: 30,
      accountId: null,
      happenedAt: DateTime(2026, 12, 10, 12),
      note: '退款 · 午饭',
      refundOfTxId: original,
    );
    await repo.addTransaction(
      ledgerId: ledger,
      type: 'income',
      amount: 20,
      accountId: null,
      happenedAt: DateTime(2026, 12, 10, 13),
      note: '退款 · 午饭',
      refundOfTxId: original,
    );
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
    ]);
    addTearDown(container.dispose);
    final values = <Map<int, double>>[];
    final sub = container.listen(ledgerRefundTotalsProvider(ledger),
        (_, next) {
      if (next.hasValue) values.add(next.requireValue);
    });
    addTearDown(sub.close);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(values, isNotEmpty);
    expect(values.last[original], 50);
  });
}