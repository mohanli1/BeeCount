import '../db.dart';

/// 预算使用情况
class BudgetUsage {
  final double used;      // 已用金额
  final double budget;    // 预算金额
  final double remaining; // 剩余金额
  final double rate;      // 使用率 (0-1)
  final String? name;     // 自定义预算名称(可空)
  final String statType;  // 统计类型: expense/income
  final int? budgetId;    // 对应预算 id(用于编辑入口)

  BudgetUsage({
    required this.used,
    required this.budget,
    this.name,
    this.statType = 'expense',
    this.budgetId,
  }) : remaining = budget - used,
       rate = budget > 0 ? (used / budget).clamp(0.0, double.infinity) : 0;

  /// 状态：normal, warning, danger, exceeded
  String get status {
    if (rate >= 1.0) return 'exceeded';
    if (rate >= 0.9) return 'danger';
    if (rate >= 0.7) return 'warning';
    return 'normal';
  }
}

/// 预算概览
class BudgetOverview {
  final BudgetUsage? totalBudget;

  /// 收入类型总预算（可为空）；与支出总预算分开呈现，避免"超支/剩余"误读。
  final BudgetUsage? incomeTotalBudget;
  final List<CategoryBudgetUsage> categoryBudgets;
  final int daysRemaining;
  final double dailyAvailable;

  const BudgetOverview({
    this.totalBudget,
    this.incomeTotalBudget,
    this.categoryBudgets = const [],
    required this.daysRemaining,
    required this.dailyAvailable,
  });
}

/// 分类预算使用情况
class CategoryBudgetUsage {
  final int budgetId;
  final int categoryId;
  final String categoryName;
  final String? categoryIcon;
  /// 完整的 Category 对象 —— 让 UI 走 CategoryIconWidget 拿 iconType /
  /// customIconPath / iconCloudFileId,自定义图片预算也能正常渲染图标。
  /// 老调用方还在读 categoryIcon 字段,这里两边并存。
  final Category? category;

  /// 多分类预算覆盖的全部分类(按选择顺序)。UI 用它本地化拼显示名。
  final List<Category>? categories;
  final BudgetUsage usage;

  /// 统计类型（expense/income），方便首页/概览把收入预算与支出预算分开处理。
  final String statType;

  const CategoryBudgetUsage({
    required this.budgetId,
    required this.categoryId,
    required this.categoryName,
    this.categoryIcon,
    this.category,
    this.categories,
    required this.usage,
    this.statType = 'expense',
  });
}


/// 预算转移记录（v0.6）：在某一期把预算金额从一条预算转到另一条预算。
/// fromBudgetId / toBudgetId 为 null 表示「无预算」一侧（无预算转入/转出）。
class BudgetTransferRecord {
  const BudgetTransferRecord({
    required this.id,
    required this.ledgerId,
    required this.fromBudgetId,
    required this.toBudgetId,
    required this.amount,
    required this.periodKey,
    required this.note,
    required this.createdAt,
    required this.updatedAt,
  });

  final int id;
  final int ledgerId;
  final int? fromBudgetId;
  final int? toBudgetId;
  final double amount;

  /// 预算锚定月（YYYY-MM），与 Budget.startMonth / 预算期间标签一致。
  final String periodKey;
  final String note;
  final DateTime createdAt;
  final DateTime updatedAt;
}

/// 预算仓库接口
abstract class BudgetRepository {
  // ============ 预算 CRUD ============

  /// 创建预算
  Future<int> createBudget({
    required int ledgerId,
    required String type,
    int? categoryId,
    required double amount,
    String period = 'monthly',
    int startDay = 1,
  });

  /// 更新预算
  Future<void> updateBudget(
    int id, {
    double? amount,
    int? startDay,
    bool? enabled,
  });

  /// 删除预算
  Future<void> deleteBudget(int id);

  /// 创建预算(增强版 v39)：支持名称/生效月份区间/统计类型/金额区间/多分类。
  Future<int> createBudgetAdvanced({
    required int ledgerId,
    required String type,
    int? categoryId,
    required double amount,
    String? name,
    String? startMonth,
    String? endMonth,
    String statType = 'expense',
    double? minAmount,
    double? maxAmount,
    String? categoryIds,
    String? projectIds,
    String? accountIds,
    String? tagIds,
    bool carryOver = false,
    String period = 'monthly',
    int startDay = 1,
  });

  /// 更新预算(增强版 v39)：null 表示不改该字段；setRange=true 时按传入的
  /// minAmount/maxAmount(可空)整体覆盖金额区间。
  Future<void> updateBudgetAdvanced(
    int id, {
    String? type,
    int? categoryId,
    double? amount,
    String? name,
    String? startMonth,
    String? endMonth,
    String? statType,
    double? minAmount,
    double? maxAmount,
    bool setRange = false,
    bool setCategoryId = false,
    String? categoryIds,
    String? projectIds,
    String? accountIds,
    String? tagIds,
    bool? carryOver,
    bool? enabled,
  });

  /// 获取账本在指定月份生效的总预算
  Future<Budget?> getTotalBudgetForMonth(int ledgerId, DateTime month);

  /// 获取账本在指定月份生效的全部总预算（含支出/收入，按创建时间排序）。
  Future<List<Budget>> getTotalBudgetsForMonth(int ledgerId, DateTime month);

  /// 获取账本在指定月份生效的分类预算
  Future<List<Budget>> getCategoryBudgetsForMonth(int ledgerId, DateTime month);

  /// 获取账本的总预算
  Future<Budget?> getTotalBudget(int ledgerId);

  /// 获取账本的所有分类预算
  Future<List<Budget>> getCategoryBudgets(int ledgerId);

  /// 获取指定分类的预算
  Future<Budget?> getBudgetByCategory(int ledgerId, int categoryId);

  /// 获取账本的所有预算
  Future<List<Budget>> getAllBudgets(int ledgerId);

  /// 获取所有账本的所有预算（用于导出）
  Future<List<Budget>> getAllBudgetsForExport();

  // ============ 预算统计 ============

  /// 获取预算使用情况
  /// [month] 为周期锚点(调用方传 now):实际统计范围 = 包含该日期的
  /// [账本起始日, 次月起始日) 周期,由账本 monthStartDay 决定(D5:预算跟随账本)。
  Future<BudgetUsage> getBudgetUsage(int budgetId, DateTime month);

  /// 获取账本当月预算概览
  /// [month] 为周期锚点(调用方传 now):实际统计范围 = 包含该日期的
  /// [账本起始日, 次月起始日) 周期,由账本 monthStartDay 决定(D5:预算跟随账本)。
  Future<BudgetOverview> getBudgetOverview(int ledgerId, DateTime month);

  /// 批量获取分类预算使用情况
  /// [month] 为周期锚点(调用方传 now):实际统计范围 = 包含该日期的
  /// [账本起始日, 次月起始日) 周期,由账本 monthStartDay 决定(D5:预算跟随账本)。
  Future<List<CategoryBudgetUsage>> getCategoryBudgetUsages(
    int ledgerId,
    DateTime month,
  );

  // ============ v0.6 预算列表 / 预算转移 ============

  /// 指定月份生效的全部预算（总预算 + 分类预算、支出 + 收入，按创建时间排序）。
  Future<List<Budget>> getActiveBudgetsForMonth(int ledgerId, DateTime month);

  /// 指定预算在某一期的转入/转出净额（用于预算详情拆分与转移校验）。
  Future<({double incoming, double outgoing})> getBudgetTransferFlow(
      int budgetId, String periodKey);

  /// 预算转移记录列表（按创建时间倒序）；[periodKey] 为空返回全部期间。
  Future<List<BudgetTransferRecord>> getBudgetTransfers(int ledgerId,
      {String? periodKey});

  /// 账本预算转移总条数（预算页入口显示「N个预算转移」）。
  Future<int> countBudgetTransfers(int ledgerId);

  /// 新增一条预算转移，返回新记录 id。
  Future<int> createBudgetTransfer({
    required int ledgerId,
    int? fromBudgetId,
    int? toBudgetId,
    required double amount,
    required String periodKey,
    String note = '',
  });

  /// 删除一条预算转移。
  Future<void> deleteBudgetTransfer(int id);

  // ============ 监听 ============

  /// 监听预算变化
  Stream<List<Budget>> watchBudgets(int ledgerId);
}
