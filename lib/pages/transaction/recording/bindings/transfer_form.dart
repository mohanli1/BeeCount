import 'dart:async';

import 'package:beecount_ui/beecount_ui.dart';
import 'package:beecount_business_ui/beecount_business_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../data/db.dart';
import '../../../../providers.dart';
import 'recording_save.dart';
import 'transfer_inline_accounts.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../account/account_edit_page.dart';
import 'amount_editor_sheet.dart';
import '../../../../utils/account_type_utils.dart';
import '../../../shared/resources/bindings/recording_category_icon.dart';

/// Account selection and the existing recording editor share one page. New
/// transfers require a same-currency pair, independent of the ledger currency.
class TransferForm extends ConsumerStatefulWidget {
  final bool initialExcludeFromStats, initialExcludeFromBudget;
  final String? initialCurrencyCode;
  final double? initialNativeAmount;
  final VoidCallback onTransferComplete;
  final ValueChanged<bool>? onSavingChanged;
  final int? initialFromAccountId, initialToAccountId, editingTransactionId;
  /// 编辑/复制时带入的交易分类 id（8 个内置转账分类之一）；新转账传 null。
  final int? initialCategoryId;
  final double? initialAmount;
  final String? initialNote;
  final DateTime? initialDate;
  final List<int>? initialTagIds;
  final bool systemKeyboardVisible;
  const TransferForm(
      {super.key,
      this.initialExcludeFromStats = false,
      this.initialExcludeFromBudget = false,
      this.initialCurrencyCode,
      this.initialNativeAmount,
      required this.onTransferComplete,
      this.onSavingChanged,
      this.initialFromAccountId,
      this.initialToAccountId,
      this.editingTransactionId,
      this.initialCategoryId,
      this.initialAmount,
      this.initialNote,
      this.initialDate,
      this.initialTagIds,
      this.systemKeyboardVisible = false});
  @override
  ConsumerState<TransferForm> createState() => TransferFormState();
}

class TransferFormState extends ConsumerState<TransferForm> {
  int? _fromAccountId, _toAccountId, _retryTransactionId;
  late final int _ledgerId;
  late DateTime _initialDate;
  GlobalKey<AmountEditorSheetState> _editorKey =
      GlobalKey<AmountEditorSheetState>();
  bool _saving = false, _reset = false;
  // 8 个内置转账分类；null 表示尚未加载完成（此时只显示账户区）。
  List<Category>? _transferCategories;
  int? _transferCategoryId;
  // 重置（「再记」）时恢复的默认分类：legacy「转账」。
  int? _defaultTransferCategoryId;
  // 本次打开的初始分类：用于判断用户是否真的改过分类（编辑非 legacy
  // 分类的既有交易不能被误判成已有草稿改动）。
  int? _initialTransferCategoryId;
  bool _transferCategoriesRequested = false;
  bool get _accountsChanged =>
      _fromAccountId != widget.initialFromAccountId ||
      _toAccountId != widget.initialToAccountId;
  bool get _categoryChanged =>
      _transferCategoryId != _initialTransferCategoryId;
  bool get hasDraftChanges =>
      _accountsChanged ||
      _categoryChanged ||
      (_editorKey.currentState?.hasDraftChanges ?? false);
  bool get hasContentToDiscard =>
      _accountsChanged ||
      _categoryChanged ||
      (_editorKey.currentState?.hasContentToDiscard ?? false);
  bool get _originalPair =>
      !_reset &&
      widget.editingTransactionId != null &&
      _fromAccountId == widget.initialFromAccountId &&
      _toAccountId == widget.initialToAccountId;
  @override
  void initState() {
    super.initState();
    _ledgerId = ref.read(currentLedgerIdProvider);
    _initialDate = widget.initialDate ?? DateTime.now();
    _fromAccountId = widget.initialFromAccountId;
    _toAccountId = widget.initialToAccountId;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_transferCategoriesRequested) return;
    _transferCategoriesRequested = true;
    // 必须用当前 BuildContext 的 AppLocalizations：widget 测试里 MaterialApp
    // 指定 zh，而平台 locale 可能是 en，不能依赖 resolveAppLocalizations(null)。
    unawaited(_loadTransferCategories(AppLocalizations.of(context)));
  }

  Future<void> _loadTransferCategories(AppLocalizations l10n) async {
    List<Category> categories;
    try {
      categories = await ref
          .read(repositoryProvider)
          .getTransferCategories(l10n: l10n);
    } catch (error) {
      debugPrint('TransferForm: 加载转账分类失败: $error');
      categories = const <Category>[];
    }
    if (!mounted) return;
    Category? legacy;
    for (final category in categories) {
      if (category.sortOrder < 0) {
        legacy = category;
        break;
      }
    }
    final defaultId = legacy?.id ??
        (categories.isEmpty ? null : categories.first.id);
    final requested = widget.initialCategoryId;
    final initialId = requested != null &&
            categories.any((category) => category.id == requested)
        ? requested
        : defaultId;
    setState(() {
      _transferCategories = categories;
      _defaultTransferCategoryId = defaultId;
      _initialTransferCategoryId = initialId;
      _transferCategoryId = initialId;
    });
  }

  Widget _buildTransferCategoryGrid(
      BuildContext context, List<Category> categories, bool narrow) {
    final theme = Theme.of(context);
    Widget tile(Category category) {
      final selected = category.id == _transferCategoryId;
      return RecordingCategoryTile(
        key: ValueKey('transfer-category-${category.id}'),
        compact: narrow,
        label: category.name,
        selected: selected,
        icon: RecordingCategoryIcon(
          category: category,
          size: 18,
          color: selected
              ? theme.colorScheme.onPrimary
              : theme.colorScheme.onSurface,
        ),
        onTap: () {
          if (_saving) return;
          FocusManager.instance.primaryFocus?.unfocus();
          setState(() => _transferCategoryId = category.id);
        },
      );
    }

    const columns = 4;
    final rows = <Widget>[];
    for (var i = 0; i < categories.length; i += columns) {
      rows.add(Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: List.generate(
            columns,
            (offset) => Expanded(
                child: i + offset < categories.length
                    ? tile(categories[i + offset])
                    : const SizedBox.shrink())),
      ));
    }
    return Padding(
      key: const ValueKey('transfer-category-section'),
      padding: const EdgeInsets.fromLTRB(13, 10, 13, 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final base = ref.watch(currentLedgerCurrencyProvider);
    final query = (
      ledgerId: _ledgerId,
      fromPin: _reset ? null : widget.initialFromAccountId,
      toPin: _reset ? null : widget.initialToAccountId
    );
    final available = ref.watch(transferInlineAccountsProvider(query));
    return available.when(
      skipLoadingOnReload: true,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, _) => Center(
          child: TextButton(
              onPressed: () =>
                  ref.invalidate(transferInlineAccountsProvider(query)),
              child: Text(l.v4RecordingRetry))),
      data: (all) {
        final pins = {
          if (query.fromPin != null) query.fromPin!,
          if (query.toPin != null) query.toPin!
        };
        final accounts = all
            .where((account) => isTransferInlineAccountEligible(account,
                pinnedIds: pins, editing: widget.editingTransactionId != null))
            .toList();
        Account? account(int? id) {
          for (final item in accounts) {
            if (item.id == id) return item;
          }
          return null;
        }

        final from = account(_fromAccountId), to = account(_toAccountId);
        final validPair = from != null &&
            to != null &&
            from.id != to.id &&
            (from.currency.toUpperCase() == to.currency.toUpperCase() ||
                _originalPair);
        final currency = _originalPair
            ? (widget.initialCurrencyCode ?? from?.currency ?? base)
            : (from?.currency ?? base);
        Future<void> select(bool isFrom) async {
          if (_saving) return;
          FocusManager.instance.primaryFocus?.unfocus();
          final candidates = isFrom
              ? accounts
              : accounts
                  .where((item) =>
                      item.id != _fromAccountId &&
                      (from == null ||
                          item.currency.toUpperCase() ==
                              from.currency.toUpperCase() ||
                          (_originalPair &&
                              item.id == widget.initialToAccountId)))
                  .toList();
          final selected = await showBeeSheet<String>(context,
              title: isFrom ? l.transferFromAccount : l.transferToAccount,
              child: BeeAccountPicker(
                  currency: from?.currency ?? base,
                  filterByCurrency: false,
                  allowUnset: false,
                  unsetLabel: l.transferSelectAccount,
                  accounts: candidates
                      .map((item) => BeeAccountChoice(
                          id: '${item.id}',
                          name: item.name,
                          currency: item.currency,
                          balance: '',
                          detail: item.hidden ? l.accountHiddenTag : null,
                          icon: AccountTypeIcon(type: item.type, icon: item.icon, size: 24)))
                      .toList(),
                  selected: '${isFrom ? _fromAccountId : _toAccountId}',
                  searchLabel: l.transferSelectAccount,
                  emptyLabel: l.widgetNoAccounts,
                  onSelected: (id) => Navigator.pop(context, id)));
          if (selected == null || !mounted) return;
          final id = int.parse(selected);
          setState(() {
            if (isFrom) {
              _fromAccountId = id;
              final newFrom = account(id), oldTo = account(_toAccountId);
              if (_toAccountId == id ||
                  (!_originalPair &&
                      newFrom != null &&
                      oldTo != null &&
                      newFrom.currency.toUpperCase() !=
                          oldTo.currency.toUpperCase())) {
                _toAccountId = null;
              }
            } else {
              _toAccountId = id;
            }
          });
        }

        Future<void> addAccount() async {
          if (_saving) return;
          FocusManager.instance.primaryFocus?.unfocus();
          await Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => AccountEditPage(ledgerId: _ledgerId)));
          if (mounted) ref.invalidate(transferInlineAccountsProvider(query));
        }

        final hasEligiblePair = validPair ||
            accounts.map((item) => item.currency.toUpperCase()).toSet().length <
                accounts.length;
        final addAccountButton = BeeButton(
            key: const ValueKey('transfer-add-account'),
            label: l.accountAddButton,
            kind: BeeButtonKind.secondary,
            compact: true,
            onPressed: addAccount);
        final transferCategories = _transferCategories;
        // 分类区始终展示（即使还没账户）：与支出/收入页一样，分类是记账页的
        // 固定组成部分；账户为空时下方仍显示「暂无账户 + 添加账户」。
        final showTransferCategories = transferCategories != null &&
            transferCategories.isNotEmpty;
        final narrow = MediaQuery.sizeOf(context).width <= 340 &&
            MediaQuery.sizeOf(context).height -
                    MediaQuery.viewPaddingOf(context).vertical <
                720;
        var selectedCategoryName = l.transferTitle;
        for (final category in transferCategories ?? const <Category>[]) {
          if (category.id == _transferCategoryId) {
            selectedCategoryName = category.name;
            break;
          }
        }
        return AmountEditorSheet(
          key: _editorKey,
          cardLayout: true,
          systemKeyboardVisible: widget.systemKeyboardVisible,
          categorySection: Column(mainAxisSize: MainAxisSize.min, children: [
            if (showTransferCategories)
              _buildTransferCategoryGrid(context, transferCategories, narrow),
            if (accounts.isEmpty)
              BeeMenuRow(
                  key: const ValueKey('transfer-empty-accounts'),
                  title: l.widgetNoAccounts,
                  leading: const BeeLineIcon('Wallet', size: 24),
                  trailing: addAccountButton)
            else ...[
              BeeTransferAccountPair(
                  fromLabel: l.transferFromAccount,
                  toLabel: l.transferToAccount,
                  fromName: from?.name ?? l.transferSelectAccount,
                  toName: to?.name ?? l.transferSelectAccount,
                  fromDetail: from?.hidden == true
                      ? l.accountHiddenTag
                      : from?.currency,
                  toDetail: to?.hidden == true
                      ? l.accountHiddenTag
                      : to?.currency,
                  fromIcon: from == null
                      ? null
                      : AccountTypeIcon(type: from.type, icon: from.icon, size: 24),
                  toIcon: to == null
                      ? null
                      : AccountTypeIcon(type: to.type, icon: to.icon, size: 24),
                  onFrom: () => select(true),
                  onTo: () => select(false)),
              if (!hasEligiblePair)
                Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: addAccountButton),
            ],
          ]),
          categoryName: selectedCategoryName,
          canSubmit: validPair,
          blockedSubmitLabel: l.transferSelectAccount,
          externalDraftChanged: _accountsChanged || _categoryChanged,
          initialDate: _initialDate,
          initialAmount: _reset ? null : widget.initialAmount,
          initialNote: _reset ? null : widget.initialNote,
          initialTagIds: _reset ? null : widget.initialTagIds,
          showAccountPicker: false,
          // v0.5：新转账也显示「再记」；保存后留在本页继续记下一笔。
          allowContinueAdding: widget.editingTransactionId == null,
          ledgerId: _ledgerId,
          editingTransactionId: widget.editingTransactionId,
          transactionKind: 'transfer',
          initialExcludeFromStats: widget.initialExcludeFromStats,
          initialExcludeFromBudget: widget.initialExcludeFromBudget,
          initialCurrencyCode: _reset ? null : widget.initialCurrencyCode,
          initialNativeAmount: _reset ? null : widget.initialNativeAmount,
          fixedCurrencyCode: currency,
          onSubmit: (result) async {
            if (_saving || !validPair) return;
            final fromId = _fromAccountId!, toId = _toAccountId!;
            setState(() => _saving = true);
            widget.onSavingChanged?.call(true);
            try {
              await persistTransferDraft(ref,
                  ledgerId: _ledgerId,
                  fromAccountId: fromId,
                  toAccountId: toId,
                  result: result,
                  editingId: widget.editingTransactionId ?? _retryTransactionId,
                  onCreated: (id) => _retryTransactionId = id,
                  pinnedAccountIds: pins,
                  categoryId: _transferCategoryId);
              _retryTransactionId = null;
              if (!mounted || !context.mounted) return;
              showBeeToast(
                  context,
                  widget.editingTransactionId == null
                      ? l.transferCreateSuccess
                      : l.transferUpdateSuccess,
                  tone: BeeTone.success);
              final continueAdding = result.continueAdding &&
                  widget.editingTransactionId == null;
              if (!continueAdding) widget.onTransferComplete();
              if (mounted && widget.editingTransactionId == null) {
                setState(() {
                  _reset = true;
                  _fromAccountId = null;
                  _toAccountId = null;
                  _initialDate = DateTime.now();
                  _editorKey = GlobalKey<AmountEditorSheetState>();
                  // 「再记」下一笔恢复默认 legacy「转账」分类。
                  _transferCategoryId = _defaultTransferCategoryId;
                  _initialTransferCategoryId = _defaultTransferCategoryId;
                });
              }
            } finally {
              if (mounted) {
                setState(() => _saving = false);
                widget.onSavingChanged?.call(false);
              }
            }
          },
        );
      },
    );
  }
}
