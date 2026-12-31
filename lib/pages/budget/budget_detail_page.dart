import 'package:beecount_business_ui/beecount_business_ui.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db.dart';
import '../../l10n/app_localizations.dart';
import '../../providers.dart';
import '../../providers/budget_providers.dart';
import '../../utils/category_utils.dart';
import '../../utils/currencies.dart';
import '../shared/scaffold/widgets/page_scaffold.dart';
import 'budget_list_helpers.dart';
import 'budget_transactions_page.dart';
import 'budget_transfer_page.dart';
import 'overview/bindings/budget_overview.dart'
    show budgetTone, canEditLedgerBudget, openBudgetEditor;
import 'widgets/budget_list_card.dart';

/// v0.6 预算详情：预算本体、执行情况、本期转入/转出拆分与相关转移记录。
class BudgetDetailPage extends ConsumerWidget {
  const BudgetDetailPage(
      {super.key, required this.budgetId, required this.month});
  final int budgetId;
  final DateTime month;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final ledgerId = ref.watch(currentLedgerIdProvider);
    final dataAsync = ref.watch(budgetDetailProvider(
        (ledgerId: ledgerId, budgetId: budgetId, month: month)));
    final canEdit = canEditLedgerBudget(ref);
    return V4PageScaffold(
      body: Column(children: [
        BeePageHeader(
          title: l.budgetDetailTitle,
          leading: const BackButton(),
          actions: [
            if (canEdit && dataAsync.valueOrNull != null)
              BeeIconButton(
                key: const ValueKey('budget-detail-edit'),
                label: l.commonEdit,
                icon: const BeeLineIcon('PencilLine'),
                onPressed: () =>
                    openBudgetEditor(context, ref, budgetId: budgetId),
              ),
          ],
        ),
        Expanded(
          child: dataAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => Center(
              child: BeeEmptyState(
                title: 'Error: $error',
                icon: const BeeLineIcon('CircleAlert', size: 36),
                action: BeeButton(
                    label: l.v4RecordingRetry,
                    onPressed: () => ref.invalidate(budgetDetailProvider(
                        (ledgerId: ledgerId, budgetId: budgetId, month: month)))),
              ),
            ),
            data: (data) => data == null
                ? Center(
                    child: BeeEmptyState(
                      title: l.budgetDetailNotFound,
                      icon: const BeeLineIcon('Wallet', size: 48),
                    ),
                  )
                : _DetailBody(
                    data: data,
                    month: month,
                    ledgerId: ledgerId,
                    canEdit: canEdit,
                  ),
          ),
        ),
      ]),
    );
  }
}

class _DetailBody extends ConsumerWidget {
  const _DetailBody({
    required this.data,
    required this.month,
    required this.ledgerId,
    required this.canEdit,
  });
  final BudgetDetailData data;
  final DateTime month;
  final int ledgerId;
  final bool canEdit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final ledger = ref.watch(currentLedgerProvider).asData?.value;
    final symbol = getCurrencySymbol(ledger?.currency ?? 'CNY');
    final b = data.budget;
    final usage = data.usage;
    final all = ref.watch(allBudgetsProvider).valueOrNull ?? const <Budget>[];
    final categories =
        ref.watch(categoriesProvider).valueOrNull ?? const <Category>[];
    final byId = {for (final c in categories) c.id: c};
    final allBudgets = [...all];
    if (!allBudgets.any((e) => e.id == b.id)) allBudgets.add(b);
    final progress = budgetPeriodProgress(allBudgets, b);
    final periods = ref
            .watch(budgetPeriodsProvider(
                (ledgerId: ledgerId, budgetId: b.id, month: month)))
            .valueOrNull ??
        const <BudgetPeriodUsage>[];
    final name = budgetDisplayNameFor(b, data.categories, context, l);
    final percent = (usage.rate * 100).round();

    String transferBudgetName(int? id) {
      if (id == null) return l.budgetTransferNoBudget;
      final found = allBudgets.where((e) => e.id == id).firstOrNull;
      if (found == null) return '#$id';
      final cats = [
        for (final cid in budgetCategoryIdsOf(found))
          if (byId[cid] != null) byId[cid]!
      ];
      return budgetDisplayNameFor(found, cats, context, l);
    }

    Widget row(String label, String value,
            {FontWeight? weight, Color? valueColor}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 104,
                child: Text(label,
                    style: TextStyle(fontSize: 12, color: theme.hintColor)),
              ),
              Expanded(
                child: Text(value,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: weight ?? FontWeight.w500,
                        color: valueColor ?? theme.colorScheme.onSurface)),
              ),
            ],
          ),
        );

    final summary = BudgetListCard(
      name: name,
      periodLabel: budgetMonthLabel(month),
      periodIndex: progress.index,
      periodTotal: progress.total,
      percentText: '$percent% of ${budgetMoney(symbol, usage.budget)}',
      remainingText:
          '${budgetIsIncome(b) ? l.budgetIncomeRemaining : l.budgetRemaining} '
          '${budgetMoney(symbol, usage.remaining)}',
      progress: usage.rate,
      tone: budgetIsIncome(b) ? BeeBudgetTone.normal : budgetTone(usage),
      negativeRemaining: usage.remaining < 0,
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        summary,
        BeeSurface(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
          child: Column(children: [
            row(l.budgetNameLabel, name),
            row(
                l.budgetFilterTypeLabel,
                b.type == 'total'
                    ? l.budgetTypeTotalLabel
                    : l.budgetTypeCategoryLabel),
            row(l.budgetStatTypeLabel,
                budgetIsIncome(b) ? l.budgetStatIncome : l.budgetStatExpense),
            if (b.type == 'category')
              row(
                  l.budgetCategoryTitle,
                  data.categories.isEmpty
                      ? '—'
                      : data.categories
                          .map((c) =>
                              CategoryUtils.getDisplayName(c.name, context))
                          .join('、')),
            row(l.budgetDetailRange, budgetRangeLabel(b, l)),
            row(l.budgetTxAmountLabel, budgetTxRangeLabel(b, l, symbol)),
            row(l.budgetAmountLabel, budgetMoney(symbol, b.amount)),
            row(l.budgetDetailTransfersIn,
                '+${budgetMoney(symbol, data.incoming)}'),
            row(l.budgetDetailTransfersOut,
                '-${budgetMoney(symbol, data.outgoing)}'),
            row(l.budgetDetailEffective, budgetMoney(symbol, usage.budget),
                weight: FontWeight.w700),
            row(l.budgetUsed, budgetMoney(symbol, usage.used)),
            row(l.budgetRemaining, budgetMoney(symbol, usage.remaining),
                weight: FontWeight.w600,
                valueColor: usage.remaining < 0 ? theme.colorScheme.error : null),
          ]),
        ),
        if (data.transfers.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(l.budgetDetailTransfers,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: theme.hintColor)),
          const SizedBox(height: 8),
          BeeSurface(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
            child: Column(children: [
              for (final t in data.transfers)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(children: [
                    Expanded(
                      child: Text(
                          '${transferBudgetName(t.fromBudgetId)} → ${transferBudgetName(t.toBudgetId)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5)),
                    ),
                    const SizedBox(width: 8),
                    Text('${t.fromBudgetId == b.id ? '-' : '+'}${budgetMoney(symbol, t.amount)}',
                        style: const TextStyle(
                            fontSize: 12.5, fontWeight: FontWeight.w600)),
                  ]),
                ),
            ]),
          ),
        ],
        if (periods.length > 1) ...[
          const SizedBox(height: 16),
          Text(l.budgetDetailPeriods,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: theme.hintColor)),
          const SizedBox(height: 8),
          BeeSurface(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Column(children: [
              for (var i = 0; i < periods.length; i++)
                Builder(builder: (context) {
                  final p = periods[i];
                  final selected = p.budget.id == b.id;
                  return BeeMenuRow(
                    key: ValueKey('budget-period-row-${p.budget.id}'),
                    title:
                        '${l.budgetPeriodProgressTitle} ${p.index} · ${budgetMonthLabel(p.month)}',
                    subtitle:
                        '${(p.usage.rate * 100).round()}% of ${budgetMoney(symbol, p.usage.budget)}',
                    selected: selected,
                    divider: i != periods.length - 1,
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (selected)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Icon(Icons.check_circle,
                              size: 16, color: theme.colorScheme.primary),
                        ),
                      Text(budgetMoney(symbol, p.usage.remaining),
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: p.usage.remaining < 0
                                  ? theme.colorScheme.error
                                  : theme.hintColor)),
                    ]),
                    onTap: selected
                        ? null
                        : () => Navigator.of(context).pushReplacement(
                            MaterialPageRoute<void>(
                                builder: (_) => BudgetDetailPage(
                                    budgetId: p.budget.id,
                                    month: p.month))),
                  );
                }),
            ]),
          ),
        ],
        const SizedBox(height: 16),
        Row(children: [
          Expanded(
            child: BeeButton(
              key: const ValueKey('budget-detail-transactions'),
              label: l.budgetTransactionsTitle,
              icon: const BeeLineIcon('List', size: 18),
              kind: BeeButtonKind.secondary,
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => BudgetTransactionsPage(
                          budgetId: b.id, month: month))),
            ),
          ),
          if (canEdit) ...[
            const SizedBox(width: 8),
            Expanded(
              child: BeeButton(
                key: const ValueKey('budget-detail-transfer'),
                label: l.budgetTransferTitle,
                icon: const BeeLineIcon('ArrowLeftRight', size: 18),
                kind: BeeButtonKind.secondary,
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => BudgetTransferEditorPage(
                            ledgerId: ledgerId,
                            month: month,
                            initialFromBudgetId: b.id))),
              ),
            ),
          ],
        ]),
        if (canEdit) ...[
          const SizedBox(height: 8),
          BeeButton(
            key: const ValueKey('budget-detail-edit-button'),
            label: l.commonEdit,
            icon: const BeeLineIcon('PencilLine', size: 18),
            onPressed: () =>
                openBudgetEditor(context, ref, budgetId: b.id),
          ),
        ],
      ],
    );
  }
}
