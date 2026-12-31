import 'package:drift/drift.dart' as d;
import 'package:uuid/uuid.dart';

import '../../db.dart';
import '../budget_repository.dart';
import '../../../utils/month_range.dart';

const _uuid = Uuid();

/// 本地预算Repository实现
/// 基于 Drift 数据库实现
///
/// 这里 NOT 直接调 changeTracker;changeTracker 的注入是通过 LocalRepository
/// 包装层(lib/data/repositories/local/local_repository.dart)在 CRUD 前后
/// 统一 recordChange,保持跟 transaction / account 的代码结构一致。
class LocalBudgetRepository implements BudgetRepository {
  final BeeDatabase db;

  LocalBudgetRepository(this.db);

  /// 读取账本的自定义每月起始日(1-28);账本缺失或查询异常时按 1(自然月)降级。
  Future<int> _monthStartDayOf(int ledgerId) async {
    try {
      final row = await (db.select(db.ledgers)
            ..where((l) => l.id.equals(ledgerId)))
          .getSingleOrNull();
      return (row?.monthStartDay ?? 1).clamp(1, 28);
    } catch (_) {
      return 1;
    }
  }

  // ============================================
  // 基础 CRUD 操作
  // ============================================

  @override
  Future<int> createBudget({
    required int ledgerId,
    required String type,
    int? categoryId,
    required double amount,
    String period = 'monthly',
    int startDay = 1,
  }) async {
    // 每条新建预算分配一个 UUID,跨设备 LWW 用。syncId 在 DB schema 上允许
    // NULL,只是为了 v22 migration 对老数据兼容;新建走这里永远填。
    return await db.into(db.budgets).insert(
      BudgetsCompanion.insert(
        ledgerId: ledgerId,
        type: d.Value(type),
        categoryId: d.Value(categoryId),
        amount: amount,
        period: d.Value(period),
        startDay: d.Value(startDay),
        syncId: d.Value(_uuid.v4()),
      ),
    );
  }

  @override
  Future<void> updateBudget(
    int id, {
    double? amount,
    int? startDay,
    bool? enabled,
  }) async {
    await (db.update(db.budgets)..where((b) => b.id.equals(id))).write(
      BudgetsCompanion(
        amount: amount != null ? d.Value(amount) : const d.Value.absent(),
        startDay: startDay != null ? d.Value(startDay) : const d.Value.absent(),
        enabled: enabled != null ? d.Value(enabled) : const d.Value.absent(),
        updatedAt: d.Value(DateTime.now()),
      ),
    );
  }

  @override
  Future<void> deleteBudget(int id) async {
    // 先获取预算信息，判断是否为总预算
    final budget = await (db.select(db.budgets)
          ..where((b) => b.id.equals(id)))
        .getSingleOrNull();

    if (budget == null) return;

    final removedIds = <int>[id];
    if (budget.type == 'total') {
      // 删除总预算时，同时删除同一账本、同期间(起止月一致)的分类预算；
      // 不同期间(如其它月份)的预算互不影响。
      final enabledQuery = db.select(db.budgets)
        ..where((b) =>
            b.ledgerId.equals(budget.ledgerId) &
            b.type.equals('category') &
            (budget.startMonth == null
                ? b.startMonth.isNull()
                : b.startMonth.equals(budget.startMonth!)) &
            (budget.endMonth == null
                ? b.endMonth.isNull()
                : b.endMonth.equals(budget.endMonth!)));
      final scope = await enabledQuery.get();
      for (final b in scope) {
        removedIds.add(b.id);
        await (db.delete(db.budgets)..where((x) => x.id.equals(b.id))).go();
      }
      await (db.delete(db.budgets)..where((b) => b.id.equals(id))).go();
    } else {
      // 删除单个分类预算
      await (db.delete(db.budgets)..where((b) => b.id.equals(id))).go();
    }

    // v0.6：预算被删后，相关预算转移记录也一起清掉，避免留下引用空预算的
    // 幽灵转移继续影响另一侧有效预算 / 预算页条数。旧库尚未迁移时忽略。
    try {
      final marks = List.filled(removedIds.length, '?').join(',');
      final vars = <d.Variable>[
        for (final x in removedIds) d.Variable<int>(x),
        for (final x in removedIds) d.Variable<int>(x),
      ];
      await db.customUpdate(
        'DELETE FROM budget_transfers '
        'WHERE from_budget_id IN ($marks) OR to_budget_id IN ($marks)',
        variables: vars,
        updates: const {},
      );
    } catch (_) {
      // budget_transfers 表不存在（未迁移的旧库 / 旧 schema 测试）时跳过。
    }
  }

  @override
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
  }) async {
    return await db.into(db.budgets).insert(
      BudgetsCompanion.insert(
        ledgerId: ledgerId,
        type: d.Value(type),
        categoryId: d.Value(categoryId),
        amount: amount,
        period: d.Value(period),
        startDay: d.Value(startDay),
        syncId: d.Value(_uuid.v4()),
        name: d.Value<String?>(
            (name == null || name.trim().isEmpty) ? null : name.trim()),
        startMonth: d.Value(startMonth),
        endMonth: d.Value(endMonth),
        statType: d.Value(statType),
        minAmount: d.Value(minAmount),
        maxAmount: d.Value(maxAmount),
        categoryIds: d.Value(categoryIds),
        projectIds: d.Value<String?>(
            (projectIds == null || projectIds.trim().isEmpty)
                ? null
                : projectIds.trim()),
        accountIds: d.Value<String?>(
            (accountIds == null || accountIds.trim().isEmpty)
                ? null
                : accountIds.trim()),
        tagIds: d.Value<String?>(
            (tagIds == null || tagIds.trim().isEmpty) ? null : tagIds.trim()),
        carryOver: d.Value(carryOver),
      ),
    );
  }

  @override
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
  }) async {
    final clearingCategory = setCategoryId && categoryId == null;
    await (db.update(db.budgets)..where((b) => b.id.equals(id))).write(
      BudgetsCompanion(
        type: type != null ? d.Value(type) : const d.Value.absent(),
        categoryId: setCategoryId || type == 'total'
            ? d.Value<int?>(
                clearingCategory || type == 'total' ? null : categoryId)
            : const d.Value.absent(),
        amount: amount != null ? d.Value(amount) : const d.Value.absent(),
        name: name != null
            ? d.Value<String?>(name.trim().isEmpty ? null : name.trim())
            : const d.Value.absent(),
        startMonth: startMonth != null
            ? d.Value(startMonth)
            : const d.Value.absent(),
        endMonth:
            endMonth != null ? d.Value(endMonth) : const d.Value.absent(),
        statType: statType != null
            ? d.Value(statType)
            : const d.Value.absent(),
        minAmount: setRange
            ? d.Value(minAmount)
            : const d.Value.absent(),
        maxAmount: setRange
            ? d.Value(maxAmount)
            : const d.Value.absent(),
        categoryIds: categoryIds != null
            ? d.Value(categoryIds)
            : const d.Value.absent(),
        projectIds: projectIds != null
            ? d.Value<String?>(
                projectIds.trim().isEmpty ? null : projectIds.trim())
            : const d.Value.absent(),
        accountIds: accountIds != null
            ? d.Value<String?>(
                accountIds.trim().isEmpty ? null : accountIds.trim())
            : const d.Value.absent(),
        tagIds: tagIds != null
            ? d.Value<String?>(tagIds.trim().isEmpty ? null : tagIds.trim())
            : const d.Value.absent(),
        carryOver:
            carryOver != null ? d.Value(carryOver) : const d.Value.absent(),
        enabled: enabled != null ? d.Value(enabled) : const d.Value.absent(),
        updatedAt: d.Value(DateTime.now()),
      ),
    );
  }

  static String monthKey(DateTime m) =>
      '${m.year.toString().padLeft(4, '0')}-${m.month.toString().padLeft(2, '0')}';

  bool _activeInMonth(Budget b, DateTime month) {
    final sm = b.startMonth, em = b.endMonth;
    if (sm == null && em == null) return true; // 旧数据：长期每月生效
    final key = monthKey(month);
    if (sm != null && sm.isNotEmpty && key.compareTo(sm) < 0) return false;
    if (em != null && em.isNotEmpty && key.compareTo(em) > 0) return false;
    return true;
  }

  /// 预算覆盖的分类 id 列表：优先 categoryIds，其次旧单分类 categoryId。
  /// 预算过滤的项目 id 列表（逗号分隔）；空 = 不限项目。
  static List<int> _parseIdList(String? raw) {
    final out = <int>[];
    if (raw != null && raw.trim().isNotEmpty) {
      for (final part in raw.split(',')) {
        final v = int.tryParse(part.trim());
        if (v != null) out.add(v);
      }
    }
    return out;
  }

  /// v45：预算过滤的账户 id 列表；空 = 不限。
  static List<int> budgetAccountIds(Budget b) => _parseIdList(b.accountIds);

  /// v45：预算过滤的标签 id 列表；空 = 不限。
  static List<int> budgetTagIds(Budget b) => _parseIdList(b.tagIds);

  static List<int> budgetProjectIds(Budget b) {
    final out = <int>[];
    final raw = b.projectIds;
    if (raw != null && raw.trim().isNotEmpty) {
      for (final part in raw.split(',')) {
        final v = int.tryParse(part.trim());
        if (v != null) out.add(v);
      }
    }
    return out;
  }

  static List<int> budgetCategoryIds(Budget b) {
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

  @override
  Future<Budget?> getTotalBudgetForMonth(int ledgerId, DateTime month) async {
    final budgets = await getTotalBudgetsForMonth(ledgerId, month);
    // 优先返回支出型总预算（历史语义）；无支出型时退回第一条。
    return budgets.where((b) => (b.statType ?? 'expense') != 'income').firstOrNull ??
        budgets.firstOrNull;
  }

  @override
  Future<List<Budget>> getTotalBudgetsForMonth(int ledgerId, DateTime month) async {
    final budgets = await (db.select(db.budgets)
          ..where((b) =>
              b.ledgerId.equals(ledgerId) &
              b.type.equals('total') &
              b.enabled.equals(true))
          ..orderBy([(b) => d.OrderingTerm(expression: b.createdAt)]))
        .get();
    return budgets.where((b) => _activeInMonth(b, month)).toList();
  }

  @override
  Future<List<Budget>> getCategoryBudgetsForMonth(
      int ledgerId, DateTime month) async {
    final budgets = await (db.select(db.budgets)
          ..where((b) =>
              b.ledgerId.equals(ledgerId) &
              b.type.equals('category') &
              b.enabled.equals(true)))
        .get();
    return budgets.where((b) => _activeInMonth(b, month)).toList();
  }

  @override
  Future<Budget?> getTotalBudget(int ledgerId) =>
      getTotalBudgetForMonth(ledgerId, DateTime.now());

  @override
  Future<List<Budget>> getCategoryBudgets(int ledgerId) =>
      getCategoryBudgetsForMonth(ledgerId, DateTime.now());

  @override
  Future<Budget?> getBudgetByCategory(int ledgerId, int categoryId) async {
    return await (db.select(db.budgets)
          ..where((b) =>
              b.ledgerId.equals(ledgerId) &
              b.type.equals('category') &
              b.categoryId.equals(categoryId) &
              b.enabled.equals(true)))
        .getSingleOrNull();
  }

  @override
  Future<List<Budget>> getAllBudgets(int ledgerId) async {
    return await (db.select(db.budgets)
          ..where((b) => b.ledgerId.equals(ledgerId))
          ..orderBy([
            (b) => d.OrderingTerm(expression: b.type),
            (b) => d.OrderingTerm(expression: b.createdAt),
          ]))
        .get();
  }

  @override
  Future<List<Budget>> getAllBudgetsForExport() async {
    return await (db.select(db.budgets)
          ..orderBy([
            (b) => d.OrderingTerm(expression: b.ledgerId),
            (b) => d.OrderingTerm(expression: b.type),
            (b) => d.OrderingTerm(expression: b.createdAt),
          ]))
        .get();
  }

  // ============================================
  // 预算统计
  // ============================================

  @override
  Future<BudgetUsage> getBudgetUsage(int budgetId, DateTime month) async {
    final budget = await (db.select(db.budgets)
          ..where((b) => b.id.equals(budgetId)))
        .getSingleOrNull();
    if (budget == null) {
      return BudgetUsage(used: 0, budget: 0);
    }
    // 预算周期跟随账本 monthStartDay；month 语义 =「包含该日期的周期」。
    final sd = await _monthStartDayOf(budget.ledgerId);
    final range = periodContaining(month, sd);
    final r = await _computeUsage(budget, range.start, range.end, 0);
    return BudgetUsage(
        used: r.used,
        budget: r.effective > 0 ? r.effective : 0,
        name: budget.name,
        statType: budget.statType ?? 'expense',
        budgetId: budget.id);
  }

  /// v45：计算预算在某周期的用量与有效预算（含账户/标签/项目过滤、
  /// 预算转移、上期结余结转）。[depth] 限制结转回溯层数（最多 12 期）。
  Future<({double used, double effective})> _computeUsage(
    Budget budget,
    DateTime startDate,
    DateTime endDate,
    int depth,
  ) async {
    final statType = budget.statType ?? 'expense';
    final txType = statType == 'income' ? 'income' : 'expense';
    final ids = budgetCategoryIds(budget);

    // 支出口径：报销中=0，已报销=原额-实收(截断为0)，其余=原额；收入不折算。
    const expenseExpr =
        "(CASE WHEN t.type = 'expense' THEN (CASE t.reimbursement_status WHEN 1 THEN 0 WHEN 2 THEN MAX(0, COALESCE(t.native_amount, t.amount) - COALESCE(t.reimbursed_amount, 0)) ELSE COALESCE(t.native_amount, t.amount) END) ELSE COALESCE(t.native_amount, t.amount) END)";

    final where = StringBuffer("""
      t.ledger_id = ?
      AND t.type = ?
      AND t.exclude_from_budget = 0
      AND t.happened_at >= ?
      AND t.happened_at < ?
    """);
    final vars = <d.Variable>[
      d.Variable.withInt(budget.ledgerId),
      d.Variable.withString(txType),
      d.Variable.withDateTime(startDate),
      d.Variable.withDateTime(endDate),
    ];

    if (ids.isNotEmpty) {
      final marks = List.filled(ids.length, '?').join(',');
      // 选一级分类时包含其子分类；只选二级分类时仅统计该二级本身。
      where.write(' AND (t.category_id IN ($marks) OR t.category_id IN '
          '(SELECT c2.id FROM categories c2 WHERE c2.parent_id IN ($marks)))');
      for (var i = 0; i < ids.length; i++) {
        vars.add(d.Variable.withInt(ids[i]));
      }
      for (var i = 0; i < ids.length; i++) {
        vars.add(d.Variable.withInt(ids[i]));
      }
    }
    final projectIds = budgetProjectIds(budget);
    if (projectIds.isNotEmpty) {
      final marks = List.filled(projectIds.length, '?').join(',');
      where.write(' AND t.project_id IN ($marks)');
      for (final pid in projectIds) {
        vars.add(d.Variable.withInt(pid));
      }
    }
    final accountIds = budgetAccountIds(budget);
    if (accountIds.isNotEmpty) {
      final marks = List.filled(accountIds.length, '?').join(',');
      where.write(' AND t.account_id IN ($marks)');
      for (final aid in accountIds) {
        vars.add(d.Variable.withInt(aid));
      }
    }
    final tagIds = budgetTagIds(budget);
    if (tagIds.isNotEmpty) {
      final marks = List.filled(tagIds.length, '?').join(',');
      where.write(' AND EXISTS (SELECT 1 FROM transaction_tags tt '
          'WHERE tt.transaction_id = t.id AND tt.tag_id IN ($marks))');
      for (final tid in tagIds) {
        vars.add(d.Variable.withInt(tid));
      }
    }
    if (budget.minAmount != null) {
      where.write(' AND COALESCE(t.native_amount, t.amount) >= ?');
      vars.add(d.Variable<double>(budget.minAmount!));
    }
    if (budget.maxAmount != null) {
      where.write(' AND COALESCE(t.native_amount, t.amount) <= ?');
      vars.add(d.Variable<double>(budget.maxAmount!));
    }

    final result = await db.customSelect(
      'SELECT COALESCE(SUM($expenseExpr), 0) as total FROM transactions t WHERE $where',
      variables: vars,
      readsFrom: {db.transactions, db.categories},
    ).getSingle();
    final used = _parseDouble(result.data['total']);
    // v0.6：预算转移按「本期」净额调整有效预算（不修改 budgets 初始金额）。
    final periodKey = monthKey(startDate);
    final flow = await _budgetTransferFlow(budget.id, periodKey);
    var effective = budget.amount + flow.incoming - flow.outgoing;
    // v45：上期正结余自动滚入本期（受生效区间限制，最多回溯 12 期）。
    if (budget.carryOver && depth < 12) {
      final sd = await _monthStartDayOf(budget.ledgerId);
      final prevRange =
          periodContaining(startDate.subtract(const Duration(days: 1)), sd);
      if (_activeInMonth(budget, prevRange.start)) {
        final prev = await _computeUsage(
            budget, prevRange.start, prevRange.end, depth + 1);
        final leftover = prev.effective - prev.used;
        if (leftover > 0) effective += leftover;
      }
    }
    return (used: used, effective: effective);
  }


  @override
  Future<BudgetOverview> getBudgetOverview(int ledgerId, DateTime month) async {
    // 该月生效的全部总预算（支出/收入）
    final totals = await getTotalBudgetsForMonth(ledgerId, month);
    BudgetUsage? totalUsage, incomeTotalUsage;
    for (final b in totals) {
      final isIncome = (b.statType ?? 'expense') == 'income';
      if (isIncome && incomeTotalUsage == null) {
        incomeTotalUsage = await getBudgetUsage(b.id, month);
      } else if (!isIncome && totalUsage == null) {
        totalUsage = await getBudgetUsage(b.id, month);
      }
    }

    // 获取该月生效的分类预算使用情况
    final categoryUsages = await getCategoryBudgetUsages(ledgerId, month);

    // 计算剩余天数(周期跟随账本 monthStartDay,与 getBudgetUsage 同口径)
    //
    // 用「今天 00:00」而不是 DateTime.now() 参与相减:end 是下个周期起点(不含),
    // 用 now 相减会把今天这天的零头去掉 —— 周期最后一天(now 距 end 不足 24h)
    // 会算出 0 天,导致「剩余日均」被兜底成 0(明明还有剩余却显示 0)。
    // 以 00:00 计,最后一天得 1、其余天数含今天,口径也符合「还能花几天」。
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final sd = await _monthStartDayOf(ledgerId);
    final endDate = periodContaining(now, sd).end;
    final daysRemaining = endDate.difference(todayStart).inDays;

    // 计算日均可用
    final remaining = totalUsage?.remaining ?? 0;
    final dailyAvailable = daysRemaining > 0 ? remaining / daysRemaining : 0.0;

    return BudgetOverview(
      totalBudget: totalUsage,
      incomeTotalBudget: incomeTotalUsage,
      categoryBudgets: categoryUsages,
      daysRemaining: daysRemaining > 0 ? daysRemaining : 0,
      dailyAvailable: dailyAvailable > 0 ? dailyAvailable : 0,
    );
  }

  @override
  Future<List<CategoryBudgetUsage>> getCategoryBudgetUsages(
    int ledgerId,
    DateTime month,
  ) async {
    final budgets = await getCategoryBudgetsForMonth(ledgerId, month);
    final result = <CategoryBudgetUsage>[];

    for (final budget in budgets) {
      final ids = budgetCategoryIds(budget);
      if (ids.isEmpty) continue;

      // 取该预算覆盖的分类(按选中顺序)
      final cats = <Category>[];
      for (final id in ids) {
        final category = await (db.select(db.categories)
              ..where((c) => c.id.equals(id)))
            .getSingleOrNull();
        if (category != null) cats.add(category);
      }
      if (cats.isEmpty) continue;

      // 获取使用情况
      final usage = await getBudgetUsage(budget.id, month);

      // 自定义名称优先；否则多分类用 "、" 拼接各分类名
      final custom = budget.name?.trim();
      final displayName = (custom != null && custom.isNotEmpty)
          ? custom
          : cats.map((c) => c.name).join('、');

      result.add(CategoryBudgetUsage(
        budgetId: budget.id,
        categoryId: cats.first.id,
        categoryName: displayName,
        categoryIcon: cats.first.icon,
        // 透传完整 Category 给 UI,让 CategoryBudgetTile 能用 CategoryIconWidget
        // 渲染 iconType='custom' 的自定义图片图标(只有 categoryIcon 字符串时
        // 走 CategoryService.getCategoryIcon switch,自定义路径会兜底成
        // Icons.category 通用占位 — 这是用户报"分类预算图标不正确"的根因)。
        category: cats.first,
        categories: List.unmodifiable(cats),
        usage: usage,
        statType: budget.statType ?? 'expense',
      ));
    }

    // 按使用率降序排列
    result.sort((a, b) => b.usage.rate.compareTo(a.usage.rate));

    return result;
  }

  // ============================================
  // v0.6 预算列表 / 预算转移
  // ============================================

  @override
  Future<List<Budget>> getActiveBudgetsForMonth(
      int ledgerId, DateTime month) async {
    final budgets = await (db.select(db.budgets)
          ..where((b) => b.ledgerId.equals(ledgerId) & b.enabled.equals(true))
          ..orderBy([
            (b) => d.OrderingTerm(expression: b.createdAt),
            (b) => d.OrderingTerm(expression: b.id),
          ]))
        .get();
    return budgets.where((b) => _activeInMonth(b, month)).toList();
  }

  Future<({double incoming, double outgoing})> _budgetTransferFlow(
      int budgetId, String periodKey) async {
    try {
      final row = await db.customSelect(
        'SELECT '
        'COALESCE(SUM(CASE WHEN to_budget_id = ? THEN amount ELSE 0 END), 0) AS incoming, '
        'COALESCE(SUM(CASE WHEN from_budget_id = ? THEN amount ELSE 0 END), 0) AS outgoing '
        'FROM budget_transfers WHERE period_key = ?',
        variables: [
          d.Variable<int>(budgetId),
          d.Variable<int>(budgetId),
          d.Variable<String>(periodKey),
        ],
      ).getSingle();
      return (
        incoming: _parseDouble(row.data['incoming']),
        outgoing: _parseDouble(row.data['outgoing']),
      );
    } catch (_) {
      // 升级迁移尚未执行 / 测试用旧 schema 时按无转移处理，不影响原预算逻辑。
      return (incoming: 0.0, outgoing: 0.0);
    }
  }

  @override
  Future<({double incoming, double outgoing})> getBudgetTransferFlow(
          int budgetId, String periodKey) =>
      _budgetTransferFlow(budgetId, periodKey);

  static const _transferColumns =
      'id, ledger_id, from_budget_id, to_budget_id, amount, period_key, note, created_at, updated_at';

  BudgetTransferRecord _mapTransfer(d.QueryRow row) {
    final createdRaw = row.data['created_at'];
    final updatedRaw = row.data['updated_at'];
    return BudgetTransferRecord(
      id: row.read<int>('id'),
      ledgerId: row.read<int>('ledger_id'),
      fromBudgetId: row.read<int?>('from_budget_id'),
      toBudgetId: row.read<int?>('to_budget_id'),
      amount: _parseDouble(row.data['amount']),
      periodKey: row.read<String>('period_key'),
      note: row.read<String>('note'),
      createdAt: DateTime.fromMillisecondsSinceEpoch(
          createdRaw is int ? createdRaw : (createdRaw as num).toInt()),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
          updatedRaw is int ? updatedRaw : (updatedRaw as num).toInt()),
    );
  }

  @override
  Future<List<BudgetTransferRecord>> getBudgetTransfers(int ledgerId,
      {String? periodKey}) async {
    final where = StringBuffer('ledger_id = ?');
    final vars = <d.Variable>[d.Variable<int>(ledgerId)];
    if (periodKey != null) {
      where.write(' AND period_key = ?');
      vars.add(d.Variable<String>(periodKey));
    }
    final rows = await db.customSelect(
      'SELECT $_transferColumns FROM budget_transfers WHERE $where '
      'ORDER BY created_at DESC, id DESC',
      variables: vars,
    ).get();
    return rows.map(_mapTransfer).toList();
  }

  @override
  Future<int> countBudgetTransfers(int ledgerId) async {
    try {
      final row = await db.customSelect(
        'SELECT COUNT(*) AS c FROM budget_transfers WHERE ledger_id = ?',
        variables: [d.Variable<int>(ledgerId)],
      ).getSingle();
      return _parseDouble(row.data['c']).toInt();
    } catch (_) {
      return 0;
    }
  }

  @override
  Future<int> createBudgetTransfer({
    required int ledgerId,
    int? fromBudgetId,
    int? toBudgetId,
    required double amount,
    required String periodKey,
    String note = '',
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = await db.customInsert(
      'INSERT INTO budget_transfers '
      '(ledger_id, from_budget_id, to_budget_id, amount, period_key, note, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        d.Variable<int>(ledgerId),
        d.Variable<int>(fromBudgetId),
        d.Variable<int>(toBudgetId),
        d.Variable<double>(amount),
        d.Variable<String>(periodKey),
        d.Variable<String>(note),
        d.Variable<int>(now),
        d.Variable<int>(now),
      ],
    );
    return id;
  }

  @override
  Future<void> deleteBudgetTransfer(int id) async {
    await db.customUpdate(
      'DELETE FROM budget_transfers WHERE id = ?',
      variables: [d.Variable<int>(id)],
      updates: const {},
    );
  }

  // ============================================
  // 监听
  // ============================================

  @override
  Stream<List<Budget>> watchBudgets(int ledgerId) {
    return (db.select(db.budgets)
          ..where((b) => b.ledgerId.equals(ledgerId))
          ..orderBy([
            (b) => d.OrderingTerm(expression: b.type),
            (b) => d.OrderingTerm(expression: b.createdAt),
          ]))
        .watch();
  }

  // ============================================
  // 辅助方法
  // ============================================

  double _parseDouble(dynamic v) {
    if (v == null) return 0.0;
    if (v is double) return v;
    if (v is int) return v.toDouble();
    if (v is num) return v.toDouble();
    return 0.0;
  }
}
