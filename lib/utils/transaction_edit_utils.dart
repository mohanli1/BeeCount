import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/db.dart';
import '../pages/transaction/transaction_editor_page.dart';
import '../data/repositories/local/local_repository.dart';
import '../services/transaction/relation_service.dart';
import '../providers/database_providers.dart';
import '../l10n/app_localizations.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'shared_ledger_picker_filter.dart' show syntheticIdForSyncId;

class TransactionEditUtils {
  static Future<void> copyTransaction(
    BuildContext context,
    WidgetRef ref,
    Transaction transaction,
  ) =>
      _openTransaction(context, ref, transaction, asCopy: true);

  static Future<void> editTransaction(
    BuildContext context,
    WidgetRef ref,
    Transaction transaction,
    Category? category,
  ) async {
    await _openTransaction(context, ref, transaction, asCopy: false);
  }

  static Future<void> _openTransaction(
    BuildContext context,
    WidgetRef ref,
    Transaction transaction, {
    required bool asCopy,
  }) async {
    // 获取交易关联的标签ID(主表 + §7 override 表)
    final repo = ref.read(repositoryProvider);
    // v40：借入借出的本金/收还款流水只能在借贷中心管理（编辑/删除会被仓储层
    // 拒绝，避免改坏剩余待收待还）；这里先给用户明确提示，不打开普通编辑器。
    if (repo is LocalRepository &&
        await repo.isLoanLinkedTransaction(transaction)) {
      if (!context.mounted) return;
      showBeeToast(
          context, AppLocalizations.of(context).loanManagedInCenter,
          tone: BeeTone.warning);
      return;
    }
    final source =
        asCopy ? await repo.getTransactionById(transaction.id) : transaction;
    transaction = source ?? transaction;
    final ledger = await repo.getLedgerById(transaction.ledgerId);
    if (!context.mounted) return;
    if (asCopy &&
        (source == null ||
            ledger == null ||
            !const {'expense', 'income', 'transfer'}
                .contains(transaction.type) ||
            (ledger.isShared &&
                !const {'owner', 'editor'}.contains(ledger.myRole)))) {
      showBeeToast(
          context, AppLocalizations.of(context).transactionCopyUnavailable,
          tone: BeeTone.warning);
      return;
    }
    // Use the latest source after an asynchronous menu selection.
    if (asCopy) {
      final category = transaction.categoryId == null
          ? null
          : await repo.getCategoryById(transaction.categoryId!);
      final account = transaction.accountId == null
          ? null
          : await repo.getAccount(transaction.accountId!);
      final toAccount = transaction.toAccountId == null
          ? null
          : await repo.getAccount(transaction.toAccountId!);
      if (!context.mounted) return;
      if ((transaction.categoryId != null && category == null) ||
          (transaction.accountId != null && account == null) ||
          (transaction.toAccountId != null && toAccount == null)) {
        showBeeToast(
            context, AppLocalizations.of(context).transactionCopyUnavailable,
            tone: BeeTone.warning);
        return;
      }
    }
    final tags = await repo.getTagsForTransaction(transaction.id);
    final tagIds = <int>[for (final t in tags) t.id];

    // §7 共享账本:加 TransactionTagOverrides → synthetic id 加进列表,
    // picker 显示选中
    if (repo is LocalRepository && transaction.syncId != null) {
      final overrides = await (repo.db.select(repo.db.transactionTagOverrides)
            ..where((t) => t.transactionSyncId.equals(transaction.syncId!)))
          .get();
      for (final ov in overrides) {
        final synthetic = syntheticIdForSyncId(ov.tagSyncId);
        if (!tagIds.contains(synthetic)) tagIds.add(synthetic);
      }
      if (asCopy && ledger != null) {
        final categories = await (repo.db.select(repo.db.sharedLedgerCategories)
              ..where((t) => t.ledgerSyncId.equals(ledger.syncId ?? '')))
            .get();
        final accounts = await (repo.db.select(repo.db.sharedLedgerAccounts)
              ..where((t) => t.ledgerSyncId.equals(ledger.syncId ?? '')))
            .get();
        final tags = await (repo.db.select(repo.db.sharedLedgerTags)
              ..where((t) => t.ledgerSyncId.equals(ledger.syncId ?? '')))
            .get();
        bool missing(String? syncId, Iterable<String> available) =>
            syncId != null && !available.contains(syncId);
        final invalid = missing(transaction.categorySyncIdOverride,
                categories.map((c) => c.syncId)) ||
            missing(transaction.accountSyncIdOverride,
                accounts.map((a) => a.syncId)) ||
            missing(transaction.toAccountSyncIdOverride,
                accounts.map((a) => a.syncId)) ||
            overrides
                .any((ov) => !tags.any((tag) => tag.syncId == ov.tagSyncId));
        if (!context.mounted) return;
        if (invalid) {
          showBeeToast(
              context, AppLocalizations.of(context).transactionCopyUnavailable,
              tone: BeeTone.warning);
          return;
        }
      }
    }

    // §7 v25 共享账本:Editor 视角下记的 tx,categoryId/accountId 为 null,
    // 真实引用在 *SyncIdOverride。编辑时用 syntheticIdForSyncId 转成 picker
    // 列表里的 synthetic id,让 editor 反查时能命中"已选"。
    final int? initialCategoryId = transaction.categorySyncIdOverride != null
        ? syntheticIdForSyncId(transaction.categorySyncIdOverride!)
        : transaction.categoryId;
    final int? initialAccountId = transaction.accountSyncIdOverride != null
        ? syntheticIdForSyncId(transaction.accountSyncIdOverride!)
        : transaction.accountId;
    final int? initialToAccountId = transaction.toAccountSyncIdOverride != null
        ? syntheticIdForSyncId(transaction.toAccountSyncIdOverride!)
        : transaction.toAccountId;

    if (!context.mounted) return;
    // The copy entry belongs to the current homepage ledger. Recheck after
    // loading references so an asynchronously changed selection cannot redirect
    // this new transaction to another ledger.
    if (asCopy && ref.read(currentLedgerIdProvider) != transaction.ledgerId) {
      showBeeToast(
          context, AppLocalizations.of(context).transactionCopyUnavailable,
          tone: BeeTone.warning);
      return;
    }

    // v46：报销统一到报销单模型——编辑时按所在报销单状态回显（报销中/已报销），
    // 旧字段仅在未迁移数据上兜底。
    var initialReimbStatus = transaction.reimbursementStatus ?? 0;
    var initialReimbAmount = transaction.reimbursedAmount ?? 0;
    String? initialReimbCurrency;
    if (repo is LocalRepository && transaction.slipId != null) {
      final slip = await SlipService.get(repo, transaction.slipId!);
      if (slip != null) {
        if (slip.status == SlipStatus.settled) {
          initialReimbStatus = 2;
          final sum = await SlipService.summary(repo, slip.id);
          // H-3 回显口径：编辑页金额行是原币，已报金额也按收款流水原币回显；
          // 多币种/无币种标记时退回本位币汇总并标注本位币，避免「已报 70」配「10 USD」。
          final currencies = sum.receipts
              .map((r) => (r.currencyCode ?? '').toUpperCase())
              .where((c) => c.isNotEmpty)
              .toSet();
          if (sum.receipts.isNotEmpty && currencies.length == 1) {
            initialReimbAmount =
                sum.receipts.fold(0.0, (s, r) => s + r.amount.abs());
            initialReimbCurrency = currencies.first;
          } else {
            initialReimbAmount = sum.receiptTotal;
            final ledger = await repo.getLedgerById(transaction.ledgerId);
            initialReimbCurrency = ledger?.currency.toUpperCase();
          }
        } else {
          initialReimbStatus = 1;
          initialReimbAmount = 0;
        }
      }
    }
    if (!context.mounted) return;

    // 所有类型（收入/支出/转账）都使用交易编辑器页面
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) {
          final editor = asCopy
              ? TransactionEditorPage.copy(source: transaction, tagIds: tagIds)
              : TransactionEditorPage(
                  initialKind:
                      transaction.type, // 'expense', 'income', 或 'transfer'
                  quickAdd: true,
                  initialCategoryId: initialCategoryId,
                  initialAmount: transaction.amount,
                  initialDate: transaction.happenedAt,
                  initialNote: transaction.note,
                  editingTransactionId: transaction.id,
                  initialAccountId: initialAccountId,
                  // 转账特有的参数
                  initialToAccountId: initialToAccountId,
                  // 标签
                  initialTagIds: tagIds,
                  // 账单标记（不计入收支/预算）回显
                  initialExcludeFromStats: transaction.excludeFromStats,
                  initialExcludeFromBudget: transaction.excludeFromBudget,
                  initialReimbursementStatus: initialReimbStatus,
                  initialReimbursedAmount: initialReimbAmount,
                  initialReimbursedCurrency: initialReimbCurrency,
                  // v30 多币种:编辑外币交易时汇率行按隐含汇率回显
                  initialCurrencyCode: transaction.currencyCode,
                  initialNativeAmount: transaction.nativeAmount,
                  // v46 支付渠道回显
                  initialPaymentChannel: transaction.paymentChannel,
                  // v49 优惠金额回显
                  initialDiscountAmount: transaction.discountAmount,
                );
          return editor;
        },
      ),
    );
  }
}
