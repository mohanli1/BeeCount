import 'package:beecount_business_ui/beecount_business_ui.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/db.dart';
import '../../../data/repositories/local/loan_store.dart';
import '../../../l10n/app_localizations.dart';
import '../../../providers.dart';
import '../../../providers/budget_providers.dart';
import '../../../services/billing/post_processor.dart';
import '../../../utils/account_type_utils.dart';
import '../../../utils/currencies.dart';
import '../../../utils/format_money.dart';
import '../../shared/pickers/wheel_date_picker.dart';
import '../../shared/scaffold/widgets/page_scaffold.dart';
import '../transaction_detail_page.dart';
import '../transaction_editor_page.dart';

String _loanDate(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// 借入借出中心：汇总待收/待还，管理本金、收还款、到期日与关联流水。
class LoanCenterPage extends ConsumerStatefulWidget {
  const LoanCenterPage({super.key});

  @override
  ConsumerState<LoanCenterPage> createState() => _LoanCenterPageState();
}

class _LoanCenterPageState extends ConsumerState<LoanCenterPage> {
  /// 0=全部 1=借出 2=借入 3=已结清
  int _filter = 0;

  /// 防止收还款底部弹窗关闭后的快速二次触发导致重复收款/还款。
  bool _settling = false;

  Future<void> _newLoan() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) =>
          const TransactionEditorPage(initialKind: 'loan', quickAdd: true),
    ));
  }

  void _refreshAfterChange(int ledgerId) {
    ref.invalidate(countsForLedgerProvider(ledgerId));
    ref.read(statsRefreshProvider.notifier).state++;
    ref.read(budgetRefreshProvider.notifier).state++;
    ref.read(loanRefreshProvider.notifier).state++;
    PostProcessor.sync(ref, ledgerId: ledgerId);
  }

  Future<void> _settle(LoanRecord loan) async {
    if (_settling) return;
    _settling = true;
    try {
      final l = AppLocalizations.of(context);
      final result = await showBeeSheet<_SettleResult>(
        context,
        title: loan.isLend
            ? '${l.loanCollectTitle} · ${loan.counterparty}'
            : '${l.loanRepayTitle} · ${loan.counterparty}',
        child: _LoanSettleSheet(loan: loan),
      );
      if (result == null || !mounted) return;
      final store = ref.read(loanStoreProvider);
      if (store == null) return;
      try {
        await store.settleLoan(
          loan: loan,
          amount: result.amount,
          fundsAccountId: result.accountId,
          happenedAt: result.date,
          note: result.note,
          interest: result.interest,
          fee: result.fee,
        );
      } catch (_) {
        if (mounted) {
          showBeeToast(context, l.loanSaveFailed, tone: BeeTone.error);
        }
        return;
      }
      if (!mounted) return;
      _refreshAfterChange(loan.ledgerId);
      HapticFeedback.lightImpact();
      showBeeToast(
        context,
        loan.isLend ? l.loanCollectSuccess : l.loanRepaySuccess,
        tone: BeeTone.success,
      );
    } finally {
      _settling = false;
    }
  }
  Future<void> _edit(LoanRecord loan) async {
    final l = AppLocalizations.of(context);
    final result = await showBeeSheet<_LoanEditResult>(
      context,
      title: l.loanEditTitle,
      child: _LoanEditSheet(loan: loan),
    );
    if (result == null || !mounted) return;
    final store = ref.read(loanStoreProvider);
    if (store == null) return;
    try {
      await store.updateLoanInfo(
        loan: loan,
        counterparty: result.counterparty,
        dueDate: result.dueDate,
        note: result.note,
        accountNamePrefix: loan.isLend
            ? l.loanAccountLendPrefix
            : l.loanAccountBorrowPrefix,
      );
    } catch (_) {
      if (mounted) showBeeToast(context, l.loanSaveFailed, tone: BeeTone.error);
      return;
    }
    if (!mounted) return;
    _refreshAfterChange(loan.ledgerId);
    showBeeToast(context, l.loanEditSaved, tone: BeeTone.success);
  }

  Future<void> _delete(LoanRecord loan) async {
    final l = AppLocalizations.of(context);
    final confirmed = await showBeeConfirm(
      context,
      title: l.loanDeleteTitle,
      message: l.loanDeleteMessage,
      confirmLabel: l.commonDelete,
      cancelLabel: l.commonCancel,
      danger: true,
    );
    if (confirmed != true || !mounted) return;
    final store = ref.read(loanStoreProvider);
    if (store == null) return;
    try {
      await store.deleteLoan(loan.id);
    } catch (_) {
      if (mounted) showBeeToast(context, l.commonFailed, tone: BeeTone.error);
      return;
    }
    if (!mounted) return;
    _refreshAfterChange(loan.ledgerId);
    showBeeToast(context, l.loanDeleted, tone: BeeTone.success);
  }

  /// 借入借出补齐：追加本金 / 单记利息 / 单记手续费 / 坏账核销。
  Future<void> _runExtra(LoanRecord loan, String kind) async {
    final l = AppLocalizations.of(context);
    final title = switch (kind) {
      'append' => loan.isLend ? '追加借出' : '追加借入',
      'interest' => loan.isLend ? '登记利息收入' : '登记利息支出',
      'fee' => '登记手续费',
      'baddebt' => loan.isLend ? '核销坏账' : '债务豁免',
      _ => '',
    };
    final result = await showBeeSheet<_LoanExtraResult>(
      context,
      title: '$title · ${loan.counterparty}',
      child: _LoanExtraSheet(loan: loan, kind: kind),
    );
    if (result == null || !mounted) return;
    final store = ref.read(loanStoreProvider);
    if (store == null) return;
    try {
      switch (kind) {
        case 'append':
          await store.appendPrincipal(
            loan: loan,
            amount: result.amount,
            fundsAccountId: result.accountId,
            happenedAt: result.date,
            note: result.note,
          );
        case 'interest':
          await store.addInterest(
            loan: loan,
            amount: result.amount,
            fundsAccountId: result.accountId,
            happenedAt: result.date,
            note: result.note,
          );
        case 'fee':
          await store.addFee(
            loan: loan,
            amount: result.amount,
            fundsAccountId: result.accountId,
            happenedAt: result.date,
            note: result.note,
          );
        case 'baddebt':
          await store.writeOffBadDebt(
            loan: loan,
            happenedAt: result.date,
            note: result.note,
          );
      }
    } catch (_) {
      if (mounted) {
        showBeeToast(context, l.loanSaveFailed, tone: BeeTone.error);
      }
      return;
    }
    if (!mounted) return;
    _refreshAfterChange(loan.ledgerId);
    HapticFeedback.lightImpact();
    showBeeToast(context, '已保存', tone: BeeTone.success);
  }

  Future<void> _openDetails(LoanRecord loan) async {
    final action = await showBeeSheet<String>(
      context,
      title: AppLocalizations.of(context).loanDetailTitle,
      child: _LoanDetailSheet(loan: loan),
    );
    if (!mounted) return;
    final act = action;
    if (act == null) return;
    switch (act) {
      case 'settle':
        await _settle(loan);
      case 'edit':
        await _edit(loan);
      case 'delete':
        await _delete(loan);
      case 'append':
      case 'interest':
      case 'fee':
      case 'baddebt':
        await _runExtra(loan, act);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final ledgerId = ref.watch(currentLedgerIdProvider);
    final hidden = ref.watch(hideAmountsProvider);
    final symbol = getCurrencySymbol(ref.watch(currentLedgerCurrencyProvider));
    final loansAsync = ref.watch(loansForLedgerProvider(ledgerId));
    final summary = ref.watch(loanSummaryProvider(ledgerId));
    final loans = loansAsync.valueOrNull ?? const <LoanRecord>[];
    final filtered = loans.where((loan) {
      switch (_filter) {
        case 1:
          return loan.isLend;
        case 2:
          return loan.isBorrow;
        case 3:
          return loan.isSettled;
        default:
          return true;
      }
    }).toList();
    String money(double v) => hidden
        ? '••••'
        : '$symbol${formatMoneyCompact(v.abs(), trimZeros: false)}';

    return V4PageScaffold(
      body: Column(children: [
        BeePageHeader(
          title: l.loanCenterTitle,
          leading: const BackButton(),
          actions: [
            BeeIconButton(
              label: l.loanNew,
              icon: const Icon(Icons.add_rounded, size: 24),
              onPressed: _newLoan,
            ),
          ],
        ),
        Expanded(
          child: ListView(
            key: const ValueKey('loan-center-list'),
            padding: const EdgeInsets.fromLTRB(17, 0, 17, 24),
            children: [
              _LoanSummaryCard(summary: summary, money: money),
              const SizedBox(height: 8),
              Text(
                l.loanCenterSubtitle,
                style: TextStyle(
                    fontSize: 11.5,
                    height: 1.5,
                    color: Theme.of(context).hintColor),
              ),
              const SizedBox(height: 12),
              BeeSegmented<int>(
                dense: true,
                items: [
                  BeeSegment(0, l.loanFilterAll),
                  BeeSegment(1, l.loanFilterLend),
                  BeeSegment(2, l.loanFilterBorrow),
                  BeeSegment(3, l.loanFilterSettled),
                ],
                value: _filter,
                onChanged: (v) => setState(() => _filter = v),
              ),
              const SizedBox(height: 12),
              if (loansAsync.isLoading && !loansAsync.hasValue)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (loansAsync.hasError)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: BeeStatus(
                    label: l.commonFailed,
                    tone: BeeTone.error,
                    action: BeeButton(
                      label: l.v4RecordingRetry,
                      onPressed: () =>
                          ref.invalidate(loansForLedgerProvider(ledgerId)),
                    ),
                  ),
                )
              else if (filtered.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 18),
                  child: BeeEmptyState(
                    title: loans.isEmpty ? l.loanEmptyTitle : l.commonEmpty,
                    message: loans.isEmpty ? l.loanEmptyMessage : null,
                    icon: const BeeLineIcon('Handshake', size: 44),
                  ),
                )
              else
                for (final loan in filtered)
                  _LoanCard(
                    key: ValueKey('loan-card-${loan.id}'),
                    loan: loan,
                    money: money,
                    onSettle: () => _settle(loan),
                    onDetails: () => _openDetails(loan),
                    onEdit: () => _edit(loan),
                    onDelete: () => _delete(loan),
                  ),
              const SizedBox(height: 6),
              SizedBox(
                height: 48,
                child: FilledButton.icon(
                  key: const ValueKey('loan-new-button'),
                  onPressed: _newLoan,
                  icon: const Icon(Icons.add_rounded, size: 20),
                  label: Text(l.loanNew,
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600)),
                ),
              ),
            ],
          ),
        ),
      ]),
    );
  }
}

class _LoanSummaryCard extends StatelessWidget {
  const _LoanSummaryCard({required this.summary, required this.money});

  final LoanSummary summary;
  final String Function(double) money;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final error = Theme.of(context).colorScheme.error;
    final divider = Theme.of(context).dividerColor.withValues(alpha: .25);
    Widget col(String label, double value, Color color) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: TextStyle(
                      fontSize: 11, color: Theme.of(context).hintColor)),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(money(value),
                    style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w600,
                        color: color)),
              ),
            ],
          ),
        );
    return BeeSurface(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      borderRadius: BorderRadius.circular(18),
      child: Row(children: [
        col(l.loanPendingCollection, summary.toCollect, primary),
        Container(width: 1, height: 36, color: divider),
        const SizedBox(width: 16),
        col(l.loanPendingRepayment, summary.toRepay, error),
      ]),
    );
  }
}

class _LoanCard extends StatelessWidget {
  const _LoanCard({
    super.key,
    required this.loan,
    required this.money,
    required this.onSettle,
    required this.onDetails,
    required this.onEdit,
    required this.onDelete,
  });

  final LoanRecord loan;
  final String Function(double) money;
  final VoidCallback onSettle, onDetails, onEdit, onDelete;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final accent =
        loan.isLend ? theme.colorScheme.primary : theme.colorScheme.error;
    final statusText = loan.isSettled
        ? l.loanSettled
        : loan.isLend
            ? (loan.settledAmount > 0.005
                ? l.loanPartiallyCollected
                : l.loanPendingCollection)
            : (loan.settledAmount > 0.005
                ? l.loanPartiallyRepaid
                : l.loanPendingRepayment);
    final paidLabel = loan.isLend ? l.loanCollectedAmount : l.loanRepaidAmount;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: BeeSurface(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
        borderRadius: BorderRadius.circular(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              key: ValueKey('loan-open-${loan.id}'),
              onTap: onDetails,
              borderRadius: BorderRadius.circular(12),
              child: Row(children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    loan.isLend
                        ? Icons.north_east_rounded
                        : Icons.south_west_rounded,
                    size: 20,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Flexible(
                          child: Text(loan.counterparty,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.w600)),
                        ),
                        const SizedBox(width: 5),
                        _LoanPill(
                          text: loan.isLend ? l.loanLend : l.loanBorrow,
                          color: accent,
                        ),
                      ]),
                      const SizedBox(height: 2),
                      Text(
                        '${loan.accountName ?? ''} · ${_loanDate(loan.happenedAt)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: hint),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      loan.isSettled ? l.loanSettled : money(loan.outstanding),
                      style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: loan.isSettled ? hint : null),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      statusText,
                      style: TextStyle(
                          fontSize: 10,
                          color: loan.isSettled
                              ? hint
                              : (loan.isOverdue
                                  ? theme.colorScheme.error
                                  : hint)),
                    ),
                  ],
                ),
              ]),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: loan.progress,
                minHeight: 5,
                backgroundColor: theme.dividerColor.withValues(alpha: .18),
                valueColor: AlwaysStoppedAnimation<Color>(accent),
              ),
            ),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(
                child: Text(
                  '${l.loanPrincipal} ${money(loan.principal)} · $paidLabel ${money(loan.settledAmount)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: hint),
                ),
              ),
              if (loan.dueDate != null) ...[
                const SizedBox(width: 6),
                Text(
                  loan.isOverdue
                      ? l.loanOverdue
                      : '${l.loanDuePrefix} ${_loanDate(loan.dueDate!)}',
                  style: TextStyle(
                      fontSize: 10.5,
                      color: loan.isOverdue ? theme.colorScheme.error : hint,
                      fontWeight:
                          loan.isOverdue ? FontWeight.w600 : FontWeight.w400),
                ),
              ],
            ]),
            const SizedBox(height: 8),
            Row(children: [
              if (!loan.isSettled)
                Expanded(
                  child: SizedBox(
                    height: 36,
                    child: FilledButton(
                      key: ValueKey('loan-settle-${loan.id}'),
                      onPressed: onSettle,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      child: Text(
                        loan.isLend
                            ? l.loanRecordCollection
                            : l.loanRecordRepayment,
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w500),
                      ),
                    ),
                  ),
                )
              else
                Expanded(
                  child: SizedBox(
                    height: 36,
                    child: OutlinedButton(
                      onPressed: onDetails,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      child: Text(l.commonDetail,
                          style: const TextStyle(fontSize: 12)),
                    ),
                  ),
                ),
              const SizedBox(width: 4),
              PopupMenuButton<String>(
                key: ValueKey('loan-menu-${loan.id}'),
                tooltip: l.commonMore,
                padding: EdgeInsets.zero,
                icon: Icon(Icons.more_horiz_rounded, size: 20, color: hint),
                onSelected: (value) {
                  switch (value) {
                    case 'detail':
                      onDetails();
                    case 'edit':
                      onEdit();
                    case 'delete':
                      onDelete();
                  }
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'detail',
                    child: Text(l.commonDetail),
                  ),
                  PopupMenuItem(
                    value: 'edit',
                    child: Text(l.commonEdit),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(l.commonDelete,
                        style: TextStyle(color: theme.colorScheme.error)),
                  ),
                ],
              ),
            ]),
          ],
        ),
      ),
    );
  }
}

class _LoanPill extends StatelessWidget {
  const _LoanPill({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(text,
            style: TextStyle(
                fontSize: 10, color: color, fontWeight: FontWeight.w600)),
      );
}
// ---------------------------------------------------------------------------
// 记收款 / 记还款
// ---------------------------------------------------------------------------

class _SettleResult {
  const _SettleResult({
    required this.amount,
    required this.accountId,
    required this.date,
    this.note,
    this.interest = 0,
    this.fee = 0,
  });
  final double amount;
  final int accountId;
  final DateTime date;
  final String? note;
  final double interest;
  final double fee;
}

class _LoanSettleSheet extends ConsumerStatefulWidget {
  const _LoanSettleSheet({required this.loan});
  final LoanRecord loan;

  @override
  ConsumerState<_LoanSettleSheet> createState() => _LoanSettleSheetState();
}

class _LoanSettleSheetState extends ConsumerState<_LoanSettleSheet> {
  late final TextEditingController _amountCtrl;
  late final TextEditingController _noteCtrl;
  late final TextEditingController _interestCtrl;
  late final TextEditingController _feeCtrl;
  late int _accountId;
  late DateTime _date;
  String? _error;

  @override
  void initState() {
    super.initState();
    _amountCtrl = TextEditingController(
        text: _trimNumber(widget.loan.outstanding));
    _noteCtrl = TextEditingController();
    _interestCtrl = TextEditingController();
    _feeCtrl = TextEditingController();
    _accountId = widget.loan.accountId;
    _date = DateTime.now();
  }

  static String _trimNumber(double v) {
    final s = v.toStringAsFixed(2);
    return s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    _interestCtrl.dispose();
    _feeCtrl.dispose();
    super.dispose();
  }

  double? get _parsed => double.tryParse(_amountCtrl.text.trim());

  double _optionalAmount(TextEditingController c) {
    final t = c.text.trim();
    if (t.isEmpty) return 0;
    return double.tryParse(t) ?? -1;
  }

  String? _validate() {
    final value = _parsed;
    if (value == null || !value.isFinite || value <= 0) {
      return AppLocalizations.of(context).loanAmountInvalid;
    }
    if (value - widget.loan.outstanding > 0.005) {
      return AppLocalizations.of(context).loanAmountTooLarge;
    }
    final interest = _optionalAmount(_interestCtrl);
    if (interest < 0) return '利息金额格式不正确';
    final fee = _optionalAmount(_feeCtrl);
    if (fee < 0) return '手续费金额格式不正确';
    return null;
  }

  void _submit() {
    final error = _validate();
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    final value = _parsed!;
    final actual =
        value > widget.loan.outstanding ? widget.loan.outstanding : value;
    Navigator.pop(
      context,
      _SettleResult(
        amount: actual,
        accountId: _accountId,
        date: _date,
        note: _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
        interest: _optionalAmount(_interestCtrl),
        fee: _optionalAmount(_feeCtrl),
      ),
    );
  }

  Future<void> _pickAccount() async {
    final l = AppLocalizations.of(context);
    final accounts =
        ref.read(loanFundsAccountsProvider(widget.loan.ledgerId)).valueOrNull ??
            const <Account>[];
    if (accounts.isEmpty) return;
    final selected = await showBeeSheet<String>(
      context,
      title: widget.loan.isLend
          ? l.loanCollectAccountLabel
          : l.loanRepayAccountLabel,
      child: BeeAccountPicker(
        currency: accounts.first.currency,
        filterByCurrency: false,
        allowUnset: false,
        unsetLabel: l.loanFundsAccount,
        accounts: accounts
            .map((item) => BeeAccountChoice(
                  id: '${item.id}',
                  name: item.name,
                  currency: item.currency,
                  balance: '',
                  icon: AccountTypeIcon(
                      type: item.type, icon: item.icon, size: 24),
                ))
            .toList(),
        selected: '$_accountId',
        searchLabel: l.commonSearch,
        emptyLabel: l.widgetNoAccounts,
        onSelected: (id) => Navigator.pop(context, id),
      ),
    );
    if (selected != null && mounted) {
      setState(() => _accountId = int.parse(selected));
    }
  }

  Future<void> _pickDate() async {
    final picked = await showWheelDatePicker(
      context,
      initial: _date,
      mode: WheelDatePickerMode.ymd,
      maxDate: DateTime.now(),
    );
    if (picked != null && mounted) setState(() => _date = picked);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final symbol = getCurrencySymbol(ref.watch(currentLedgerCurrencyProvider));
    final accountsAsync =
        ref.watch(loanFundsAccountsProvider(widget.loan.ledgerId));
    final accounts = accountsAsync.valueOrNull ?? const <Account>[];
    Account? account;
    for (final item in accounts) {
      if (item.id == _accountId) {
        account = item;
        break;
      }
    }
    if (account == null && accounts.isNotEmpty) {
      // 原资金账户已不可用（被隐藏/删除）时退回第一个可用账户。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _accountId = accounts.first.id);
      });
    }
    final outstanding = widget.loan.outstanding;
    final quickAmounts = <double>[
      outstanding,
      if (outstanding > 0.01) outstanding / 2,
    ];
    final error = _error;
    final valid = _validate() == null && account != null;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${l.loanOutstanding} $symbol${formatMoneyCompact(outstanding, trimZeros: false)}',
                style: TextStyle(fontSize: 12, color: hint),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('loan-settle-amount'),
                controller: _amountCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                ],
                onChanged: (_) => setState(() => _error = null),
                style:
                    const TextStyle(fontSize: 26, fontWeight: FontWeight.w600),
                decoration: InputDecoration(
                  prefixText: '$symbol ',
                  prefixStyle: TextStyle(
                      fontSize: 18, color: theme.colorScheme.onSurface),
                  hintText: l.loanAmountLabel,
                  errorText: error,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none),
                  filled: true,
                  fillColor: BeeCardTheme.of(context).soft,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final quick in quickAmounts)
                  ActionChip(
                    key: ValueKey(
                        'loan-quick-${quick == outstanding ? 'full' : 'half'}'),
                    label: Text(
                      quick == outstanding
                          ? '${l.loanSettleFull} $symbol${formatMoneyCompact(quick, trimZeros: false)}'
                          : '$symbol${formatMoneyCompact(quick, trimZeros: false)}',
                      style: const TextStyle(fontSize: 11),
                    ),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() {
                      _amountCtrl.text = _trimNumber(quick);
                      _error = null;
                    }),
                  ),
              ]),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('loan-settle-interest'),
                      controller: _interestCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                      ],
                      onChanged: (_) => setState(() => _error = null),
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        labelText: widget.loan.isLend ? '利息收入(可选)' : '利息支出(可选)',
                        isDense: true,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none),
                        filled: true,
                        fillColor: BeeCardTheme.of(context).soft,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('loan-settle-fee'),
                      controller: _feeCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                      ],
                      onChanged: (_) => setState(() => _error = null),
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        labelText: '手续费(可选)',
                        isDense: true,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none),
                        filled: true,
                        fillColor: BeeCardTheme.of(context).soft,
                      ),
                    ),
                  ),
                ]),
              ),
              const SizedBox(height: 6),
              _SheetRow(
                key: const ValueKey('loan-settle-account'),
                icon: Icons.account_balance_wallet_outlined,
                label: widget.loan.isLend
                    ? l.loanCollectAccountLabel
                    : l.loanRepayAccountLabel,
                value: account?.name ?? l.loanChooseAccountFirst,
                onTap: accounts.isEmpty ? null : _pickAccount,
              ),
              _SheetRow(
                key: const ValueKey('loan-settle-date'),
                icon: Icons.event_outlined,
                label: l.loanDateLabel,
                value: _loanDate(_date),
                onTap: _pickDate,
              ),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextField(
                  key: const ValueKey('loan-settle-note'),
                  controller: _noteCtrl,
                  decoration: InputDecoration(
                    labelText: l.loanNoteLabel,
                    hintText: l.commonNoteHint,
                    isDense: true,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none),
                    filled: true,
                    fillColor: BeeCardTheme.of(context).soft,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                height: 46,
                child: FilledButton(
                  key: const ValueKey('loan-settle-submit'),
                  onPressed: valid ? _submit : null,
                  child: Text(
                    '${widget.loan.isLend ? l.loanCollectTitle : l.loanRepayTitle}'
                    '${_parsed == null ? '' : ' $symbol${formatMoneyCompact(_parsed!, trimZeros: false)}'}',
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    this.onTap,
  });
  final IconData icon;
  final String label, value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 10),
        child: Row(children: [
          Icon(icon, size: 18, color: hint),
          const SizedBox(width: 8),
          Text(label, style: const TextStyle(fontSize: 13)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: hint),
            ),
          ),
          const SizedBox(width: 4),
          Icon(Icons.chevron_right, size: 16, color: hint),
        ]),
      ),
    );
  }
}
// ---------------------------------------------------------------------------
// 编辑借贷（只改对方 / 到期日 / 备注）
// ---------------------------------------------------------------------------

class _LoanEditResult {
  const _LoanEditResult({
    required this.counterparty,
    required this.dueDate,
    required this.note,
  });
  final String counterparty;
  final DateTime? dueDate;
  final String note;
}

class _LoanEditSheet extends ConsumerStatefulWidget {
  const _LoanEditSheet({required this.loan});
  final LoanRecord loan;

  @override
  ConsumerState<_LoanEditSheet> createState() => _LoanEditSheetState();
}

class _LoanEditSheetState extends ConsumerState<_LoanEditSheet> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _noteCtrl;
  DateTime? _dueDate;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.loan.counterparty);
    _noteCtrl = TextEditingController(text: widget.loan.note ?? '');
    _dueDate = widget.loan.dueDate;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showWheelDatePicker(
      context,
      initial: _dueDate ?? DateTime.now().add(const Duration(days: 30)),
      mode: WheelDatePickerMode.ymd,
      minDate: DateTime(2000),
    );
    if (picked != null && mounted) {
      setState(() =>
          _dueDate = DateTime(picked.year, picked.month, picked.day));
    }
  }

  void _submit() {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() =>
          _error = AppLocalizations.of(context).loanCounterpartyRequired);
      return;
    }
    Navigator.pop(
      context,
      _LoanEditResult(
        counterparty: name,
        dueDate: _dueDate,
        note: _noteCtrl.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final hint = Theme.of(context).hintColor;
    return SafeArea(
      top: false,
      child: Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('loan-edit-counterparty'),
                controller: _nameCtrl,
                onChanged: (_) => setState(() => _error = null),
                decoration: InputDecoration(
                  labelText: '${l.loanCounterparty} *',
                  errorText: _error,
                  isDense: true,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none),
                  filled: true,
                  fillColor: BeeCardTheme.of(context).soft,
                ),
              ),
              const SizedBox(height: 6),
              _SheetRow(
                key: const ValueKey('loan-edit-due-date'),
                icon: Icons.event_outlined,
                label: l.loanDueDateOptional,
                value: _dueDate == null ? '—' : _loanDate(_dueDate!),
                onTap: _pickDate,
              ),
              if (_dueDate != null)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => setState(() => _dueDate = null),
                    child: Text(l.loanDueDateClear),
                  ),
                ),
              TextField(
                key: const ValueKey('loan-edit-note'),
                controller: _noteCtrl,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: l.loanNoteLabel,
                  isDense: true,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none),
                  filled: true,
                  fillColor: BeeCardTheme.of(context).soft,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '${l.loanPrincipal} ${widget.loan.principal.toStringAsFixed(2)} · ${l.loanOutstanding} ${widget.loan.outstanding.toStringAsFixed(2)}',
                style: TextStyle(fontSize: 11, color: hint),
              ),
              const SizedBox(height: 14),
              SizedBox(
                height: 46,
                child: FilledButton(
                  key: const ValueKey('loan-edit-submit'),
                  onPressed: _submit,
                  child: Text(l.commonSave,
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
// ---------------------------------------------------------------------------
// 借贷详情 + 流水
// ---------------------------------------------------------------------------

class _LoanDetailSheet extends ConsumerStatefulWidget {
  const _LoanDetailSheet({required this.loan});
  final LoanRecord loan;

  @override
  ConsumerState<_LoanDetailSheet> createState() => _LoanDetailSheetState();
}

class _LoanDetailSheetState extends ConsumerState<_LoanDetailSheet> {
  Future<List<Transaction>>? _events;

  @override
  void initState() {
    super.initState();
    final store = ref.read(loanStoreProvider);
    if (store != null) _events = store.getEvents(widget.loan);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final loan = widget.loan;
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final accent =
        loan.isLend ? theme.colorScheme.primary : theme.colorScheme.error;
    final hidden = ref.watch(hideAmountsProvider);
    final symbol = getCurrencySymbol(ref.watch(currentLedgerCurrencyProvider));
    String money(double v) => hidden
        ? '••••'
        : '$symbol${formatMoneyCompact(v.abs(), trimZeros: false)}';
    final paidLabel = loan.isLend ? l.loanCollectedAmount : l.loanRepaidAmount;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(2, 0, 2, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  loan.isLend
                      ? Icons.north_east_rounded
                      : Icons.south_west_rounded,
                  size: 22,
                  color: accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text(loan.counterparty,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 17, fontWeight: FontWeight.w600)),
                      ),
                      const SizedBox(width: 5),
                      _LoanPill(
                        text: loan.isLend ? l.loanLend : l.loanBorrow,
                        color: accent,
                      ),
                    ]),
                    const SizedBox(height: 2),
                    Text(
                      '${loan.accountName ?? ''} · ${_loanDate(loan.happenedAt)}',
                      style: TextStyle(fontSize: 11, color: hint),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(money(loan.outstanding),
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.w700)),
                  Text(loan.isSettled ? l.loanSettled : l.loanOutstanding,
                      style: TextStyle(fontSize: 10, color: hint)),
                ],
              ),
            ]),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: loan.progress,
                minHeight: 6,
                backgroundColor: theme.dividerColor.withValues(alpha: .18),
                valueColor: AlwaysStoppedAnimation<Color>(accent),
              ),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: _InfoTile(
                    label: l.loanPrincipal, value: money(loan.principal)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _InfoTile(
                    label: paidLabel, value: money(loan.settledAmount)),
              ),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: _InfoTile(
                    label: l.loanDateLabel, value: _loanDate(loan.happenedAt)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _InfoTile(
                  label: l.loanDueDateOptional,
                  value: loan.dueDate == null ? '—' : _loanDate(loan.dueDate!),
                  valueColor: loan.isOverdue ? theme.colorScheme.error : null,
                ),
              ),
            ]),
            if (loan.note != null && loan.note!.isNotEmpty) ...[
              const SizedBox(height: 8),
              _InfoTile(label: l.loanNoteLabel, value: loan.note!),
            ],
            if (loan.interestTotal > 0.005 ||
                loan.feeTotal > 0.005 ||
                loan.badDebt > 0.005) ...[
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: _InfoTile(
                    label: '利息合计',
                    value: money(loan.interestTotal),
                    valueColor: loan.isLend
                        ? theme.colorScheme.primary
                        : theme.colorScheme.error,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _InfoTile(
                    label: '手续费合计',
                    value: money(loan.feeTotal),
                  ),
                ),
                if (loan.badDebt > 0.005) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: _InfoTile(
                      label: '已核销坏账',
                      value: money(loan.badDebt),
                      valueColor: theme.colorScheme.error,
                    ),
                  ),
                ],
              ]),
            ],
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              _ExtraChip(
                key: const ValueKey('loan-detail-append'),
                icon: Icons.add_card_outlined,
                label: loan.isLend ? '追加借出' : '追加借入',
                onTap: () => Navigator.pop(context, 'append'),
              ),
              _ExtraChip(
                key: const ValueKey('loan-detail-interest'),
                icon: Icons.percent_rounded,
                label: '记利息',
                onTap: () => Navigator.pop(context, 'interest'),
              ),
              _ExtraChip(
                key: const ValueKey('loan-detail-fee'),
                icon: Icons.receipt_long_outlined,
                label: '手续费',
                onTap: () => Navigator.pop(context, 'fee'),
              ),
              if (!loan.isSettled)
                _ExtraChip(
                  key: const ValueKey('loan-detail-baddebt'),
                  icon: Icons.report_problem_outlined,
                  label: loan.isLend ? '核销坏账' : '债务豁免',
                  danger: true,
                  onTap: () => Navigator.pop(context, 'baddebt'),
                ),
            ]),
            const SizedBox(height: 14),
            Text(
              '${l.loanDetailRecords} · ${loan.eventCount}',
              style: TextStyle(fontSize: 12, color: hint),
            ),
            const SizedBox(height: 4),
            FutureBuilder<List<Transaction>>(
              future: _events,
              builder: (context, snapshot) {
                final events = snapshot.data;
                if (events == null) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Center(
                      child: snapshot.hasError
                          ? Text(l.commonFailed)
                          : const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2)),
                    ),
                  );
                }
                return Column(children: [
                  for (final tx in events)
                    _EventRow(
                      tx: tx,
                      loan: loan,
                      money: money,
                      opening: tx.id == loan.openingTransactionId,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => TransactionDetailPage(
                            transactionId: tx.id,
                            ledgerId: tx.ledgerId,
                          ),
                        ),
                      ),
                    ),
                ]);
              },
            ),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                child: SizedBox(
                  height: 42,
                  child: OutlinedButton(
                    key: const ValueKey('loan-detail-edit'),
                    onPressed: () => Navigator.pop(context, 'edit'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: Text(l.commonEdit,
                        style: const TextStyle(fontSize: 13)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SizedBox(
                  height: 42,
                  child: OutlinedButton(
                    key: const ValueKey('loan-detail-delete'),
                    onPressed: () => Navigator.pop(context, 'delete'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      foregroundColor: theme.colorScheme.error,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: Text(l.commonDelete,
                        style: const TextStyle(fontSize: 13)),
                  ),
                ),
              ),
              if (!loan.isSettled) ...[
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: SizedBox(
                    height: 42,
                    child: FilledButton(
                      key: const ValueKey('loan-detail-settle'),
                      onPressed: () => Navigator.pop(context, 'settle'),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: Text(
                        loan.isLend
                            ? l.loanRecordCollection
                            : l.loanRecordRepayment,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
              ],
            ]),
          ],
        ),
      ),
    );
  }
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({required this.label, required this.value, this.valueColor});
  final String label, value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: BeeCardTheme.of(context).soft,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label,
                style: TextStyle(
                    fontSize: 10, color: Theme.of(context).hintColor)),
            const SizedBox(height: 2),
            Text(value,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: valueColor)),
          ],
        ),
      );
}

class _EventRow extends StatelessWidget {
  const _EventRow({
    required this.tx,
    required this.loan,
    required this.money,
    required this.opening,
    this.onTap,
  });
  final Transaction tx;
  final LoanRecord loan;
  final String Function(double) money;
  final bool opening;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final label = opening
        ? (loan.isLend ? l.loanEventOpeningLend : l.loanEventOpeningBorrow)
        : (loan.isLend ? l.loanEventCollect : l.loanEventRepay);
    // 借出：本金流出、收款流入；借入：本金流入、还款流出。
    final sign = loan.isLend ? (opening ? '-' : '+') : (opening ? '+' : '-');
    final positive = sign == '+';
    final color = positive ? theme.colorScheme.primary : null;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: (positive ? theme.colorScheme.primary : hint)
                .withValues(alpha: .10),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            positive ? Icons.south_west_rounded : Icons.north_east_rounded,
            size: 14,
            color: positive ? theme.colorScheme.primary : hint,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontSize: 12.5)),
              const SizedBox(height: 1),
              Text(
                '${_loanDate(tx.happenedAt)}'
                '${(tx.note ?? '').isEmpty ? '' : ' · ${tx.note}'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10.5, color: hint),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Text('$sign${money(tx.amount)}',
            style: TextStyle(
                fontSize: 12.5, fontWeight: FontWeight.w600, color: color)),
      ]),
      ),
    );
  }
}
/// 借贷扩展操作 chip（追加本金 / 利息 / 手续费 / 坏账核销）。
class _ExtraChip extends StatelessWidget {
  const _ExtraChip({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = danger ? theme.colorScheme.error : theme.colorScheme.primary;
    return ActionChip(
      avatar: Icon(icon, size: 15, color: color),
      label: Text(label, style: TextStyle(fontSize: 12, color: color)),
      onPressed: onTap,
      visualDensity: VisualDensity.compact,
      side: BorderSide(color: color.withValues(alpha: .25)),
      backgroundColor: color.withValues(alpha: .06),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    );
  }
}

class _LoanExtraResult {
  const _LoanExtraResult({
    required this.amount,
    required this.accountId,
    required this.date,
    this.note,
  });
  final double amount;
  final int accountId;
  final DateTime date;
  final String? note;
}

/// 通用「借贷扩展」输入弹层：kind = append / interest / fee / baddebt。
class _LoanExtraSheet extends ConsumerStatefulWidget {
  const _LoanExtraSheet({required this.loan, required this.kind});
  final LoanRecord loan;
  final String kind;

  @override
  ConsumerState<_LoanExtraSheet> createState() => _LoanExtraSheetState();
}

class _LoanExtraSheetState extends ConsumerState<_LoanExtraSheet> {
  final _amountCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  late int _accountId;
  late DateTime _date;
  String? _error;

  bool get _isBadDebt => widget.kind == 'baddebt';

  @override
  void initState() {
    super.initState();
    _accountId = widget.loan.accountId;
    _date = DateTime.now();
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  double? get _amount {
    if (_isBadDebt) return widget.loan.outstanding;
    final v = double.tryParse(_amountCtrl.text.trim());
    if (v == null || !v.isFinite || v <= 0) return null;
    return v;
  }

  void _submit() {
    final v = _amount;
    if (v == null || v <= 0) {
      setState(() => _error = '请输入正确金额');
      return;
    }
    Navigator.pop(
      context,
      _LoanExtraResult(
        amount: v,
        accountId: _accountId,
        date: _date,
        note: _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
      ),
    );
  }

  Future<void> _pickAccount() async {
    final l = AppLocalizations.of(context);
    final accounts =
        ref.read(loanFundsAccountsProvider(widget.loan.ledgerId)).valueOrNull ??
            const <Account>[];
    if (accounts.isEmpty) return;
    final selected = await showBeeSheet<String>(
      context,
      title: '资金账户',
      child: BeeAccountPicker(
        currency: accounts.first.currency,
        filterByCurrency: false,
        allowUnset: false,
        unsetLabel: l.loanFundsAccount,
        accounts: accounts
            .map((item) => BeeAccountChoice(
                  id: '${item.id}',
                  name: item.name,
                  currency: item.currency,
                  balance: '',
                  icon: AccountTypeIcon(
                      type: item.type, icon: item.icon, size: 24),
                ))
            .toList(),
        selected: '$_accountId',
        searchLabel: l.commonSearch,
        emptyLabel: l.widgetNoAccounts,
        onSelected: (id) => Navigator.pop(context, id),
      ),
    );
    if (selected != null && mounted) {
      setState(() => _accountId = int.parse(selected));
    }
  }

  Future<void> _pickDate() async {
    final picked = await showWheelDatePicker(
      context,
      initial: _date,
      mode: WheelDatePickerMode.ymd,
      maxDate: DateTime.now(),
    );
    if (picked != null && mounted) setState(() => _date = picked);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final symbol = getCurrencySymbol(ref.watch(currentLedgerCurrencyProvider));
    final accounts =
        ref.watch(loanFundsAccountsProvider(widget.loan.ledgerId)).valueOrNull ??
            const <Account>[];
    Account? account;
    for (final a in accounts) {
      if (a.id == _accountId) {
        account = a;
        break;
      }
    }
    final label = switch (widget.kind) {
      'append' => widget.loan.isLend ? '追加借出金额' : '追加借入金额',
      'interest' => widget.loan.isLend ? '利息收入金额' : '利息支出金额',
      'fee' => '手续费金额',
      _ => '核销金额',
    };
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_isBadDebt)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.error.withValues(alpha: .08),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    widget.loan.isLend
                        ? '将剩余待收 $symbol${formatMoneyCompact(widget.loan.outstanding, trimZeros: false)} 全额核销为坏账损失，借贷自动结清。'
                        : '将剩余待还 $symbol${formatMoneyCompact(widget.loan.outstanding, trimZeros: false)} 全额记为债务豁免收益，借贷自动结清。',
                    style: const TextStyle(fontSize: 12.5, height: 1.5),
                  ),
                )
              else
                TextField(
                  key: const ValueKey('loan-extra-amount'),
                  controller: _amountCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                  ],
                  onChanged: (_) => setState(() => _error = null),
                  style: const TextStyle(
                      fontSize: 24, fontWeight: FontWeight.w600),
                  decoration: InputDecoration(
                    prefixText: '$symbol ',
                    labelText: label,
                    errorText: _error,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none),
                    filled: true,
                    fillColor: BeeCardTheme.of(context).soft,
                  ),
                ),
              const SizedBox(height: 6),
              if (!_isBadDebt)
                _SheetRow(
                  key: const ValueKey('loan-extra-account'),
                  icon: Icons.account_balance_wallet_outlined,
                  label: '资金账户',
                  value: account?.name ?? '请选择账户',
                  onTap: accounts.isEmpty ? null : _pickAccount,
                ),
              _SheetRow(
                key: const ValueKey('loan-extra-date'),
                icon: Icons.event_outlined,
                label: '日期',
                value: _loanDate(_date),
                onTap: _pickDate,
              ),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextField(
                  key: const ValueKey('loan-extra-note'),
                  controller: _noteCtrl,
                  decoration: InputDecoration(
                    labelText: '备注',
                    isDense: true,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none),
                    filled: true,
                    fillColor: BeeCardTheme.of(context).soft,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                height: 46,
                child: FilledButton(
                  key: const ValueKey('loan-extra-submit'),
                  onPressed: (_amount != null && account != null) || _isBadDebt
                      ? _submit
                      : null,
                  child: const Text('保存',
                      style: TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
