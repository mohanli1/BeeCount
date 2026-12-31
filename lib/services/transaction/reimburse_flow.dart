import 'package:drift/drift.dart' as d;
import 'package:shared_preferences/shared_preferences.dart';

import '../../cloud/sync/local_settings_sync.dart';
import '../../data/db.dart';
import '../../data/repositories/local/local_repository.dart';
import '../../utils/reimbursement_amounts.dart';
import 'relation_service.dart';

/// v46 报销统一模型（方案 A）：以「报销单」为唯一数据模型。
///
/// - 记账页勾选「报销中」→ 自动建一张未结清的报销单并绑定该支出；
/// - 勾选「已报销」→ 建单 + 登记收款 + 自动结清（差额生成补贴/坏账流水）；
/// - 旧版单笔报销字段（transactions.reimbursement_status / reimbursed_amount）
///   仅保留列做历史兼容与云同步，不再由新流程写入；首次启动时由
///   [migrateLegacy] 无损迁移成报销单。
class ReimburseFlow {
  const ReimburseFlow._();

  // ==================== 记账页快捷入口 → 报销单 ====================

  /// 把记账页的报销选择落到报销单模型。幂等，可在保存后重复调用。
  static Future<void> applyFromEditor(
    LocalRepository repo, {
    required int txId,
    required int status,
    double? received,
    int? accountId,
    DateTime? date,
  }) async {
    final tx = await repo.getTransactionById(txId);
    if (tx == null || tx.type != 'expense') return;

    final currentSlip = tx.slipId == null
        ? null
        : await SlipService.get(repo, tx.slipId!);

    // 已结清的报销单不能改报销状态（当前没有撤销结清功能），避免破坏已生成的差额流水。
    if (currentSlip != null && currentSlip.status == SlipStatus.settled) {
      if (status != ReimbursementStatus.done) {
        throw StateError('该支出所属报销单已结清，不能修改报销状态；如需调整请先删除该报销单');
      }
      return;
    }

    if (status == ReimbursementStatus.none) {
      if (currentSlip != null) {
        await SlipService.unbindExpense(repo, currentSlip.id, txId);
        final sum = await SlipService.summary(repo, currentSlip.id);
        if (sum.expenses.isEmpty && sum.receipts.isEmpty) {
          await SlipService.delete(repo, currentSlip.id);
        }
      }
      return;
    }

    var slipId = currentSlip?.id;
    if (slipId == null) {
      slipId = await SlipService.create(repo, tx.ledgerId, slipNameFor(tx));
      await SlipService.bindExpense(repo, slipId, txId);
    }
    if (status == ReimbursementStatus.pending) return;

    // status == done：登记收款 + 结清。
    final sum = await SlipService.summary(repo, slipId);
    // 未启用账户功能时允许账户为空（与记账页一致，流水不挂账户也能结算）。
    final acc = accountId ??
        (sum.receipts.isNotEmpty ? sum.receipts.first.accountId : null) ??
        tx.accountId;
    // H-3：未手填到账金额时，默认收款额按「收款账户币种」取——账户与支出同币种
    // 取原币金额；否则（含无账户 → 本位币）取本位币折算值，避免外币支出默认收款记错币种。
    final base = tx.amount.abs();
    final baseNative = (tx.nativeAmount ?? tx.amount).abs();
    var defaultAmount = baseNative;
    if (acc != null) {
      final accRow = await repo.getAccount(acc);
      final accCcy = (accRow != null && accRow.currency.isNotEmpty)
          ? accRow.currency.toUpperCase()
          : null;
      final ledger = await repo.getLedgerById(tx.ledgerId);
      final baseCcy = (ledger != null && ledger.currency.isNotEmpty)
          ? ledger.currency.toUpperCase()
          : 'CNY';
      final txCcy = (tx.currencyCode != null && tx.currencyCode!.isNotEmpty)
          ? tx.currencyCode!.toUpperCase()
          : baseCcy;
      if (accCcy == null || accCcy == txCcy) defaultAmount = base;
    }
    final amount = (received != null && received.isFinite && received > 0)
        ? received
        : defaultAmount;
    final when = date ?? DateTime.now();
    if (sum.receipts.isEmpty) {
      await SlipService.addReceipt(
        repo,
        slipId,
        amount: amount,
        accountId: acc,
        date: when,
        note: '报销收款',
      );
    }
    // settle 内部会把多收部分从收款流水拆成「报销补贴」进同一收款账户；
    // 少收的「报销坏账」不挂账户（没有真实资金流出）。
    await SlipService.settle(repo, slipId, date: when);
  }

  static String slipNameFor(Transaction tx) {
    final note = tx.note?.trim() ?? '';
    if (note.isNotEmpty) {
      return note.length > 24 ? '${note.substring(0, 24)}…' : note;
    }
    final d0 = tx.happenedAt;
    return '报销 ${d0.month.toString().padLeft(2, '0')}-${d0.day.toString().padLeft(2, '0')}';
  }

  // ==================== 旧数据迁移 ====================

  /// 把所有仍带旧单笔报销字段的支出迁成报销单，返回成功迁移的笔数。
  ///
  /// 幂等：只处理 `reimbursement_status != 0 且 slip_id IS NULL` 的支出；
  /// 单笔失败（如账户已不可用）会回滚并保留旧字段，下次启动重试，不阻断其它笔。
  static Future<int> migrateLegacy(LocalRepository repo,
      {bool forceRebalance = false}) async {
    // v0.9.26 自愈：v0.9.20~v0.9.25 的已结清单据口径不统一——
    // · v0.9.20~v0.9.24：报销收款记全额 + 补贴又挂收款账户（账户重复加钱）；
    // · v0.9.25：补贴摘成无账户（账户对了但补贴显示「无账户」）。
    // 统一改造成：收款只留支出本金，多收部分拆成「报销补贴」挂到收款账户。
    // 只在升级后首次启动跑一次（H-5/M-10），不再每次启动扫全表。
    await _rebalanceSettledSlips(repo, force: forceRebalance);
    final rows = await repo.db.customSelect(
      "SELECT id FROM transactions "
      "WHERE type = 'expense' "
      "  AND COALESCE(reimbursement_status, 0) <> 0 "
      "  AND slip_id IS NULL "
      "ORDER BY id",
    ).get();
    if (rows.isEmpty) return 0;
    var count = 0;
    for (final row in rows) {
      final id = (row.data['id'] as num).toInt();
      try {
        await _migrateOne(repo, id);
        count++;
      } catch (_) {
        // 保留旧数据等待下次重试，不中断迁移。
      }
    }
    return count;
  }

  /// 把历史已结清单据的差额流水改造成 v0.9.26 口径（一次性，H-5）：
  /// - 「报销坏账」支出：没有真实资金流出 → 摘掉账户（不扣余额）；
  /// - 「报销补贴」收入：把仍留在报销收款里的多收部分回抽出来，补贴挂到收款账户。
  ///
  /// 仅当「多收金额」与补贴金额吻合（|over − subsidy| ≤ 0.005）才回抽，
  /// 避免已结清单据被改动后误抽收款；跑完用 SharedPreferences 打版本标记，
  /// 之后启动不再扫全表（[force] 供旧快照导入等显式路径强制跑一次）。
  static const String _rebalancedV2Key = 'reimburse_rebalanced_v2';

  static Future<void> _rebalanceSettledSlips(LocalRepository repo,
      {bool force = false}) async {
    final prefs = await SharedPreferences.getInstance();
    if (!force && prefs.getBool(_rebalancedV2Key) == true) return;
    final db = repo.db;
    final settles = await (db.select(db.transactions)
          ..where((t) => t.relationKind.equals(TxRelationKind.slipSettle)))
        .get();
    var failed = false;
    for (final s in settles) {
      try {
        if (s.type == 'expense') {
          if (s.accountId != null) await SlipService.setTxAccount(repo, s, null);
          continue;
        }
        final slipId = s.slipId;
        if (slipId == null) continue;
        final sum = await SlipService.summary(repo, slipId);
        final over = sum.receiptTotal - sum.expenseTotal;
        final subsidy = (s.nativeAmount ?? s.amount).abs();
        if (over > 0.005 && (over - subsidy).abs() <= 0.005) {
          final accountId =
              await SlipService.clawBackExcess(repo, sum.receipts, over);
          if (accountId != null) await SlipService.setTxAccount(repo, s, accountId);
        }
      } catch (_) {
        // 单张单据修复失败不阻断本次启动；任一失败都不打完成标记，下次启动重试。
        failed = true;
      }
    }
    if (!failed) await prefs.setBool(_rebalancedV2Key, true);
  }

  static Future<void> _migrateOne(LocalRepository repo, int txId) async {
    final db = repo.db;
    final tx = await repo.getTransactionById(txId);
    if (tx == null || tx.type != 'expense') return;
    final status = tx.reimbursementStatus ?? 0;
    if (status == 0 || tx.slipId != null) return;

    await db.transaction(() async {
      final slipId = await SlipService.create(repo, tx.ledgerId, slipNameFor(tx));
      await SlipService.bindExpense(repo, slipId, txId);

      // 报销中：未结清的单据即可。
      if (status == ReimbursementStatus.pending) return;

      // 已报销：把旧的报销到账收入收编为报销单收款（或补一笔收款），再结清。
      final linked = await repo.getReimbursementIncomeForExpense(txId);
      if (linked != null && linked.type == 'income') {
        await (db.update(db.transactions)..where((t) => t.id.equals(linked.id)))
            .write(TransactionsCompanion(
          slipId: d.Value<int?>(slipId),
          relationKind: const d.Value<String?>(TxRelationKind.slipReceipt),
          excludeFromStats: const d.Value(true),
          excludeFromBudget: const d.Value(true),
          reimbursementOfTxId: const d.Value<int?>(null),
        ));
        final fresh = await repo.getTransactionById(linked.id);
        if (fresh != null) await markTxRelationChanged(db, fresh);
      } else {
        final reimbursed = tx.reimbursedAmount ?? 0;
        if (reimbursed > 0.005) {
          final acc = tx.accountId;
          await SlipService.addReceipt(
            repo,
            slipId,
            amount: reimbursed,
            accountId: acc,
            date: tx.happenedAt,
            note: '报销收款（迁移）',
          );
        }
        // reimbursed <= 0 且无关联收入：旧口径把该笔全额计为个人支出，
        // 不补收款、直接结清 → 差额= -支出 生成「报销坏账」支出，口径一致。
      }

      // 差额日期沿用原支出日期，保持历史月份统计口径不变。
      await SlipService.settle(repo, slipId, date: tx.happenedAt);
    });
  }
}
