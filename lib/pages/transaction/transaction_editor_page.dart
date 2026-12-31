import 'dart:async';

import '../shared/scaffold/widgets/page_scaffold.dart';
import '../shared/pickers/wheel_date_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:beecount_business_ui/beecount_business_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../providers.dart';
import '../../data/db.dart';
import '../../data/repositories/local/local_repository.dart';
import '../../utils/shared_ledger_picker_filter.dart';
import 'recording/bindings/amount_editor_sheet.dart';
import 'recording/bindings/transfer_form.dart';
import 'recording/bindings/recording_category_section.dart';
import 'recording/bindings/recording_save.dart';
import '../../data/repositories/local/loan_store.dart';
import '../../providers/budget_providers.dart';
import '../../services/billing/post_processor.dart';

/// 交易编辑器页面
/// 支持创建/编辑收入、支出和转账记录
class TransactionEditorPage extends ConsumerStatefulWidget {
  final bool isCopy;
  final String initialKind; // 'expense', 'income', or 'transfer'
  // Retained for existing callers; recording now opens the full editor.
  final bool quickAdd;

  final int? initialCategoryId;
  final String? initialNote; // 用于金额输入弹窗回填备注
  final double? initialAmount;
  final DateTime? initialDate;
  final int? editingTransactionId;
  final int? initialAccountId;
  final int? initialToAccountId; // 转账时的目标账户
  final List<int>? initialTagIds; // 初始标签ID列表
  final bool initialExcludeFromStats; // 不计入收支，编辑模式回显
  final bool initialExcludeFromBudget; // 不计入预算，编辑模式回显
  /// v39 报销三态回显(0/1/2)，仅支出可见。
  final int initialReimbursementStatus;
  final double initialReimbursedAmount;
  /// 已结清报销单回显实收金额的币种（收款流水原币或本位币），仅展示用。
  final String? initialReimbursedCurrency;
  // v30 多币种编辑回显(推隐含汇率用)
  final String? initialCurrencyCode;
  final double? initialNativeAmount;
  /// v46 支付渠道回显（稳定 key；null = 未记录/自动识别）。
  final String? initialPaymentChannel;

  /// v49 优惠金额回显（编辑支出时回填；null/0 = 无优惠）。
  final double? initialDiscountAmount;

  const TransactionEditorPage({
    super.key,
    this.isCopy = false,
    required this.initialKind,
    this.quickAdd = false,
    this.initialCategoryId,
    this.initialNote,
    this.initialAmount,
    this.initialDate,
    this.editingTransactionId,
    this.initialAccountId,
    this.initialToAccountId,
    this.initialTagIds,
    this.initialExcludeFromStats = false,
    this.initialExcludeFromBudget = false,
    this.initialReimbursementStatus = 0,
    this.initialReimbursedAmount = 0,
    this.initialReimbursedCurrency,
    this.initialCurrencyCode,
    this.initialNativeAmount,
    this.initialPaymentChannel,
    this.initialDiscountAmount,
  });

  /// Reuse business fields only; saving takes the normal creation path.
  factory TransactionEditorPage.copy({
    required Transaction source,
    required List<int> tagIds,
    DateTime? now,
  }) =>
      TransactionEditorPage(
        isCopy: true,
        initialKind: source.type,
        quickAdd: true,
        initialCategoryId: source.categorySyncIdOverride == null
            ? source.categoryId
            : syntheticIdForSyncId(source.categorySyncIdOverride!),
        initialAccountId: source.accountSyncIdOverride == null
            ? source.accountId
            : syntheticIdForSyncId(source.accountSyncIdOverride!),
        initialToAccountId: source.toAccountSyncIdOverride == null
            ? source.toAccountId
            : syntheticIdForSyncId(source.toAccountSyncIdOverride!),
        initialAmount: source.amount,
        initialDate: now ?? DateTime.now(),
        initialNote: source.note,
        initialTagIds: List.unmodifiable(tagIds),
        initialExcludeFromStats: source.excludeFromStats,
        initialExcludeFromBudget: source.excludeFromBudget,
        // 复制为新账默认"非报销"：沿用已报销会让副本直接不进统计。
        initialCurrencyCode: source.currencyCode,
        initialNativeAmount: source.nativeAmount,
        initialPaymentChannel: source.paymentChannel,
        initialDiscountAmount: source.discountAmount,
      );

  @override
  ConsumerState<TransactionEditorPage> createState() =>
      _TransactionEditorPageState();
}

class _TransactionEditorPageState extends ConsumerState<TransactionEditorPage> {
  late int _selectedType;
  Category? _cardCategory;
  GlobalKey<AmountEditorSheetState> _cardEditorKey =
      GlobalKey<AmountEditorSheetState>();
  final _transferEditorKey = GlobalKey<TransferFormState>();
  final _moreCategoriesFallback = ValueNotifier<VoidCallback?>(null);
  bool _cardReset = false;
  int? _retryTransactionId;
  bool _cardDirty = false;
  bool _cardReady = false;
  bool _cardInitFailed = false;
  bool _cardSaving = false;
  bool _homeScrollScheduled = false;
  int? _cardInitialAccountId;
  late int _cardLedgerId;
  late DateTime _cardInitialDate;

  // v40 借贷草稿：金额/备注/日期/账户复用 AmountEditorSheet 内部状态，
  // 这里只保存借贷特有字段。
  final TextEditingController _loanCounterpartyCtrl = TextEditingController();
  int _loanDirection = 0; // 0=借出 1=借入
  DateTime? _loanDueDate;

  bool get _hasLoanDraft =>
      _loanCounterpartyCtrl.text.trim().isNotEmpty || _loanDueDate != null;

  @override
  void dispose() {
    _loanCounterpartyCtrl.dispose();
    _moreCategoriesFallback.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _cardInitialDate = widget.initialDate ?? DateTime.now();
    _selectedType = switch (widget.initialKind) {
      'income' => 1,
      'transfer' => 2,
      'loan' => 3,
      _ => 0,
    };
    _cardLedgerId = ref.read(currentLedgerIdProvider);
    _initializeCardEditor();
  }

  Future<void> _initializeCardEditor() async {
    if (_cardInitFailed) setState(() => _cardInitFailed = false);
    try {
      final repo = ref.read(repositoryProvider);
      final initialId = widget.initialCategoryId;
      Category? category;
      if (initialId != null) {
        category = initialId < 0 && repo is LocalRepository
            ? await repo.db.findCategoryBySyntheticId(initialId)
            : await repo.getCategoryById(initialId);
      }
      final account = widget.initialAccountId ??
          (widget.editingTransactionId == null && !widget.isCopy
              ? await defaultRecordingAccount(
                  ref, widget.initialKind, _cardLedgerId)
              : null);
      if (!mounted) return;
      setState(() {
        _cardCategory = category;
        _cardInitialAccountId = account;
        _cardReady = true;
      });
    } catch (_) {
      if (mounted) setState(() => _cardInitFailed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cards = BeeCardTheme.fromBrightness(theme.brightness);
    final l10n = AppLocalizations.of(context);
    final onPrimary =
        ThemeData.estimateBrightnessForColor(theme.colorScheme.primary) ==
                Brightness.light
            ? const Color(0xff262829)
            : Colors.white;
    final kind = switch (_selectedType) {
      1 => 'income',
      2 => 'transfer',
      3 => 'loan',
      _ => 'expense',
    };
    final isTransfer = kind == 'transfer';
    final isLoan = kind == 'loan';
    final preferredColumns = isTransfer || isLoan
        ? 4
        : ref.watch(recordingCategoryColumnsProvider
            .select((preference) => preference.valueOrNull ?? 4));
    return Theme(
      data: theme.copyWith(
          textButtonTheme: TextButtonThemeData(
              style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.onSurfaceVariant)),
          filledButtonTheme: FilledButtonThemeData(
              style: FilledButton.styleFrom(
                  foregroundColor: onPrimary,
                  backgroundColor: theme.colorScheme.primary,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)))),
          outlinedButtonTheme: OutlinedButtonThemeData(
              style: OutlinedButton.styleFrom(
                  foregroundColor: theme.colorScheme.onSurface,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)))),
          colorScheme: theme.colorScheme.copyWith(onPrimary: onPrimary),
          extensions: [
            ...theme.extensions.values
                .where((extension) => extension is! BeeCardTheme),
            cards
          ]),
      child: V4PageScaffold(
          backgroundColor: cards.canvas,
          body: SafeArea(
              child: AbsorbPointer(
            absorbing: _cardSaving,
            child: Column(children: [
              RecordingHeader(
                  height: MediaQuery.sizeOf(context).height -
                              MediaQuery.viewPaddingOf(context).vertical <
                          720
                      ? (MediaQuery.sizeOf(context).width <= 340 ? 44 : 46)
                      : 50,
                  labels: [
                    l10n.categoryExpense,
                    l10n.categoryIncome,
                    l10n.transferTitle,
                    l10n.loanTitle
                  ],
                  selectedIndex: _selectedType,
                  backLabel: l10n.commonBack,
                  onBack: () => Navigator.maybePop(context),
                  moreLabel: l10n.txFlagMoreOptions,
                  onMore: isTransfer || isLoan
                      ? null
                      : () =>
                          _cardEditorKey.currentState?.showRecordingOptions(),
                  onChanged: _changeType),
              Expanded(
                child: _cardInitFailed
                    ? Center(
                        child: TextButton(
                            onPressed: _initializeCardEditor,
                            child: Text(l10n.v4RecordingRetry)))
                    : !_cardReady
                        ? const Center(child: CircularProgressIndicator())
                        : isTransfer
                            ? TransferForm(
                                key: _transferEditorKey,
                                systemKeyboardVisible:
                                    MediaQuery.viewInsetsOf(context).bottom >
                                        kMinInteractiveDimension,
                                onSavingChanged: (saving) {
                                  if (mounted) {
                                    setState(() => _cardSaving = saving);
                                  }
                                },
                                onTransferComplete: () {
                                  _showLatestAfterRecording();
                                  Navigator.pop(context);
                                },
                                initialFromAccountId: widget.initialAccountId,
                                initialToAccountId: widget.initialToAccountId,
                                editingTransactionId:
                                    widget.editingTransactionId,
                                // 编辑/复制转账时带入原分类，回显到转账分类宫格。
                                initialCategoryId: _cardCategory?.id,
                                initialAmount: widget.initialAmount,
                                initialNote: widget.initialNote,
                                initialDate: widget.initialDate,
                                initialTagIds: widget.initialTagIds,
                                initialExcludeFromStats:
                                    widget.initialExcludeFromStats,
                                initialExcludeFromBudget:
                                    widget.initialExcludeFromBudget,
                                initialCurrencyCode: widget.initialCurrencyCode,
                                initialNativeAmount: widget.initialNativeAmount,
                              )
                            : AmountEditorSheet(
                                key: _cardEditorKey,
                                cardLayout: true,
                                systemKeyboardVisible:
                                    // Some floating/minimized IMEs report a
                                    // 1px inset without covering the editor.
                                    MediaQuery.viewInsetsOf(context).bottom >
                                        kMinInteractiveDimension,
                                categoryName: isLoan ? l10n.loanTitle : _cardCategory?.name ?? '',
                                categoryId: _cardCategory?.id,
                                categorySyncId: (_cardCategory?.id ?? 0) < 0
                                    ? _cardCategory?.syncId
                                    : null,
                                categorySection: isLoan ? _buildLoanSection(context) : RecordingCategorySection(
                                    ledgerId: _cardLedgerId,
                                    kind: kind,
                                    preferredColumns: preferredColumns,
                                    selectedId: _cardCategory?.id,
                                    moreInDetails: _moreCategoriesFallback,
                                    // v0.5：垂直滚动铺开全部一级分类，去掉「更多」格与二级菜单弹窗。
                                    scrollable: true,
                                    onSelected: (category) => setState(() {
                                          _cardCategory = category;
                                          _cardDirty = true;
                                        })),
                                moreCategoriesFallback: isLoan ? null : _moreCategoriesFallback,
                                canSubmit: isLoan
                                    ? _loanCounterpartyCtrl.text.trim().isNotEmpty
                                    : _cardCategory != null,
                                blockedSubmitLabel: isLoan
                                    ? l10n.loanCounterpartyRequired
                                    : null,
                                requireAccount: isLoan,
                                onLedgerChanged:
                                    widget.editingTransactionId == null &&
                                            !widget.isCopy
                                        ? _changeCardLedger
                                        : null,
                                externalDraftChanged: _cardDirty || (isLoan && _hasLoanDraft),
                                initialDate: _cardInitialDate,
                                initialAmount:
                                    _cardReset ? null : widget.initialAmount,
                                initialNote:
                                    _cardReset ? null : widget.initialNote,
                                initialAccountId: _cardInitialAccountId,
                                initialTagIds:
                                    _cardReset ? null : widget.initialTagIds,
                                showAccountPicker: true,
                                ledgerId: _cardLedgerId,
                                editingTransactionId:
                                    widget.editingTransactionId,
                                transactionKind: kind,
                                initialExcludeFromStats:
                                    widget.initialExcludeFromStats,
                                initialExcludeFromBudget:
                                    widget.initialExcludeFromBudget,
                                initialReimbursementStatus: _cardReset
                                    ? 0
                                    : widget.initialReimbursementStatus,
                                initialReimbursedAmount: _cardReset
                                    ? 0
                                    : widget.initialReimbursedAmount,
                                initialReimbursedCurrency: _cardReset
                                    ? null
                                    : widget.initialReimbursedCurrency,
                                initialCurrencyCode: _cardReset
                                    ? null
                                    : widget.initialCurrencyCode,
                                initialNativeAmount: _cardReset
                                    ? null
                                    : widget.initialNativeAmount,
                                initialPaymentChannel: _cardReset
                                    ? null
                                    : widget.initialPaymentChannel,
                                initialDiscountAmount: _cardReset
                                    ? null
                                    : widget.initialDiscountAmount,
                                fixedCurrencyCode: isLoan
                                    ? ref.watch(currentLedgerCurrencyProvider)
                                    : null,
                                allowContinueAdding: !widget.isCopy &&
                                    widget.editingTransactionId == null,
                                onSubmit: (result) async {
                                  if (isLoan) {
                                    if (_cardSaving) return;
                                    setState(() => _cardSaving = true);
                                    try {
                                      await _saveLoan(result,
                                          targetLedgerId: _cardLedgerId);
                                    } finally {
                                      if (mounted) {
                                        setState(() => _cardSaving = false);
                                      }
                                    }
                                    return;
                                  }
                                  final category = _cardCategory;
                                  if (category == null || _cardSaving) return;
                                  setState(() => _cardSaving = true);
                                  try {
                                    await _saveTransaction(
                                        category, kind, result,
                                        targetLedgerId: _cardLedgerId);
                                  } finally {
                                    if (mounted) {
                                      setState(() => _cardSaving = false);
                                    }
                                  }
                                }),
              ),
            ]),
          ))),
    );
  }

  Future<void> _changeCardLedger(int ledgerId) async {
    final accountKind = _selectedType == 1 ? 'income' : 'expense';
    final accountId = await defaultRecordingAccount(ref, accountKind, ledgerId);
    if (!mounted) return;
    ref.read(currentLedgerIdProvider.notifier).state = ledgerId;
    _moreCategoriesFallback.value = null;
    setState(() {
      _cardLedgerId = ledgerId;
      _cardInitialAccountId = accountId;
      _cardCategory = null;
      _cardDirty = false;
      _cardReset = true;
      _cardInitialDate = DateTime.now();
      _retryTransactionId = null;
      _loanCounterpartyCtrl.clear();
      _loanDueDate = null;
      _cardEditorKey = GlobalKey<AmountEditorSheetState>();
    });
  }

  Future<void> _changeType(int index) async {
    if (!_cardReady || _cardSaving || _selectedType == index) return;
    final previousIndex = _selectedType;
    final previousLedger = _cardLedgerId;
    final previousIsTransfer = previousIndex == 2;
    final previousIsLoan = previousIndex == 3;
    final nextIsTransfer = index == 2;
    final sheetState = _cardEditorKey.currentState;
    final hasInput = previousIsTransfer
        ? (_transferEditorKey.currentState?.hasContentToDiscard ?? false)
        : previousIsLoan
            ? ((sheetState?.hasContentToDiscard ?? false) || _hasLoanDraft)
            : _cardCategory != null ||
                (sheetState?.hasContentToDiscard ?? false);
    // 转账与借贷使用独立的表单状态：切入/切出会丢掉对方已填内容，先确认。
    final crossesIndependentForm =
        previousIsTransfer || nextIsTransfer || previousIsLoan;
    if (crossesIndependentForm && hasInput) {
      final l10n = AppLocalizations.of(context);
      final discard = await showBeeConfirm(context,
          title: l10n.v4RecordingDiscardTitle,
          message: l10n.v4RecordingDiscardMessage,
          confirmLabel: l10n.commonConfirm,
          cancelLabel: l10n.commonCancel);
      if (!discard || !mounted) return;
    }
    var hadChanges = _cardCategory != null ||
        (sheetState?.hasDraftChanges ?? false) ||
        (previousIsLoan && _hasLoanDraft);
    if (!hadChanges &&
        !previousIsTransfer &&
        !nextIsTransfer &&
        widget.editingTransactionId == null &&
        !widget.isCopy &&
        widget.initialAccountId == null &&
        widget.initialCurrencyCode == null) {
      final accountId = await defaultRecordingAccount(
          ref, index == 1 ? 'income' : 'expense', _cardLedgerId);
      if (!mounted ||
          _selectedType != previousIndex ||
          _cardLedgerId != previousLedger) {
        return;
      }
      // Input may have changed while the default account was loading.
      hadChanges = _cardCategory != null ||
          (_cardEditorKey.currentState?.hasDraftChanges ?? false) ||
          (previousIsLoan && _hasLoanDraft);
      if (!hadChanges &&
          (_cardEditorKey.currentState
                  ?.applyDefaultAccountIfUntouched(accountId) ??
              false)) {
        _cardInitialAccountId = accountId;
      }
    }
    if (!mounted ||
        _selectedType != previousIndex ||
        _cardLedgerId != previousLedger) {
      return;
    }
    _moreCategoriesFallback.value = null;
    setState(() {
      _selectedType = index;
      _cardCategory = null;
      if (previousIsLoan && index != 3) {
        // 用户确认放弃借贷草稿后，避免草稿在再次切回时“复活”。
        _loanCounterpartyCtrl.clear();
        _loanDueDate = null;
      }
      _cardDirty = crossesIndependentForm ? false : hadChanges;
    });
  }
  void _showLatestAfterRecording() {
    if (widget.editingTransactionId != null || _homeScrollScheduled) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    _homeScrollScheduled = true;
    final homeScroll = ref.read(homeScrollToTopProvider.notifier);
    // Wait for the editor to exit, including after a series of saves.
    unawaited(route.completed.then((_) {
      if (homeScroll.mounted) homeScroll.state++;
    }));
  }

  Future<void> _saveTransaction(
    Category c,
    String kind,
    AmountEditorResult res, {
    required int targetLedgerId,
  }) async {
    await persistRecordingDraft(ref,
        ledgerId: targetLedgerId,
        category: c,
        kind: kind,
        result: res,
        editingId: widget.editingTransactionId ?? _retryTransactionId,
        onCreated: (id) => _retryTransactionId = id);
    // 更新小组件数据（后台执行，不阻塞UI）
    if (mounted) {
      _showLatestAfterRecording();
      updateAppWidget(ref);
    }
    _retryTransactionId = null;
    if (res.continueAdding && mounted) {
      setState(() {
        _cardEditorKey = GlobalKey<AmountEditorSheetState>();
        _cardReset = true;
        _cardCategory = null;
        _cardDirty = false;
        _retryTransactionId = null;
        _cardInitialDate = DateTime.now();
      });
    }
    if (!res.continueAdding && mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
    if (res.continueAdding && mounted) {
      showBeeToast(
        context,
        AppLocalizations.of(context).transactionSavedNextCategory,
        tone: BeeTone.success,
      );
    }
    // 反馈：轻微触感 + 系统点击音
    HapticFeedback.lightImpact();
    SystemSound.play(SystemSoundType.click);
  }


  // ---------------- v40 借入借出 ----------------

  Future<void> _pickLoanDueDate() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final initial = _loanDueDate ?? DateTime.now().add(const Duration(days: 30));
    final res = await showWheelDatePicker(
      context,
      initial: initial,
      mode: WheelDatePickerMode.ymd,
      minDate: DateTime(2000),
    );
    if (res != null && mounted) {
      setState(() {
        _loanDueDate = DateTime(res.year, res.month, res.day);
        _cardDirty = true;
      });
    }
  }

  Widget _buildLoanSection(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final cards = BeeCardTheme.of(context);
    final lend = _loanDirection == 0;
    final due = _loanDueDate;
    String fmt(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return Padding(
      key: const ValueKey('loan-form'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
        BeeSegmented<int>(
          dense: true,
          items: [
            BeeSegment(0, l10n.loanTabLend),
            BeeSegment(1, l10n.loanTabBorrow),
          ],
          value: _loanDirection,
          onChanged: (value) {
            if (value == _loanDirection) return;
            setState(() {
              _loanDirection = value;
              _cardDirty = true;
            });
          },
        ),
        const SizedBox(height: 10),
        Text(lend ? l10n.loanLendHint : l10n.loanBorrowHint,
            style: TextStyle(fontSize: 11, height: 1.5, color: hint)),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('loan-counterparty'),
          controller: _loanCounterpartyCtrl,
          onChanged: (_) => setState(() => _cardDirty = true),
          textInputAction: TextInputAction.done,
          maxLength: 30,
          style: const TextStyle(fontSize: 14),
          decoration: InputDecoration(
            labelText: '${l10n.loanCounterparty} *',
            hintText: l10n.loanCounterpartyHint,
            counterText: '',
            isDense: true,
            filled: true,
            fillColor: cards.soft,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            prefixIcon: Icon(Icons.person_outline, size: 18, color: hint),
            prefixIconConstraints:
                const BoxConstraints(minWidth: 40, minHeight: 20),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(22),
                borderSide: BorderSide.none),
            enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(22),
                borderSide: BorderSide.none),
            focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(22),
                borderSide: BorderSide(
                    color: theme.colorScheme.primary.withValues(alpha: .55))),
          ),
        ),
        const SizedBox(height: 10),
        Material(
          color: cards.soft,
          borderRadius: BorderRadius.circular(22),
          child: InkWell(
            key: const ValueKey('loan-due-date'),
            borderRadius: BorderRadius.circular(22),
            onTap: _pickLoanDueDate,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(children: [
                Icon(Icons.event_outlined, size: 18, color: hint),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    due == null
                        ? l10n.loanDueDateOptional
                        : '${l10n.loanDuePrefix} ${fmt(due)}',
                    style: TextStyle(
                        fontSize: 13,
                        color: due == null ? hint : theme.colorScheme.onSurface),
                  ),
                ),
                if (due != null)
                  GestureDetector(
                    key: const ValueKey('loan-due-date-clear'),
                    onTap: () => setState(() {
                      _loanDueDate = null;
                      _cardDirty = true;
                    }),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(Icons.close, size: 16, color: hint),
                    ),
                  )
                else
                  Icon(Icons.chevron_right, size: 16, color: hint),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: theme.colorScheme.primary.withValues(alpha: .07),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.info_outline,
                size: 15, color: theme.colorScheme.primary),
            const SizedBox(width: 7),
            Expanded(
              child: Text(l10n.loanSelectFundsAccountHint,
                  style: TextStyle(fontSize: 11, height: 1.45, color: hint)),
            ),
          ]),
        ),
        ],
      ),
    );
  }

  Future<void> _saveLoan(AmountEditorResult res,
      {required int targetLedgerId}) async {
    final l10n = AppLocalizations.of(context);
    final counterparty = _loanCounterpartyCtrl.text.trim();
    if (counterparty.isEmpty) return;
    final accountId = res.accountId;
    if (accountId == null) {
      showBeeToast(context, l10n.loanChooseAccountFirst,
          tone: BeeTone.warning);
      return;
    }
    final store = ref.read(loanStoreProvider);
    if (store == null) throw StateError('Loan store unavailable');
    final isLend = _loanDirection == 0;
    try {
      await store.createLoan(
        ledgerId: targetLedgerId,
        direction: isLend ? LoanDirection.lend : LoanDirection.borrow,
        counterparty: counterparty,
        principal: res.amount,
        fundsAccountId: accountId,
        happenedAt: res.date,
        dueDate: _loanDueDate,
        note: res.note,
        accountNamePrefix: isLend
            ? l10n.loanAccountLendPrefix
            : l10n.loanAccountBorrowPrefix,
      );
    } catch (_) {
      if (mounted) {
        showBeeToast(context, l10n.loanSaveFailed, tone: BeeTone.error);
      }
      return;
    }
    _refreshAfterLoanChange(targetLedgerId);
    if (mounted) {
      _showLatestAfterRecording();
      updateAppWidget(ref);
      showBeeToast(context, l10n.loanSaveSuccess, tone: BeeTone.success);
    }
    if (res.continueAdding && mounted) {
      setState(() {
        _cardEditorKey = GlobalKey<AmountEditorSheetState>();
        _cardReset = true;
        _cardCategory = null;
        _cardDirty = false;
        _retryTransactionId = null;
        _cardInitialDate = DateTime.now();
        _loanCounterpartyCtrl.clear();
        _loanDueDate = null;
      });
    } else if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
    HapticFeedback.lightImpact();
    SystemSound.play(SystemSoundType.click);
  }

  void _refreshAfterLoanChange(int ledgerId) {
    ref.invalidate(countsForLedgerProvider(ledgerId));
    ref.read(statsRefreshProvider.notifier).state++;
    ref.read(budgetRefreshProvider.notifier).state++;
    ref.read(loanRefreshProvider.notifier).state++;
    PostProcessor.sync(ref, ledgerId: ledgerId);
  }}
