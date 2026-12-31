import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'database_providers.dart';

/// 账本内每个原账单已退金额汇总：原账单 id -> 已退金额。
///
/// 供流水列表显示「已退款 / 已全额退款」标记；退款关联本身写在退款流水的
/// `refund_of_tx_id` 上，这里直接监听交易表，退款新增/删除/改金额都会即时刷新。
final ledgerRefundTotalsProvider =
    StreamProvider.autoDispose.family<Map<int, double>, int>((ref, ledgerId) {
  final db = ref.watch(databaseProvider);
  if (ledgerId <= 0) return Stream.value(const <int, double>{});
  return (db.select(db.transactions)
        ..where((t) => t.ledgerId.equals(ledgerId))
        ..where((t) => t.refundOfTxId.isNotNull()))
      .watch()
      .map((rows) {
    final totals = <int, double>{};
    for (final row in rows) {
      final originalId = row.refundOfTxId;
      if (originalId == null || originalId <= 0) continue;
      totals[originalId] =
          (totals[originalId] ?? 0) + row.amount.abs();
    }
    return totals;
  });
});