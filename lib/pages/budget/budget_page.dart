import 'package:beecount_business_ui/beecount_business_ui.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/db.dart';
import '../../data/repositories/local/local_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../providers.dart';
import '../../providers/budget_providers.dart';
import '../../utils/currencies.dart';
import '../shared/scaffold/widgets/page_scaffold.dart';
import 'budget_detail_page.dart';
import 'budget_list_helpers.dart';
import 'budget_transactions_page.dart';
import 'budget_transfer_page.dart';
import 'overview/bindings/budget_overview.dart'
    show budgetTone, canEditLedgerBudget, openBudgetEditor;
import 'widgets/budget_list_card.dart';

/// v0.6 预算页：预算列表（筛选/期间切换/卡片菜单/预算转移入口/使用说明/长按排序）。
class BudgetPage extends ConsumerStatefulWidget {
  const BudgetPage({super.key});
  @override
  ConsumerState<BudgetPage> createState() => _BudgetPageState();
}

enum _BudgetFilter { all, expense, income, total, category }

class _BudgetPageState extends ConsumerState<BudgetPage> {
  late DateTime _month;
  _BudgetFilter _filter = _BudgetFilter.all;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month);
  }

  String _filterLabel(AppLocalizations l, _BudgetFilter f) => switch (f) {
        _BudgetFilter.all => l.budgetFilterAll,
        _BudgetFilter.expense => l.budgetFilterExpense,
        _BudgetFilter.income => l.budgetFilterIncome,
        _BudgetFilter.total => l.budgetFilterTotal,
        _BudgetFilter.category => l.budgetFilterCategory,
      };

  bool _matches(Budget b, _BudgetFilter f) => switch (f) {
        _BudgetFilter.all => true,
        _BudgetFilter.expense => !budgetIsIncome(b),
        _BudgetFilter.income => budgetIsIncome(b),
        _BudgetFilter.total => b.type == 'total',
        _BudgetFilter.category => b.type == 'category',
      };

  void _shiftMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta);
    });
  }

  Future<void> _pickFilter(AppLocalizations l) async {
    final picked = await showBeeSheet<_BudgetFilter>(
      context,
      title: l.budgetFilterTypeLabel,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final f in _BudgetFilter.values)
            BeeMenuRow(
              key: ValueKey('budget-filter-option-${f.name}'),
              title: _filterLabel(l, f),
              selected: _filter == f,
              divider: f != _BudgetFilter.values.last,
              trailing: _filter == f
                  ? const BeeLineIcon('Check', size: 18)
                  : null,
              onTap: () => Navigator.pop(context, f),
            ),
        ],
      ),
    );
    if (picked != null && mounted) setState(() => _filter = picked);
  }

  DateTime? _parseMonthKey(String? raw) {
    if (raw == null) return null;
    final parts = raw.trim().split('-');
    if (parts.length != 2) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (y == null || m == null || m < 1 || m > 12) return null;
    return DateTime(y, m);
  }

  Future<void> _pickPeriod(BudgetListItem item, List<Budget> everyBudget,
      List<BudgetListItem> active) async {
    final l = AppLocalizations.of(context);
    final sig = budgetSignature(item.budget);
    final group = everyBudget.where((b) => budgetSignature(b) == sig).toList()
      ..sort((a, b) {
        final sa = a.startMonth ?? '';
        final sb = b.startMonth ?? '';
        final byMonth = sa.compareTo(sb);
        return byMonth != 0 ? byMonth : a.id.compareTo(b.id);
      });
    if (group.length <= 1) return;
    final chosen = await showBeeSheet<DateTime>(
      context,
      title: l.budgetSwitchPeriod,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < group.length; i++)
            Builder(builder: (context) {
              final b = group[i];
              final month = _parseMonthKey(b.startMonth) ?? _month;
              final selected = month.year == _month.year &&
                  month.month == _month.month;
              final cats = active
                      .where((e) => e.budget.id == b.id)
                      .firstOrNull
                      ?.categories ??
                  const <Category>[];
              return BeeMenuRow(
                key: ValueKey('budget-period-option-${b.id}'),
                title: '${l.budgetPeriodProgressTitle} ${i + 1}'
                    ' · ${budgetMonthLabel(month)}',
                subtitle: budgetDisplayNameFor(b, cats, context, l),
                selected: selected,
                divider: i != group.length - 1,
                onTap: () => Navigator.pop(context, month),
              );
            }),
        ],
      ),
    );
    if (chosen != null && mounted) {
      setState(() => _month = DateTime(chosen.year, chosen.month));
    }
  }

  Future<void> _showActions(BudgetListItem item) async {
    final l = AppLocalizations.of(context);
    final ledgerId = ref.read(currentLedgerIdProvider);
    final canEdit = canEditLedgerBudget(ref);
    final name =
        budgetDisplayNameFor(item.budget, item.categories, context, l);
    final action = await showBeeSheet<String>(
      context,
      title: name,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          BeeMenuRow(
            key: const ValueKey('budget-action-detail'),
            title: l.budgetDetailTitle,
            leading: const BeeLineIcon('FileText', size: 19),
            divider: true,
            onTap: () => Navigator.pop(context, 'detail'),
          ),
          BeeMenuRow(
            key: const ValueKey('budget-action-transactions'),
            title: l.budgetTransactionsTitle,
            leading: const BeeLineIcon('List', size: 19),
            divider: canEdit,
            onTap: () => Navigator.pop(context, 'transactions'),
          ),
          if (canEdit) ...[
            BeeMenuRow(
              key: const ValueKey('budget-action-transfer'),
              title: l.budgetTransferTitle,
              leading: const BeeLineIcon('ArrowLeftRight', size: 19),
              divider: true,
              onTap: () => Navigator.pop(context, 'transfer'),
            ),
            BeeMenuRow(
              key: const ValueKey('budget-action-edit'),
              title: l.commonEdit,
              leading: const BeeLineIcon('PencilLine', size: 19),
              divider: true,
              onTap: () => Navigator.pop(context, 'edit'),
            ),
            BeeMenuRow(
              key: const ValueKey('budget-action-delete'),
              title: l.commonDelete,
              leading: const BeeLineIcon('Trash2', size: 19),
              danger: true,
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'detail':
        await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => BudgetDetailPage(
                budgetId: item.budget.id, month: _month)));
        break;
      case 'transactions':
        await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => BudgetTransactionsPage(
                budgetId: item.budget.id, month: _month)));
        break;
      case 'transfer':
        await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => BudgetTransferEditorPage(
                ledgerId: ledgerId,
                month: _month,
                initialFromBudgetId: item.budget.id)));
        break;
      case 'edit':
        await openBudgetEditor(context, ref, budgetId: item.budget.id);
        break;
      case 'delete':
        await _deleteBudget(item);
        break;
    }
  }

  Future<void> _deleteBudget(BudgetListItem item) async {
    final l = AppLocalizations.of(context);
    final ok = await showBeeDialog<bool>(
      context,
      title: l.commonDelete,
      child: Text(l.budgetDeleteConfirm),
      actions: [
        BeeButton(
            label: l.commonCancel,
            kind: BeeButtonKind.secondary,
            onPressed: () => Navigator.pop(context, false)),
        BeeButton(
            label: l.commonDelete,
            kind: BeeButtonKind.danger,
            onPressed: () => Navigator.pop(context, true)),
      ],
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(repositoryProvider).deleteBudget(item.budget.id);
      ref.read(budgetRefreshProvider.notifier).state++;
      if (mounted) {
        showBeeToast(context, l.budgetDeleteSuccess, tone: BeeTone.success);
      }
    } catch (error) {
      if (mounted) {
        showBeeToast(context, '${l.commonError}: $error', tone: BeeTone.error);
      }
    }
  }

  Future<void> _onReorder(
      List<BudgetListItem> displayed, int oldIndex, int newIndex) async {
    if (newIndex > oldIndex) newIndex -= 1;
    if (newIndex == oldIndex) return;
    final reordered = [...displayed];
    final moved = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, moved);
    final ledgerId = ref.read(currentLedgerIdProvider);
    final repo = ref.read(repositoryProvider);
    final all = await repo.getAllBudgets(ledgerId);
    final saved = await ref.read(budgetOrderProvider(ledgerId).future);
    final ordered = orderBySavedBudgetIds(all, saved, (b) => b.id);
    final displayedIds = displayed.map((e) => e.budget.id).toList();
    final positions = <int>[];
    for (var i = 0; i < ordered.length; i++) {
      if (displayedIds.contains(ordered[i].id)) positions.add(i);
    }
    for (var k = 0; k < positions.length && k < reordered.length; k++) {
      ordered[positions[k]] = reordered[k].budget;
    }
    if (repo is LocalRepository) {
      // 同时写本地偏好 + 登记 budget_order 云端变更（v0.7 云备份）。
      await repo.saveBudgetOrder(ledgerId, [for (final b in ordered) b.id]);
    } else {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
          'budget_order_$ledgerId', [for (final b in ordered) '${b.id}']);
    }
    if (mounted) {
      ref.invalidate(budgetOrderProvider(ledgerId));
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final ledgerId = ref.watch(currentLedgerIdProvider);
    final ledger = ref.watch(currentLedgerProvider).asData?.value;
    final symbol = getCurrencySymbol(ledger?.currency ?? 'CNY');
    final canEdit = canEditLedgerBudget(ref);
    final list = ref.watch(
        budgetListProvider((ledgerId: ledgerId, month: _month)));
    final order = ref.watch(budgetOrderProvider(ledgerId)).valueOrNull ??
        const <int>[];
    final transferCount =
        ref.watch(budgetTransferCountProvider(ledgerId)).valueOrNull ?? 0;
    final everyBudget =
        ref.watch(allBudgetsProvider).valueOrNull ?? const <Budget>[];
    ref.listen<int>(currentLedgerIdProvider, (prev, next) {
      if (prev != null && prev != next && mounted) {
        final now = DateTime.now();
        setState(() {
          _month = DateTime(now.year, now.month);
          _filter = _BudgetFilter.all;
        });
      }
    });

    return V4PageScaffold(
      body: Column(children: [
        BeePageHeader(
          title: l.budgetTitle,
          leading: const BackButton(),
          actions: [
            if (canEdit)
              BeeIconButton(
                key: const ValueKey('budget-add'),
                label: l.commonAdd,
                icon: const BeeLineIcon('Plus'),
                onPressed: () => openBudgetEditor(context, ref),
              )
          ],
        ),
        Expanded(
          child: list.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => Center(
              child: BeeEmptyState(
                title: 'Error: $error',
                icon: const BeeLineIcon('CircleAlert', size: 36),
                action: BeeButton(
                    label: l.v4RecordingRetry,
                    onPressed: () =>
                        ref.invalidate(budgetListProvider((ledgerId: ledgerId, month: _month)))),
              ),
            ),
            data: (all) {
              final ordered = orderBySavedBudgetIds(
                  all, order, (BudgetListItem e) => e.budget.id);
              final filtered =
                  ordered.where((e) => _matches(e.budget, _filter)).toList();
              // 期数进度必须按「整个重复预算组」算（可能跨多个月），不能只看
              // 当前锚定月生效的那几条；allBudgetsProvider 尚未返回时先合并
              // 当月生效项，保证卡片至少能显示。
              final allBudgets = [...everyBudget];
              for (final e in all) {
                if (!allBudgets.any((b) => b.id == e.budget.id)) {
                  allBudgets.add(e.budget);
                }
              }
              return CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    sliver: SliverToBoxAdapter(
                      child: _filterRow(l),
                    ),
                  ),
                  if (filtered.isEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      sliver: SliverToBoxAdapter(
                        child: BeeEmptyState(
                          title: all.isEmpty
                              ? l.budgetEmptyHint
                              : l.budgetEmptyFiltered,
                          icon: const BeeLineIcon('Wallet', size: 48),
                          action: canEdit && all.isEmpty
                              ? BeeButton(
                                  label: l.budgetAddTotal,
                                  icon: const BeeLineIcon('Plus', size: 18),
                                  onPressed: () => openBudgetEditor(context, ref))
                              : null,
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      sliver: SliverReorderableList(
                        itemCount: filtered.length,
                        onReorder: (oldIndex, newIndex) =>
                            _onReorder(filtered, oldIndex, newIndex),
                        itemBuilder: (context, index) {
                          final item = filtered[index];
                          final b = item.budget;
                          final progress =
                              budgetPeriodProgress(allBudgets, b);
                          final percent = (item.usage.rate * 100).round();
                          final tone = budgetIsIncome(b)
                              ? BeeBudgetTone.normal
                              : budgetTone(item.usage);
                          final name = budgetDisplayNameFor(
                              b, item.categories, context, l);
                          // SliverReorderableList 要求应用自己用拖拽监听器包住
                          // 子项；Delayed = 长按后拖动（移动端默认交互）。
                          return ReorderableDelayedDragStartListener(
                            key: ValueKey('budget-card-${b.id}'),
                            index: index,
                            child: BudgetListCard(
                              periodBadgeKey:
                                  ValueKey('budget-period-badge-${b.id}'),
                              name: name,
                              periodLabel: budgetMonthLabel(_month),
                              periodIndex: progress.index,
                              periodTotal: progress.total,
                              percentText:
                                  '$percent% of ${budgetMoney(symbol, item.usage.budget)}',
                              remainingText:
                                  '${budgetIsIncome(b) ? l.budgetIncomeRemaining : l.budgetRemaining} '
                                  '${budgetMoney(symbol, item.usage.remaining)}',
                              progress: item.usage.rate,
                              tone: tone,
                              negativeRemaining: item.usage.remaining < 0,
                              onTap: () => _showActions(item),
                              onPeriodTap: progress.total > 1
                                  ? () => _pickPeriod(item, everyBudget, all)
                                  : null,
                            ),
                          );
                        },
                      ),
                    ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                    sliver: SliverToBoxAdapter(
                      child: _footer(l, ledgerId, symbol, transferCount, canEdit),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ]),
    );
  }

  Widget _filterRow(AppLocalizations l) {
    final theme = Theme.of(context);
    final cards = BeeCardTheme.of(context);
    return Row(children: [
      Expanded(
        flex: 5,
        child: Material(
          color: cards.surface,
          borderRadius: BorderRadius.circular(22),
          child: InkWell(
            key: const ValueKey('budget-filter-type'),
            borderRadius: BorderRadius.circular(22),
            onTap: () => _pickFilter(l),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(13, 10, 8, 10),
              child: Row(children: [
                Expanded(
                  child: Text(_filterLabel(l, _filter),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w600)),
                ),
                Icon(Icons.keyboard_arrow_down,
                    size: 18, color: theme.hintColor),
              ]),
            ),
          ),
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        flex: 4,
        child: Material(
          color: cards.surface,
          borderRadius: BorderRadius.circular(22),
          child: Row(children: [
            _periodArrow(
                key: const ValueKey('budget-period-prev'),
                icon: Icons.chevron_left,
                tooltip: l.budgetPeriodPrev,
                onTap: () => _shiftMonth(-1),
                enabled: true),
            Expanded(
              child: Text(budgetMonthLabel(_month),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: const TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w600)),
            ),
            _periodArrow(
                key: const ValueKey('budget-period-next'),
                icon: Icons.chevron_right,
                tooltip: l.budgetPeriodNext,
                onTap: () => _shiftMonth(1),
                enabled: true),
          ]),
        ),
      ),
    ]);
  }

  Widget _periodArrow(
      {required Key key,
      required IconData icon,
      required String tooltip,
      required VoidCallback onTap,
      required bool enabled}) {
    final theme = Theme.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: SizedBox(
          width: 34,
          height: 38,
          child: Icon(icon,
              size: 20,
              color: enabled ? theme.colorScheme.onSurface : theme.hintColor),
        ),
      ),
    );
  }

  Widget _footer(AppLocalizations l, int ledgerId, String symbol,
      int transferCount, bool canEdit) {
    final theme = Theme.of(context);
    final hintStyle = TextStyle(fontSize: 11, height: 1.55, color: theme.hintColor);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: TextButton(
            key: const ValueKey('budget-transfer-entry'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => BudgetTransferListPage(
                    ledgerId: ledgerId, month: _month, canEdit: canEdit))),
            child: Text('$transferCount${l.budgetTransferEntryUnit} ›',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.primary)),
          ),
        ),
        const SizedBox(height: 8),
        Text(l.budgetGuideTitle,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurface.withValues(alpha: .75))),
        const SizedBox(height: 6),
        for (final (i, line) in [
          l.budgetGuide1,
          l.budgetGuide2,
          l.budgetGuide3,
          l.budgetGuide4,
          l.budgetGuide5,
          l.budgetGuide6,
          l.budgetGuide7,
        ].indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Text('${i + 1}. $line', style: hintStyle),
          ),
        const SizedBox(height: 12),
        BeeSurface(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          child: BeeToggleRow(
            title: l.budgetShowOnHome,
            leading: const BeeLineIcon('Eye', size: 20),
            value: ref.watch(homeBudgetCardEnabledProvider),
            onChanged: (value) => ref
                .read(homeBudgetCardEnabledProvider.notifier)
                .toggle(value),
          ),
        ),
      ],
    );
  }
}
