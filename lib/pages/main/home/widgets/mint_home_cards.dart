import 'dart:math' as math;

import 'package:beecount_ui/card_frame.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../data/db.dart';
import '../../../../providers.dart';
import '../../../../providers/budget_providers.dart';
import '../../../../providers/calendar_providers.dart';
import '../../../../utils/currencies.dart';
import '../../../../utils/format_money.dart';
import '../../../../utils/reimbursement_amounts.dart';
import '../../../budget/budget_page.dart';
import '../../../budget/budget_track_settings_page.dart';
import '../../../calendar/calendar_page.dart';
import '../../../shared/selectors/category_selector_dialog.dart';

/// 薄荷风格三卡片：今日预算环 / 今日交易 / 分类每日预算追踪
/// 作为交易列表的头部 item 一起滚动；数据全部复用现有 Provider，不新增表结构。
class MintHomeCards extends ConsumerStatefulWidget {
  const MintHomeCards({super.key});

  @override
  ConsumerState<MintHomeCards> createState() => _MintHomeCardsState();
}

class _MintHomeCardsState extends ConsumerState<MintHomeCards> {
  @override
  Widget build(BuildContext context) {
    final ledgerId = ref.watch(currentLedgerIdProvider);
    final hidden = ref.watch(hideAmountsProvider);
    final symbol = getCurrencySymbol(ref.watch(currentLedgerCurrencyProvider));
    // 独立每日预算（按账本存 SharedPreferences）；null 表示回退到月预算折算。
    final dailyBudget = ref.watch(dailyBudgetProvider(ledgerId)).valueOrNull;
    final now = DateTime.now();
    // 关键：family 参数必须是「同一天内稳定」的值。DateTime.now() 精确到微秒，
    // 每次 build 都不同，会让 transactionsByDateProvider 的 key 每次都变 →
    // Provider 永远处于 loading（valueOrNull == null）且无限重建，表现为
    // 「今日交易」明细空白 + 记账卡顿。归一化到当天 00:00 可修复。
    final today = DateTime(now.year, now.month, now.day);
    final month = DateTime(now.year, now.month, 1);
    final todayKey = _key(now);

    final totals = ref
            .watch(
                dailyTotalsByMonthProvider((ledgerId: ledgerId, month: month)))
            .valueOrNull ??
        const <String, (double, double)>{};
    final todayIncome = totals[todayKey]?.$1 ?? 0;

    final overview = ref.watch(budgetOverviewProvider).valueOrNull;
    final todayTx = ref
            .watch(transactionsByDateProvider((ledgerId: ledgerId, date: today)))
            .valueOrNull ??
        const [];

    // 日预算可绑定到某个分类：绑定后「今日支出」只累计该分类（选一级分类时含其子类）。
    final budgetCatId =
        ref.watch(dailyBudgetCategoryProvider(ledgerId)).valueOrNull;
    final categories = ref.watch(categoriesProvider).valueOrNull ?? const <Category>[];
    String? budgetCatName;
    if (budgetCatId != null) {
      for (final c in categories) {
        if (c.id == budgetCatId) {
          budgetCatName = c.name;
          break;
        }
      }
    }
    // 全天支出（所有分类）——「今日交易」卡片用这个口径，与它列出的明细一致。
    final todayExpense = totals[todayKey]?.$2 ?? 0;
    // 日预算口径：绑定分类后只累计该分类（选一级分类时含其子类），未绑定则等于全天支出。
    var budgetExpense = todayExpense;
    if (budgetCatId != null) {
      double sum = 0;
      for (final r in todayTx) {
        if (r.t.type != 'expense') continue;
        // v46：已绑报销单 / 标记不计收支的支出不计入日预算。
        if (r.t.excludeFromStats) continue;
        if (r.t.categoryId == budgetCatId ||
            r.category?.parentId == budgetCatId) {
          sum += r.t.amount;
        }
      }
      budgetExpense = sum;
    }

    final daysInMonth = DateTime(now.year, now.month + 1, 0).day;

    // 首页「预算追踪」：默认显示独立日预算 + 全部支出分类月度预算；用户可在
    // 「自定义追踪」里逐项开关，并添加自定义预算。配置按账本存 SharedPreferences。
    final trackConfig = ref
            .watch(budgetTrackConfigProvider(ledgerId))
            .valueOrNull ??
        const BudgetTrackConfig();
    final hasMonthlyCustom =
        trackConfig.customBudgets.any((b) => b.isMonthly);
    final monthTx = hasMonthlyCustom
        ? (ref
                    .watch(budgetTrackMonthTransactionsProvider(
                        (ledgerId: ledgerId, month: month)))
                    .valueOrNull ??
                const <BudgetTrackTxRow>[])
        : const <BudgetTrackTxRow>[];

    String money(double v) => hidden
        ? '••••'
        : '${v < 0 ? '-' : ''}$symbol${formatMoneyCompact(v.abs(), trimZeros: false)}';

    // 纵向三卡堆叠，作为交易列表的头部 item 一起滚动（不再内部独立滚动）。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ringCard(context, now, daysInMonth, budgetExpense, overview,
            dailyBudget, budgetCatId, budgetCatName, money),
        const SizedBox(height: 8),
        _todayCard(context, now, todayTx, todayExpense, todayIncome, money),
        const SizedBox(height: 8),
        _trackCard(context, now, todayTx, overview, dailyBudget, budgetCatId,
            budgetCatName, money,
            categories: categories,
            trackConfig: trackConfig,
            monthTx: monthTx),
        const SizedBox(height: 12),
      ],
    );
  }

  // ---------------- 卡1：今日预算环 ----------------
  Widget _ringCard(
      BuildContext context,
      DateTime now,
      int daysInMonth,
      double todayExpense,
      dynamic overview,
      double? dailyBudget,
      int? budgetCatId,
      String? budgetCatName,
      String Function(double) money) {
    final totalUsage = overview?.totalBudget;
    final totalIsIncome = (totalUsage?.statType as String?) == 'income';
    final monthBudget =
        totalIsIncome ? 0.0 : (totalUsage?.budget as double?) ?? 0;
    // 独立日预算优先；未设置时回退到「月度总预算 ÷ 当月天数」。
    final useIndependent = dailyBudget != null && dailyBudget > 0;
    final daily = useIndependent
        ? dailyBudget
        : (monthBudget > 0 ? monthBudget / daysInMonth : 0.0);
    final remaining = daily - todayExpense;
    final rate = daily > 0 ? (todayExpense / daily).clamp(0.0, 1.0) : 0.0;
    final primary = Theme.of(context).colorScheme.primary;
    // 与下方预算追踪一致：剩余 >= 0 用主题色；超支（剩余 < 0）用错误色红。
    final ringColor =
        remaining >= 0 ? primary : Theme.of(context).colorScheme.error;

    // 「剩余日均」口径跟随当前卡片:
    //  - 未绑分类 → 全账本月度总预算剩余 ÷ 剩余天数(overview.dailyAvailable)
    //  - 已绑分类 → 该分类月度预算剩余 ÷ 剩余天数(与左边的分类「剩余」同一套账)
    //  - 已绑分类但该分类没设月度预算 → null,显示「—」而不是编一个总预算数字
    final overviewCats =
        (overview?.categoryBudgets as List?) ?? const <Object>[];
    final overviewDays = (overview?.daysRemaining as int?) ?? 0;
    double? dailyAvg;
    if (budgetCatId == null) {
      dailyAvg = (overview?.dailyAvailable as double?) ?? 0;
    } else {
      for (final c in overviewCats) {
        if ((c.statType as String?) == 'income') continue;
        final usage = (c as dynamic).usage;
        if ((c.categoryId as int) == budgetCatId) {
          if (overviewDays > 0) {
            dailyAvg = (usage.remaining as double) / overviewDays;
          }
          break;
        }
      }
    }
    return _frame(
      context,
      onTap: () =>
          _showDailyBudgetDialog(context, dailyBudget, budgetCatId, budgetCatName),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Flexible(
              child: Text(
                  '${now.month}.${now.day} ${budgetCatName == null ? '' : '$budgetCatName '}预算',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w600)),
            ),
            if (useIndependent)
              Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                          color: primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8)),
                      child: Text('独立日预算',
                          style: TextStyle(fontSize: 10, color: primary)))),
            const Spacer(),
            Icon(Icons.tune, size: 16, color: Theme.of(context).hintColor),
          ]),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text('支出',
                      style: TextStyle(
                          fontSize: 12, color: Theme.of(context).hintColor)),
                  Text('-${money(todayExpense)}',
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
            SizedBox(
              width: 100,
              height: 100,
              child: Stack(alignment: Alignment.center, children: [
                CustomPaint(
                    key: const ValueKey('budget-ring-paint'),
                    size: const Size(100, 100),
                    painter: BudgetRingPainter(rate: rate, color: ringColor)),
                // 大字号下环内三行文本会超出 100x100 圆环；用 FittedBox 等比
                // 缩小（不截断金额），避免 RenderFlex 溢出。
                Padding(
                  padding: const EdgeInsets.all(6),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('剩余',
                            style: TextStyle(
                                fontSize: 10,
                                color: Theme.of(context).hintColor)),
                        Text(money(remaining),
                            key: const ValueKey('budget-ring-remaining'),
                            style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: remaining < 0 ? ringColor : null)),
                        Text('预算 ${money(daily)}',
                            style: TextStyle(
                                fontSize: 9,
                                color: Theme.of(context).hintColor)),
                      ],
                    ),
                  ),
                ),
              ]),
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text('剩余日均',
                      style: TextStyle(
                          fontSize: 12, color: Theme.of(context).hintColor)),
                  Text(dailyAvg == null ? '—' : money(dailyAvg),
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ]),
        ],
      ),
    );
  }

  /// 点击预算环：设置/清除该账本的独立每日预算，并可选绑定统计分类。
  void _showDailyBudgetDialog(BuildContext context, double? current,
      int? currentCatId, String? currentCatName) {
    final ledgerId = ref.read(currentLedgerIdProvider);
    final symbol = getCurrencySymbol(ref.read(currentLedgerCurrencyProvider));
    final ctrl = TextEditingController(
        text: current != null && current > 0 ? current.toStringAsFixed(0) : '');
    final notifier = ref.read(dailyBudgetProvider(ledgerId).notifier);
    final catNotifier =
        ref.read(dailyBudgetCategoryProvider(ledgerId).notifier);
    int? selCatId = currentCatId;
    String? selCatName = currentCatName;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSt) => AlertDialog(
          title: const Text('设置每日预算'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('独立设置每天可用预算；可指定只统计某个分类（选一级分类会包含其子类）。留空表示按「月度总预算 ÷ 当月天数」自动计算。',
                  style: TextStyle(
                      fontSize: 12, color: Theme.of(context).hintColor)),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                    prefixText: symbol,
                    labelText: '每日预算',
                    border: const OutlineInputBorder()),
              ),
              const SizedBox(height: 14),
              Text('统计范围',
                  style: TextStyle(
                      fontSize: 12, color: Theme.of(context).hintColor)),
              const SizedBox(height: 6),
              InkWell(
                onTap: () async {
                  final picked = await showCategorySelector(
                    ctx,
                    type: 'expense',
                    includeParentCategories: true,
                    currentCategoryId: selCatId,
                    title: '日预算统计范围',
                  );
                  if (picked != null) {
                    setSt(() {
                      selCatId = picked.id;
                      selCatName = picked.name;
                    });
                  }
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                      border: Border.all(color: Theme.of(context).dividerColor),
                      borderRadius: BorderRadius.circular(8)),
                  child: Row(children: [
                    Expanded(
                      child: Text(
                          selCatId == null ? '全部支出' : (selCatName ?? '已选分类'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 14)),
                    ),
                    if (selCatId != null)
                      GestureDetector(
                        onTap: () => setSt(() {
                          selCatId = null;
                          selCatName = null;
                        }),
                        child: Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Icon(Icons.close,
                              size: 16, color: Theme.of(context).hintColor),
                        ),
                      ),
                    Icon(Icons.chevron_right,
                        size: 18, color: Theme.of(context).hintColor),
                  ]),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            if (current != null)
              TextButton(
                  onPressed: () async {
                    await notifier.set(null);
                    await catNotifier.set(null);
                    if (ctx.mounted) Navigator.pop(ctx);
                  },
                  child: const Text('清除')),
            FilledButton(
                onPressed: () async {
                  await notifier.set(double.tryParse(ctrl.text.trim()));
                  await catNotifier.set(selCatId);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                child: const Text('保存')),
          ],
        ),
      ),
    );
  }

  // ---------------- 卡2：今日交易 ----------------
  Widget _todayCard(BuildContext context, DateTime now, List<dynamic> txs,
      double expense, double income, String Function(double) money) {
    final net = income - expense;
    final items = txs.take(3).toList();
    return _frame(
      context,
      onTap: () => Navigator.push(
          context, MaterialPageRoute(builder: (_) => const CalendarPage())),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Text('今日交易',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            const Spacer(),
            Text('${net >= 0 ? '+' : '-'}${money(net.abs())}',
                style: TextStyle(
                    fontSize: 13,
                    color: net >= 0
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.error)),
          ]),
          const SizedBox(height: 8),
          if (items.isEmpty)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text('今天还没有记账',
                    style: TextStyle(
                        fontSize: 13, color: Theme.of(context).hintColor)))
          else
            ...items.map((r) {
              final t = r.t;
              final isIncome = t.type == 'income';
              final name = (r.category?.name as String?) ?? '未分类';
              final note = (t.note as String?) ?? '';
              final time =
                  '${t.happenedAt.hour.toString().padLeft(2, '0')}:${t.happenedAt.minute.toString().padLeft(2, '0')}';
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(children: [
                  Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isIncome
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.error),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13)),
                        Text('$time${note.isEmpty ? '' : ' · $note'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11,
                                color: Theme.of(context).hintColor)),
                      ],
                    ),
                  ),
                  Text('${isIncome ? '+' : '-'}${money(t.amount as double)}',
                      style: TextStyle(
                          fontSize: 13,
                          color: isIncome
                              ? Theme.of(context).colorScheme.primary
                              : null)),
                ]),
              );
            }),
        ],
      ),
    );
  }

  // ---------------- 卡3：预算追踪（多预算 + 自定义） ----------------
  Widget _trackCard(
      BuildContext context,
      DateTime now,
      List<dynamic> txs,
      dynamic overview,
      double? dailyBudget,
      int? budgetCatId,
      String? budgetCatName,
      String Function(double) money, {
      required List<Category> categories,
      required BudgetTrackConfig trackConfig,
      required List<BudgetTrackTxRow> monthTx,
  }) {
    final primary = Theme.of(context).colorScheme.primary;
    final error = Theme.of(context).colorScheme.error;
    final useIndependent = dailyBudget != null && dailyBudget > 0;
    final rows = <_TrackRowData>[];

    // 1) 独立每日预算（按今日分类支出，口径与旧版一致：个人支出净额）。
    if (useIndependent && trackConfig.showDaily) {
      double used = 0;
      for (final r in txs) {
        final t = r.t;
        if (t.type != 'expense') continue;
        final cat = r.category as Category?;
        if (budgetCatId == null ||
            t.categoryId == budgetCatId ||
            cat?.parentId == budgetCatId) {
          used += personalExpenseAmount(t);
        }
      }
      rows.add(_TrackRowData(
        key: 'daily',
        title:
            '${now.month}.${now.day} - ${budgetCatName == null ? '' : '$budgetCatName '}每日预算',
        used: used,
        budget: dailyBudget,
      ));
    }

    // 2) 已有分类预算：只显示支出预算；按预算真实周期（月度）的已用/预算展示。
    final cats = ((overview?.categoryBudgets as List?) ?? const [])
        .where((c) => (c.statType as String?) != 'income')
        .toList();
    for (final c in cats) {
      final usage = (c as dynamic).usage;
      final budget = (usage.budget as num?)?.toDouble() ?? 0.0;
      if (budget <= 0) continue;
      final budgetId = (c as dynamic).budgetId as int?;
      if (budgetId != null &&
          trackConfig.hiddenCategoryBudgetIds.contains(budgetId)) {
        continue;
      }
      final customName = ((usage.name as String?) ?? '').trim();
      final catName = ((c as dynamic).categoryName as String? ?? '').trim();
      final titleName = customName.isNotEmpty
          ? customName
          : '${catName.isEmpty ? '' : '$catName '}月度预算';
      rows.add(_TrackRowData(
        key: 'cat-${budgetId ?? catName}',
        title: '${now.month}.${now.day} - $titleName',
        used: (usage.used as num?)?.toDouble() ?? 0.0,
        budget: budget,
      ));
    }

    // 3) 自定义预算：daily 用今日流水；monthly 用本月流水；可选关联分类（含子类）。
    for (final item in trackConfig.customBudgets) {
      final source = item.isMonthly ? monthTx : txs;
      double used = 0;
      for (final r in source) {
        final t = r.t;
        if (t.type != 'expense') continue;
        final cat = r.category as Category?;
        final id = item.categoryId;
        if (id == null || t.categoryId == id || cat?.parentId == id) {
          used += personalExpenseAmount(t);
        }
      }
      rows.add(_TrackRowData(
        key: 'custom-${item.id}',
        title:
            '${now.month}.${now.day} - ${item.name} ${item.isMonthly ? '月度预算' : '每日预算'}',
        used: used,
        budget: item.amount,
      ));
    }

    final hasAnyAvailable = useIndependent ||
        cats.any((c) => (((c as dynamic).usage.budget as num?) ?? 0) > 0) ||
        trackConfig.customBudgets.isNotEmpty;

    if (rows.isEmpty) {
      final hint = hasAnyAvailable
          ? '还没有追踪的预算，点这里去预算页或右上角管理添加'
          : (budgetCatName == null
              ? '还没有分类预算，点这里去设置'
              : '「$budgetCatName」还没有月度预算，点这里去设置\n（也可以点上方预算卡，直接设独立日预算）');
      return _frame(
        context,
        onTap: () => _openBudgetPage(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _trackHeader(context),
            const SizedBox(height: 8),
            Text(hint,
                style: TextStyle(
                    fontSize: 12, color: Theme.of(context).hintColor)),
          ],
        ),
      );
    }

    return _frame(
      context,
      onTap: () => _openBudgetPage(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _trackHeader(context),
          const SizedBox(height: 10),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const SizedBox(height: 14),
            _trackRow(context, rows[i], money, primary, error),
          ],
        ],
      ),
    );
  }

  Widget _trackHeader(BuildContext context) {
    return Row(children: [
      const Text('预算追踪',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
      const Spacer(),
      IconButton(
        key: const ValueKey('budget-track-manage'),
        tooltip: '自定义追踪',
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
        visualDensity: VisualDensity.compact,
        icon: Icon(Icons.tune, size: 16, color: Theme.of(context).hintColor),
        onPressed: () => _openTrackSettings(context),
      ),
    ]);
  }

  Widget _trackRow(BuildContext context, _TrackRowData row,
      String Function(double) money, Color primary, Color error) {
    final left = row.remaining;
    final color = left >= 0 ? primary : error;
    final rawRate = row.budget > 0 ? row.used / row.budget : 0.0;
    final progress = rawRate.clamp(0.0, 1.0);
    return Column(
      key: ValueKey('budget-track-row-${row.key}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Expanded(
            child: Text(row.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13)),
          ),
          Text('${money(left.abs())} ${left >= 0 ? '剩余' : '超支'}',
              style: TextStyle(fontSize: 13, color: color)),
        ]),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
              value: progress,
              minHeight: 8,
              backgroundColor:
                  Theme.of(context).dividerColor.withValues(alpha: 0.3),
              valueColor: AlwaysStoppedAnimation<Color>(color)),
        ),
        const SizedBox(height: 8),
        Text('${money(row.used)} / ${money(row.budget)}　${(rawRate * 100).round()}%',
            style:
                TextStyle(fontSize: 11, color: Theme.of(context).hintColor)),
      ],
    );
  }

  void _openBudgetPage(BuildContext context) {
    Navigator.push(
        context, MaterialPageRoute(builder: (_) => const BudgetPage()));
  }

  void _openTrackSettings(BuildContext context) {
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => const BudgetTrackSettingsPage()));
  }

  Widget _frame(BuildContext context,
      {required Widget child, VoidCallback? onTap}) {
    final card = BeeCardFrame(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14), child: child);
    if (onTap == null) return card;
    return GestureDetector(onTap: onTap, child: card);
  }

  static String _key(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

class _TrackRowData {
  const _TrackRowData({
    required this.key,
    required this.title,
    required this.used,
    required this.budget,
  });

  final String key;
  final String title;
  final double used;
  final double budget;

  double get remaining => budget - used;
}

class BudgetRingPainter extends CustomPainter {
  BudgetRingPainter({required this.rate, required this.color});
  final double rate;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 9.0;
    final rect = Rect.fromLTWH(
        stroke / 2, stroke / 2, size.width - stroke, size.height - stroke);
    canvas.drawArc(
        rect,
        0,
        math.pi * 2,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..color = color.withValues(alpha: 0.15));
    if (rate > 0) {
      canvas.drawArc(
          rect,
          -math.pi / 2,
          math.pi * 2 * rate.clamp(0.0, 1.0),
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = stroke
            ..strokeCap = StrokeCap.round
            ..color = color);
    }
  }

  @override
  bool shouldRepaint(covariant BudgetRingPainter oldDelegate) =>
      oldDelegate.rate != rate || oldDelegate.color != color;
}
