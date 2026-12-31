import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db.dart';
import '../../data/repositories/budget_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../providers.dart';
import '../../providers/budget_providers.dart';
import '../../services/billing/post_processor.dart';
import '../../utils/currencies.dart';
import '../../utils/format_money.dart';
import '../shared/selectors/category_selector_dialog.dart';
import 'budget_page.dart';

/// 首页「预算追踪」的自定义配置页：
///  - 已有预算（独立每日预算 / 各分类月度预算）可逐项开启/关闭追踪；
///  - 自定义预算可添加/编辑/删除（名称、金额、周期、关联分类）；
///  - 配置按账本保存在 SharedPreferences，改动后登记自定义实体云同步。
class BudgetTrackSettingsPage extends ConsumerWidget {
  const BudgetTrackSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final ledgerId = ref.watch(currentLedgerIdProvider);
    final symbol = getCurrencySymbol(ref.watch(currentLedgerCurrencyProvider));
    final hidden = ref.watch(hideAmountsProvider);
    final config = ref.watch(budgetTrackConfigProvider(ledgerId)).valueOrNull ??
        const BudgetTrackConfig();
    final dailyBudget = ref.watch(dailyBudgetProvider(ledgerId)).valueOrNull;
    final dailyCatId =
        ref.watch(dailyBudgetCategoryProvider(ledgerId)).valueOrNull;
    final overview = ref.watch(budgetOverviewProvider).valueOrNull;
    final categories = ref.watch(categoriesProvider).valueOrNull ??
        const <Category>[];
    final notifier = ref.read(budgetTrackConfigProvider(ledgerId).notifier);
    final theme = Theme.of(context);

    String money(double v) =>
        hidden ? '••••' : '$symbol${formatMoneyCompact(v, trimZeros: false)}';
    String categoryNameOf(int? id, {String? fallback}) {
      if (id == null) return l.budgetTrackAllExpense;
      for (final c in categories) {
        if (c.id == id) return c.name;
      }
      return fallback ?? l.budgetTrackCategoryDeleted;
    }

    final dailyCatName = dailyCatId == null
        ? l.budgetTrackAllExpense
        : categoryNameOf(dailyCatId);
    final categoryBudgets = ((overview?.categoryBudgets as List?) ??
            const <CategoryBudgetUsage>[])
        .where((c) =>
            c.statType != 'income' && (c.usage.budget as double) > 0)
        .toList();

    return Scaffold(
      backgroundColor: BeeCardTheme.of(context).canvas,
      body: Column(
        children: [
          BeePageHeader(
            title: l.budgetTrackSettingsTitle,
            leading: BeeIconButton(
              label: l.commonBack,
              icon: const BeeLineIcon('ChevronLeft', size: 22),
              onPressed: () => Navigator.maybePop(context),
            ),
          ),
          Expanded(
            child: BeePageBody(
              eager: true,
              children: [
                BeeSurface(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    l.budgetTrackSettingsIntro,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: theme.hintColor,
                    ),
                  ),
                ),
                BeeSectionLabel(l.budgetTrackExistingTitle),
                BeeSurface(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    children: [
                      if (dailyBudget != null && dailyBudget > 0)
                        BeeToggleRow(
                          key: const ValueKey('budget-track-daily'),
                          leading:
                              Icon(Icons.today_outlined, size: 18, color: theme.hintColor),
                          title: l.budgetTrackDailyBudget,
                          subtitle:
                              '${l.budgetTrackPerDay} ${money(dailyBudget)} · $dailyCatName',
                          value: config.showDaily,
                          onChanged: (v) async {
                            await notifier.setShowDaily(v);
                            PostProcessor.sync(ref, ledgerId: ledgerId);
                          },
                        )
                      else
                        BeeMenuRow(
                          leading: Icon(Icons.today_outlined,
                              size: 18, color: theme.hintColor),
                          title: l.budgetTrackDailyBudget,
                          subtitle: l.budgetTrackDailyNotSet,
                        ),
                      ...categoryBudgets.map((c) {
                        final usage = c.usage;
                        final customName = (usage.name ?? '').trim();
                        final title = customName.isNotEmpty
                            ? customName
                            : (c.categoryName.trim().isEmpty
                                ? l.budgetTrackAllExpense
                                : c.categoryName);
                        return BeeToggleRow(
                          key: ValueKey('budget-track-cat-${c.budgetId}'),
                          leading: Icon(Icons.category_outlined,
                              size: 18, color: theme.hintColor),
                          title: title,
                          subtitle:
                              '${money(usage.used)} / ${money(usage.budget)} · ${l.budgetTrackPerMonth}',
                          value:
                              !config.hiddenCategoryBudgetIds.contains(c.budgetId),
                          onChanged: (v) async {
                            await notifier.setCategoryBudgetTracked(c.budgetId, v);
                            PostProcessor.sync(ref, ledgerId: ledgerId);
                          },
                        );
                      }),
                      if ((dailyBudget == null || dailyBudget <= 0) &&
                          categoryBudgets.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              l.budgetTrackNoBudgetsHint,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.5,
                                color: theme.hintColor,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: BeeButton(
                    key: const ValueKey('budget-track-go-budget'),
                    kind: BeeButtonKind.quiet,
                    compact: true,
                    label: l.budgetTrackGoBudget,
                    icon: Icon(Icons.account_balance_wallet_outlined,
                        size: 16, color: theme.colorScheme.onSurface),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                          builder: (_) => const BudgetPage()),
                    ),
                  ),
                ),
                BeeSectionLabel(l.budgetTrackCustomSection),
                BeeSurface(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    children: [
                      if (config.customBudgets.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              l.budgetTrackCustomEmpty,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.hintColor,
                              ),
                            ),
                          ),
                        )
                      else
                        ...config.customBudgets.map((item) {
                          final periodLabel = item.isMonthly
                              ? l.budgetTrackMonthlyLabel
                              : l.budgetTrackDailyLabel;
                          final catName = categoryNameOf(item.categoryId,
                              fallback: item.categoryName);
                          return BeeMenuRow(
                            key: ValueKey('budget-track-custom-${item.id}'),
                            leading: Icon(Icons.tune,
                                size: 18, color: theme.hintColor),
                            title: item.name,
                            subtitle:
                                '$periodLabel · ${money(item.amount)} · $catName',
                            onTap: () => _openCustomDialog(
                              context,
                              ref,
                              ledgerId,
                              symbol,
                              categories,
                              existing: item,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  key: ValueKey(
                                      'budget-track-edit-${item.id}'),
                                  tooltip: l.commonEdit,
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                      minWidth: 32, minHeight: 32),
                                  icon: Icon(Icons.edit_outlined,
                                      size: 18, color: theme.hintColor),
                                  onPressed: () => _openCustomDialog(
                                    context,
                                    ref,
                                    ledgerId,
                                    symbol,
                                    categories,
                                    existing: item,
                                  ),
                                ),
                                IconButton(
                                  key: ValueKey(
                                      'budget-track-delete-${item.id}'),
                                  tooltip: l.commonDelete,
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                      minWidth: 32, minHeight: 32),
                                  icon: Icon(Icons.delete_outline,
                                      size: 18, color: theme.hintColor),
                                  onPressed: () => _confirmDelete(
                                    context,
                                    ref,
                                    l,
                                    ledgerId,
                                    item,
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                    ],
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: BeeButton(
                    key: const ValueKey('budget-track-add-custom'),
                    label: l.budgetTrackAddCustom,
                    icon: const Icon(Icons.add, size: 18),
                    onPressed: () => _openCustomDialog(
                      context,
                      ref,
                      ledgerId,
                      symbol,
                      categories,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    l.budgetTrackCustomNote,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.5,
                      color: theme.hintColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openCustomDialog(
    BuildContext context,
    WidgetRef ref,
    int ledgerId,
    String symbol,
    List<Category> categories, {
    CustomBudgetTrack? existing,
  }) async {
    final result = await showDialog<CustomBudgetTrack>(
      context: context,
      builder: (_) => _CustomBudgetDialog(
        initial: existing,
        symbol: symbol,
        categories: categories,
      ),
    );
    if (result == null) return;
    final notifier = ref.read(budgetTrackConfigProvider(ledgerId).notifier);
    if (existing == null) {
      await notifier.addCustom(result);
    } else {
      await notifier.updateCustom(result);
    }
    PostProcessor.sync(ref, ledgerId: ledgerId);
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l,
    int ledgerId,
    CustomBudgetTrack item,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.budgetTrackDeleteCustomTitle),
        content: Text(l.budgetTrackDeleteCustomBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            key: const ValueKey('budget-track-delete-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.commonDelete),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ref
          .read(budgetTrackConfigProvider(ledgerId).notifier)
          .removeCustom(item.id);
      PostProcessor.sync(ref, ledgerId: ledgerId);
    }
  }
}

class _CustomBudgetDialog extends StatefulWidget {
  const _CustomBudgetDialog({
    this.initial,
    required this.symbol,
    required this.categories,
  });

  final CustomBudgetTrack? initial;
  final String symbol;
  final List<Category> categories;

  @override
  State<_CustomBudgetDialog> createState() => _CustomBudgetDialogState();
}

class _CustomBudgetDialogState extends State<_CustomBudgetDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _amountCtrl;
  String _period = 'daily';
  int? _categoryId;
  String? _categoryName;
  String? _error;

  @override
  void initState() {
    super.initState();
    final it = widget.initial;
    _nameCtrl = TextEditingController(text: it?.name ?? '');
    _amountCtrl = TextEditingController(
      text: it == null
          ? ''
          : (it.amount == it.amount.roundToDouble()
              ? it.amount.toStringAsFixed(0)
              : it.amount.toString()),
    );
    _period = it?.period == 'monthly' ? 'monthly' : 'daily';
    _categoryId = it?.categoryId;
    _categoryName = it?.categoryName;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _amountCtrl.dispose();
    super.dispose();
  }

  String _resolvedCategoryName(AppLocalizations l) {
    final id = _categoryId;
    if (id == null) return l.budgetTrackAllExpense;
    for (final c in widget.categories) {
      if (c.id == id) return c.name;
    }
    return _categoryName ?? l.budgetTrackCategoryDeleted;
  }

  Future<void> _pickCategory(AppLocalizations l) async {
    final picked = await showCategorySelector(
      context,
      type: 'expense',
      includeParentCategories: true,
      currentCategoryId: _categoryId,
      title: l.budgetTrackSelectCategory,
    );
    if (picked != null) {
      setState(() {
        _categoryId = picked.id;
        _categoryName = picked.name;
      });
    }
  }

  void _save(AppLocalizations l) {
    final name = _nameCtrl.text.trim();
    final amount =
        double.tryParse(_amountCtrl.text.trim().replaceAll(',', '.'));
    if (name.isEmpty) {
      setState(() => _error = l.budgetTrackInvalidName);
      return;
    }
    if (amount == null || amount <= 0) {
      setState(() => _error = l.budgetTrackInvalidAmount);
      return;
    }
    final item = CustomBudgetTrack(
      id: widget.initial?.id ??
          DateTime.now().microsecondsSinceEpoch.toString(),
      name: name,
      amount: amount,
      period: _period,
      categoryId: _categoryId,
      categoryName: _categoryId == null ? null : _resolvedCategoryName(l),
    );
    Navigator.pop(context, item);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final editing = widget.initial != null;
    return AlertDialog(
      title: Text(editing
          ? l.budgetTrackEditCustomTitle
          : l.budgetTrackAddCustomTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('budget-track-custom-name'),
              controller: _nameCtrl,
              autofocus: true,
              decoration: InputDecoration(
                labelText: l.budgetTrackName,
                hintText: l.budgetTrackNameHint,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('budget-track-custom-amount'),
              controller: _amountCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                prefixText: widget.symbol,
                labelText: l.budgetTrackAmount,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 14),
            Text(l.budgetTrackPeriod,
                style: TextStyle(fontSize: 12, color: theme.hintColor)),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              key: const ValueKey('budget-track-custom-period'),
              segments: [
                ButtonSegment<String>(
                  value: 'daily',
                  label: Text(l.budgetTrackPerDay),
                ),
                ButtonSegment<String>(
                  value: 'monthly',
                  label: Text(l.budgetTrackPerMonth),
                ),
              ],
              selected: {_period},
              onSelectionChanged: (s) {
                if (s.isNotEmpty) setState(() => _period = s.first);
              },
            ),
            const SizedBox(height: 14),
            Text(l.budgetTrackCategory,
                style: TextStyle(fontSize: 12, color: theme.hintColor)),
            const SizedBox(height: 6),
            InkWell(
              key: const ValueKey('budget-track-custom-category'),
              onTap: () => _pickCategory(l),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  border: Border.all(color: theme.dividerColor),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _resolvedCategoryName(l),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 14),
                      ),
                    ),
                    if (_categoryId != null)
                      GestureDetector(
                        key: const ValueKey('budget-track-custom-category-clear'),
                        onTap: () => setState(() {
                          _categoryId = null;
                          _categoryName = null;
                        }),
                        child: Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Icon(Icons.close,
                              size: 16, color: theme.hintColor),
                        ),
                      ),
                    Icon(Icons.chevron_right,
                        size: 18, color: theme.hintColor),
                  ],
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                key: const ValueKey('budget-track-custom-error'),
                style: TextStyle(fontSize: 12, color: theme.colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.commonCancel),
        ),
        FilledButton(
          key: const ValueKey('budget-track-custom-save'),
          onPressed: () => _save(l),
          child: Text(l.commonSave),
        ),
      ],
    );
  }
}
