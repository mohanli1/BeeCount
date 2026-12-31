import 'package:drift/drift.dart' as d;
import 'package:uuid/uuid.dart';

import '../../cloud/sync/local_settings_sync.dart';
import '../../data/db.dart';
import '../../data/repositories/base_repository.dart';
import '../../data/repositories/local/local_repository.dart';
import '../../utils/account_type_utils.dart';

/// 关联流水类型（transactions.relation_kind）。
class TxRelationKind {
  const TxRelationKind._();

  /// 拆分出来的子流水（parentTxId 指向原交易）。
  static const String split = 'split';

  /// 手续费子流水（parentTxId 指向原交易）。
  static const String fee = 'fee';

  /// 退款子流水（parentTxId 指向原交易，兼容旧 refund_of_tx_id）。
  static const String refund = 'refund';

  /// 报销单收款（slipId 指向报销单）。
  static const String slipReceipt = 'slip_receipt';

  /// 报销单结清差额（slipId 指向报销单，type 取决于多收/少收）。
  static const String slipSettle = 'slip_settle';
}

/// 报销单状态。
class SlipStatus {
  const SlipStatus._();
  static const int open = 0;
  static const int settled = 1;
}

const _uuid = Uuid();

/// 校验「报销到账 / 收款 / 差额」目标账户必须是真实资金账户：
/// 不能是借贷往来虚拟账户（应收/应付）、估值账户或隐藏账户。
Future<void> _assertFundsAccount(LocalRepository repo, int accountId) async {
  final acc = await repo.getAccount(accountId);
  if (acc == null) throw StateError('账户不存在');
  if (acc.hidden ||
      !isTradableType(acc.type) ||
      acc.type == 'receivable' ||
      acc.type == 'payable') {
    throw StateError('该账户不能作为报销到账账户（借出/借入往来账户与隐藏账户不可选）');
  }
}

/// 自动创建/复用系统分类（与 ReimbursementService._ensureCategory 同思路）。
Future<int> _ensureCategory(
  BaseRepository repo, {
  required String name,
  required String kind,
  required String icon,
}) async {
  final categories = await repo.getUsableCategories(kind);
  for (final c in categories) {
    if (c.id > 0 && c.name == name) return c.id;
  }
  return repo.upsertCategory(name: name, kind: kind, icon: icon);
}

/// 写回交易表的关联/优惠列，并登记云端变更（transaction 本体 + 关系 sidecar）。
Future<void> _writeTxRelation(
  LocalRepository repo,
  int txId, {
  d.Value<int?> projectId = const d.Value.absent(),
  d.Value<int?> slipId = const d.Value.absent(),
  d.Value<int?> parentTxId = const d.Value.absent(),
  d.Value<String?> relationKind = const d.Value.absent(),
  d.Value<double?> discountAmount = const d.Value.absent(),
  d.Value<bool> excludeFromStats = const d.Value.absent(),
  d.Value<bool> excludeFromBudget = const d.Value.absent(),
}) async {
  final db = repo.db;
  await (db.update(db.transactions)..where((t) => t.id.equals(txId))).write(
    TransactionsCompanion(
      projectId: projectId,
      slipId: slipId,
      parentTxId: parentTxId,
      relationKind: relationKind,
      discountAmount: discountAmount,
      excludeFromStats: excludeFromStats,
      excludeFromBudget: excludeFromBudget,
    ),
  );
  final tx = await (db.select(db.transactions)..where((t) => t.id.equals(txId)))
      .getSingleOrNull();
  if (tx == null) return;
  final tracker = repo.changeTracker;
  if (tracker != null && tx.syncId != null && tx.syncId!.isNotEmpty) {
    await tracker.recordLedgerChange(
      entityType: 'transaction',
      entityId: txId,
      entitySyncId: tx.syncId!,
      ledgerId: tx.ledgerId,
      action: 'update',
    );
  }
  await markTxRelationChanged(db, tx);
}

// ============================================================================
// 项目（薄荷「项目」）
// ============================================================================

class ProjectService {
  const ProjectService._();

  static Future<List<Project>> list(LocalRepository repo, int ledgerId) async {
    final db = repo.db;
    return (db.select(db.projects)
          ..where((p) => p.ledgerId.equals(ledgerId))
          ..orderBy([
            (p) => d.OrderingTerm(expression: p.sortOrder),
            (p) => d.OrderingTerm(expression: p.id),
          ]))
        .get();
  }

  static Stream<List<Project>> watch(LocalRepository repo, int ledgerId) {
    final db = repo.db;
    return (db.select(db.projects)
          ..where((p) => p.ledgerId.equals(ledgerId))
          ..orderBy([
            (p) => d.OrderingTerm(expression: p.sortOrder),
            (p) => d.OrderingTerm(expression: p.id),
          ]))
        .watch();
  }

  static Future<int> create(LocalRepository repo, int ledgerId, String name,
      {int? color, String? icon}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw StateError('项目名称不能为空');
    final db = repo.db;
    final existing = await list(repo, ledgerId);
    var candidate = trimmed;
    var i = 2;
    while (existing.any((p) => p.name == candidate)) {
      candidate = '$trimmed ($i)';
      i++;
    }
    final id = await db.into(db.projects).insert(
          ProjectsCompanion.insert(
            ledgerId: ledgerId,
            name: candidate,
            color: d.Value(color),
            icon: d.Value(icon),
            syncId: d.Value(_uuid.v4()),
          ),
        );
    await markProjectChanged(db, id);
    return id;
  }

  static Future<void> rename(
      LocalRepository repo, int projectId, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw StateError('项目名称不能为空');
    final db = repo.db;
    await (db.update(db.projects)..where((p) => p.id.equals(projectId))).write(
      ProjectsCompanion(name: d.Value(trimmed), updatedAt: d.Value(DateTime.now())),
    );
    await markProjectChanged(db, projectId);
  }

  /// 删除项目：项目下的流水保留，只清空 projectId（与薄荷「删除项目」不同：
  /// 我们不连带删流水，避免误删账目）。
  static Future<void> delete(LocalRepository repo, int projectId) async {
    final db = repo.db;
    final row = await (db.select(db.projects)
          ..where((p) => p.id.equals(projectId)))
        .getSingleOrNull();
    if (row == null) return;
    final txs = await (db.select(db.transactions)
          ..where((t) => t.projectId.equals(projectId)))
        .get();
    await (db.update(db.transactions)..where((t) => t.projectId.equals(projectId)))
        .write(const TransactionsCompanion(projectId: d.Value<int?>(null)));
    for (final tx in txs) {
      final fresh = await (db.select(db.transactions)
            ..where((t) => t.id.equals(tx.id)))
          .getSingleOrNull();
      if (fresh != null) await markTxRelationChanged(db, fresh);
    }
    await (db.delete(db.projects)..where((p) => p.id.equals(projectId))).go();
    await markProjectDeleted(db, projectId, row.syncId ?? '', row.ledgerId);
  }

  static Future<void> setForTransaction(
      LocalRepository repo, int txId, int? projectId) async {
    await _writeTxRelation(repo, txId,
        projectId: d.Value<int?>(projectId));
  }
}

// ============================================================================
// 报销单（薄荷「报销单」：多笔归集 + 分次收款 + 结清差额）
// ============================================================================

class SlipSummary {
  const SlipSummary({
    required this.expenses,
    required this.receipts,
    required this.settles,
  });

  final List<Transaction> expenses;
  final List<Transaction> receipts;
  final List<Transaction> settles;

  /// H-3：统一按账本本位币口径汇总——外币流水取 nativeAmount，
  /// 同币种（或无折算值）退回原币 amount，避免把不同币种的原币金额直接相加减。
  static double _base(Transaction t) => (t.nativeAmount ?? t.amount).abs();

  double get expenseTotal => expenses.fold(0.0, (s, t) => s + _base(t));

  double get receiptTotal => receipts.fold(0.0, (s, t) => s + _base(t));

  /// 正数 = 多收（结清时生成报销补贴收入），负数 = 少收（生成报销坏账支出）。
  double get diff => receiptTotal - expenseTotal;
}

class SlipService {
  const SlipService._();

  static Future<List<ReimbursementSlip>> list(
      LocalRepository repo, int ledgerId) async {
    final db = repo.db;
    return (db.select(db.reimbursementSlips)
          ..where((s) => s.ledgerId.equals(ledgerId))
          ..orderBy([
            (s) => d.OrderingTerm(
                expression: s.createdAt, mode: d.OrderingMode.desc),
            (s) => d.OrderingTerm(expression: s.id, mode: d.OrderingMode.desc),
          ]))
        .get();
  }

  static Future<ReimbursementSlip?> get(LocalRepository repo, int slipId) {
    final db = repo.db;
    return (db.select(db.reimbursementSlips)
          ..where((s) => s.id.equals(slipId)))
        .getSingleOrNull();
  }

  static Future<SlipSummary> summary(LocalRepository repo, int slipId) async {
    final db = repo.db;
    final rows = await (db.select(db.transactions)
          ..where((t) => t.slipId.equals(slipId))
          ..orderBy([
            (t) =>
                d.OrderingTerm(expression: t.happenedAt, mode: d.OrderingMode.desc),
            (t) => d.OrderingTerm(expression: t.id, mode: d.OrderingMode.desc),
          ]))
        .get();
    final expenses = <Transaction>[];
    final receipts = <Transaction>[];
    final settles = <Transaction>[];
    for (final t in rows) {
      final kind = t.relationKind;
      if (kind == TxRelationKind.slipReceipt) {
        receipts.add(t);
      } else if (kind == TxRelationKind.slipSettle) {
        settles.add(t);
      } else if (t.type == 'expense') {
        expenses.add(t);
      } else {
        receipts.add(t);
      }
    }
    return SlipSummary(expenses: expenses, receipts: receipts, settles: settles);
  }

  static Future<int> create(LocalRepository repo, int ledgerId, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw StateError('报销单名称不能为空');
    final db = repo.db;
    final existing = await list(repo, ledgerId);
    var candidate = trimmed;
    var i = 2;
    while (existing.any((s) => s.name == candidate)) {
      candidate = '$trimmed ($i)';
      i++;
    }
    final id = await db.into(db.reimbursementSlips).insert(
          ReimbursementSlipsCompanion.insert(
            ledgerId: ledgerId,
            name: candidate,
            syncId: d.Value(_uuid.v4()),
          ),
        );
    await markSlipChanged(db, id);
    return id;
  }

  static Future<void> rename(
      LocalRepository repo, int slipId, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw StateError('报销单名称不能为空');
    final db = repo.db;
    await (db.update(db.reimbursementSlips)..where((s) => s.id.equals(slipId)))
        .write(ReimbursementSlipsCompanion(
      name: d.Value(trimmed),
      updatedAt: d.Value(DateTime.now()),
    ));
    await markSlipChanged(db, slipId);
  }

  /// 删除报销单：解绑支出、删除收款/结清流水，再删单据。
  static Future<void> delete(LocalRepository repo, int slipId) async {
    final db = repo.db;
    final slip = await get(repo, slipId);
    if (slip == null) return;
    final rows = await (db.select(db.transactions)
          ..where((t) => t.slipId.equals(slipId)))
        .get();
    for (final t in rows) {
      if (t.relationKind == TxRelationKind.slipReceipt ||
          t.relationKind == TxRelationKind.slipSettle) {
        await repo.deleteTransaction(t.id, allowSlipLinked: true);
      } else {
        // 解绑支出与 unbindExpense 同口径：恢复计入收支/预算，避免删单后
        // 残留 excludeFromStats/excludeFromBudget=true 变成“隐形支出”。
        await _writeTxRelation(repo, t.id,
            slipId: const d.Value<int?>(null),
            relationKind: const d.Value<String?>(null),
            excludeFromStats: const d.Value(false),
            excludeFromBudget: const d.Value(false));
      }
    }
    await (db.delete(db.reimbursementSlips)..where((s) => s.id.equals(slipId)))
        .go();
    await markSlipDeleted(db, slipId, slip.syncId ?? '', slip.ledgerId);
  }

  /// 把支出绑进报销单：标记 excludeFromStats/Budget（结清差额才是真正的个人成本），
  /// 与单笔报销（reimbursementStatus/reimbursedAmount）互斥——绑定即清零旧报销字段。
  static Future<void> bindExpense(
      LocalRepository repo, int slipId, int txId) async {
    final db = repo.db;
    final slip = await get(repo, slipId);
    if (slip == null) throw StateError('报销单不存在');
    if (slip.status == SlipStatus.settled) throw StateError('报销单已结清，不能再修改');
    final tx = await (db.select(db.transactions)..where((t) => t.id.equals(txId)))
        .getSingleOrNull();
    if (tx == null || tx.type != 'expense') throw StateError('只有支出可以加入报销单');
    if (tx.slipId != null && tx.slipId != slipId) {
      throw StateError('该支出已在其他报销单中');
    }
    await (db.update(db.transactions)..where((t) => t.id.equals(txId))).write(
      TransactionsCompanion(
        slipId: d.Value<int?>(slipId),
        excludeFromStats: const d.Value(true),
        excludeFromBudget: const d.Value(true),
        reimbursementStatus: const d.Value<int?>(0),
        reimbursedAmount: const d.Value<double?>(0),
      ),
    );
    await _writeTxRelation(repo, txId,
        slipId: d.Value<int?>(slipId), relationKind: const d.Value<String?>(null));
  }

  static Future<void> unbindExpense(
      LocalRepository repo, int slipId, int txId) async {
    final db = repo.db;
    final slip = await get(repo, slipId);
    if (slip == null) return;
    if (slip.status == SlipStatus.settled) throw StateError('报销单已结清，不能再修改');
    await (db.update(db.transactions)..where((t) => t.id.equals(txId))).write(
      TransactionsCompanion(
        excludeFromStats: const d.Value(false),
        excludeFromBudget: const d.Value(false),
      ),
    );
    await _writeTxRelation(repo, txId,
        slipId: const d.Value<int?>(null),
        relationKind: const d.Value<String?>(null));
  }

  /// 添加一笔收款（报销到账）：收入流水进所选账户，不进收支统计。
  static Future<int> addReceipt(
    LocalRepository repo,
    int slipId, {
    required double amount,
    int? accountId,
    required DateTime date,
    String? note,
  }) async {
    final slip = await get(repo, slipId);
    if (slip == null) throw StateError('报销单不存在');
    if (slip.status == SlipStatus.settled) throw StateError('报销单已结清，不能再修改');
    if (amount <= 0) throw StateError('收款金额必须大于 0');
    // v46：未启用账户功能时允许不选账户（accountId = null）。
    if (accountId != null) await _assertFundsAccount(repo, accountId);
    final categoryId = await _ensureCategory(repo,
        name: '报销收款', kind: 'income', icon: 'receipt_long');
    final id = await repo.addTransaction(
      ledgerId: slip.ledgerId,
      type: 'income',
      amount: amount,
      categoryId: categoryId,
      accountId: accountId,
      happenedAt: date,
      note: (note == null || note.trim().isEmpty) ? '报销收款' : note.trim(),
      excludeFromStats: true,
      excludeFromBudget: true,
    );
    await _writeTxRelation(repo, id,
        slipId: d.Value<int?>(slipId),
        relationKind: const d.Value<String?>(TxRelationKind.slipReceipt));
    return id;
  }

  static Future<void> deleteReceipt(LocalRepository repo, int txId) async {
    final db = repo.db;
    final tx = await (db.select(db.transactions)..where((t) => t.id.equals(txId)))
        .getSingleOrNull();
    if (tx == null) return;
    if (tx.slipId != null) {
      final slip = await get(repo, tx.slipId!);
      if (slip != null && slip.status == SlipStatus.settled) {
        throw StateError('报销单已结清，不能再修改');
      }
    }
    await repo.deleteTransaction(txId, allowSlipLinked: true);
  }

  /// v0.9.26：把收款流水里的多收部分「回抽」出来（按时间倒序从最新一笔扣，
  /// 被整笔抵扣的直接删除，否则改小金额）。返回被抵扣到的收款账户，
  /// 供「报销补贴」入账使用。回抽后收款合计 = 支出合计（本金）。
  ///
  /// H-3：[excess] 以账本本位币计；对每笔收款按其隐含汇率（native/amount）
  /// 折算回该笔原币后再扣减。
  static Future<int?> clawBackExcess(
      LocalRepository repo, List<Transaction> receiptsDesc, double excess) async {
    int? accountId;
    var left = excess;
    for (final r in receiptsDesc) {
      if (left <= 0.005) break;
      final amt = r.amount.abs();
      final native = (r.nativeAmount ?? r.amount).abs();
      final rate = (r.nativeAmount != null && amt > 0) ? native / amt : 1.0;
      final takeNative = left >= native - 0.005 ? native : left;
      final restNative = native - takeNative;
      accountId ??= r.accountId;
      if (restNative <= 0.005) {
        await repo.deleteTransaction(r.id,
            allowReimbursementLinked: true, allowSlipLinked: true);
      } else {
        final newAmount = rate > 0 ? restNative / rate : restNative;
        await _adjustTxAmount(repo, r, newAmount);
      }
      left -= takeNative;
    }
    return accountId;
  }

  /// 只改金额（含折算原币金额按比例缩放），并登记云同步增量编辑。
  static Future<void> _adjustTxAmount(
      LocalRepository repo, Transaction tx, double newAmount) async {
    final db = repo.db;
    final oldNative = tx.nativeAmount;
    final newNative =
        (oldNative != null && tx.amount != 0) ? oldNative / tx.amount * newAmount : null;
    await (db.update(db.transactions)..where((t) => t.id.equals(tx.id)))
        .write(TransactionsCompanion(
      amount: d.Value(newAmount),
      nativeAmount:
          newNative == null ? const d.Value.absent() : d.Value<double?>(newNative),
    ));
    final after = await repo.getTransactionById(tx.id);
    final tracker = repo.changeTracker;
    if (after != null && tracker != null) {
      await tracker.recordTransactionEdit(tx, after);
    }
  }

  /// 改挂账户（迁移历史数据用），并登记云同步增量编辑。
  static Future<void> setTxAccount(
      LocalRepository repo, Transaction tx, int? accountId) async {
    if (tx.accountId == accountId) return;
    final db = repo.db;
    await (db.update(db.transactions)..where((t) => t.id.equals(tx.id)))
        .write(TransactionsCompanion(accountId: d.Value<int?>(accountId)));
    final after = await repo.getTransactionById(tx.id);
    final tracker = repo.changeTracker;
    if (after != null && tracker != null) {
      await tracker.recordTransactionEdit(tx, after);
    }
  }

  /// 结清：按 收款合计 − 支出合计 的差额生成一笔报销补贴（收入）或报销坏账（支出），
  /// 与薄荷一致——差额流水计入收支统计，其余绑单流水都不计入。
  ///
  /// v0.9.26：
  /// - 多收：真实到账 = 支出本金 + 多收部分。「报销收款」只保留本金（不计收支），
  ///   多收部分从收款流水里回抽（[clawBackExcess]），记为「报销补贴」收入并
  ///   挂到收款账户 → 账户增加额 = 实际到账，统计只多出补贴收益；
  /// - 少收：差额没有真实资金流出，「报销坏账」支出不挂账户（不扣余额），只计入统计。
  static Future<int?> settle(
    LocalRepository repo,
    int slipId, {
    DateTime? date,
  }) async {
    final db = repo.db;
    final slip = await get(repo, slipId);
    if (slip == null) throw StateError('报销单不存在');
    if (slip.status == SlipStatus.settled) throw StateError('报销单已结清');
    final sum = await summary(repo, slipId);
    if (sum.expenses.isEmpty) throw StateError('报销单里还没有支出');
    final diff = sum.diff;
    final now = date ?? DateTime.now();
    final ledger = await repo.getLedgerById(slip.ledgerId);
    final baseCcy = (ledger?.currency.isNotEmpty ?? false)
        ? ledger!.currency.toUpperCase()
        : 'CNY';
    int? settleTxId;
    if (diff > 0.005) {
      final accountId = await clawBackExcess(repo, sum.receipts, diff);
      final categoryId = await _ensureCategory(repo,
          name: '报销补贴', kind: 'income', icon: 'redeem');
      // H-3：diff 以账本本位币计。补贴挂到收款账户时，若账户币种不是本位币，
      // 用收款流水的隐含汇率折算成账户币种金额，nativeAmount 仍记本位币。
      var payAmount = diff;
      var payCcy = baseCcy;
      if (accountId != null) {
        final acc = await repo.getAccount(accountId);
        final accCcy = (acc?.currency.isNotEmpty ?? false)
            ? acc!.currency.toUpperCase()
            : baseCcy;
        if (accCcy != baseCcy) {
          double? rate;
          for (final r in sum.receipts) {
            if (r.accountId == accountId &&
                r.nativeAmount != null &&
                r.amount.abs() > 0) {
              rate = r.nativeAmount!.abs() / r.amount.abs();
              break;
            }
          }
          if (rate != null && rate > 0) {
            payAmount = diff / rate;
            payCcy = accCcy;
          }
        }
      }
      settleTxId = await repo.addTransaction(
        ledgerId: slip.ledgerId,
        type: 'income',
        amount: payAmount,
        currencyCode: payCcy,
        nativeAmount: diff,
        categoryId: categoryId,
        accountId: accountId,
        happenedAt: now,
        note: '报销补贴 · ${slip.name}',
      );
      await _writeTxRelation(repo, settleTxId,
          slipId: d.Value<int?>(slipId),
          relationKind: const d.Value<String?>(TxRelationKind.slipSettle));
    } else if (diff < -0.005) {
      final categoryId = await _ensureCategory(repo,
          name: '报销坏账', kind: 'expense', icon: 'money_off');
      settleTxId = await repo.addTransaction(
        ledgerId: slip.ledgerId,
        type: 'expense',
        amount: -diff,
        currencyCode: baseCcy,
        nativeAmount: -diff,
        categoryId: categoryId,
        accountId: null,
        happenedAt: now,
        note: '报销坏账 · ${slip.name}',
      );
      await _writeTxRelation(repo, settleTxId,
          slipId: d.Value<int?>(slipId),
          relationKind: const d.Value<String?>(TxRelationKind.slipSettle));
    }
    await (db.update(db.reimbursementSlips)..where((s) => s.id.equals(slipId)))
        .write(ReimbursementSlipsCompanion(
      status: const d.Value(SlipStatus.settled),
      settledAt: d.Value(now),
      updatedAt: d.Value(now),
    ));
    await markSlipChanged(db, slipId);
    return settleTxId;
  }
}

// ============================================================================
// 关联：优惠 / 手续费 / 拆分 / 通用关联
// ============================================================================

class TxRelationService {
  const TxRelationService._();

  /// 优惠：amount 始终保存折后净额，discountAmount 保存优惠额。
  /// 只对支出生效（收入/转账暂不支持）。
  static Future<void> setDiscount(
      LocalRepository repo, int txId, double discount) async {
    final db = repo.db;
    final tx = await (db.select(db.transactions)..where((t) => t.id.equals(txId)))
        .getSingleOrNull();
    if (tx == null) throw StateError('流水不存在');
    if (tx.type != 'expense') throw StateError('优惠只支持支出');
    final oldDiscount = tx.discountAmount ?? 0;
    final gross = tx.amount + oldDiscount;
    if (discount < 0 || discount >= gross) {
      throw StateError('优惠金额需小于原价');
    }
    final newAmount = gross - discount;
    double? newNative;
    if (tx.nativeAmount != null) {
      newNative = tx.amount <= 0
          ? newAmount
          : tx.nativeAmount! * (newAmount / tx.amount);
    }
    await (db.update(db.transactions)..where((t) => t.id.equals(txId))).write(
      TransactionsCompanion(
        amount: d.Value(newAmount),
        nativeAmount: d.Value(newNative),
        discountAmount: d.Value(discount <= 0 ? null : discount),
      ),
    );
    await _writeTxRelation(repo, txId,
        discountAmount: d.Value<double?>(discount <= 0 ? null : discount));
  }

  /// 手续费：默认支出（amount > 0），传负数生成收入。计入收支统计与账户余额。
  static Future<int> addFee(
    LocalRepository repo, {
    required int parentTxId,
    required double amount,
    int? accountId,
    DateTime? date,
    String? note,
  }) async {
    final db = repo.db;
    final parent = await (db.select(db.transactions)
          ..where((t) => t.id.equals(parentTxId)))
        .getSingleOrNull();
    if (parent == null) throw StateError('流水不存在');
    if (amount.abs() <= 0.004) throw StateError('手续费金额不能为 0');
    final isIncome = amount < 0;
    final categoryId = await _ensureCategory(repo,
        name: '手续费', kind: isIncome ? 'income' : 'expense', icon: 'percent');
    final id = await repo.addTransaction(
      ledgerId: parent.ledgerId,
      type: isIncome ? 'income' : 'expense',
      amount: amount.abs(),
      categoryId: categoryId,
      accountId: accountId ?? parent.accountId,
      happenedAt: date ?? parent.happenedAt,
      note: (note == null || note.trim().isEmpty) ? '手续费' : note.trim(),
    );
    await _writeTxRelation(repo, id,
        parentTxId: d.Value<int?>(parentTxId),
        relationKind: const d.Value<String?>(TxRelationKind.fee));
    return id;
  }

  /// 拆分：从原交易挖出 [amount] 到指定分类/账户的新流水，原交易金额等额减少。
  static Future<int> split(
    LocalRepository repo, {
    required int parentTxId,
    required double amount,
    required int categoryId,
    int? accountId,
    String? note,
  }) async {
    final db = repo.db;
    final parent = await (db.select(db.transactions)
          ..where((t) => t.id.equals(parentTxId)))
        .getSingleOrNull();
    if (parent == null) throw StateError('流水不存在');
    if (parent.type == 'transfer') throw StateError('转账暂不支持拆分');
    if (amount <= 0) throw StateError('拆分金额必须大于 0');
    if (amount > parent.amount - 0.005) throw StateError('拆分金额不能大于等于原金额');
    double? childNative;
    if (parent.nativeAmount != null && parent.amount > 0) {
      childNative = parent.nativeAmount! * (amount / parent.amount);
    }
    final childId = await repo.addTransaction(
      ledgerId: parent.ledgerId,
      type: parent.type,
      amount: amount,
      categoryId: categoryId,
      accountId: accountId ?? parent.accountId,
      happenedAt: parent.happenedAt,
      note: note ?? parent.note,
      excludeFromStats: parent.excludeFromStats,
      excludeFromBudget: parent.excludeFromBudget,
      currencyCode: parent.currencyCode,
      nativeAmount: childNative,
    );
    final newAmount = parent.amount - amount;
    double? newNative;
    if (parent.nativeAmount != null) {
      newNative = parent.nativeAmount! - (childNative ?? amount);
      if (newNative < 0) newNative = newAmount;
    }
    await (db.update(db.transactions)..where((t) => t.id.equals(parentTxId)))
        .write(TransactionsCompanion(
      amount: d.Value(newAmount),
      nativeAmount: d.Value(newNative),
    ));
    final updatedParent = await (db.select(db.transactions)
          ..where((t) => t.id.equals(parentTxId)))
        .getSingleOrNull();
    if (updatedParent != null) {
      final tracker = repo.changeTracker;
      if (tracker != null &&
          updatedParent.syncId != null &&
          updatedParent.syncId!.isNotEmpty) {
        await tracker.recordLedgerChange(
          entityType: 'transaction',
          entityId: parentTxId,
          entitySyncId: updatedParent.syncId!,
          ledgerId: updatedParent.ledgerId,
          action: 'update',
        );
      }
      await markTxRelationChanged(db, updatedParent);
    }
    await _writeTxRelation(repo, childId,
        parentTxId: d.Value<int?>(parentTxId),
        relationKind: const d.Value<String?>(TxRelationKind.split));
    return childId;
  }

  /// 删除拆分/手续费子流水：拆分子流水删除时把金额还回原交易。
  static Future<void> deleteChild(LocalRepository repo, int childId) async {
    final db = repo.db;
    final child = await (db.select(db.transactions)
          ..where((t) => t.id.equals(childId)))
        .getSingleOrNull();
    if (child == null) return;
    if (child.parentTxId == null || child.relationKind != TxRelationKind.split) {
      await repo.deleteTransaction(childId, allowLinkedChild: true);
      return;
    }
    final parent = await (db.select(db.transactions)
          ..where((t) => t.id.equals(child.parentTxId!)))
        .getSingleOrNull();
    if (parent != null) {
      final newAmount = parent.amount + child.amount;
      double? newNative;
      if (parent.nativeAmount != null) {
        newNative = parent.nativeAmount! + (child.nativeAmount ?? child.amount);
      }
      await (db.update(db.transactions)..where((t) => t.id.equals(parent.id)))
          .write(TransactionsCompanion(
        amount: d.Value(newAmount),
        nativeAmount: d.Value(newNative),
      ));
      final updatedParent = await (db.select(db.transactions)
            ..where((t) => t.id.equals(parent.id)))
          .getSingleOrNull();
      if (updatedParent != null) {
        final tracker = repo.changeTracker;
        if (tracker != null &&
            updatedParent.syncId != null &&
            updatedParent.syncId!.isNotEmpty) {
          await tracker.recordLedgerChange(
            entityType: 'transaction',
            entityId: updatedParent.id,
            entitySyncId: updatedParent.syncId!,
            ledgerId: updatedParent.ledgerId,
            action: 'update',
          );
        }
      }
    }
    await repo.deleteTransaction(childId, allowLinkedChild: true);
  }

  static Future<List<Transaction>> childrenOf(
      LocalRepository repo, int parentTxId) {
    final db = repo.db;
    return (db.select(db.transactions)
          ..where((t) => t.parentTxId.equals(parentTxId))
          ..orderBy([
            (t) => d.OrderingTerm(expression: t.id),
          ]))
        .get();
  }

  /// 通用关联：两笔交易互相挂上关系（去重：已存在同向/反向则忽略）。
  static Future<void> addLink(
      LocalRepository repo, int sourceTxId, int targetTxId) async {
    if (sourceTxId == targetTxId) throw StateError('不能关联到自己');
    final db = repo.db;
    final existing = await (db.select(db.transactionLinks)
          ..where((l) =>
              (l.sourceTxId.equals(sourceTxId) &
                  l.targetTxId.equals(targetTxId)) |
              (l.sourceTxId.equals(targetTxId) &
                  l.targetTxId.equals(sourceTxId))))
        .get();
    if (existing.isNotEmpty) return;
    final source = await (db.select(db.transactions)
          ..where((t) => t.id.equals(sourceTxId)))
        .getSingleOrNull();
    if (source == null) throw StateError('流水不存在');
    final id = await db.into(db.transactionLinks).insert(
          TransactionLinksCompanion.insert(
            ledgerId: source.ledgerId,
            sourceTxId: sourceTxId,
            targetTxId: targetTxId,
            syncId: d.Value(_uuid.v4()),
          ),
        );
    await markTxLinkChanged(db, id, 'upsert');
  }

  static Future<void> removeLink(LocalRepository repo, int linkId) async {
    final db = repo.db;
    final row = await (db.select(db.transactionLinks)
          ..where((l) => l.id.equals(linkId)))
        .getSingleOrNull();
    if (row == null) return;
    await markTxLinkChanged(db, linkId, 'delete');
    await (db.delete(db.transactionLinks)..where((l) => l.id.equals(linkId)))
        .go();
  }

  static Future<List<TransactionLink>> linksOf(
      LocalRepository repo, int txId) {
    final db = repo.db;
    return (db.select(db.transactionLinks)
          ..where((l) =>
              l.sourceTxId.equals(txId) | l.targetTxId.equals(txId)))
        .get();
  }
}
