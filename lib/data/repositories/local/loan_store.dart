import 'package:drift/drift.dart';

import '../../db.dart';
import 'local_repository.dart';
import 'custom_sync_ids.dart';

/// 借入借出方向。
class LoanDirection {
  const LoanDirection._();

  /// 借出：钱从资金账户出去，形成应收款（别人欠我）。
  static const String lend = 'lend';

  /// 借入：钱进入资金账户，形成应付款（我欠别人）。
  static const String borrow = 'borrow';
}

/// 一条借入借出记录（含实时计算的剩余待收/待还）。
///
/// 记账实现：每笔借贷在 accounts 表里有一个隐藏的「借出·张三 / 借入·张三」
/// 虚拟往来账户，本金与收/还款都是一笔 transfer 流水。
///  - 借出：资金账户 -> 应收款账户（资产）；收款反向。
///  - 借入：应付款账户（负债）-> 资金账户；还款反向。
/// 因此账户余额、净资产、收支统计全部沿用现有口径，不新增交易类型、不碰
/// 收支/预算 SQL。剩余金额直接由虚拟账户余额（或反方向）计算。
class LoanRecord {
  const LoanRecord({
    required this.id,
    required this.ledgerId,
    required this.direction,
    required this.counterparty,
    required this.principal,
    required this.accountId,
    required this.loanAccountId,
    required this.openingTransactionId,
    required this.happenedAt,
    required this.dueDate,
    required this.note,
    required this.createdAt,
    required this.updatedAt,
    required this.outstanding,
    required this.eventCount,
    required this.accountName,
    this.interestTotal = 0,
    this.feeTotal = 0,
    this.badDebt = 0,
  });

  final int id;
  final int ledgerId;
  final String direction;
  final String counterparty;
  final double principal;

  /// 本金进出的真实资金账户。
  final int accountId;

  /// 自动生成的隐藏往来账户（应收款 / 应付款）。
  final int loanAccountId;
  final int openingTransactionId;
  final DateTime happenedAt;
  final DateTime? dueDate;
  final String? note;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// 剩余待收（借出）或待还（借入），不会为负。
  final double outstanding;
  final int eventCount;
  final String? accountName;

  /// v45：累计利息收入(借出)/利息支出(借入)。
  final double interestTotal;

  /// v45：累计手续费。
  final double feeTotal;

  /// v45：累计已核销坏账金额。
  final double badDebt;

  bool get hasBadDebt => badDebt > 0.005;

  bool get isLend => direction == LoanDirection.lend;
  bool get isBorrow => direction == LoanDirection.borrow;
  bool get isSettled => outstanding <= 0.005;

  /// 已收回 / 已归还的本金（0..principal）。
  double get settledAmount {
    final v = principal - outstanding;
    if (v < 0) return 0;
    if (v > principal) return principal;
    return v;
  }

  double get progress {
    if (principal <= 0) return isSettled ? 1 : 0;
    final v = settledAmount / principal;
    return v.clamp(0.0, 1.0).toDouble();
  }

  bool get isOverdue {
    final due = dueDate;
    if (due == null || isSettled) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final d = DateTime(due.year, due.month, due.day);
    return d.isBefore(today);
  }
}

/// [LoanRecord] 的读取入口。底层是 raw SQL 的 `loan_records` 表（v40 迁移创建），
/// 不在 Drift 生成代码里；表结构见 db.dart 的 `_createLoanRecordsSql`。
class LoanStore {
  LoanStore(this.repo);

  final LocalRepository repo;
  BeeDatabase get db => repo.db;

  static const String table = 'loan_records';

  static const String _selectSql = '''
    SELECT l.id, l.ledger_id, l.direction, l.counterparty, l.principal,
           l.account_id, l.loan_account_id, l.opening_transaction_id,
           l.happened_at, l.due_date, l.note, l.created_at, l.updated_at,
           l.interest_total, l.fee_total, l.bad_debt,
           fa.name AS account_name,
           COALESCE((
             SELECT SUM(CASE
                          WHEN t.type = 'income' AND t.account_id = l.loan_account_id THEN t.amount
                          WHEN t.to_account_id = l.loan_account_id THEN t.amount
                          ELSE 0 END)
                  - SUM(CASE
                          WHEN t.type != 'income' AND t.account_id = l.loan_account_id THEN t.amount
                          ELSE 0 END)
             FROM transactions t
             WHERE t.ledger_id = l.ledger_id
               AND (t.account_id = l.loan_account_id OR t.to_account_id = l.loan_account_id)
           ), 0) AS loan_net,
           (SELECT COUNT(*) FROM transactions t
             WHERE t.ledger_id = l.ledger_id
               AND (t.account_id = l.loan_account_id OR t.to_account_id = l.loan_account_id)
           ) AS event_count
    FROM loan_records l
    LEFT JOIN accounts fa ON fa.id = l.account_id
  ''';

  static int _sec(DateTime d) => d.millisecondsSinceEpoch ~/ 1000;
  static DateTime _dateFromSec(num? v) =>
      DateTime.fromMillisecondsSinceEpoch(((v ?? 0) * 1000).round());

  LoanRecord _fromRow(QueryRow row) {
    final m = row.data;
    final direction = m['direction'] as String? ?? LoanDirection.lend;
    final net = (m['loan_net'] as num?)?.toDouble() ?? 0.0;
    final rawOutstanding = direction == LoanDirection.lend ? net : -net;
    final dueRaw = m['due_date'] as num?;
    final noteRaw = m['note'] as String?;
    return LoanRecord(
      id: (m['id'] as num).toInt(),
      ledgerId: (m['ledger_id'] as num).toInt(),
      direction: direction,
      counterparty: m['counterparty'] as String? ?? '',
      principal: (m['principal'] as num?)?.toDouble() ?? 0.0,
      accountId: (m['account_id'] as num).toInt(),
      loanAccountId: (m['loan_account_id'] as num).toInt(),
      openingTransactionId: (m['opening_transaction_id'] as num?)?.toInt() ?? 0,
      happenedAt: _dateFromSec(m['happened_at'] as num?),
      dueDate: dueRaw == null || dueRaw == 0 ? null : _dateFromSec(dueRaw),
      note: (noteRaw == null || noteRaw.isEmpty) ? null : noteRaw,
      createdAt: _dateFromSec(m['created_at'] as num?),
      updatedAt: _dateFromSec(m['updated_at'] as num?),
      outstanding: rawOutstanding > 0 ? rawOutstanding : 0.0,
      eventCount: (m['event_count'] as num?)?.toInt() ?? 0,
      accountName: m['account_name'] as String?,
      interestTotal: (m['interest_total'] as num?)?.toDouble() ?? 0.0,
      feeTotal: (m['fee_total'] as num?)?.toDouble() ?? 0.0,
      badDebt: (m['bad_debt'] as num?)?.toDouble() ?? 0.0,
    );
  }

  /// 登记一条 loan_record 云端变更（借 sync_changes 事件日志备份）。
  /// 本地 `loan_records` 没有 sync_id 列，映射在 `sync_entity_ids`（v42）。
  Future<void> _recordLoanChange(int loanId, String action) async {
    final tracker = repo.changeTracker;
    if (tracker == null) return;
    final rows = await db.customSelect(
      'SELECT ledger_id FROM loan_records WHERE id = ?',
      variables: [Variable<int>(loanId)],
    ).get();
    if (rows.isEmpty) return;
    final ledgerId = (rows.first.data['ledger_id'] as num).toInt();
    final syncId = await ensureCustomSyncId(db, 'loan_record', loanId);
    await tracker.recordLedgerChange(
      entityType: 'loan_record',
      entityId: loanId,
      entitySyncId: syncId,
      ledgerId: ledgerId,
      action: action,
    );
  }

  /// 实时监听某账本的借贷记录。account/transaction 是本机真实变更来源；
  /// LoanStore 自己的写操作也会显式 updates 这两张表触发刷新。
  Stream<List<LoanRecord>> watchLoans(int ledgerId) => db
      .customSelect(
        '$_selectSql WHERE l.ledger_id = ? ORDER BY l.happened_at DESC, l.id DESC',
        variables: [Variable<int>(ledgerId)],
        readsFrom: {db.transactions, db.accounts},
      )
      .watch()
      .map((rows) => rows.map(_fromRow).toList(growable: false));

  Future<List<LoanRecord>> listLoans(int ledgerId) async {
    final rows = await db.customSelect(
      '$_selectSql WHERE l.ledger_id = ? ORDER BY l.happened_at DESC, l.id DESC',
      variables: [Variable<int>(ledgerId)],
      readsFrom: {db.transactions, db.accounts},
    ).get();
    return rows.map(_fromRow).toList(growable: false);
  }

  Future<LoanRecord?> getLoan(int id) async {
    final rows = await db.customSelect(
      '$_selectSql WHERE l.id = ?',
      variables: [Variable<int>(id)],
      readsFrom: {db.transactions, db.accounts},
    ).get();
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  /// 某笔借贷的关联流水（倒序）。分类/账户名可从 repo 侧再查，或让调用方用
  /// 现有交易详情能力。
  Future<List<Transaction>> getEvents(LoanRecord loan) {
    return (db.select(db.transactions)
          ..where((t) =>
              t.ledgerId.equals(loan.ledgerId) &
              (t.accountId.equals(loan.loanAccountId) |
                  t.toAccountId.equals(loan.loanAccountId)))
          ..orderBy([
            (t) => OrderingTerm(expression: t.happenedAt, mode: OrderingMode.desc),
            (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
          ]))
        .get();
  }

  Future<String> _uniqueAccountName(String base, {int? excludeAccountId}) async {
    const maxBase = 26;
    var stem = base.length > maxBase ? base.substring(0, maxBase).trim() : base;
    if (stem.isEmpty) stem = '借贷';
    var candidate = stem;
    for (var i = 2; i < 1000; i++) {
      final rows = await (db.select(db.accounts)
            ..where((a) => a.name.equals(candidate)))
          .get();
      if (rows.isEmpty ||
          (excludeAccountId != null &&
              rows.length == 1 &&
              rows.first.id == excludeAccountId)) {
        return candidate;
      }
      candidate = '$stem ($i)';
    }
    return '$stem ${DateTime.now().millisecondsSinceEpoch}';
  }

  static String _defaultAccountNamePrefix(String direction) =>
      direction == LoanDirection.lend ? '借出·' : '借入·';

  /// 新建一笔借贷并生成对应的隐藏往来账户与首笔本金转账流水。
  ///
  /// [accountNamePrefix] 由 UI 按当前语言传入，如「借出·」/「Lent to 」。
  /// 只允许账本本位币账户，金额始终为正数。
  Future<int> createLoan({
    required int ledgerId,
    required String direction,
    required String counterparty,
    required double principal,
    required int fundsAccountId,
    required DateTime happenedAt,
    DateTime? dueDate,
    String? note,
    String? accountNamePrefix,
  }) async {
    if (direction != LoanDirection.lend && direction != LoanDirection.borrow) {
      throw ArgumentError.value(direction, 'direction');
    }
    final name = counterparty.trim();
    if (name.isEmpty) throw ArgumentError('counterparty');
    if (!principal.isFinite || principal <= 0) throw ArgumentError('principal');

    final ledger = await repo.getLedgerById(ledgerId);
    if (ledger == null) throw StateError('Ledger not found');
    final funds = await repo.getAccount(fundsAccountId);
    if (funds == null) throw StateError('Funds account not found');
    final currency = funds.currency.toUpperCase();
    if (currency != ledger.currency.toUpperCase()) {
      throw StateError('Loan funds account must use the ledger currency');
    }

    final prefix = accountNamePrefix ?? _defaultAccountNamePrefix(direction);
    final loanType = direction == LoanDirection.lend ? 'receivable' : 'payable';
    final category = await repo.getTransferCategory();
    final trimmedNote = (note ?? '').trim();

    return db.transaction(() async {
      final loanAccountName = await _uniqueAccountName('$prefix$name');
      final loanAccountId = await repo.createAccount(
        ledgerId: ledgerId,
        name: loanAccountName,
        type: loanType,
        currency: currency,
        initialBalance: 0.0,
        note: '借入借出自动生成 · 余额即待收/待还，请通过借贷中心管理',
      );
      await repo.updateAccount(loanAccountId, hidden: true);

      final txId = await repo.addTransaction(
        ledgerId: ledgerId,
        type: 'transfer',
        amount: principal,
        categoryId: category.id,
        accountId: direction == LoanDirection.lend ? fundsAccountId : loanAccountId,
        toAccountId: direction == LoanDirection.lend ? loanAccountId : fundsAccountId,
        happenedAt: happenedAt,
        note: trimmedNote.isEmpty
            ? (direction == LoanDirection.lend ? '借出·$name' : '借入·$name')
            : trimmedNote,
        excludeFromStats: true,
        excludeFromBudget: true,
        currencyCode: currency,
        nativeAmount: principal,
      );

      final now = _sec(DateTime.now());
      final loanId = await db.customInsert(
        'INSERT INTO loan_records '
        '(ledger_id, direction, counterparty, principal, account_id, loan_account_id, '
        'opening_transaction_id, happened_at, due_date, note, created_at, updated_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        variables: [
          Variable<int>(ledgerId),
          Variable<String>(direction),
          Variable<String>(name),
          Variable<double>(principal),
          Variable<int>(fundsAccountId),
          Variable<int>(loanAccountId),
          Variable<int>(txId),
          Variable<int>(_sec(happenedAt)),
          Variable<int>(dueDate == null ? 0 : _sec(dueDate)),
          Variable<String>(trimmedNote),
          Variable<int>(now),
          Variable<int>(now),
        ],
        updates: {db.transactions, db.accounts},
      );
      await _recordLoanChange(loanId, 'create');
      return loanId;
    });
  }

  Future<int> _ensureCategoryId(String name, String kind, String icon) async {
    final list = await repo.getUsableCategories(kind);
    for (final c in list) {
      if (c.id > 0 && c.name == name) return c.id;
    }
    return repo.upsertCategory(name: name, kind: kind, icon: icon);
  }

  /// 记一笔利息/手续费类流水（不挂借贷隐藏账户，直接走真实资金账户）。
  Future<int> _addSideTx({
    required LoanRecord fresh,
    required String type, // income / expense
    required double amount,
    required int accountId,
    required DateTime happenedAt,
    required String categoryName,
    required String categoryIcon,
    required String note,
  }) async {
    final categoryId =
        await _ensureCategoryId(categoryName, type, categoryIcon);
    return repo.addTransaction(
      ledgerId: fresh.ledgerId,
      type: type,
      amount: amount,
      categoryId: categoryId,
      accountId: accountId,
      happenedAt: happenedAt,
      note: note,
      currencyCode: (await repo.getLedgerById(fresh.ledgerId))!
          .currency
          .toUpperCase(),
      nativeAmount: amount,
    );
  }

  /// 校验资金账户可用且与账本同币种。
  Future<Account> _requireFundsAccount(int fundsAccountId, int ledgerId) async {
    final funds = await repo.getAccount(fundsAccountId);
    if (funds == null || funds.hidden) {
      throw StateError('Funds account unavailable');
    }
    final ledger = await repo.getLedgerById(ledgerId);
    if (ledger == null) throw StateError('Ledger not found');
    if (funds.currency.toUpperCase() != ledger.currency.toUpperCase()) {
      throw StateError('Funds account must use the ledger currency');
    }
    return funds;
  }

  /// 记一笔收款（借出）或还款（借入）。金额不超过剩余待收/待还。
  /// [interest] 为本次同时发生的利息（借出=收息，借入=付息）；
  /// [fee] 为本次同时发生的手续费（支出）。
  /// 返回生成的本金 transfer 流水 id。
  Future<int> settleLoan({
    required LoanRecord loan,
    required double amount,
    required int fundsAccountId,
    required DateTime happenedAt,
    String? note,
    double interest = 0,
    double fee = 0,
  }) async {
    if (!amount.isFinite || amount <= 0) throw ArgumentError('amount');
    if (!interest.isFinite || interest < 0) throw ArgumentError('interest');
    if (!fee.isFinite || fee < 0) throw ArgumentError('fee');
    if (fundsAccountId == loan.loanAccountId) throw ArgumentError('funds account');
    // 在事务内重新读取剩余额并封顶：避免 UI 快照过期/快速双击时重复超额收款。
    return db.transaction(() async {
      final fresh = await getLoan(loan.id);
      if (fresh == null || fresh.ledgerId != loan.ledgerId) {
        throw StateError('Loan not found');
      }
      final outstanding = fresh.outstanding;
      if (outstanding <= 0.005) throw StateError('Loan already settled');
      final actual = amount > outstanding ? outstanding : amount;

      final funds = await _requireFundsAccount(fundsAccountId, fresh.ledgerId);
      final currency = funds.currency.toUpperCase();

      final category = await repo.getTransferCategory();
      final trimmedNote = (note ?? '').trim();
      final defaultNote = fresh.isLend
          ? '收回·${fresh.counterparty}'
          : '还款·${fresh.counterparty}';
      // 借出收款：应收款账户 -> 资金账户；借入还款：资金账户 -> 应付款账户。
      final fromId = fresh.isLend ? fresh.loanAccountId : fundsAccountId;
      final toId = fresh.isLend ? fundsAccountId : fresh.loanAccountId;
      final principalTxId = await repo.addTransaction(
        ledgerId: fresh.ledgerId,
        type: 'transfer',
        amount: actual,
        categoryId: category.id,
        accountId: fromId,
        toAccountId: toId,
        happenedAt: happenedAt,
        note: trimmedNote.isEmpty ? defaultNote : trimmedNote,
        excludeFromStats: true,
        excludeFromBudget: true,
        currencyCode: currency,
        nativeAmount: actual,
      );
      var interestSum = 0.0;
      var feeSum = 0.0;
      if (interest > 0.005) {
        await _addSideTx(
          fresh: fresh,
          type: fresh.isLend ? 'income' : 'expense',
          amount: interest,
          accountId: fundsAccountId,
          happenedAt: happenedAt,
          categoryName: fresh.isLend ? '利息收入' : '利息支出',
          categoryIcon: 'percent',
          note: (fresh.isLend ? '收息·' : '付息·') + fresh.counterparty,
        );
        interestSum += interest;
      }
      if (fee > 0.005) {
        await _addSideTx(
          fresh: fresh,
          type: 'expense',
          amount: fee,
          accountId: fundsAccountId,
          happenedAt: happenedAt,
          categoryName: '借贷手续费',
          categoryIcon: 'receipt_long',
          note: '手续费·${fresh.counterparty}',
        );
        feeSum += fee;
      }
      if (interestSum > 0 || feeSum > 0) {
        await db.customUpdate(
          'UPDATE loan_records SET interest_total = interest_total + ?, '
          'fee_total = fee_total + ?, updated_at = ? WHERE id = ?',
          variables: [
            Variable<double>(interestSum),
            Variable<double>(feeSum),
            Variable<int>(_sec(DateTime.now())),
            Variable<int>(fresh.id),
          ],
          updates: {db.transactions, db.accounts},
        );
        await _recordLoanChange(fresh.id, 'update');
      }
      return principalTxId;
    });
  }

  /// 追加本金（再次借出/借入）：新增一笔本金 transfer 流水并累加 principal。
  Future<int> appendPrincipal({
    required LoanRecord loan,
    required double amount,
    required int fundsAccountId,
    required DateTime happenedAt,
    String? note,
  }) async {
    if (!amount.isFinite || amount <= 0) throw ArgumentError('amount');
    final trimmed = (note ?? '').trim();
    return db.transaction(() async {
      final fresh = await getLoan(loan.id);
      if (fresh == null) throw StateError('Loan not found');
      final funds = await _requireFundsAccount(fundsAccountId, fresh.ledgerId);
      final currency = funds.currency.toUpperCase();
      final category = await repo.getTransferCategory();
      final txId = await repo.addTransaction(
        ledgerId: fresh.ledgerId,
        type: 'transfer',
        amount: amount,
        categoryId: category.id,
        accountId:
            fresh.isLend ? fundsAccountId : fresh.loanAccountId,
        toAccountId:
            fresh.isLend ? fresh.loanAccountId : fundsAccountId,
        happenedAt: happenedAt,
        note: trimmed.isNotEmpty
            ? trimmed
            : (fresh.isLend ? '追加借出·' : '追加借入·') + fresh.counterparty,
        excludeFromStats: true,
        excludeFromBudget: true,
        currencyCode: currency,
        nativeAmount: amount,
      );
      await db.customUpdate(
        'UPDATE loan_records SET principal = principal + ?, updated_at = ? WHERE id = ?',
        variables: [
          Variable<double>(amount),
          Variable<int>(_sec(DateTime.now())),
          Variable<int>(fresh.id),
        ],
        updates: {db.transactions, db.accounts},
      );
      await _recordLoanChange(fresh.id, 'update');
      return txId;
    });
  }

  /// 单独登记一笔利息（借出=收入，借入=支出）。
  Future<int> addInterest({
    required LoanRecord loan,
    required double amount,
    required int fundsAccountId,
    required DateTime happenedAt,
    String? note,
  }) async {
    if (!amount.isFinite || amount <= 0) throw ArgumentError('amount');
    return db.transaction(() async {
      final fresh = await getLoan(loan.id);
      if (fresh == null) throw StateError('Loan not found');
      final funds = await _requireFundsAccount(fundsAccountId, fresh.ledgerId);
      final trimmed = (note ?? '').trim();
      final txId = await _addSideTx(
        fresh: fresh,
        type: fresh.isLend ? 'income' : 'expense',
        amount: amount,
        accountId: fundsAccountId,
        happenedAt: happenedAt,
        categoryName: fresh.isLend ? '利息收入' : '利息支出',
        categoryIcon: 'percent',
        note: trimmed.isNotEmpty
            ? trimmed
            : (fresh.isLend ? '收息·' : '付息·') + fresh.counterparty,
      );
      await db.customUpdate(
        'UPDATE loan_records SET interest_total = interest_total + ?, updated_at = ? WHERE id = ?',
        variables: [
          Variable<double>(amount),
          Variable<int>(_sec(DateTime.now())),
          Variable<int>(fresh.id),
        ],
        updates: {db.transactions, db.accounts},
      );
      await _recordLoanChange(fresh.id, 'update');
      return txId;
    });
  }

  /// 单独登记一笔手续费（支出）。
  Future<int> addFee({
    required LoanRecord loan,
    required double amount,
    required int fundsAccountId,
    required DateTime happenedAt,
    String? note,
  }) async {
    if (!amount.isFinite || amount <= 0) throw ArgumentError('amount');
    return db.transaction(() async {
      final fresh = await getLoan(loan.id);
      if (fresh == null) throw StateError('Loan not found');
      await _requireFundsAccount(fundsAccountId, fresh.ledgerId);
      final trimmed = (note ?? '').trim();
      final txId = await _addSideTx(
        fresh: fresh,
        type: 'expense',
        amount: amount,
        accountId: fundsAccountId,
        happenedAt: happenedAt,
        categoryName: '借贷手续费',
        categoryIcon: 'receipt_long',
        note: trimmed.isNotEmpty ? trimmed : '手续费·${fresh.counterparty}',
      );
      await db.customUpdate(
        'UPDATE loan_records SET fee_total = fee_total + ?, updated_at = ? WHERE id = ?',
        variables: [
          Variable<double>(amount),
          Variable<int>(_sec(DateTime.now())),
          Variable<int>(fresh.id),
        ],
        updates: {db.transactions, db.accounts},
      );
      await _recordLoanChange(fresh.id, 'update');
      return txId;
    });
  }

  /// 核销坏账：把剩余待收/待还一次性转成坏账损失（借出）或债务豁免收益（借入）。
  /// 流水直接记在隐藏往来账户上，使其余额归零 -> 借贷自动变为已结清。
  Future<int> writeOffBadDebt({
    required LoanRecord loan,
    required DateTime happenedAt,
    String? note,
  }) async {
    return db.transaction(() async {
      final fresh = await getLoan(loan.id);
      if (fresh == null) throw StateError('Loan not found');
      final outstanding = fresh.outstanding;
      if (outstanding <= 0.005) throw StateError('Loan already settled');
      final ledger = await repo.getLedgerById(fresh.ledgerId);
      if (ledger == null) throw StateError('Ledger not found');
      final currency = ledger.currency.toUpperCase();
      final trimmed = (note ?? '').trim();
      final txId = await _addSideTx(
        fresh: fresh,
        type: fresh.isLend ? 'expense' : 'income',
        amount: outstanding,
        accountId: fresh.loanAccountId,
        happenedAt: happenedAt,
        categoryName: fresh.isLend ? '坏账损失' : '债务豁免收益',
        categoryIcon: 'warning',
        note: trimmed.isNotEmpty
            ? trimmed
            : (fresh.isLend ? '坏账核销·' : '债务豁免·') + fresh.counterparty,
      );
      await db.customUpdate(
        'UPDATE loan_records SET bad_debt = bad_debt + ?, updated_at = ? WHERE id = ?',
        variables: [
          Variable<double>(outstanding),
          Variable<int>(_sec(DateTime.now())),
          Variable<int>(fresh.id),
        ],
        updates: {db.transactions, db.accounts},
      );
      await _recordLoanChange(fresh.id, 'update');
      return txId;
    });
  }


  /// 只允许修改对方、到期日、备注（方向与本金不支持修改）。
  Future<void> updateLoanInfo({
    required LoanRecord loan,
    required String counterparty,
    DateTime? dueDate,
    String? note,
    String? accountNamePrefix,
  }) async {
    final name = counterparty.trim();
    if (name.isEmpty) throw ArgumentError('counterparty');
    final prefix = accountNamePrefix ?? _defaultAccountNamePrefix(loan.direction);
    final account = await repo.getAccount(loan.loanAccountId);
    final accountName = await _uniqueAccountName(
      '$prefix$name',
      excludeAccountId: account?.id,
    );
    final trimmedNote = (note ?? '').trim();
    await db.transaction(() async {
      await db.customUpdate(
        'UPDATE loan_records SET counterparty = ?, due_date = ?, note = ?, updated_at = ? WHERE id = ?',
        variables: [
          Variable<String>(name),
          Variable<int>(dueDate == null ? 0 : _sec(dueDate)),
          Variable<String>(trimmedNote),
          Variable<int>(_sec(DateTime.now())),
          Variable<int>(loan.id),
        ],
        updates: {db.transactions, db.accounts},
      );
      await repo.updateAccount(loan.loanAccountId, name: accountName);
    });
    await _recordLoanChange(loan.id, 'update');
  }

  /// 删除借贷记录：级联删除关联的本金/收还款流水与隐藏往来账户。
  /// 查询与删除在同一事务内，避免期间新增收还款流水成为孤儿。
  Future<void> deleteLoan(int loanId) async {
    await db.transaction(() async {
      final loan = await getLoan(loanId);
      if (loan == null) return;
      final events = await getEvents(loan);
      for (final event in events) {
        await repo.deleteTransaction(event.id, allowLoanLinked: true);
      }
      await repo.deleteAccount(loan.loanAccountId);
      // 必须先登记（此时 loan_records 行还在，才能查到 ledgerId / syncId）。
      await _recordLoanChange(loanId, 'delete');
      await db.customUpdate(
        'DELETE FROM loan_records WHERE id = ?',
        variables: [Variable<int>(loanId)],
        updates: {db.transactions, db.accounts},
      );
    });
  }
}