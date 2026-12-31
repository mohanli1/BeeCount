import 'dart:async';
import 'package:beecount_business_ui/beecount_business_ui.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/db.dart';
import '../../data/repositories/local/local_repository.dart';
import '../../services/transaction/relation_service.dart';
import '../../l10n/app_localizations.dart';
import 'overview/bindings/budget_overview.dart';
import '../shared/scaffold/widgets/page_scaffold.dart';
import '../shared/resources/bindings/recording_category_icon.dart';
import '../../providers.dart';
import '../../providers/budget_providers.dart';
import '../../services/billing/post_processor.dart';
import '../../utils/category_utils.dart';
import '../../utils/currencies.dart';
part 'editor/bindings/budget_editor_actions.dart';

class BudgetEditPage extends ConsumerStatefulWidget {
  const BudgetEditPage({super.key, this.budget, this.isCategory = false});
  final Budget? budget;
  final bool isCategory;
  @override
  ConsumerState<BudgetEditPage> createState() => _BudgetEditPageState();
}

class _BudgetEditPageState extends ConsumerState<BudgetEditPage>
    with _BudgetEditorActions {
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context),
        ledger = ref.watch(currentLedgerProvider).asData?.value;
    final permitted = canEditLedgerBudget(ref);
    return V4PageScaffold(
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      BeePageHeader(
          title: widget.budget == null ? l.budgetAddTitle : l.budgetEditTitle,
          leading: BackButton(
              onPressed: _saving ? null : () => Navigator.maybePop(context)),
          actions: [
            if (widget.budget != null && permitted)
              BeeIconButton(
                  label: l.commonDelete,
                  icon: const BeeLineIcon('Trash2'),
                  onPressed: _saving || _loading ? null : _delete)
          ]),
      Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _loadError != null
                  ? BeeEmptyState(
                      title: '${l.commonError}: $_loadError',
                      action: BeeButton(
                          label: l.v4RecordingRetry, onPressed: _load))
                  : BeePageBody(eager: true, children: [
                      BeeBudgetEditorForm(
                          amountController: _amount,
                          type: _type,
                          mintLayout: true,
                          labels: BeeBudgetEditorLabels(
                              period: l.budgetPeriodRangeLabel,
                              statType: l.budgetStatTypeLabel,
                              statExpense: l.budgetStatExpense,
                              statIncome: l.budgetStatIncome,
                              category: l.budgetCategoryTitle,
                              name: l.budgetNameLabel,
                              nameHint: l.budgetNameHint,
                              txAmount: l.budgetTxAmountLabel,
                              txAny: l.budgetTxAmountAny,
                              txRange: l.budgetTxAmountRange,
                              txMinHint: l.budgetTxMinHint,
                              txMaxHint: l.budgetTxMaxHint,
                              repeat: l.budgetRepeatLabel,
                              repeatHint: l.budgetRepeatHint,
                              repeatTimes: l.budgetRepeatTimes,
                              timesUnit: l.budgetTimesUnit),
                          totalLabel: l.budgetTypeTotalLabel,
                          categoryTypeLabel: l.budgetTypeCategoryLabel,
                          categoryLabel: l.budgetCategoryLabel,
                          categoryHint: l.budgetCategoryMultiHint,
                          amountLabel: l.budgetAmountLabel,
                          amountHint: l.budgetAmountHint,
                          symbol: getCurrencySymbol(ledger?.currency ?? 'CNY'),
                          categoryName: _categoryDisplayNames.isEmpty
                              ? null
                              : _categoryDisplayNames.join('、'),
                          categoryNames: _categoryDisplayNames,
                          categoryIcon: _selectedCategories.isEmpty
                              ? null
                              : RecordingCategoryIcon(
                                  category: _selectedCategories.first,
                                  size: 24),
                          amountError: _amountError,
                          editing: widget.budget != null,
                          totalUnavailable: _totalUnavailable,
                          enabled: !_saving && permitted,
                          startMonth: _startMonth,
                          endMonth: _endMonth,
                          onStartMonth: _changeStartMonth,
                          onEndMonth: _changeEndMonth,
                          statType: _statType,
                          onStatType: _changeStatType,
                          onType: (value) => setState(() => _type = value),
                          onCategory: _pickCategory,
                          onRemoveCategoryIndex: _removeCategoryAt,
                          nameController: _name,
                          periodError: _periodError,
                          txRangeEnabled: _txRangeEnabled,
                          onTxRangeChanged: (value) => setState(() {
                            _txRangeEnabled = value;
                            _rangeError = null;
                          }),
                          minAmountController: _minAmount,
                          maxAmountController: _maxAmount,
                          rangeError: _rangeError,
                          showRepeat: widget.budget == null,
                          repeatEnabled: _repeatEnabled,
                          onRepeatChanged: (value) =>
                              setState(() => _repeatEnabled = value),
                          repeatCount: _repeatCount,
                          onRepeatCountChanged: (value) =>
                              setState(() => _repeatCount = value.clamp(1, 24)),
                          onAmountChanged: (_) {
                            if (_amountError != null) {
                              setState(() => _amountError = null);
                            }
                          }),
                      if (_allProjects.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(17, 14, 17, 4),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('项目过滤（可选）· 只统计所选项目下的交易',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: Theme.of(context).hintColor)),
                                const SizedBox(height: 8),
                                Wrap(spacing: 8, runSpacing: 6, children: [
                                  for (final p in _allProjects)
                                    BeeChoiceChip(
                                      label: p.name,
                                      compact: true,
                                      selected: _selectedProjects
                                          .any((x) => x.id == p.id),
                                      onSelected: (_) => setState(() {
                                        final i = _selectedProjects.indexWhere(
                                            (x) => x.id == p.id);
                                        if (i >= 0) {
                                          _selectedProjects.removeAt(i);
                                        } else {
                                          _selectedProjects.add(p);
                                        }
                                      }),
                                    ),
                                ]),
                              ]),
                        ),
                      if (_allAccounts.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(17, 14, 17, 4),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('账户过滤（可选）· 只统计所选账户下的交易',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: Theme.of(context).hintColor)),
                                const SizedBox(height: 8),
                                Wrap(spacing: 8, runSpacing: 6, children: [
                                  for (final a in _allAccounts)
                                    BeeChoiceChip(
                                      label: a.name,
                                      compact: true,
                                      selected: _selectedAccounts
                                          .any((x) => x.id == a.id),
                                      onSelected: (_) => setState(() {
                                        final i = _selectedAccounts.indexWhere(
                                            (x) => x.id == a.id);
                                        if (i >= 0) {
                                          _selectedAccounts.removeAt(i);
                                        } else {
                                          _selectedAccounts.add(a);
                                        }
                                      }),
                                    ),
                                ]),
                              ]),
                        ),
                      if (_allTags.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(17, 14, 17, 4),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('标签过滤（可选）· 只统计带有所选标签的交易',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: Theme.of(context).hintColor)),
                                const SizedBox(height: 8),
                                Wrap(spacing: 8, runSpacing: 6, children: [
                                  for (final t in _allTags)
                                    BeeChoiceChip(
                                      label: t.name,
                                      compact: true,
                                      selected:
                                          _selectedTags.any((x) => x.id == t.id),
                                      onSelected: (_) => setState(() {
                                        final i = _selectedTags
                                            .indexWhere((x) => x.id == t.id);
                                        if (i >= 0) {
                                          _selectedTags.removeAt(i);
                                        } else {
                                          _selectedTags.add(t);
                                        }
                                      }),
                                    ),
                                ]),
                              ]),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(17, 14, 17, 4),
                        child: Row(children: [
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('上期结余结转到本期',
                                      style: TextStyle(fontSize: 13)),
                                  const SizedBox(height: 2),
                                  Text('上期预算未花完的余额自动滚入本期有效预算',
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: Theme.of(context).hintColor)),
                                ]),
                          ),
                          Switch(
                            key: const ValueKey('budget-carry-over-switch'),
                            value: _carryOver,
                            onChanged: (v) => setState(() => _carryOver = v),
                          ),
                        ]),
                      ),
                    ])),
      SafeArea(
          top: false,
          child: Padding(
              padding: const EdgeInsets.fromLTRB(17, 8, 17, 12),
              child: BeeButton(
                  label: l.commonSave,
                  icon: const BeeLineIcon('Check', size: 18),
                  loading: _saving,
                  onPressed:
                      _saving || _loading || _loadError != null || !permitted
                          ? null
                          : _save)))
    ]));
  }
}
