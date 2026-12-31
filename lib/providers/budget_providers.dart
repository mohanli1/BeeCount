import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/db.dart';
import '../data/repositories/budget_repository.dart';
import '../providers.dart';

/// 首页预算卡片显示开关（持久化）
const _budgetCardEnabledKey = 'home_budget_card_enabled';

final homeBudgetCardEnabledProvider =
    StateNotifierProvider<_BudgetCardEnabledNotifier, bool>(
  (ref) => _BudgetCardEnabledNotifier(),
);

class _BudgetCardEnabledNotifier extends StateNotifier<bool> {
  _BudgetCardEnabledNotifier() : super(true) {
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    state = prefs.getBool(_budgetCardEnabledKey) ?? true;
  }

  Future<void> toggle(bool value) async {
    state = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_budgetCardEnabledKey, value);
  }
}

/// 预算刷新触发器
final budgetRefreshProvider = StateProvider<int>((ref) => 0);

/// 当前账本的总预算
final totalBudgetProvider = FutureProvider<Budget?>((ref) async {
  ref.watch(budgetRefreshProvider);

  final ledgerId = ref.watch(currentLedgerIdProvider);
  final repo = ref.watch(repositoryProvider);

  return repo.getTotalBudget(ledgerId);
});

/// 当前账本的所有预算
final allBudgetsProvider = FutureProvider<List<Budget>>((ref) async {
  ref.watch(budgetRefreshProvider);

  final ledgerId = ref.watch(currentLedgerIdProvider);
  final repo = ref.watch(repositoryProvider);

  return repo.getAllBudgets(ledgerId);
});

/// 当前账本的预算概览
final budgetOverviewProvider = FutureProvider<BudgetOverview?>((ref) async {
  ref.watch(budgetRefreshProvider);

  final ledgerId = ref.watch(currentLedgerIdProvider);
  final repo = ref.watch(repositoryProvider);
  final now = DateTime.now();

  return repo.getBudgetOverview(ledgerId, now);
});

/// 分类预算列表
final categoryBudgetsProvider = FutureProvider<List<CategoryBudgetUsage>>((ref) async {
  ref.watch(budgetRefreshProvider);

  final ledgerId = ref.watch(currentLedgerIdProvider);
  final repo = ref.watch(repositoryProvider);
  final now = DateTime.now();

  return repo.getCategoryBudgetUsages(ledgerId, now);
});

/// 监听预算变化
final budgetsStreamProvider = StreamProvider<List<Budget>>((ref) {
  final ledgerId = ref.watch(currentLedgerIdProvider);
  final repo = ref.watch(repositoryProvider);

  return repo.watchBudgets(ledgerId);
});

/// 指定分类的预算使用情况
final categoryBudgetUsageProvider = FutureProvider.family<CategoryBudgetUsage?, int>((ref, categoryId) async {
  ref.watch(budgetRefreshProvider);

  final ledgerId = ref.watch(currentLedgerIdProvider);
  final repo = ref.watch(repositoryProvider);

  final budget = await repo.getBudgetByCategory(ledgerId, categoryId);
  if (budget == null) return null;

  final now = DateTime.now();
  final usage = await repo.getBudgetUsage(budget.id, now);

  // 获取分类信息
  final categories = await repo.getAllCategories();
  final category = categories.where((c) => c.id == categoryId).firstOrNull;
  if (category == null) return null;

  return CategoryBudgetUsage(
    budgetId: budget.id,
    categoryId: categoryId,
    categoryName: category.name,
    categoryIcon: category.icon,
    usage: usage,
  );
});


// ============================================================================
// v0.6 预算列表 / 预算详情 / 预算转移
// ============================================================================

/// 预算「锚定月」→ 用于 getBudgetUsage / getActiveBudgetsForMonth 的采样日期。
/// getBudgetUsage 用 periodContaining(date, monthStartDay) 找所属周期；选择
/// 每月 28 日可保证对 1..28 的任意账本月起始日都落在「该月」周期内。
DateTime budgetAnchorDate(DateTime labelMonth) =>
    DateTime(labelMonth.year, labelMonth.month, 28);

/// 预算锚定月 key（YYYY-MM），与 Budget.startMonth / BudgetTransferRecord.periodKey 一致。
String budgetMonthKey(DateTime labelMonth) =>
    '${labelMonth.year.toString().padLeft(4, '0')}-${labelMonth.month.toString().padLeft(2, '0')}';

/// 预算覆盖分类 id（与 LocalBudgetRepository.budgetCategoryIds 同口径）。
List<int> budgetCategoryIdsOf(Budget b) {
  final out = <int>[];
  final raw = b.categoryIds;
  if (raw != null && raw.trim().isNotEmpty) {
    for (final part in raw.split(',')) {
      final v = int.tryParse(part.trim());
      if (v != null) out.add(v);
    }
  }
  if (out.isEmpty && b.type == 'category' && b.categoryId != null) {
    out.add(b.categoryId!);
  }
  return out;
}

/// 一条预算在指定锚定月的列表项：预算本体 + 当期 usage + 覆盖分类对象。
class BudgetListItem {
  const BudgetListItem(
      {required this.budget,
      required this.usage,
      required this.categories});
  final Budget budget;
  final BudgetUsage usage;
  final List<Category> categories;
}

/// 预算详情数据：列表项 + 本期转移拆分。
class BudgetDetailData {
  const BudgetDetailData({
    required this.budget,
    required this.usage,
    required this.categories,
    required this.incoming,
    required this.outgoing,
    required this.transfers,
    required this.periodKey,
  });
  final Budget budget;
  final BudgetUsage usage;
  final List<Category> categories;
  final double incoming;
  final double outgoing;
  final List<BudgetTransferRecord> transfers;
  final String periodKey;
}

/// 指定锚定月生效的全部预算（含支出/收入、总预算/分类预算）及当期执行情况。
final budgetListProvider = FutureProvider.family<List<BudgetListItem>,
    ({int ledgerId, DateTime month})>((ref, arg) async {
  ref.watch(budgetRefreshProvider);
  ref.watch(categoryListRefreshProvider);
  final repo = ref.watch(repositoryProvider);
  final anchor = budgetAnchorDate(arg.month);
  final budgets = await repo.getActiveBudgetsForMonth(arg.ledgerId, anchor);
  final allCategories = await repo.getAllCategories();
  final byId = {for (final c in allCategories) c.id: c};
  final result = <BudgetListItem>[];
  for (final b in budgets) {
    final usage = await repo.getBudgetUsage(b.id, anchor);
    final cats = [
      for (final id in budgetCategoryIdsOf(b))
        if (byId[id] != null) byId[id]!
    ];
    result.add(BudgetListItem(budget: b, usage: usage, categories: cats));
  }
  return result;
});

/// 预算详情：预算本体、当期 usage、分类、本期转入/转出与相关转移记录。
final budgetDetailProvider = FutureProvider.family<BudgetDetailData?,
    ({int ledgerId, int budgetId, DateTime month})>((ref, arg) async {
  ref.watch(budgetRefreshProvider);
  ref.watch(categoryListRefreshProvider);
  final repo = ref.watch(repositoryProvider);
  final anchor = budgetAnchorDate(arg.month);
  final budgets = await repo.getAllBudgets(arg.ledgerId);
  final budget = budgets.where((b) => b.id == arg.budgetId).firstOrNull;
  if (budget == null) return null;
  final usage = await repo.getBudgetUsage(budget.id, anchor);
  final allCategories = await repo.getAllCategories();
  final byId = {for (final c in allCategories) c.id: c};
  final cats = [
    for (final id in budgetCategoryIdsOf(budget))
      if (byId[id] != null) byId[id]!
  ];
  final periodKey = budgetMonthKey(arg.month);
  final flow = await repo.getBudgetTransferFlow(budget.id, periodKey);
  final transfers = (await repo.getBudgetTransfers(arg.ledgerId,
          periodKey: periodKey))
      .where((t) => t.fromBudgetId == budget.id || t.toBudgetId == budget.id)
      .toList();
  return BudgetDetailData(
    budget: budget,
    usage: usage,
    categories: cats,
    incoming: flow.incoming,
    outgoing: flow.outgoing,
    transfers: transfers,
    periodKey: periodKey,
  );
});

/// 账本全部预算转移记录（倒序）。
final budgetTransfersProvider =
    FutureProvider.family<List<BudgetTransferRecord>, int>((ref, ledgerId) async {
  ref.watch(budgetRefreshProvider);
  final repo = ref.watch(repositoryProvider);
  return repo.getBudgetTransfers(ledgerId);
});

/// 账本预算转移总条数（预算页入口 N 个预算转移）。
final budgetTransferCountProvider =
    FutureProvider.family<int, int>((ref, ledgerId) async {
  ref.watch(budgetRefreshProvider);
  final repo = ref.watch(repositoryProvider);
  return repo.countBudgetTransfers(ledgerId);
});

/// 预算卡片自定义排序（按账本本地持久化 id 顺序）。
final budgetOrderProvider =
    FutureProvider.family<List<int>, int>((ref, ledgerId) async {
  // 云端 pull 应用 budget_order 后只改本地 prefs；同步完成会 bump
  // budgetRefreshProvider，这里跟着重算，远端顺序才能及时生效。
  ref.watch(budgetRefreshProvider);
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getStringList('budget_order_$ledgerId');
  if (raw == null) return const <int>[];
  return [
    for (final s in raw)
      if (int.tryParse(s) != null) int.parse(s)
  ];
});


/// 同一重复预算组中的一期执行情况（预算详情「各期执行情况」用）。
class BudgetPeriodUsage {
  const BudgetPeriodUsage({
    required this.budget,
    required this.month,
    required this.index,
    required this.total,
    required this.usage,
  });
  final Budget budget;

  /// 该期标签月（Budget.startMonth；缺失时用当前锚定月）。
  final DateTime month;
  final int index;
  final int total;
  final BudgetUsage usage;
}

String _budgetProgressSignature(Budget b) {
  final ids = [...budgetCategoryIdsOf(b)]..sort();
  return [
    b.type,
    b.statType ?? 'expense',
    b.amount.toStringAsFixed(4),
    (b.name ?? '').trim(),
    ids.join(','),
  ].join('|');
}

DateTime? _parseBudgetMonthKey(String? raw) {
  if (raw == null) return null;
  final parts = raw.trim().split('-');
  if (parts.length != 2) return null;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  if (y == null || m == null || m < 1 || m > 12) return null;
  return DateTime(y, m);
}

/// 重复预算组各期执行情况（按 startMonth、id 升序）；单期预算返回 1 条。
/// 只读复用 getBudgetUsage；不会修改任何预算/交易。
final budgetPeriodsProvider = FutureProvider.family<List<BudgetPeriodUsage>,
    ({int ledgerId, int budgetId, DateTime month})>((ref, arg) async {
  ref.watch(budgetRefreshProvider);
  final repo = ref.watch(repositoryProvider);
  final all = await repo.getAllBudgets(arg.ledgerId);
  final current = all.where((b) => b.id == arg.budgetId).firstOrNull;
  if (current == null) return const <BudgetPeriodUsage>[];
  final sig = _budgetProgressSignature(current);
  final group = all.where((b) => _budgetProgressSignature(b) == sig).toList()
    ..sort((a, b) {
      final sa = a.startMonth ?? '';
      final sb = b.startMonth ?? '';
      final byMonth = sa.compareTo(sb);
      return byMonth != 0 ? byMonth : a.id.compareTo(b.id);
    });
  final out = <BudgetPeriodUsage>[];
  for (var i = 0; i < group.length; i++) {
    final b = group[i];
    final labelMonth = _parseBudgetMonthKey(b.startMonth) ?? arg.month;
    final usage = await repo.getBudgetUsage(b.id, budgetAnchorDate(labelMonth));
    out.add(BudgetPeriodUsage(
        budget: b,
        month: labelMonth,
        index: i + 1,
        total: group.length,
        usage: usage));
  }
  return out;
});
