import 'dart:io';

import 'package:flutter/services.dart';
import '../../../../utils/account_type_utils.dart';

import 'package:beecount_business_ui/transaction_detail.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../data/db.dart';
import '../../../../data/repositories/local/local_repository.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../account/account_detail_page.dart';
import '../../../attachment/attachment_preview_page.dart';
import '../../../tag/tag_detail_page.dart';
import '../../category_detail_page.dart';
import '../../loan/loan_center_page.dart';
import '../../transaction_detail_page.dart';
import '../../transaction_move.dart';
import '../../../shared/pickers/wheel_date_picker.dart';
import '../../../../providers.dart';
import '../../../../providers/budget_providers.dart';
import '../../../../services/billing/post_processor.dart';
import '../../../../services/transaction/relation_service.dart';
import '../../../../utils/category_utils.dart';
import '../../../../utils/payment_channel_label.dart';
import '../../../../utils/transaction_edit_utils.dart';
import '../../../../utils/format_money.dart';
import '../../../../utils/currencies.dart';
import '../../../../utils/slip_delete_message.dart';
import 'transaction_receipt_dialog.dart';
import '../../../shared/scaffold/widgets/page_scaffold.dart';
import '../../../shared/dialogs/app_dialogs.dart';
import '../../../shared/resources/bindings/recording_category_icon.dart';
import 'relation_sheets.dart';
import '../../reimbursement/reimbursement_slip_page.dart';
import 'transaction_detail_data.dart';

class TransactionDetailControls extends ConsumerStatefulWidget {
  const TransactionDetailControls(
      {super.key,
      required this.transactionId,
      this.ledgerId,
      this.allLedgers = false,
      this.previewOnly = false});
  final int transactionId;
  final int? ledgerId;
  final bool allLedgers, previewOnly;
  @override
  ConsumerState<TransactionDetailControls> createState() =>
      _TransactionDetailControlsState();
}

class _TransactionDetailControlsState
    extends ConsumerState<TransactionDetailControls> {
  bool _busy = false;
  int? _movedLedgerId;
  String? _actionError;
  TransactionDetailRequest get request =>
      TransactionDetailRequest(widget.transactionId,
          ledgerId: _movedLedgerId ?? widget.ledgerId);
  void _refresh() => ref.invalidate(transactionDetailDataProvider(request));

  void _refreshAfterWrite(int ledgerId) {
    ref.invalidate(countsForLedgerProvider(ledgerId));
    ref.read(statsRefreshProvider.notifier).state++;
    ref.read(budgetRefreshProvider.notifier).state++;
    PostProcessor.sync(ref, ledgerId: ledgerId);
  }

  Future<void> _createRefund(TransactionDetailData data, AppLocalizations l) async {
    final remaining = data.remainingRefundable;
    if (remaining <= 0) {
      showBeeToast(context, l.refundFullyRefunded, tone: BeeTone.warning);
      return;
    }
    final original = data.row.t;
    final repo = ref.read(repositoryProvider);
    // v45：退款可退到任意可交易账户（含隐藏账户），不再固定原路退回。
    final accounts = (await repo.getAllAccounts())
        .where((a) => isTradableType(a.type))
        .toList();
    if (!mounted) return;
    final result = await showBeeSheet<_RefundResult>(
        context,
        title: l.refundSheetTitle,
        child: _RefundSheet(
            maxAmount: remaining,
            currency: data.currency,
            accounts: accounts,
            initialAccountId: original.accountId,
            hint: l.refundAmountHint,
            maxLabel: l.refundMaxLabel,
            invalidMessage: l.refundInvalidAmount,
            confirmLabel: l.commonConfirm,
            cancelLabel: l.commonCancel));
    if (result == null || !mounted) return;
    final amount = result.amount;
    final refundCategoryName =
        l.categoryIncomeRefund.split('-').first.trim();
    final incomeCategories = await repo.getUsableCategories('income');
    final refundCategory = incomeCategories
        .where((c) => c.id > 0 && c.name == refundCategoryName)
        .firstOrNull;
    final categoryId = refundCategory?.id ??
        await repo.upsertCategory(
            name: refundCategoryName, kind: 'income', icon: 'undo');
    final originalNote = original.note?.trim() ?? '';
    final note = '${l.refundNotePrefix}'
        '${originalNote.isEmpty ? refundCategoryName : originalNote}';
    final originalAmount = original.amount.abs();
    final nativeAmount = original.nativeAmount != null && originalAmount > 0
        ? original.nativeAmount! * amount / originalAmount
        : null;
    await repo.addTransaction(
        ledgerId: original.ledgerId,
        type: 'income',
        amount: amount,
        categoryId: categoryId,
        accountId: result.accountId ?? original.accountId,
        happenedAt: result.date,
        note: note,
        currencyCode: data.currency,
        nativeAmount: nativeAmount,
        excludeFromStats: original.excludeFromStats,
        excludeFromBudget: original.excludeFromBudget,
        refundOfTxId: original.id);
    _refreshAfterWrite(original.ledgerId);
    if (mounted) {
      showBeeToast(context, l.refundCreated, tone: BeeTone.success);
    }
  }

  Future<void> _deleteTransaction(
      TransactionDetailData data, AppLocalizations l) async {
    // v47：报销单流水可直接删，但会连带整张报销单，确认框给出说明。
    final isSlipLinked = data.row.t.slipId != null;
    final confirmed = await AppDialog.confirm<bool>(context,
        title: isSlipLinked ? slipDeleteConfirmTitle : l.deleteConfirmTitle,
        message: isSlipLinked
            ? slipDeleteConfirmMessage
            : l.deleteConfirmMessage);
    if (confirmed != true || !mounted) return;
    final ledgerId = data.row.t.ledgerId;
    await ref.read(repositoryProvider).deleteTransaction(data.row.t.id);
    _refreshAfterWrite(ledgerId);
    if (!mounted) return;
    showBeeToast(context, l.ledgersDeleted, tone: BeeTone.success);
    if (Navigator.of(context).canPop()) Navigator.of(context).pop(true);
  }

  Future<void> _open(Widget page) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await Navigator.push(
          context, MaterialPageRoute<void>(builder: (_) => page));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _refresh();
      }
    }
  }

  Future<void> _action(String action) async {
    if (_busy) return;
    final l = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      final data =
          await loadTransactionDetail(ref.read(repositoryProvider), request);
      if (!mounted) return;
      if (data == null) {
        _refresh();
        return;
      }
      if (action != 'receipt' && !data.canWrite) {
        throw StateError(l.commonFailed);
      }
      if (data.row.t.reimbursementOfTxId != null &&
          (action == 'edit' || action == 'delete')) {
        throw StateError('该笔为报销到账流水，请到「报销管理」修改报销状态');
      }
      switch (action) {
        case 'edit':
          await TransactionEditUtils.editTransaction(
              context, ref, data.row.t, data.row.category);
        case 'copy':
          await TransactionEditUtils.copyTransaction(context, ref, data.row.t);
        case 'move':
          final target = await showTransactionMove(context, ref,
              sourceLedgerId: data.row.t.ledgerId,
              transactionIds: {data.row.t.id});
          if (mounted && target != null) _movedLedgerId = target;
        case 'receipt':
          await TransactionReceiptDialog.open(context, ref, data.row.t);
        case 'refund':
          await _createRefund(data, l);
        case 'delete':
          final child = data.row.t;
          if (child.parentTxId != null &&
              (child.relationKind == 'split' || child.relationKind == 'fee')) {
            final confirmed = await AppDialog.confirm<bool>(context,
                title: l.deleteConfirmTitle, message: l.deleteConfirmMessage);
            if (confirmed == true) {
              final repo = ref.read(repositoryProvider);
              if (repo is LocalRepository) {
                await TxRelationService.deleteChild(repo, child.id);
                if (!mounted) return;
                ref.invalidate(countsForLedgerProvider(child.ledgerId));
                ref.read(statsRefreshProvider.notifier).state++;
                ref.read(budgetRefreshProvider.notifier).state++;
                PostProcessor.sync(ref, ledgerId: child.ledgerId);
                Navigator.of(context).maybePop();
                return;
              }
            }
          } else {
            await _deleteTransaction(data, l);
          }
      }
    } catch (error) {
      if (mounted) {
        setState(() => _actionError = error.toString());
        showBeeToast(context, '${l.commonError}: $error', tone: BeeTone.error);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _refresh();
      }
    }
  }

  /// v45：详情页关联类操作（项目/优惠/拆分/手续费/关联/报销单）统一收口：
  /// 写库 → 刷新详情 → 刷新统计/预算 → 触发后台同步。
  Future<void> _runRelation(
      Future<bool> Function() action, TransactionDetailData data) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final changed = await action();
      if (!mounted) return;
      if (changed) {
        _refresh();
        _refreshAfterWrite(data.row.t.ledgerId);
      }
    } catch (e) {
      if (mounted) showBeeToast(context, '$e', tone: BeeTone.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context),
        hidden = ref.watch(hideAmountsProvider);
    final data = ref.watch(transactionDetailDataProvider(request));
    if (widget.previewOnly) {
      return data.when(
          skipLoadingOnReload: true,
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) =>
              BeeStatus(label: '${l.commonError}: $error', tone: BeeTone.error),
          data: (value) => value == null
              ? BeeEmptyState(title: l.aiChatTransactionNotFound)
              : _content(context, value, hidden));
    }
    return V4PageScaffold(
        body: Column(children: [
      BeePageHeader(
          title: l.v4TransactionDetailTitle,
          leading: const BackButton(),
          actions: [
            BeeIconButton(
                label: hidden ? l.v4AmountsShow : l.v4AmountsHide,
                icon: BeeLineIcon(hidden ? 'EyeOff' : 'Eye'),
                onPressed: () =>
                    ref.read(hideAmountsProvider.notifier).state = !hidden),
          ]),
      Expanded(
          child: data.when(
              skipLoadingOnReload: true,
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => BeeEmptyState(
                  title: '${l.commonError}: $error',
                  action: BeeButton(
                      label: l.v4RecordingRetry, onPressed: _refresh)),
              data: (value) => value == null
                  ? BeeEmptyState(title: l.aiChatTransactionNotFound)
                  : BeePageBody(eager: true, children: [
                      _content(context, value, hidden),
                      if (_actionError != null)
                        BeeStatus(
                            label: '${l.commonError}: $_actionError',
                            tone: BeeTone.error),
                    ]))),
    ]));
  }

  Widget _content(
      BuildContext context, TransactionDetailData data, bool hidden) {
    final l = AppLocalizations.of(context),
        tx = data.row.t,
        category = data.row.category;
    final accountsEnabled =
        ref.watch(accountFeatureEnabledProvider).valueOrNull ?? true;
    final isTransfer = tx.type == 'transfer';
    final kind = tx.type == 'income'
        ? BeeTransactionKind.income
        : tx.type == 'expense'
            ? BeeTransactionKind.expense
            : BeeTransactionKind.transfer;
    final kindLabel = tx.type == 'income'
        ? l.exportTypeIncome
        : tx.type == 'expense'
            ? l.exportTypeExpense
            : tx.type == 'transfer'
                ? l.exportTypeTransfer
                : tx.type;
    final categoryName = category == null
        ? l.v4DetailMissingCategory
        : CategoryUtils.getDisplayName(category.name, context, kind: tx.type);
    final parentName = data.parentCategory == null
        ? null
        : CategoryUtils.getDisplayName(data.parentCategory!.name, context,
            kind: tx.type);
    final title = tx.note?.isNotEmpty == true
        ? tx.note!
        : isTransfer
            // 转账分类（含 8 个内置类型）优先展示分类名；无分类才退回「转账」。
            ? (category == null ? l.transferTitle : categoryName)
            : categoryName;
    // Same sign convention as TransactionListItem, including negative refunds.
    final signedValue = tx.type == 'expense' ? -tx.amount : tx.amount;
    final sign = isTransfer || signedValue == 0
        ? ''
        : signedValue < 0
            ? '−'
            : '+';
    final amount =
        '$sign${formatMoneyCompact(signedValue.abs(), trimZeros: false)}';
    final scopeAll =
        widget.allLedgers || ref.watch(currentLedgerIdProvider) != tx.ledgerId;
    VoidCallback? categoryAction =
        widget.previewOnly || category == null || category.id <= 0 || isTransfer
            ? null
            : () => _open(CategoryDetailPage(
                categoryId: category.id,
                categoryName: categoryName,
                allLedgers: scopeAll));
    Widget value(String text) => Text(text,
        textAlign: TextAlign.right,
        style: const TextStyle(fontSize: 13, height: 1.5));
    BeeDetailItem accountItem(String label, Account? account) => BeeDetailItem(
        label: label,
        value: account == null
            ? value(l.accountNone)
            : Row(mainAxisSize: MainAxisSize.min, children: [
                AccountTypeIcon(type: account.type, icon: account.icon, size: 20),
                const SizedBox(width: 6),
                Flexible(child: value(account.name)),
              ]),
        onTap:
            !widget.previewOnly && account != null && account.id > 0 && !_busy
                ? () => _open(AccountDetailPage(account: account))
                : null);
    final isProtected = tx.reimbursementOfTxId != null || data.loanLinked;
    final items = <BeeDetailItem>[
      if (!isTransfer)
        BeeDetailItem(
            label: l.importFieldCategory,
            value: value(
                '${parentName == null ? '' : '$parentName / '}$categoryName'),
            onTap: _busy ? null : categoryAction),
      if (accountsEnabled && !isTransfer)
        if (tx.paymentChannel != null &&
            tx.paymentChannel!.isNotEmpty &&
            data.row.account == null)
          // v46.1：有渠道但账户为空（AI 给的具体付款方式匹配不到本地账户）
          // → 明确提示「账户未识别」，点击进入编辑补选，不再默默显示"不选择账户"。
          BeeDetailItem(
              label: l.importFieldAccount,
              value: Text(l.paymentChannelAccountUnrecognizedAction,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      fontWeight: FontWeight.w500,
                      color: Theme.of(context).colorScheme.primary)),
              onTap: !widget.previewOnly && data.canWrite && !_busy
                  ? () => TransactionEditUtils.editTransaction(
                      context, ref, tx, data.row.category)
                  : null)
        else
          accountItem(l.importFieldAccount, data.row.account),
      if (accountsEnabled && isTransfer) ...[
        accountItem(l.transferFromAccount, data.row.account),
        accountItem(l.transferToAccount, data.row.toAccount)
      ],
      // v46 支付链路：有渠道才显示；点击进入编辑。转账不写渠道。
      if (!isTransfer &&
          tx.paymentChannel != null &&
          tx.paymentChannel!.isNotEmpty)
        BeeDetailItem(
            label: l.paymentChannelDetailTitle,
            value: value(paymentChannelRouteText(l,
                channel: tx.paymentChannel,
                accountName: data.row.account?.name,
                accountFallback: l.paymentChannelAccountUnrecognized)),
            onTap: !widget.previewOnly && data.canWrite && !_busy
                ? () => TransactionEditUtils.editTransaction(
                    context, ref, tx, data.row.category)
                : null),
      if (isTransfer && category != null)
        BeeDetailItem(
            label: l.transferCategoryLabel, value: value(categoryName)),
      BeeDetailItem(
          label: l.transactionReceiptLedger, value: value(data.ledger.name)),
      BeeDetailItem(
          label: l.importFieldDate,
          value: value(DateFormat('yyyy.MM.dd HH:mm:ss')
              .format(tx.happenedAt.toLocal()))),
      if (tx.type == 'expense' && data.refunds.isNotEmpty) ...[
        BeeDetailItem(
            label: l.transactionDetailRefunded,
            value: value(
                '${getCurrencySymbol(data.currency)}${formatMoneyCompact(data.refundedAmount, trimZeros: false)}')),
        BeeDetailItem(
            label: l.transactionDetailRemainingRefundable,
            value: value(
                '${getCurrencySymbol(data.currency)}${formatMoneyCompact(data.remainingRefundable, trimZeros: false)}')),
        for (final r in data.refunds)
          BeeDetailItem(
              label: '退款流水',
              value: value(
                  '${r.note?.trim().isNotEmpty == true ? r.note!.trim() : '退款'} · ${getCurrencySymbol(data.currency)}${formatMoneyCompact(r.amount.abs(), trimZeros: false)}'),
              onTap: !widget.previewOnly && !_busy
                  ? () => _open(TransactionDetailPage(
                      transactionId: r.id,
                      ledgerId: r.ledgerId,
                      allLedgers: scopeAll))
                  : null),
      ],
      if (tx.refundOfTxId != null)
        BeeDetailItem(
            label: l.transactionDetailRefundOf,
            value: value(data.refundOf == null
                ? l.refundOriginalMissing
                : (data.refundOf!.note?.trim().isNotEmpty == true
                    ? data.refundOf!.note!.trim()
                    : l.exportTypeExpense)),
            onTap: !widget.previewOnly &&
                    data.refundOf != null &&
                    !_busy
                ? () => _open(TransactionDetailPage(
                    transactionId: data.refundOf!.id,
                    ledgerId: data.refundOf!.ledgerId,
                    allLedgers: scopeAll))
                : null),
    if (data.loanLinked)
      BeeDetailItem(
          label: '借入借出',
          value: value('查看借贷记录'),
          onTap: !widget.previewOnly && !_busy
              ? () => _open(const LoanCenterPage())
              : null),
      // ---- v45：项目 / 报销单 / 优惠 / 拆分 / 手续费 / 关联 ----
      if (!widget.previewOnly) ...[
        BeeDetailItem(
            label: '项目',
            value: value(data.project?.name ?? '未设置'),
            onTap: !_busy
                ? () => _runRelation(
                    () => showProjectSheet(context, ref, tx), data)
                : null),
        if (tx.type == 'expense')
          BeeDetailItem(
              label: '优惠',
              value: value((tx.discountAmount ?? 0) > 0
                  ? '-${getCurrencySymbol(data.currency)}${formatMoneyCompact(tx.discountAmount!, trimZeros: false)}'
                      '（原价 ${getCurrencySymbol(data.currency)}${formatMoneyCompact(tx.amount + tx.discountAmount!, trimZeros: false)}）'
                  : '点击添加优惠'),
              onTap: !_busy && !isProtected
                  ? () => _runRelation(
                      () => showDiscountSheet(context, ref, tx), data)
                  : null),
        if (!isProtected && !isTransfer)
          BeeDetailItem(
              label: '拆分',
              value: value(data.splitChildren.isEmpty
                  ? '点击添加拆分'
                  : '已拆分 ${data.splitChildren.length} 笔 · 合计 ${getCurrencySymbol(data.currency)}${formatMoneyCompact(data.splitChildren.fold(0.0, (s, c) => s + c.amount.abs()), trimZeros: false)}'),
              onTap: !_busy
                  ? () => _runRelation(
                      () => showSplitSheet(context, ref, tx), data)
                  : null),
        if (!isProtected)
          BeeDetailItem(
              label: '手续费',
              value: value(data.feeChildren.isEmpty
                  ? '点击添加手续费'
                  : '${data.feeChildren.length} 笔 · 合计 ${getCurrencySymbol(data.currency)}${formatMoneyCompact(data.feeChildren.fold(0.0, (s, c) => s + c.amount.abs()), trimZeros: false)}'),
              onTap: !_busy
                  ? () => _runRelation(
                      () => showFeeSheet(context, ref, tx), data)
                  : null),
        BeeDetailItem(
            label: '关联',
            value: value(data.links.isEmpty
                ? '点击关联其他流水'
                : '${data.links.length} 条关联'),
            onTap: !_busy
                ? () => _runRelation(
                    () => showLinkSheet(context, ref, tx,
                        titleOf: (t) => (t.note?.trim().isNotEmpty == true)
                            ? t.note!.trim()
                            : t.type),
                    data)
                : null),
        for (final c in data.splitChildren)
          BeeDetailItem(
              label: '拆分明细',
              value: value(
                  '${c.note?.trim().isNotEmpty == true ? c.note!.trim() : '拆分'} · ${getCurrencySymbol(data.currency)}${formatMoneyCompact(c.amount, trimZeros: false)}'),
              onTap: !_busy
                  ? () => _open(TransactionDetailPage(
                      transactionId: c.id,
                      ledgerId: c.ledgerId,
                      allLedgers: scopeAll))
                  : null),
        for (final c in data.feeChildren)
          BeeDetailItem(
              label: '手续费明细',
              value: value(
                  '${c.note?.trim().isNotEmpty == true ? c.note!.trim() : '手续费'} · ${getCurrencySymbol(data.currency)}${formatMoneyCompact(c.amount, trimZeros: false)}'),
              onTap: !_busy
                  ? () => _open(TransactionDetailPage(
                      transactionId: c.id,
                      ledgerId: c.ledgerId,
                      allLedgers: scopeAll))
                  : null),
        for (final e in data.links)
          BeeDetailItem(
              label: '关联流水',
              value: value(
                  '${e.other.note?.trim().isNotEmpty == true ? e.other.note!.trim() : e.other.type} · ${getCurrencySymbol(data.currency)}${formatMoneyCompact(e.other.amount, trimZeros: false)}'),
              onTap: !_busy
                  ? () => _open(TransactionDetailPage(
                      transactionId: e.other.id,
                      ledgerId: e.other.ledgerId,
                      allLedgers: scopeAll))
                  : null),
      ] else if (data.project != null)
        BeeDetailItem(label: '项目', value: value(data.project!.name)),
      if (tx.type == 'expense' || data.slip != null)
        BeeDetailItem(
            label: '报销单',
            value: value(data.slip == null
                ? '未报销 · 点击加入报销单'
                : '${data.slip!.name} · ${data.slip!.status == 1 ? '已结清' : '报销中'}'),
            onTap: !widget.previewOnly && !_busy && !isProtected
                ? () => _runRelation(
                    () async {
                      if (data.slip != null) {
                        await _open(ReimbursementSlipPage(
                            slipId: data.slip!.id));
                        return false;
                      }
                      return showBindSlipSheet(context, ref, tx);
                    },
                    data)
                : (data.slip != null && !widget.previewOnly && !_busy
                    ? () => _open(ReimbursementSlipPage(slipId: data.slip!.id))
                    : null)),
    ];
    final directory = data.attachments.isEmpty
        ? null
        : ref.watch(transactionDetailDirectoryProvider);
    final models = directory?.valueOrNull == null
        ? <BeeAttachment>[]
        : [
            for (final a in data.attachments)
              BeeAttachment(
                  id: '${a.id}',
                  image: FileImage(
                      File('${directory!.valueOrNull}/${a.fileName}')),
                  label: a.originalName ?? a.fileName,
                  info: a.fileSize == null ? '' : '${a.fileSize} B')
          ];
    final placeholder = directory?.when(
        data: (_) => null,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => BeeStatus(
            label: l.commonError,
            tone: BeeTone.error,
            action: BeeButton(
                label: l.v4RecordingRetry,
                onPressed: () =>
                    ref.invalidate(transactionDetailDirectoryProvider))));
    final tags = [
      for (final tag in data.tags)
        BeeTagData('${tag.id}', tag.name, _tagColor(tag.color, context))
    ];
    final historical = data.historicalAmount, rate = data.historicalRate;
    // v45：报销到账流水、借贷流水由各自中心维护，普通详情不暴露无效的编辑/删除
    // 按钮（原逻辑点击后才抛错），改为通过关联入口跳转管理。
    final protectedVoucher =
        tx.reimbursementOfTxId != null || data.loanLinked;
    return BeeTransactionDetail(
      title: title,
      kindLabel: kindLabel,
      kind: kind,
      currency: data.currency,
      amount: amount,
      hidden: hidden,
      icon: isTransfer
          ? (category == null
              ? const BeeLineIcon('ArrowLeftRight', size: 26)
              : RecordingCategoryIcon(category: category, size: 26))
          : category == null
              ? const BeeLineIcon('Shapes', size: 26)
              : RecordingCategoryIcon(category: category, size: 26),
      incomeIsRed: ref.watch(incomeExpenseColorSchemeProvider),
      onCategory: categoryAction,
      items: items,
      snapshotLabel: data.foreign ? l.v4TransactionDetailSnapshot : null,
      snapshotAmount: historical == null
          ? (data.foreign ? l.unconvertedBadge : null)
          : '≈ ${data.baseCurrency} ${formatMoneyCompact(historical, trimZeros: false)}',
      snapshotRateLabel: l.v4TransactionDetailSnapshotRate,
      snapshotRate: rate == null
          ? null
          : '1 ${data.currency} ≈ ${rate.toStringAsPrecision(6)} ${data.baseCurrency}',
      note: tx.note,
      noteLabel: l.exportCsvHeaderNote,
      tags: tags,
      tagsLabel: l.transactionReceiptTags,
      readOnlyTagIds: {
        for (final tag in data.tags)
          if (tag.id < 0 || widget.previewOnly) '${tag.id}'
      },
      onTag: (tag) {
        final id = int.parse(tag.id);
        if (id > 0) {
          _open(TagDetailPage(
              tagId: id, tagName: tag.label, allLedgers: scopeAll));
        }
      },
      attachments: models,
      attachmentPlaceholder: placeholder,
      attachmentLabel: l.exportCsvHeaderAttachments,
      attachmentCountLabel: l.attachmentCount(data.attachments.length),
      onAttachment: (index) => _open(AttachmentPreviewPage.fromTransaction(
          transactionId: tx.id, initialIndex: index, allowDelete: false)),
      statusLabels: [
        if (tx.excludeFromStats) l.txFlagExcludeFromStats,
        if (tx.excludeFromBudget) l.txFlagExcludeFromBudget,
        if (data.slip != null && tx.type == 'expense')
          data.slip!.status == 1 ? '报销已结清' : '报销中',
        if (tx.relationKind == 'slip_receipt') '报销收款',
        if (tx.relationKind == 'slip_settle') '结清差额',
        if (tx.reimbursementOfTxId != null) '报销到账',
        if (tx.refundOfTxId != null) '退款到账',
        if (tx.type == 'expense' && data.reimbursementIncome != null)
          '已报销 · 转入${data.reimbursementIncomeAccount?.name ?? '原账户'}',
        if (tx.type == 'expense' &&
            data.refunds.isNotEmpty &&
            data.remainingRefundable <= 0)
          l.refundFullyRefunded,
      ],
      copyLabel: l.transactionCopyAction,
      editLabel: l.commonEdit,
      receiptLabel: l.transactionReceiptAction,
      busy: _busy,
      onCopy: !widget.previewOnly &&
              data.canWrite &&
              ref.watch(currentLedgerIdProvider) == tx.ledgerId
          ? () => _action('copy')
          : null,
      onEdit: !widget.previewOnly && data.canWrite && !protectedVoucher
          ? () => _action('edit')
          : null,
      onReceipt: widget.previewOnly ? null : () => _action('receipt'),
      moveLabel: !widget.previewOnly &&
              data.canWrite &&
              isPrivateTransactionMoveLedger(data.ledger) &&
              ref.watch(transactionMoveAvailableProvider).valueOrNull == true
          ? l.transactionMoveAction
          : null,
      onMove: () => _action('move'),
      refundLabel: !widget.previewOnly &&
              data.canWrite &&
              tx.type == 'expense' &&
              data.remainingRefundable > 0
          ? l.refundAction
          : null,
      onRefund: () => _action('refund'),
      deleteLabel: !widget.previewOnly && data.canWrite && !protectedVoucher
          ? l.commonDelete
          : null,
      onDelete: () => _action('delete'),
    );
  }

  Color _tagColor(String? input, BuildContext context) {
    final raw = input?.replaceFirst('#', ''),
        parsed = raw == null
            ? null
            : int.tryParse(raw.length == 6 ? 'ff$raw' : raw, radix: 16);
    return parsed == null
        ? Theme.of(context).colorScheme.primary
        : Color(parsed);
  }
}

class _RefundResult {
  const _RefundResult(
      {required this.amount, required this.accountId, required this.date});
  final double amount;
  final int? accountId;
  final DateTime date;
}

/// 退款面板：默认填入剩余可退，支持部分退款、选择到账账户与退款日期。
class _RefundSheet extends StatefulWidget {
  const _RefundSheet({
    required this.maxAmount,
    required this.currency,
    required this.hint,
    required this.maxLabel,
    required this.invalidMessage,
    required this.confirmLabel,
    required this.cancelLabel,
    this.accounts = const [],
    this.initialAccountId,
  });
  final double maxAmount;
  final String currency;
  final String hint, maxLabel, invalidMessage, confirmLabel, cancelLabel;
  final List<Account> accounts;
  final int? initialAccountId;
  @override
  State<_RefundSheet> createState() => _RefundSheetState();
}

class _RefundSheetState extends State<_RefundSheet> {
  late final TextEditingController _amount = TextEditingController(
      text: widget.maxAmount
          .toStringAsFixed(2)
          .replaceFirst(RegExp(r'\.?0+$'), ''));
  String? _error;
  int? _accountId;
  DateTime _date = DateTime.now();

  @override
  void initState() {
    super.initState();
    _accountId = widget.initialAccountId;
    if (_accountId != null &&
        widget.accounts.isNotEmpty &&
        !widget.accounts.any((a) => a.id == _accountId)) {
      _accountId = null;
    }
    if (_accountId == null && widget.accounts.isNotEmpty) {
      _accountId = widget.accounts.first.id;
    }
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  String _fmtDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  void _submit() {
    final value = double.tryParse(_amount.text.trim());
    if (value == null || value <= 0 || value > widget.maxAmount + 0.000001) {
      setState(() => _error = widget.invalidMessage);
      return;
    }
    Navigator.pop(
        context,
        _RefundResult(
            amount: value,
            accountId: _accountId ?? widget.initialAccountId,
            date: _date));
  }

  @override
  Widget build(BuildContext context) {
    final sym = getCurrencySymbol(widget.currency);
    return SingleChildScrollView(
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                  '${widget.maxLabel} $sym${formatMoneyCompact(widget.maxAmount, trimZeros: false)}',
                  style: TextStyle(
                      fontSize: 12, color: Theme.of(context).hintColor)),
              const SizedBox(height: 8),
              TextField(
                  controller: _amount,
                  autofocus: true,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                  ],
                  decoration: InputDecoration(
                      hintText: widget.hint,
                      prefixText: sym,
                      errorText: _error)),
              if (widget.accounts.isNotEmpty) ...[
                const SizedBox(height: 12),
                InputDecorator(
                  decoration: const InputDecoration(
                    labelText: '退款到账账户',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<int>(
                      isExpanded: true,
                      value: _accountId,
                      hint: const Text('选择到账账户'),
                      items: [
                        for (final a in widget.accounts)
                          DropdownMenuItem<int>(
                            value: a.id,
                            child: Text(
                                a.hidden ? '${a.name}（已隐藏）' : a.name,
                                overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (v) => setState(() => _accountId = v),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              InputDecorator(
                decoration: const InputDecoration(
                  labelText: '退款日期',
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                ),
                child: InkWell(
                  onTap: () async {
                    final now = DateTime.now();
                    final picked = await showWheelDatePicker(
                      context,
                      initial: _date,
                      mode: WheelDatePickerMode.ymd,
                      maxDate: now,
                    );
                    if (picked != null && mounted) setState(() => _date = picked);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text(_fmtDate(_date)),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(widget.cancelLabel)),
                const SizedBox(width: 8),
                FilledButton(
                    onPressed: _submit, child: Text(widget.confirmLabel)),
              ]),
            ]));
  }
}
