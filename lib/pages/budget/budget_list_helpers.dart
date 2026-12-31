import 'package:flutter/widgets.dart';

import '../../data/db.dart';
import '../../l10n/app_localizations.dart';
import '../../providers/budget_providers.dart' show budgetCategoryIdsOf;
import '../../utils/category_utils.dart';
import '../../utils/format_money.dart';

/// v0.6 预算列表 / 详情共用的纯展示辅助（不改变任何会计口径）。

/// 预算期间标签：`2026.12`。
String budgetMonthLabel(DateTime month) =>
    '${month.year}.${month.month.toString().padLeft(2, '0')}';

bool budgetIsIncome(Budget b) => (b.statType ?? 'expense') == 'income';

/// 预算名称：自定义名称优先；分类预算按分类本地化名拼接；否则总预算默认名。
String budgetDisplayNameFor(
    Budget b, List<Category> categories, BuildContext context, AppLocalizations l) {
  final custom = b.name?.trim();
  if (custom != null && custom.isNotEmpty) return custom;
  if (b.type == 'category') {
    if (categories.isNotEmpty) {
      return categories
          .map((c) => CategoryUtils.getDisplayName(c.name, context))
          .join('、');
    }
    return l.budgetTypeCategoryLabel;
  }
  return budgetIsIncome(b)
      ? l.budgetIncomeTotalDefaultName
      : l.budgetTypeTotalLabel;
}

/// 生效期间：`2026.01 ~ 2026.06`；无起止 = 长期有效。
String budgetRangeLabel(Budget b, AppLocalizations l) {
  final sm = b.startMonth?.trim();
  final em = b.endMonth?.trim();
  final hasStart = sm != null && sm.isNotEmpty;
  final hasEnd = em != null && em.isNotEmpty;
  if (!hasStart && !hasEnd) return l.budgetRangeForever;
  return '${hasStart ? sm : '…'} ~ ${hasEnd ? em : '…'}';
}

/// 交易金额区间：不限 / ≥min / ≤max / min~max。
String budgetTxRangeLabel(Budget b, AppLocalizations l, String symbol) {
  final min = b.minAmount;
  final max = b.maxAmount;
  if (min == null && max == null) return l.budgetTxAmountAny;
  String money(double v) => '$symbol${formatMoneyCompact(v)}';
  if (min != null && max != null) return '${money(min)} ~ ${money(max)}';
  if (min != null) return '≥ ${money(min)}';
  return '≤ ${money(max!)}';
}

/// 同一「重复预算组」的签名：名称、类型、统计类型、金额、覆盖分类一致。
/// 编辑器里的「重复次数」会为每期各插一行 budgets；这一签名把同一组各期归到
/// 一起，从而算出 `已到第几期 / 共几期`（例如 3/12）。
String budgetSignature(Budget b) {
  final ids = [...budgetCategoryIdsOf(b)]..sort();
  return [
    b.type,
    b.statType ?? 'expense',
    b.amount.toStringAsFixed(4),
    (b.name ?? '').trim(),
    ids.join(','),
  ].join('|');
}

/// 重复预算的期数进度：`(第几期从 1 开始, 共几期)`。
/// 非重复预算返回 `(1, 1)`；同组按 startMonth 升序、id 升序排期。
({int index, int total}) budgetPeriodProgress(List<Budget> all, Budget b) {
  final sig = budgetSignature(b);
  final group = all.where((x) => budgetSignature(x) == sig).toList()
    ..sort((a, c) {
      final sa = a.startMonth ?? '';
      final sc = c.startMonth ?? '';
      final byMonth = sa.compareTo(sc);
      return byMonth != 0 ? byMonth : a.id.compareTo(c.id);
    });
  final i = group.indexWhere((x) => x.id == b.id);
  return (index: i < 0 ? 0 : i + 1, total: group.isEmpty ? 1 : group.length);
}

/// 把一组预算按本地保存的顺序排序；不在保存顺序里的按原顺序追加。
List<T> orderBySavedBudgetIds<T>(
    List<T> items, List<int> savedIds, int Function(T) idOf) {
  if (savedIds.isEmpty) return items;
  final rank = <int, int>{for (var i = 0; i < savedIds.length; i++) savedIds[i]: i};
  final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])];
  indexed.sort((a, c) {
    final ra = rank[idOf(a.$2)] ?? (savedIds.length + a.$1);
    final rc = rank[idOf(c.$2)] ?? (savedIds.length + c.$1);
    return ra.compareTo(rc);
  });
  return [for (final e in indexed) e.$2];
}

/// 货币展示：负数符号放最前（`-¥15.20` 而不是 `¥-15.20`）。
String budgetMoney(String symbol, double value, {bool compact = true}) {
  final abs = value.abs();
  final text = compact
      ? formatMoneyCompact(abs)
      : abs.toStringAsFixed(2);
  return '${value < 0 ? '-' : ''}$symbol$text';
}
