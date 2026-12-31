import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud/sync/local_settings_sync.dart';
import '../data/db.dart';
import '../providers.dart';
import 'calendar_providers.dart';

/// 首页「预算追踪」里用户自定义的一条预算。
///
/// 保存在本机 SharedPreferences（按账本），不写入 Budget 表；配置会通过
/// 自定义实体 `budget_track_config` 参与云同步。仅用于首页追踪展示。周期：
///  - daily：已用 = 今日该分类（含子类）的个人支出净额；预算 = amount。
///  - monthly：已用 = 本月该分类（含子类）的个人支出净额；预算 = amount。
class CustomBudgetTrack {
  const CustomBudgetTrack({
    required this.id,
    required this.name,
    required this.amount,
    this.period = 'daily',
    this.categoryId,
    this.categoryName,
  });

  final String id;
  final String name;
  final double amount;

  /// 'daily' | 'monthly'
  final String period;
  final int? categoryId;
  final String? categoryName;

  bool get isMonthly => period == 'monthly';

  CustomBudgetTrack copyWith({
    String? id,
    String? name,
    double? amount,
    String? period,
    int? categoryId,
    String? categoryName,
    bool clearCategory = false,
  }) {
    return CustomBudgetTrack(
      id: id ?? this.id,
      name: name ?? this.name,
      amount: amount ?? this.amount,
      period: period ?? this.period,
      categoryId: clearCategory ? null : (categoryId ?? this.categoryId),
      categoryName: clearCategory ? null : (categoryName ?? this.categoryName),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'amount': amount,
        'period': period,
        'categoryId': categoryId,
        'categoryName': categoryName,
      };

  static CustomBudgetTrack? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = (raw['id'] ?? '').toString();
    final name = (raw['name'] ?? '').toString().trim();
    final rawAmount = raw['amount'];
    final amount = rawAmount is num
        ? rawAmount.toDouble()
        : double.tryParse('${rawAmount ?? ''}');
    if (id.isEmpty || name.isEmpty || amount == null || amount <= 0) {
      return null;
    }
    final rawCategory = raw['categoryId'];
    final categoryId = rawCategory is num
        ? rawCategory.toInt()
        : int.tryParse('${rawCategory ?? ''}');
    final rawName = raw['categoryName'];
    final categoryName = rawName is String && rawName.trim().isNotEmpty
        ? rawName.trim()
        : null;
    return CustomBudgetTrack(
      id: id,
      name: name,
      amount: amount,
      period: raw['period'] == 'monthly' ? 'monthly' : 'daily',
      categoryId: categoryId != null && categoryId > 0 ? categoryId : null,
      categoryName: categoryName,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CustomBudgetTrack &&
      other.id == id &&
      other.name == name &&
      other.amount == amount &&
      other.period == period &&
      other.categoryId == categoryId &&
      other.categoryName == categoryName;

  @override
  int get hashCode =>
      Object.hash(id, name, amount, period, categoryId, categoryName);
}

/// 首页「预算追踪」的本地配置：
///  - [showDaily]：是否追踪独立每日预算（设置过 dailyBudget 时才生效）；
///  - [hiddenCategoryBudgetIds]：被用户从追踪列表移除的已有分类预算 id；
///    默认显示全部，所以新增的分类预算会自动出现，除非用户手动移除；
///  - [customBudgets]：用户自定义的追踪预算。
class BudgetTrackConfig {
  const BudgetTrackConfig({
    this.showDaily = true,
    this.hiddenCategoryBudgetIds = const {},
    this.customBudgets = const [],
  });

  final bool showDaily;
  final Set<int> hiddenCategoryBudgetIds;
  final List<CustomBudgetTrack> customBudgets;

  BudgetTrackConfig copyWith({
    bool? showDaily,
    Set<int>? hiddenCategoryBudgetIds,
    List<CustomBudgetTrack>? customBudgets,
  }) {
    return BudgetTrackConfig(
      showDaily: showDaily ?? this.showDaily,
      hiddenCategoryBudgetIds:
          hiddenCategoryBudgetIds ?? this.hiddenCategoryBudgetIds,
      customBudgets: customBudgets ?? this.customBudgets,
    );
  }

  Map<String, dynamic> toJson() => {
        'showDaily': showDaily,
        'hiddenCategoryBudgetIds': hiddenCategoryBudgetIds.toList()..sort(),
        'customBudgets': customBudgets.map((e) => e.toJson()).toList(),
      };

  static BudgetTrackConfig fromJson(Map<String, dynamic> raw) {
    final rawHidden = raw['hiddenCategoryBudgetIds'];
    final hidden = <int>{};
    if (rawHidden is List) {
      for (final e in rawHidden) {
        final id = e is num ? e.toInt() : int.tryParse('$e');
        if (id != null && id > 0) hidden.add(id);
      }
    }
    final rawCustom = raw['customBudgets'];
    final custom = <CustomBudgetTrack>[];
    if (rawCustom is List) {
      for (final e in rawCustom) {
        final item = CustomBudgetTrack.fromJson(e);
        if (item != null) custom.add(item);
      }
    }
    return BudgetTrackConfig(
      showDaily: raw['showDaily'] != false,
      hiddenCategoryBudgetIds: hidden,
      customBudgets: custom,
    );
  }
}

/// 按账本保存「预算追踪」配置（SharedPreferences JSON，不改数据库结构）。
/// 改动后登记 `budget_track_config` 变更，经事件日志同步到其他设备。
class BudgetTrackConfigNotifier
    extends FamilyAsyncNotifier<BudgetTrackConfig, int> {
  static String keyFor(int ledgerId) => 'budget_track_config_$ledgerId';

  @override
  Future<BudgetTrackConfig> build(int arg) async {
    // 云端 pull 应用 budget_track_config 后只改本地 prefs；同步完成会 bump
    // syncGenerationProvider，这里跟着重读，UI 才能立即看到远端配置。
    ref.watch(syncGenerationProvider);
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(keyFor(arg));
    if (raw == null || raw.isEmpty) return const BudgetTrackConfig();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return BudgetTrackConfig.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // 损坏的本地配置回退到默认（显示全部已有预算）。
    }
    return const BudgetTrackConfig();
  }

  Future<BudgetTrackConfig> _current() async =>
      state.valueOrNull ?? await future;

  Future<void> _save(BudgetTrackConfig config) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(keyFor(arg), jsonEncode(config.toJson()));
    state = AsyncData(config);
    try {
      await markBudgetTrackConfigChanged(ref.read(databaseProvider), arg);
    } catch (_) {
      // 同步登记失败不能影响本地保存。
    }
  }

  Future<void> setShowDaily(bool value) async {
    final current = await _current();
    await _save(current.copyWith(showDaily: value));
  }

  Future<void> setCategoryBudgetTracked(int budgetId, bool tracked) async {
    final current = await _current();
    final hidden = {...current.hiddenCategoryBudgetIds};
    if (tracked) {
      hidden.remove(budgetId);
    } else {
      hidden.add(budgetId);
    }
    await _save(current.copyWith(hiddenCategoryBudgetIds: hidden));
  }

  Future<void> addCustom(CustomBudgetTrack item) async {
    final current = await _current();
    await _save(current.copyWith(
      customBudgets: [...current.customBudgets, item],
    ));
  }

  Future<void> updateCustom(CustomBudgetTrack item) async {
    final current = await _current();
    final next = current.customBudgets
        .map((e) => e.id == item.id ? item : e)
        .toList(growable: false);
    await _save(current.copyWith(customBudgets: next));
  }

  Future<void> removeCustom(String id) async {
    final current = await _current();
    await _save(current.copyWith(
      customBudgets:
          current.customBudgets.where((e) => e.id != id).toList(growable: false),
    ));
  }
}

final budgetTrackConfigProvider = AsyncNotifierProvider.family<
    BudgetTrackConfigNotifier, BudgetTrackConfig, int>(
  BudgetTrackConfigNotifier.new,
);

/// 月度自定义预算的已用金额需要本月流水（带分类）；只在存在月度自定义预算时
/// 才 watch，避免没有自定义预算时多查一次库。
typedef BudgetTrackTxRow = ({
  Transaction t,
  Category? category,
  List<Tag> tags,
  List<TransactionAttachment> attachments,
  Account? account,
});

final budgetTrackMonthTransactionsProvider = FutureProvider.autoDispose
    .family<List<BudgetTrackTxRow>, ({int ledgerId, DateTime month})>(
  (ref, params) async {
    ref.watch(calendarRefreshProvider);
    ref.watch(statsRefreshProvider);
    final repo = ref.watch(repositoryProvider);
    final link = ref.keepAlive();
    ref.onDispose(link.close);
    final start = DateTime(params.month.year, params.month.month, 1);
    final end = DateTime(params.month.year, params.month.month + 1, 0, 23, 59, 59);
    return repo.getTransactionsByDateRange(
      ledgerId: params.ledgerId,
      startDate: start,
      endDate: end,
    );
  },
);
