import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db.dart';
import '../../data/repositories/budget_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../providers.dart';
import '../../providers/budget_providers.dart';
import '../../utils/currencies.dart';
import '../shared/scaffold/widgets/page_scaffold.dart';
import 'budget_list_helpers.dart';

/// v0.6 预算转移列表：全部转移记录（期间 + 转出方 → 转入方 + 金额 + 删除）。
class BudgetTransferListPage extends ConsumerWidget {
  const BudgetTransferListPage(
      {super.key,
      required this.ledgerId,
      required this.month,
      required this.canEdit});
  final int ledgerId;
  final DateTime month;
  final bool canEdit;

  String _name(
      BuildContext context,
      AppLocalizations l,
      List<Budget> budgets,
      List<Category> categories,
      int? id) {
    if (id == null) return l.budgetTransferNoBudget;
    final b = budgets.where((e) => e.id == id).firstOrNull;
    if (b == null) return '#$id';
    final byId = {for (final c in categories) c.id: c};
    final cats = [
      for (final cid in budgetCategoryIdsOf(b))
        if (byId[cid] != null) byId[cid]!
    ];
    return budgetDisplayNameFor(b, cats, context, l);
  }

  Future<void> _delete(BuildContext context, WidgetRef ref,
      BudgetTransferRecord transfer) async {
    final l = AppLocalizations.of(context);
    final ok = await showBeeDialog<bool>(
      context,
      title: l.commonDelete,
      child: Text(l.budgetTransferDeleteConfirm),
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
    if (ok != true || !context.mounted) return;
    try {
      await ref.read(repositoryProvider).deleteBudgetTransfer(transfer.id);
      ref.read(budgetRefreshProvider.notifier).state++;
      if (context.mounted) {
        showBeeToast(context, l.budgetTransferDeleteSuccess,
            tone: BeeTone.success);
      }
    } catch (error) {
      if (context.mounted) {
        showBeeToast(context, '${l.commonError}: $error', tone: BeeTone.error);
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final transfersAsync = ref.watch(budgetTransfersProvider(ledgerId));
    final budgets =
        ref.watch(allBudgetsProvider).valueOrNull ?? const <Budget>[];
    final categories =
        ref.watch(categoriesProvider).valueOrNull ?? const <Category>[];
    final ledger = ref.watch(currentLedgerProvider).asData?.value;
    final symbol = getCurrencySymbol(ledger?.currency ?? 'CNY');
    return V4PageScaffold(
      body: Column(children: [
        BeePageHeader(
          title: l.budgetTransferTitle,
          leading: const BackButton(),
          actions: [
            if (canEdit)
              BeeIconButton(
                key: const ValueKey('budget-transfer-add'),
                label: l.commonAdd,
                icon: const BeeLineIcon('Plus'),
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => BudgetTransferEditorPage(
                            ledgerId: ledgerId, month: month))),
              ),
          ],
        ),
        Expanded(
          child: transfersAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => Center(
              child: BeeEmptyState(
                title: 'Error: $error',
                icon: const BeeLineIcon('CircleAlert', size: 36),
                action: BeeButton(
                    label: l.v4RecordingRetry,
                    onPressed: () =>
                        ref.invalidate(budgetTransfersProvider(ledgerId))),
              ),
            ),
            data: (list) {
              if (list.isEmpty) {
                return Center(
                  child: BeeEmptyState(
                    title: l.budgetTransferEmpty,
                    icon: const BeeLineIcon('ArrowLeftRight', size: 44),
                    action: canEdit
                        ? BeeButton(
                            label: l.budgetTransferCreateTitle,
                            icon: const BeeLineIcon('Plus', size: 18),
                            onPressed: () =>
                                Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                        builder: (_) =>
                                            BudgetTransferEditorPage(
                                                ledgerId: ledgerId,
                                                month: month))),
                          )
                        : null,
                  ),
                );
              }
              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                itemCount: list.length,
                separatorBuilder: (_, __) => const SizedBox(height: 6),
                itemBuilder: (context, index) {
                  final t = list[index];
                  final from =
                      _name(context, l, budgets, categories, t.fromBudgetId);
                  final to =
                      _name(context, l, budgets, categories, t.toBudgetId);
                  final note = t.note.trim();
                  return BeeSurface(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: BeeMenuRow(
                      key: ValueKey('budget-transfer-row-${t.id}'),
                      title: '$from → $to',
                      subtitle: '${t.periodKey}${note.isEmpty ? '' : ' · $note'}',
                      leading: const BeeLineIcon('ArrowLeftRight', size: 20),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text(budgetMoney(symbol, t.amount),
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w600)),
                        if (canEdit)
                          BeeIconButton(
                            key: ValueKey('budget-transfer-delete-${t.id}'),
                            label: l.commonDelete,
                            icon: const BeeLineIcon('Trash2', size: 18),
                            onPressed: () => _delete(context, ref, t),
                          ),
                      ]),
                      onTap: canEdit ? () => _delete(context, ref, t) : null,
                    ),
                  );
                },
              );
            },
          ),
        ),
      ]),
    );
  }
}

/// v0.6 新增预算转移：转出预算（可为「无预算」）→ 转入预算（可为「无预算」），
/// 只调整所选月份这一期的有效预算（净额计入 getBudgetUsage）。
class BudgetTransferEditorPage extends ConsumerStatefulWidget {
  const BudgetTransferEditorPage(
      {super.key,
      required this.ledgerId,
      required this.month,
      this.initialFromBudgetId});
  final int ledgerId;
  final DateTime month;
  final int? initialFromBudgetId;

  @override
  ConsumerState<BudgetTransferEditorPage> createState() =>
      _BudgetTransferEditorPageState();
}

class _BudgetTransferEditorPageState
    extends ConsumerState<BudgetTransferEditorPage> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  int? _fromId, _toId;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _fromId = widget.initialFromBudgetId;
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  String _nameOf(int? id, List<BudgetListItem> items) {
    final l = AppLocalizations.of(context);
    if (id == null) return l.budgetTransferNoBudget;
    final found = items.where((e) => e.budget.id == id).firstOrNull;
    if (found == null) return '#$id';
    return budgetDisplayNameFor(
        found.budget, found.categories, context, l);
  }

  Future<void> _pickBudget(
      {required bool isFrom, required List<BudgetListItem> items}) async {
    final l = AppLocalizations.of(context);
    final current = isFrom ? _fromId : _toId;
    final picked = await showBeeSheet<int>(
      context,
      title: l.budgetTransferBudgetPickerTitle,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(l.budgetTransferNoTargets,
                style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
          ),
        BeeMenuRow(
          key: ValueKey('budget-transfer-option-none-${isFrom ? 'from' : 'to'}'),
          title: l.budgetTransferNoBudget,
          selected: current == null,
          divider: items.isNotEmpty,
          trailing: current == null
              ? const BeeLineIcon('Check', size: 18)
              : null,
          onTap: () => Navigator.pop(context, -1),
        ),
        for (var i = 0; i < items.length; i++)
          Builder(builder: (context) {
            final item = items[i];
            final selected = current == item.budget.id;
            return BeeMenuRow(
              key: ValueKey(
                  'budget-transfer-option-${item.budget.id}-${isFrom ? 'from' : 'to'}'),
              title: budgetDisplayNameFor(
                  item.budget, item.categories, context, l),
              subtitle:
                  '${budgetMonthLabel(widget.month)} · ${budgetMoney(getCurrencySymbol(ref.read(currentLedgerCurrencyProvider)), item.usage.budget)}',
              selected: selected,
              divider: i != items.length - 1,
              trailing: selected ? const BeeLineIcon('Check', size: 18) : null,
              onTap: () => Navigator.pop(context, item.budget.id),
            );
          }),
      ]),
    );
    if (picked == null || !mounted) return;
    setState(() {
      final id = picked == -1 ? null : picked;
      if (isFrom) {
        _fromId = id;
        if (id != null && _toId == id) _toId = null;
      } else {
        _toId = id;
        if (id != null && _fromId == id) _fromId = null;
      }
      _error = null;
    });
  }

  Future<void> _save(List<BudgetListItem> items) async {
    if (_saving) return;
    final l = AppLocalizations.of(context);
    final raw = BeeDecimalInputFormatter.normalize(_amount.text.trim());
    final value = double.tryParse(raw);
    if (value == null || !value.isFinite || value <= 0) {
      setState(() => _error = l.budgetTransferAmountHint);
      return;
    }
    if ((_fromId == null && _toId == null) || _fromId == _toId) {
      setState(() => _error = l.budgetTransferInvalidPair);
      return;
    }
    BudgetListItem? fromItem;
    if (_fromId != null) {
      fromItem =
          items.where((e) => e.budget.id == _fromId).firstOrNull;
      if (fromItem == null) {
        setState(() => _error = l.budgetTransferInvalidPair);
        return;
      }
      if (value > fromItem.usage.budget + 1e-9) {
        setState(() => _error = l.budgetTransferExceeds);
        return;
      }
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(repositoryProvider).createBudgetTransfer(
            ledgerId: widget.ledgerId,
            fromBudgetId: _fromId,
            toBudgetId: _toId,
            amount: value,
            periodKey: budgetMonthKey(widget.month),
            note: _note.text.trim(),
          );
      ref.read(budgetRefreshProvider.notifier).state++;
      if (!mounted) return;
      showBeeToast(context, l.budgetTransferSaveSuccess,
          tone: BeeTone.success);
      Navigator.of(context).pop();
    } catch (error) {
      if (mounted) {
        setState(() => _error = '${l.commonError}: $error');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _picker(
      {required Key key,
      required String label,
      required String value,
      required VoidCallback onTap}) {
    final theme = Theme.of(context);
    final cards = BeeCardTheme.of(context);
    return Material(
      color: cards.soft,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
          child: Row(children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      style: TextStyle(fontSize: 11, color: theme.hintColor)),
                  const SizedBox(height: 2),
                  Text(value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 13.5, fontWeight: FontWeight.w500)),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 20, color: theme.hintColor),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cards = BeeCardTheme.of(context);
    final itemsAsync = ref.watch(budgetListProvider(
        (ledgerId: widget.ledgerId, month: widget.month)));
    return V4PageScaffold(
      body: Column(children: [
        BeePageHeader(
          title: l.budgetTransferCreateTitle,
          leading: BackButton(
              onPressed:
                  _saving ? null : () => Navigator.maybePop(context)),
        ),
        Expanded(
          child: itemsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => Center(
              child: BeeEmptyState(
                title: 'Error: $error',
                icon: const BeeLineIcon('CircleAlert', size: 36),
                action: BeeButton(
                    label: l.v4RecordingRetry,
                    onPressed: () => ref.invalidate(budgetListProvider(
                        (ledgerId: widget.ledgerId, month: widget.month)))),
              ),
            ),
            data: (items) => ListView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
              children: [
                Text('${l.budgetTransferPeriod}: ${budgetMonthLabel(widget.month)}',
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(l.budgetTransferPeriodFixedHint,
                    style: TextStyle(fontSize: 11, color: theme.hintColor)),
                const SizedBox(height: 14),
                _picker(
                  key: const ValueKey('budget-transfer-from'),
                  label: l.budgetTransferFrom,
                  value: _nameOf(_fromId, items),
                  onTap: () => _pickBudget(isFrom: true, items: items),
                ),
                const SizedBox(height: 8),
                _picker(
                  key: const ValueKey('budget-transfer-to'),
                  label: l.budgetTransferTo,
                  value: _nameOf(_toId, items),
                  onTap: () => _pickBudget(isFrom: false, items: items),
                ),
                const SizedBox(height: 16),
                TextField(
                  key: const ValueKey('budget-transfer-amount'),
                  controller: _amount,
                  autofocus: false,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [BeeDecimalInputFormatter()],
                  style: const TextStyle(fontSize: 15),
                  decoration: InputDecoration(
                    labelText: l.budgetTransferAmount,
                    hintText: l.budgetTransferAmountHint,
                    filled: true,
                    fillColor: cards.soft,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none),
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none),
                    focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide(
                            color:
                                theme.colorScheme.primary.withValues(alpha: .55))),
                  ),
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const ValueKey('budget-transfer-note'),
                  controller: _note,
                  maxLength: 60,
                  style: const TextStyle(fontSize: 14),
                  decoration: InputDecoration(
                    labelText: l.budgetTransferNote,
                    hintText: l.budgetTransferNoteHint,
                    counterText: '',
                    filled: true,
                    fillColor: cards.soft,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none),
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none),
                    focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide(
                            color:
                                theme.colorScheme.primary.withValues(alpha: .55))),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_error!,
                        style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.error)),
                  ),
                const SizedBox(height: 18),
                BeeButton(
                  key: const ValueKey('budget-transfer-save'),
                  label: l.commonSave,
                  loading: _saving,
                  onPressed: _saving ? null : () => _save(items),
                ),
              ],
            ),
          ),
        ),
      ]),
    );
  }
}
