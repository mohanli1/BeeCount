import 'package:drift/drift.dart' as d;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/db.dart';
import '../data/repositories/local/loan_store.dart';
import '../data/repositories/local/local_repository.dart';
import 'database_providers.dart';
import 'loan_providers.dart';
import 'statistics_providers.dart';
import 'sync_providers.dart';
import '../utils/transaction_link_labels.dart';

/// 账本内每笔支出对应的报销到账收入流水：原支出 id -> 收入流水。
///
/// 流水列表据此在原支出上显示「已报销 · 转入微信」之类的标记；直接监听交易表，
/// 报销状态改为已报销/取消时即时刷新。
final ledgerReimbursementIncomeProvider = StreamProvider.autoDispose
    .family<Map<int, Transaction>, int>((ref, ledgerId) {
  final db = ref.watch(databaseProvider);
  if (ledgerId <= 0) return Stream.value(const <int, Transaction>{});
  return (db.select(db.transactions)
        ..where((t) => t.ledgerId.equals(ledgerId))
        ..where((t) => t.reimbursementOfTxId.isNotNull()))
      .watch()
      .map((rows) {
    final map = <int, Transaction>{};
    for (final row in rows) {
      final originalId = row.reimbursementOfTxId;
      if (originalId == null || originalId <= 0) continue;
      map[originalId] = row;
    }
    return map;
  });
});

/// 账本内借入借出相关流水的标记：交易 id -> 「借出本金 / 借出收款 / 借入本金 / 借入还款」。
///
/// 本金流水由 loan_records.opening_transaction_id 直接对应；收还款流水是
/// 与隐藏往来账户（loan_account_id）发生的 transfer。
final ledgerLoanLabelsProvider = FutureProvider.autoDispose
    .family<Map<int, String>, int>((ref, ledgerId) async {
  ref.watch(loanRefreshProvider);
  ref.watch(statsRefreshProvider);
  ref.watch(syncGenerationProvider);
  final store = ref.watch(loanStoreProvider);
  final repo = ref.watch(repositoryProvider);
  if (store == null || repo is! LocalRepository || ledgerId <= 0) {
    return const <int, String>{};
  }
  final loans = await store.listLoans(ledgerId);
  if (loans.isEmpty) return const <int, String>{};
  final labels = <int, String>{};
  final byLoanAccount = <int, LoanRecord>{};
  for (final loan in loans) {
    byLoanAccount[loan.loanAccountId] = loan;
    labels[loan.openingTransactionId] =
        loan.isLend ? '借出本金' : '借入本金';
  }
  final txs = await repo.getTransactionsByLedger(ledgerId);
  for (final tx in txs) {
    if (labels.containsKey(tx.id) || tx.type != 'transfer') continue;
    final loan = byLoanAccount[tx.accountId] ?? byLoanAccount[tx.toAccountId];
    if (loan == null) continue;
    labels[tx.id] = loan.isLend ? '借出收款' : '借入还款';
  }
  return labels;
});

/// 报销单相关流水的薄荷式标签：交易 id -> 标签列表。
///
/// 支出 `花呗 → 报销` + 报销中/已结清；报销收款 `报销 → 微信` + `已报 X`；
/// 补贴/坏账 `报销补贴` / `报销坏账`。首页、日历、详情、搜索共用。
final ledgerSlipLabelsProvider = FutureProvider.autoDispose
    .family<Map<int, List<String>>, int>((ref, ledgerId) async {
  ref.watch(statsRefreshProvider);
  ref.watch(syncGenerationProvider);
  final repo = ref.watch(repositoryProvider);
  if (repo is! LocalRepository || ledgerId <= 0) {
    return const <int, List<String>>{};
  }
  final db = repo.db;
  final slips = await (db.select(db.reimbursementSlips)
        ..where((s) => s.ledgerId.equals(ledgerId)))
      .get();
  if (slips.isEmpty) return const <int, List<String>>{};
  final txs = await (db.select(db.transactions)
        ..where((t) => t.ledgerId.equals(ledgerId) & t.slipId.isNotNull()))
      .get();
  if (txs.isEmpty) return const <int, List<String>>{};
  final accounts = await db.select(db.accounts).get();
  return buildSlipLinkLabels(
    slipTxs: txs,
    slipStatuses: {for (final s in slips) s.id: s.status},
    accountNames: {for (final a in accounts) a.id: a.name},
  );
});