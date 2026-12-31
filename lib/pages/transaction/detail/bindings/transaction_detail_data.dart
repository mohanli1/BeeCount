import 'package:drift/drift.dart' as d;
import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../data/db.dart';
import '../../../../data/repositories/base_repository.dart';
import '../../../../data/repositories/local/local_repository.dart';
import '../../../../providers.dart';
import '../../../../providers/shared_ledger_providers.dart';
import '../../../../services/attachment_service.dart';
import '../../search/bindings/transaction_search.dart';

/// Stable entry arguments: no stale transaction objects are needed on reopening.
@immutable
class TransactionDetailRequest {
  const TransactionDetailRequest(this.transactionId, {this.ledgerId});
  final int transactionId;
  final int? ledgerId;
  @override
  bool operator ==(Object other) =>
      other is TransactionDetailRequest &&
      other.transactionId == transactionId &&
      other.ledgerId == ledgerId;
  @override
  int get hashCode => Object.hash(transactionId, ledgerId);
}

class TransactionDetailData {
  const TransactionDetailData(
      {required this.row,
      required this.ledger,
      required this.tags,
      required this.attachments,
      this.parentCategory,
      this.refunds = const [],
      this.refundOf,
      this.reimbursementIncome,
      this.reimbursementIncomeAccount,
      this.reimbursementOf,
      this.loanLinked = false,
      this.project,
      this.slip,
      this.splitChildren = const [],
      this.feeChildren = const [],
      this.links = const []});
  final SearchTransaction row;
  final Ledger ledger;
  final Category? parentCategory;
  final List<Tag> tags;
  final List<TransactionAttachment> attachments;

  /// v43 关联退款：当前支出下面挂的所有退款收入流水。
  final List<Transaction> refunds;

  /// 当前收入若由退款生成，则指向被退的原支出。
  final Transaction? refundOf;

  /// v44 当前支出已报销时关联的报销到账收入流水及其入账账户。
  final Transaction? reimbursementIncome;
  final Account? reimbursementIncomeAccount;

  /// 当前收入若是报销到账，则指向原支出。
  final Transaction? reimbursementOf;

  /// v45 当前流水是否由「借入借出」生成（本金/收还款的隐藏往来转账）。
  final bool loanLinked;

  /// v45 项目 / 报销单 / 拆分子流水 / 手续费子流水 / 通用关联。
  final Project? project;
  final ReimbursementSlip? slip;
  final List<Transaction> splitChildren;
  final List<Transaction> feeChildren;
  final List<({int linkId, Transaction other})> links;

  /// 本流水能否挂项目 / 优惠 / 拆分 / 手续费 / 关联（受保护凭证不开放）。
  bool get isProtectedVoucher =>
      row.t.reimbursementOfTxId != null || loanLinked;

  /// 已退金额（原币口径，与退款流水 amount 一致）。
  double get refundedAmount =>
      refunds.fold(0.0, (sum, t) => sum + t.amount.abs());

  /// 剩余可退金额（原币口径），非支出恒为 0。
  double get remainingRefundable {
    if (row.t.type != 'expense') return 0;
    final remaining = row.t.amount.abs() - refundedAmount;
    return remaining > 0 ? remaining : 0;
  }
  static String? _code(String? value) =>
      value == null || value.trim().isEmpty ? null : value.trim().toUpperCase();
  String get baseCurrency => _code(ledger.currency) ?? 'CNY';
  String get currency =>
      _code(row.t.currencyCode) ?? _code(row.account?.currency) ?? baseCurrency;
  bool get foreign => currency != baseCurrency;
  double? get historicalAmount =>
      foreign && row.t.nativeAmount?.isFinite == true
          ? row.t.nativeAmount
          : null;
  double? get historicalRate {
    final native = historicalAmount, original = row.t.amount;
    if (native == null || !original.isFinite || original == 0) return null;
    final rate = (native / original).abs();
    return rate.isFinite ? rate : null;
  }

  bool get canWrite =>
      const {'expense', 'income', 'transfer'}.contains(row.t.type) &&
      (!ledger.isShared || const {'owner', 'editor'}.contains(ledger.myRole));
}

/// Reuses the production shared-reference hydration. Synthetic IDs are matched
/// against its combined category projection; never queried as local entity IDs.
Future<TransactionDetailData?> loadTransactionDetail(
    BaseRepository repo, TransactionDetailRequest request) async {
  if (request.transactionId <= 0) return null;
  final tx = await repo.getTransactionById(request.transactionId);
  if (tx == null ||
      request.ledgerId != null && request.ledgerId != tx.ledgerId) {
    return null;
  }
  final ledger = await repo.getLedgerById(tx.ledgerId);
  if (ledger == null) return null;
  final rows = await repo.getTransactionsWithCategoryByIds(
      ledgerId: tx.ledgerId, transactionIds: [tx.id]);
  final row = rows.where((r) => r.t.id == tx.id).firstOrNull;
  if (row == null) return null;
  final categories = await repo.getAllCategoriesIncludingShared();
  final category =
      categories.where((c) => c.id == row.category?.id).firstOrNull ??
          row.category;
  final parent = category?.parentId == null
      ? null
      : categories.where((c) => c.id == category!.parentId).firstOrNull;
  final tags = await repo.getTagsForTransaction(tx.id);
  final attachments = await repo.getAttachmentsByTransaction(tx.id);
  // v43 关联退款：已退金额从关联收入流水实时汇总，删退款流水后自动回退。
  final refunds = <Transaction>[];
  Transaction? reimbursementIncome;
  if (tx.type == 'expense') {
    final ledgerTxs = await repo.getTransactionsByLedger(tx.ledgerId);
    refunds.addAll(ledgerTxs.where((t) => t.refundOfTxId == tx.id));
    reimbursementIncome = ledgerTxs
        .where((t) => t.reimbursementOfTxId == tx.id)
        .firstOrNull;
  }
  final refundOf = tx.refundOfTxId == null
      ? null
      : await repo.getTransactionById(tx.refundOfTxId!);
  final reimbursementOf = tx.reimbursementOfTxId == null
      ? null
      : await repo.getTransactionById(tx.reimbursementOfTxId!);
  final reimbursementIncomeAccount = reimbursementIncome?.accountId == null
      ? null
      : await repo.getAccount(reimbursementIncome!.accountId!);
  final loanLinked =
      repo is LocalRepository ? await repo.isLoanLinkedTransaction(tx) : false;
  // v45：项目 / 报销单 / 子流水 / 通用关联
  Project? project;
  ReimbursementSlip? slip;
  var children = <Transaction>[];
  final linkEntries = <({int linkId, Transaction other})>[];
  if (repo is LocalRepository) {
    final db = repo.db;
    if (tx.projectId != null) {
      project = await (db.select(db.projects)
            ..where((p) => p.id.equals(tx.projectId!)))
          .getSingleOrNull();
    }
    if (tx.slipId != null) {
      slip = await (db.select(db.reimbursementSlips)
            ..where((s) => s.id.equals(tx.slipId!)))
          .getSingleOrNull();
    }
    children = await (db.select(db.transactions)
          ..where((t) => t.parentTxId.equals(tx.id)))
        .get();
    final linkRows = await (db.select(db.transactionLinks)
          ..where((l) =>
              l.sourceTxId.equals(tx.id) | l.targetTxId.equals(tx.id)))
        .get();
    for (final l in linkRows) {
      final otherId = l.sourceTxId == tx.id ? l.targetTxId : l.sourceTxId;
      final other = await repo.getTransactionById(otherId);
      if (other != null) linkEntries.add((linkId: l.id, other: other));
    }
  }
  return TransactionDetailData(
      row: (
        t: row.t,
        category: category,
        account: row.account,
        toAccount: row.toAccount
      ),
      ledger: ledger,
      parentCategory: parent,
      tags: tags,
      attachments: attachments,
      refunds: refunds,
      refundOf: refundOf,
      reimbursementIncome: reimbursementIncome,
      reimbursementIncomeAccount: reimbursementIncomeAccount,
      reimbursementOf: reimbursementOf,
      loanLinked: loanLinked,
      project: project,
      slip: slip,
      splitChildren:
          children.where((c) => c.relationKind == 'split').toList(),
      feeChildren: children.where((c) => c.relationKind == 'fee').toList(),
      links: linkEntries);
}

final transactionDetailDataProvider = FutureProvider.autoDispose
    .family<TransactionDetailData?, TransactionDetailRequest>((ref, request) {
  ref.watch(statsRefreshProvider);
  ref.watch(tagListRefreshProvider);
  ref.watch(syncGenerationProvider);
  ref.watch(sharedResourceRefreshProvider);
  ref.watch(attachmentListRefreshProvider);
  return loadTransactionDetail(ref.watch(repositoryProvider), request);
});

final transactionDetailDirectoryProvider = FutureProvider<String>(
    (ref) async =>
        (await ref.watch(attachmentServiceProvider).getAttachmentDirectory())
            .path);
