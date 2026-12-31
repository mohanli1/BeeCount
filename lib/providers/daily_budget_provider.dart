import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 独立「每日预算」——与月度总预算互不干扰，按账本分别存储。
///
/// 背景：薄荷风格的「今日预算环 / 每日预算追踪」需要每天一个独立预算值。
/// 现有 Budget 表只有 monthly/weekly/yearly 周期（见 db.dart），没有 daily，
/// 且改动表结构会牵连数据库 migration 与云同步。因此这里用 SharedPreferences
/// 以 `daily_budget_<ledgerId>` 为键单独存一个 double，风险最低、完全本地。
///
/// 语义：null / <=0 表示「未设置」，此时调用方回退到「月度总预算 ÷ 当月天数」，
/// 保持与旧版本行为兼容。
class DailyBudgetNotifier extends FamilyAsyncNotifier<double?, int> {
  static String keyFor(int ledgerId) => 'daily_budget_$ledgerId';

  @override
  Future<double?> build(int arg) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getDouble(keyFor(arg));
  }

  /// 设置每日预算；传入 null 或 <= 0 表示清除（回退到月预算折算）。
  Future<void> set(double? value) async {
    final prefs = await SharedPreferences.getInstance();
    final key = keyFor(arg);
    if (value == null || value <= 0) {
      await prefs.remove(key);
      state = const AsyncData(null);
      return;
    }
    await prefs.setDouble(key, value);
    state = AsyncData(value);
  }
}

/// 按账本 ID 提供独立日预算。读取：ref.watch(dailyBudgetProvider(ledgerId)).valueOrNull
final dailyBudgetProvider =
    AsyncNotifierProvider.family<DailyBudgetNotifier, double?, int>(
  DailyBudgetNotifier.new,
);

/// 日预算绑定的分类（null = 统计当天全部支出）。
///
/// 与 [dailyBudgetProvider] 配对使用：金额决定「每天多少」，分类决定「算哪部分支出」。
/// 选一级分类时，其子类的支出也计入（见 mint_home_cards 的 parentId 判断）。
class DailyBudgetCategoryNotifier extends FamilyAsyncNotifier<int?, int> {
  static String keyFor(int ledgerId) => 'daily_budget_category_$ledgerId';

  @override
  Future<int?> build(int arg) async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getInt(keyFor(arg));
    return (v == null || v <= 0) ? null : v;
  }

  /// 传入 null 或 <= 0 表示「全部支出」。
  Future<void> set(int? categoryId) async {
    final prefs = await SharedPreferences.getInstance();
    final key = keyFor(arg);
    if (categoryId == null || categoryId <= 0) {
      await prefs.remove(key);
      state = const AsyncData(null);
      return;
    }
    await prefs.setInt(key, categoryId);
    state = AsyncData(categoryId);
  }
}

final dailyBudgetCategoryProvider =
    AsyncNotifierProvider.family<DailyBudgetCategoryNotifier, int?, int>(
  DailyBudgetCategoryNotifier.new,
);
