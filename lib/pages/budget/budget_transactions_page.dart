import 'dart:math' as math;

import 'package:beecount_business_ui/beecount_business_ui.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../data/db.dart';
import '../../l10n/app_localizations.dart';
import '../../providers.dart';
import '../../providers/budget_providers.dart';
import '../../services/billing/post_processor.dart';
import '../../utils/category_utils.dart';
import '../../utils/currencies.dart';
import '../../utils/month_range.dart';
import '../../utils/slip_delete_message.dart';
import '../shared/dialogs/app_dialogs.dart';
import '../shared/resources/bindings/recording_category_icon.dart';
import '../shared/scaffold/widgets/page_scaffold.dart';
import 'budget_list_helpers.dart';

/// v0.6 预算「查看交易」：与 getBudgetUsage 同口径（类型、分类含子类、
/// exclude_from_budget、金额区间、账本月周期、报销折算）列出本期相关流水。
class BudgetTransactionsPage extends ConsumerStatefulWidget {
  const BudgetTransactionsPage(
      {super.key, required this.budgetId, required this.month});
  final int budgetId;
  final DateTime month;

  @override
  ConsumerState<BudgetTransactionsPage> createState() =>
      _BudgetTransactionsPageState();
}

class _BudgetTransactionsPageState
    extends ConsumerState<BudgetTransactionsPage> {
  late final int _ledgerId;
  Future<_BudgetTxData?>? _future;

  @override
  void initState() {
    super.initState();
    _ledgerId = ref.read(currentLedgerIdProvider);
    _future = _load();
  }

  Future<_BudgetTxData?> _load() async {
    final repo = ref.read(repositoryProvider);
    final ledger = ref.read(currentLedgerProvider).asData?.value;
    final budgets = await repo.getAllBudgets(_ledgerId);
    final budget = budgets.where((b) => b.id == widget.budgetId).firstOrNull;
    if (budget == null) return null;
    final categories = await repo.getAllCategories();
    final byId = {for (final c in categories) c.id: c};
    final ids = budgetCategoryIdsOf(budget).toSet();
    final statType = budgetIsIncome(budget) ? 'income' : 'expense';
    final startDay = ledger?.monthStartDay ?? 1;
    final range = periodForLabel(widget.month.year, widget.month.month, startDay);
    final txs = await repo.getTransactionsByLedger(_ledgerId);
    final matched = <Transaction>[];
    for (final t in txs) {
      if (t.type != statType) continue;
      if (t.excludeFromBudget) continue;
      if (t.happenedAt.isBefore(range.start) ||
          !t.happenedAt.isBefore(range.end)) {
        continue;
      }
      if (ids.isNotEmpty) {
        final catId = t.categoryId;
        if (catId == null) continue;
        final cat = byId[catId];
        final match = ids.contains(catId) ||
            (cat?.parentId != null && ids.contains(cat!.parentId));
        if (!match) continue;
      }
      final amount = t.nativeAmount ?? t.amount;
      if (budget.minAmount != null && amount < budget.minAmount!) continue;
      if (budget.maxAmount != null && amount > budget.maxAmount!) continue;
      matched.add(t);
    }
    matched.sort((a, c) => c.happenedAt.compareTo(a.happenedAt));
    return _BudgetTxData(
      budget: budget,
      categories: [for (final id in ids) if (byId[id] != null) byId[id]!],
      categoryById: byId,
      transactions: matched,
    );
  }

  Future<void> _deleteTransaction(Transaction t) async {
    final l = AppLocalizations.of(context);
    final ledgerId = _ledgerId;
    try {
      final repo = ref.read(repositoryProvider);
      final tx = await repo.getTransactionById(t.id);
      if (tx == null || tx.ledgerId != ledgerId) {
        throw StateError('Transaction scope changed');
      }
      await repo.deleteTransaction(t.id);
      if (!mounted) return;
      ref.invalidate(countsForLedgerProvider(ledgerId));
      ref.read(statsRefreshProvider.notifier).state++;
      ref.read(budgetRefreshProvider.notifier).state++;
      PostProcessor.sync(ref, ledgerId: ledgerId);
      setState(() => _future = _load());
      if (mounted) {
        showBeeToast(context, l.ledgersDeleted, tone: BeeTone.success);
      }
    } catch (e) {
      if (mounted) {
        showBeeToast(context, '${l.commonError}: $e', tone: BeeTone.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final ledger = ref.watch(currentLedgerProvider).asData?.value;
    final symbol = getCurrencySymbol(ledger?.currency ?? 'CNY');
    return V4PageScaffold(
      body: Column(children: [
        BeePageHeader(
          title: l.budgetTransactionsTitle,
          leading: const BackButton(),
        ),
        Expanded(
          child: FutureBuilder<_BudgetTxData?>(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(
                  child: BeeEmptyState(
                    title: 'Error: ${snapshot.error}',
                    icon: const BeeLineIcon('CircleAlert', size: 36),
                  ),
                );
              }
              final data = snapshot.data;
              if (data == null) {
                return Center(
                  child: BeeEmptyState(
                    title: l.budgetDetailNotFound,
                    icon: const BeeLineIcon('Wallet', size: 48),
                  ),
                );
              }
              final name = budgetDisplayNameFor(
                  data.budget, data.categories, context, l);
              if (data.transactions.isEmpty) {
                return Column(children: [
                  _caption(name, symbol, l),
                  Expanded(
                    child: Center(
                      child: BeeEmptyState(
                        title: l.budgetTransactionsEmpty,
                        icon: const BeeLineIcon('ReceiptText', size: 44),
                      ),
                    ),
                  ),
                ]);
              }
              return Column(children: [
                _caption(name, symbol, l),
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    itemCount: data.transactions.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final t = data.transactions[index];
                      final category = t.categoryId == null
                          ? null
                          : data.categoryById[t.categoryId];
                      final catName = category == null
                          ? l.v4DetailMissingCategory
                          : CategoryUtils.getDisplayName(category.name, context,
                              kind: t.type);
                      final amount = _countedAmount(t);
                      final note = t.note?.trim() ?? '';
                      final surface = BeeSurface(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: BeeMenuRow(
                          title: catName,
                          subtitle: '${DateFormat('yyyy.MM.dd').format(t.happenedAt)}'
                              '${note.isEmpty ? '' : ' · $note'}',
                          leading: category == null
                              ? const BeeLineIcon('Shapes', size: 22)
                              : RecordingCategoryIcon(
                                  category: category, size: 22),
                          trailing: Text(
                            budgetMoney(symbol, amount, compact: false),
                            style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600),
                          ),
                        ),
                      );
                      return TransactionSwipeAction(
                        deleteLabel: l.commonDelete,
                        onDeleteRequested: () async {
                          final confirmed = await AppDialog.confirm<bool>(
                              context,
                              title: t.slipId != null
                                  ? slipDeleteConfirmTitle
                                  : l.deleteConfirmTitle,
                              message: t.slipId != null
                                  ? slipDeleteConfirmMessage
                                  : l.deleteConfirmMessage);
                          if (confirmed == true) {
                            await _deleteTransaction(t);
                          }
                        },
                        child: surface,
                      );
                    },
                  ),
                ),
              ]);
            },
          ),
        ),
      ]),
    );
  }

  Widget _caption(String name, String symbol, AppLocalizations l) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 2, 20, 8),
        child: Row(children: [
          Expanded(
            child: Text('$name · ${budgetMonthLabel(widget.month)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 12, color: Theme.of(context).hintColor)),
          ),
          Text(l.budgetUsed,
              style: TextStyle(
                  fontSize: 11, color: Theme.of(context).hintColor)),
        ]),
      );

  /// 与 getBudgetUsage 的 expenseExpr 同口径：报销中=0；已报销=原额-实收。
  double _countedAmount(Transaction t) {
    final native = t.nativeAmount ?? t.amount;
    if (t.type == 'expense') {
      if (t.reimbursementStatus == 1) return 0;
      if (t.reimbursementStatus == 2) {
        return math.max(0, native - (t.reimbursedAmount ?? 0));
      }
    }
    return native;
  }
}

class _BudgetTxData {
  const _BudgetTxData({
    required this.budget,
    required this.categories,
    required this.categoryById,
    required this.transactions,
  });
  final Budget budget;
  final List<Category> categories;
  final Map<int, Category> categoryById;
  final List<Transaction> transactions;
}
