part of 'sync_engine.dart';

/// v0.7 云备份：v0.6 新增的本地原生实体（预算转移 / 预算排序）以及之前
/// 本机自定义的借贷记录，没有服务端 projection 表。这里复用 BeeCount Cloud
/// 的 `sync_changes` 事件日志：
///
/// - push：`_serializeEntityForPush` 生成 payload，`_outgoing` 以
///   `entity_type` = 下面的自定义类型写到 `/sync/push`；服务端会把它存进
///   `sync_changes`（不认识的类型不写 projection，但事件日志完整保留）。
/// - pull：`/sync/pull` 原样返回所有 `sync_changes`（含自定义类型），
///   `_applyRemoteChange` 分发到这里落回本地表 / 本地偏好。
/// - 重装/新设备：首次登录会从 cursor=0 重放事件日志，自定义实体随之恢复。
/// - 手动「从云端下载」走 `/sync/full` 快照（不含自定义类型），
///   `_doRunFullPull` 在快照水合后再调用 `_replayCustomEntitiesFromLog`
///   把自定义实体从事件日志补回来。
const String _kBudgetTransferEntity = 'budget_transfer';
const String _kLoanRecordEntity = 'loan_record';
const String _kBudgetOrderEntity = 'budget_order';

// v0.9.16：之前只存本机 SharedPreferences/本地字段的功能也接入事件日志。
const String _kBudgetTrackConfigPrefPrefix = 'budget_track_config_';
const String _kMerchantMemoryPrefsKey = 'merchant_category_memory_v1';

bool _isCustomSyncEntity(String type) =>
    type == _kBudgetTransferEntity ||
    type == _kLoanRecordEntity ||
    type == _kBudgetOrderEntity ||
    type == kRefundLinkSyncEntity ||
    type == kReimbursementLinkSyncEntity ||
    type == kBudgetTrackConfigSyncEntity ||
    type == kMerchantMemorySyncEntity ||
    type == kProjectSyncEntity ||
    type == kSlipSyncEntity ||
    type == kTxRelationSyncEntity ||
    type == kTxLinkSyncEntity;

extension SyncEngineCustomSyncExt on SyncEngine {
  // ==================== 通用小查询 ====================

  Future<String?> _customLedgerSyncId(int ledgerId) async {
    final row = await (db.select(db.ledgers)
          ..where((l) => l.id.equals(ledgerId)))
        .getSingleOrNull();
    return row?.syncId;
  }

  Future<String?> _customBudgetSyncId(int? budgetId) async {
    if (budgetId == null) return null;
    final row = await (db.select(db.budgets)
          ..where((b) => b.id.equals(budgetId)))
        .getSingleOrNull();
    return row?.syncId;
  }

  Future<int?> _customBudgetLocalId(String? syncId) async {
    if (syncId == null || syncId.isEmpty) return null;
    final row = await (db.select(db.budgets)
          ..where((b) => b.syncId.equals(syncId)))
        .getSingleOrNull();
    return row?.id;
  }

  Future<String?> _customAccountSyncId(int? accountId) async {
    if (accountId == null) return null;
    final row = await (db.select(db.accounts)
          ..where((a) => a.id.equals(accountId)))
        .getSingleOrNull();
    return row?.syncId;
  }

  Future<int?> _customAccountLocalId(String? syncId) async {
    if (syncId == null || syncId.isEmpty) return null;
    final row = await (db.select(db.accounts)
          ..where((a) => a.syncId.equals(syncId)))
        .getSingleOrNull();
    return row?.id;
  }

  Future<String?> _customCategorySyncId(int? categoryId) async {
    if (categoryId == null || categoryId <= 0) return null;
    final row = await (db.select(db.categories)
          ..where((c) => c.id.equals(categoryId)))
        .getSingleOrNull();
    return row?.syncId;
  }

  // ==================== push 序列化 ====================

  Future<Map<String, dynamic>> _serializeCustomEntityForPush({
    required String entityType,
    required int entityId,
    required int ledgerId,
  }) async {
    switch (entityType) {
      case _kBudgetTransferEntity:
        return _serializeBudgetTransfer(entityId);
      case _kLoanRecordEntity:
        return _serializeLoanRecord(entityId);
      case _kBudgetOrderEntity:
        return _serializeBudgetOrder(ledgerId);
      case kRefundLinkSyncEntity:
        return _serializeRefundLink(entityId);
      case kReimbursementLinkSyncEntity:
        return _serializeReimbursementLink(entityId);
      case kBudgetTrackConfigSyncEntity:
        return _serializeBudgetTrackConfig(ledgerId);
      case kMerchantMemorySyncEntity:
        return _serializeMerchantMemory(ledgerId);
      case kProjectSyncEntity:
        return serializeProjectV45(entityId);
      case kSlipSyncEntity:
        return serializeSlipV45(entityId);
      case kTxRelationSyncEntity:
        return serializeTxRelationV45(entityId);
      case kTxLinkSyncEntity:
        return serializeTxLinkV45(entityId);
      default:
        return <String, dynamic>{};
    }
  }

  Future<Map<String, dynamic>> _serializeBudgetTransfer(int entityId) async {
    final rows = await db.customSelect(
      'SELECT * FROM budget_transfers WHERE id = ?',
      variables: [d.Variable<int>(entityId)],
    ).get();
    if (rows.isEmpty) return <String, dynamic>{};
    final m = rows.first.data;
    final ledgerId = (m['ledger_id'] as num).toInt();
    final syncId = await ensureCustomSyncId(db, _kBudgetTransferEntity, entityId);
    return {
      'syncId': syncId,
      'ledgerSyncId': await _customLedgerSyncId(ledgerId),
      // 跨设备本地 int id 不同：预算侧带预算 syncId（无预算为 null）。
      'fromBudgetId':
          await _customBudgetSyncId((m['from_budget_id'] as num?)?.toInt()),
      'toBudgetId':
          await _customBudgetSyncId((m['to_budget_id'] as num?)?.toInt()),
      'amount': (m['amount'] as num?)?.toDouble() ?? 0.0,
      'periodKey': m['period_key'] as String? ?? '',
      'note': m['note'] as String? ?? '',
      'createdAt': (m['created_at'] as num?)?.toInt() ?? 0,
      'updatedAt': (m['updated_at'] as num?)?.toInt() ?? 0,
    };
  }

  Future<Map<String, dynamic>> _serializeLoanRecord(int entityId) async {
    final rows = await db.customSelect(
      'SELECT * FROM loan_records WHERE id = ?',
      variables: [d.Variable<int>(entityId)],
    ).get();
    if (rows.isEmpty) return <String, dynamic>{};
    final m = rows.first.data;
    final ledgerId = (m['ledger_id'] as num).toInt();
    final syncId = await ensureCustomSyncId(db, _kLoanRecordEntity, entityId);
    final openingId = (m['opening_transaction_id'] as num?)?.toInt();
    String? openingSyncId;
    if (openingId != null && openingId > 0) {
      final tx = await (db.select(db.transactions)
            ..where((t) => t.id.equals(openingId)))
          .getSingleOrNull();
      openingSyncId = tx?.syncId;
    }
    return {
      'syncId': syncId,
      'ledgerSyncId': await _customLedgerSyncId(ledgerId),
      'direction': m['direction'] as String? ?? 'lend',
      'counterparty': m['counterparty'] as String? ?? '',
      'principal': (m['principal'] as num?)?.toDouble() ?? 0.0,
      'accountId':
          await _customAccountSyncId((m['account_id'] as num?)?.toInt()),
      'loanAccountId':
          await _customAccountSyncId((m['loan_account_id'] as num?)?.toInt()),
      'openingTransactionId': openingSyncId,
      'happenedAt': (m['happened_at'] as num?)?.toInt() ?? 0,
      'dueDate': (m['due_date'] as num?)?.toInt() ?? 0,
      'note': m['note'] as String? ?? '',
      'interestTotal': (m['interest_total'] as num?)?.toDouble() ?? 0.0,
      'feeTotal': (m['fee_total'] as num?)?.toDouble() ?? 0.0,
      'badDebt': (m['bad_debt'] as num?)?.toDouble() ?? 0.0,
      'createdAt': (m['created_at'] as num?)?.toInt() ?? 0,
      'updatedAt': (m['updated_at'] as num?)?.toInt() ?? 0,
    };
  }

  Future<Map<String, dynamic>> _serializeBudgetOrder(int ledgerId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList('budget_order_$ledgerId') ?? const <String>[];
    final budgetSyncIds = <String>[];
    for (final s in raw) {
      final localId = int.tryParse(s);
      if (localId == null) continue;
      final sid = await _customBudgetSyncId(localId);
      if (sid != null && sid.isNotEmpty) budgetSyncIds.add(sid);
    }
    return {
      'ledgerSyncId': await _customLedgerSyncId(ledgerId),
      'budgetIds': budgetSyncIds,
    };
  }

  /// 退款关联：以退款流水自己的 syncId 作为 entitySyncId，payload 带原账单 syncId。
  Future<Map<String, dynamic>> _serializeRefundLink(int refundLocalId) async {
    final tx = await (db.select(db.transactions)
          ..where((t) => t.id.equals(refundLocalId)))
        .getSingleOrNull();
    if (tx == null || tx.refundOfTxId == null || tx.syncId == null) {
      return <String, dynamic>{};
    }
    final original = await (db.select(db.transactions)
          ..where((t) => t.id.equals(tx.refundOfTxId!)))
        .getSingleOrNull();
    if (original == null || original.syncId == null) {
      return <String, dynamic>{};
    }
    return {
      'ledgerSyncId': await _customLedgerSyncId(tx.ledgerId),
      'refundTransactionSyncId': tx.syncId,
      'originalTransactionSyncId': original.syncId,
    };
  }

  /// v44 报销到账关联：以报销收入流水自己的 syncId 作为 entitySyncId。
  Future<Map<String, dynamic>> _serializeReimbursementLink(
      int incomeLocalId) async {
    final tx = await (db.select(db.transactions)
          ..where((t) => t.id.equals(incomeLocalId)))
        .getSingleOrNull();
    if (tx == null || tx.reimbursementOfTxId == null || tx.syncId == null) {
      return <String, dynamic>{};
    }
    final original = await (db.select(db.transactions)
          ..where((t) => t.id.equals(tx.reimbursementOfTxId!)))
        .getSingleOrNull();
    if (original == null || original.syncId == null) {
      return <String, dynamic>{};
    }
    return {
      'ledgerSyncId': await _customLedgerSyncId(tx.ledgerId),
      'reimbursementTransactionSyncId': tx.syncId,
      'originalTransactionSyncId': original.syncId,
    };
  }

  /// 预算追踪配置：本地 prefs 里的预算/分类 id 全部换成云端 syncId。
  Future<Map<String, dynamic>> _serializeBudgetTrackConfig(int ledgerId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_kBudgetTrackConfigPrefPrefix$ledgerId');
    Map<String, dynamic> config = const {};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          config = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    final hiddenSyncIds = <String>[];
    final hiddenRaw = config['hiddenCategoryBudgetIds'];
    if (hiddenRaw is List) {
      for (final e in hiddenRaw) {
        final id = e is num ? e.toInt() : int.tryParse('$e');
        if (id == null || id <= 0) continue;
        final sid = await _customBudgetSyncId(id);
        if (sid != null && sid.isNotEmpty) hiddenSyncIds.add(sid);
      }
    }
    final custom = <Map<String, dynamic>>[];
    final customRaw = config['customBudgets'];
    if (customRaw is List) {
      for (final e in customRaw) {
        if (e is! Map) continue;
        final item = Map<String, dynamic>.from(e);
        final id = (item['id'] ?? '').toString();
        final name = (item['name'] ?? '').toString().trim();
        final rawAmount = item['amount'];
        final amount = rawAmount is num
            ? rawAmount.toDouble()
            : double.tryParse('${rawAmount ?? ''}');
        if (id.isEmpty || name.isEmpty || amount == null || amount <= 0) {
          continue;
        }
        final rawCategoryId = item['categoryId'];
        final categoryId = rawCategoryId is num
            ? rawCategoryId.toInt()
            : int.tryParse('${rawCategoryId ?? ''}');
        custom.add({
          'id': id,
          'name': name,
          'amount': amount,
          'period': item['period'] == 'monthly' ? 'monthly' : 'daily',
          'categorySyncId': await _customCategorySyncId(categoryId),
          'categoryName': item['categoryName'],
        });
      }
    }
    return {
      'ledgerSyncId': await _customLedgerSyncId(ledgerId),
      'showDaily': config['showDaily'] != false,
      'hiddenCategoryBudgetSyncIds': hiddenSyncIds,
      'customBudgets': custom,
    };
  }

  /// 商家 → 分类记忆：分类 id 换成 syncId，商家归一化 key 原样保留。
  Future<Map<String, dynamic>> _serializeMerchantMemory(int ledgerId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kMerchantMemoryPrefsKey);
    final entries = <String, dynamic>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final ledgerRaw = decoded['$ledgerId'];
          if (ledgerRaw is Map) {
            for (final entry in ledgerRaw.entries) {
              final value = entry.value;
              if (value is! Map) continue;
              final idRaw = value['id'];
              final categoryId =
                  idRaw is num ? idRaw.toInt() : int.tryParse('$idRaw');
              if (categoryId == null || categoryId <= 0) continue;
              final cat = await (db.select(db.categories)
                    ..where((c) => c.id.equals(categoryId)))
                  .getSingleOrNull();
              if (cat == null ||
                  cat.syncId == null ||
                  cat.syncId!.isEmpty) {
                continue;
              }
              entries[entry.key.toString()] = {
                'categorySyncId': cat.syncId,
                'name': (value['name'] ?? cat.name).toString(),
                'ts': value['ts'] is num ? (value['ts'] as num).toInt() : 0,
              };
            }
          }
        }
      } catch (_) {}
    }
    return {
      'ledgerSyncId': await _customLedgerSyncId(ledgerId),
      'entries': entries,
    };
  }

  // ==================== pull apply ====================

  Future<void> _applyCustomEntity(BeeCountCloudSyncChange change) async {
    switch (change.entityType) {
      case _kBudgetTransferEntity:
        await _applyBudgetTransferSyncChange(change);
      case _kLoanRecordEntity:
        await _applyLoanRecordSyncChange(change);
      case _kBudgetOrderEntity:
        await _applyBudgetOrderSyncChange(change);
      case kRefundLinkSyncEntity:
        await _applyRefundLinkSyncChange(change);
      case kReimbursementLinkSyncEntity:
        await _applyReimbursementLinkSyncChange(change);
      case kBudgetTrackConfigSyncEntity:
        await _applyBudgetTrackConfigSyncChange(change);
      case kMerchantMemorySyncEntity:
        await _applyMerchantMemorySyncChange(change);
      case kProjectSyncEntity:
        await applyProjectV45(change);
      case kSlipSyncEntity:
        await applySlipV45(change);
      case kTxRelationSyncEntity:
        await applyTxRelationV45(change);
      case kTxLinkSyncEntity:
        await applyTxLinkV45(change);
    }
  }

  Future<void> _applyBudgetTransferSyncChange(
      BeeCountCloudSyncChange change) async {
    final syncId = change.entitySyncId;
    final existingLocal =
        await lookupCustomLocalId(db, _kBudgetTransferEntity, syncId);

    if (change.action == 'delete') {
      if (existingLocal != null) {
        await db.customUpdate(
          'DELETE FROM budget_transfers WHERE id = ?',
          variables: [d.Variable<int>(existingLocal)],
          updates: const {},
        );
        logger.debug('SyncEngine', 'pull: 删除预算转移 $syncId');
      }
      return;
    }

    final payload = change.payload ?? const <String, dynamic>{};
    final localLedgerId =
        await _resolveLedgerIdBySyncId(payload['ledgerSyncId'] as String?);
    if (localLedgerId == null) {
      logger.info('SyncEngine',
          'pull: 预算转移 $syncId 的账本未就绪,跳过');
      return;
    }
    final fromSync = payload['fromBudgetId'] as String?;
    final toSync = payload['toBudgetId'] as String?;
    int? fromId;
    int? toId;
    if (fromSync != null && fromSync.isNotEmpty) {
      fromId = await _customBudgetLocalId(fromSync);
      if (fromId == null) {
        logger.info('SyncEngine', 'pull: 预算转移 $syncId 的转出预算未就绪,跳过');
        return;
      }
    }
    if (toSync != null && toSync.isNotEmpty) {
      toId = await _customBudgetLocalId(toSync);
      if (toId == null) {
        logger.info('SyncEngine', 'pull: 预算转移 $syncId 的转入预算未就绪,跳过');
        return;
      }
    }
    final amount = (payload['amount'] as num?)?.toDouble() ?? 0.0;
    final periodKey = payload['periodKey'] as String? ?? '';
    final note = payload['note'] as String? ?? '';
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final createdAt = (payload['createdAt'] as num?)?.toInt() ?? nowSec;
    final updatedAt = (payload['updatedAt'] as num?)?.toInt() ?? nowSec;

    int localId;
    if (existingLocal != null) {
      final hit = await db.customSelect(
        'SELECT id FROM budget_transfers WHERE id = ?',
        variables: [d.Variable<int>(existingLocal)],
      ).get();
      if (hit.isNotEmpty) {
        localId = existingLocal;
        await db.customUpdate(
          'UPDATE budget_transfers SET ledger_id = ?, from_budget_id = ?, '
          'to_budget_id = ?, amount = ?, period_key = ?, note = ?, '
          'created_at = ?, updated_at = ? WHERE id = ?',
          variables: [
            d.Variable<int>(localLedgerId),
            d.Variable<int>(fromId),
            d.Variable<int>(toId),
            d.Variable<double>(amount),
            d.Variable<String>(periodKey),
            d.Variable<String>(note),
            d.Variable<int>(createdAt),
            d.Variable<int>(updatedAt),
            d.Variable<int>(localId),
          ],
          updates: const {},
        );
      } else {
        localId = await _insertBudgetTransferRow(
            localLedgerId, fromId, toId, amount, periodKey, note, createdAt, updatedAt);
      }
    } else {
      localId = await _insertBudgetTransferRow(
          localLedgerId, fromId, toId, amount, periodKey, note, createdAt, updatedAt);
    }
    await bindCustomSyncId(db, _kBudgetTransferEntity, localId, syncId);
    await changeTracker.recordPulledFromServer(
      entityType: _kBudgetTransferEntity,
      entityId: localId,
      entitySyncId: syncId,
      ledgerId: localLedgerId,
    );
    logger.debug('SyncEngine', 'pull: 写入预算转移 $syncId');
  }

  Future<int> _insertBudgetTransferRow(
    int ledgerId,
    int? fromId,
    int? toId,
    double amount,
    String periodKey,
    String note,
    int createdAt,
    int updatedAt,
  ) {
    return db.customInsert(
      'INSERT INTO budget_transfers '
      '(ledger_id, from_budget_id, to_budget_id, amount, period_key, note, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        d.Variable<int>(ledgerId),
        d.Variable<int>(fromId),
        d.Variable<int>(toId),
        d.Variable<double>(amount),
        d.Variable<String>(periodKey),
        d.Variable<String>(note),
        d.Variable<int>(createdAt),
        d.Variable<int>(updatedAt),
      ],
      updates: const {},
    );
  }

  Future<void> _applyLoanRecordSyncChange(BeeCountCloudSyncChange change) async {
    final syncId = change.entitySyncId;
    final existingLocal =
        await lookupCustomLocalId(db, _kLoanRecordEntity, syncId);

    if (change.action == 'delete') {
      if (existingLocal != null) {
        await db.customUpdate(
          'DELETE FROM loan_records WHERE id = ?',
          variables: [d.Variable<int>(existingLocal)],
          updates: const {},
        );
        logger.debug('SyncEngine', 'pull: 删除借贷记录 $syncId');
      }
      return;
    }

    final payload = change.payload ?? const <String, dynamic>{};
    final localLedgerId =
        await _resolveLedgerIdBySyncId(payload['ledgerSyncId'] as String?);
    if (localLedgerId == null) {
      logger.info('SyncEngine', 'pull: 借贷记录 $syncId 的账本未就绪,跳过');
      return;
    }
    final accountId = await _customAccountLocalId(payload['accountId'] as String?);
    final loanAccountId =
        await _customAccountLocalId(payload['loanAccountId'] as String?);
    if (accountId == null || loanAccountId == null) {
      logger.info('SyncEngine', 'pull: 借贷记录 $syncId 的账户未就绪,跳过');
      return;
    }
    int openingId = 0;
    final openingSync = payload['openingTransactionId'] as String?;
    if (openingSync != null && openingSync.isNotEmpty) {
      final tx = await (db.select(db.transactions)
            ..where((t) => t.syncId.equals(openingSync)))
          .getSingleOrNull();
      openingId = tx?.id ?? 0;
    }
    final direction = payload['direction'] as String? ?? 'lend';
    final counterparty = payload['counterparty'] as String? ?? '';
    final principal = (payload['principal'] as num?)?.toDouble() ?? 0.0;
    final happenedAt = (payload['happenedAt'] as num?)?.toInt() ?? 0;
    final dueDate = (payload['dueDate'] as num?)?.toInt() ?? 0;
    final note = payload['note'] as String? ?? '';
    final interestTotal =
        (payload['interestTotal'] as num?)?.toDouble() ?? 0.0;
    final feeTotal = (payload['feeTotal'] as num?)?.toDouble() ?? 0.0;
    final badDebt = (payload['badDebt'] as num?)?.toDouble() ?? 0.0;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final createdAt = (payload['createdAt'] as num?)?.toInt() ?? nowSec;
    final updatedAt = (payload['updatedAt'] as num?)?.toInt() ?? nowSec;

    int localId;
    var updateExisting = false;
    if (existingLocal != null) {
      final hit = await db.customSelect(
        'SELECT id FROM loan_records WHERE id = ?',
        variables: [d.Variable<int>(existingLocal)],
      ).get();
      if (hit.isNotEmpty) {
        localId = existingLocal;
        updateExisting = true;
      } else {
        localId = await _insertLoanRecordRow(localLedgerId, direction,
            counterparty, principal, accountId, loanAccountId, openingId,
            happenedAt, dueDate, note, createdAt, updatedAt,
            interestTotal, feeTotal, badDebt);
      }
    } else {
      localId = await _insertLoanRecordRow(localLedgerId, direction,
          counterparty, principal, accountId, loanAccountId, openingId,
          happenedAt, dueDate, note, createdAt, updatedAt,
          interestTotal, feeTotal, badDebt);
    }
    if (updateExisting) {
      await db.customUpdate(
        'UPDATE loan_records SET ledger_id = ?, direction = ?, counterparty = ?, '
        'principal = ?, account_id = ?, loan_account_id = ?, '
        'opening_transaction_id = ?, happened_at = ?, due_date = ?, note = ?, '
        'interest_total = ?, fee_total = ?, bad_debt = ?, '
        'created_at = ?, updated_at = ? WHERE id = ?',
        variables: [
          d.Variable<int>(localLedgerId),
          d.Variable<String>(direction),
          d.Variable<String>(counterparty),
          d.Variable<double>(principal),
          d.Variable<int>(accountId),
          d.Variable<int>(loanAccountId),
          d.Variable<int>(openingId),
          d.Variable<int>(happenedAt),
          d.Variable<int>(dueDate),
          d.Variable<String>(note),
          d.Variable<double>(interestTotal),
          d.Variable<double>(feeTotal),
          d.Variable<double>(badDebt),
          d.Variable<int>(createdAt),
          d.Variable<int>(updatedAt),
          d.Variable<int>(localId),
        ],
        updates: const {},
      );
    }
    await bindCustomSyncId(db, _kLoanRecordEntity, localId, syncId);
    await changeTracker.recordPulledFromServer(
      entityType: _kLoanRecordEntity,
      entityId: localId,
      entitySyncId: syncId,
      ledgerId: localLedgerId,
    );
    logger.debug('SyncEngine', 'pull: 写入借贷记录 $syncId');
  }

  Future<int> _insertLoanRecordRow(
    int ledgerId,
    String direction,
    String counterparty,
    double principal,
    int accountId,
    int loanAccountId,
    int openingTransactionId,
    int happenedAt,
    int dueDate,
    String note,
    int createdAt,
    int updatedAt, [
    double interestTotal = 0,
    double feeTotal = 0,
    double badDebt = 0,
  ]) {
    return db.customInsert(
      'INSERT INTO loan_records '
      '(ledger_id, direction, counterparty, principal, account_id, loan_account_id, '
      'opening_transaction_id, happened_at, due_date, note, '
      'interest_total, fee_total, bad_debt, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        d.Variable<int>(ledgerId),
        d.Variable<String>(direction),
        d.Variable<String>(counterparty),
        d.Variable<double>(principal),
        d.Variable<int>(accountId),
        d.Variable<int>(loanAccountId),
        d.Variable<int>(openingTransactionId),
        d.Variable<int>(happenedAt),
        d.Variable<int>(dueDate),
        d.Variable<String>(note),
        d.Variable<double>(interestTotal),
        d.Variable<double>(feeTotal),
        d.Variable<double>(badDebt),
        d.Variable<int>(createdAt),
        d.Variable<int>(updatedAt),
      ],
      updates: const {},
    );
  }

  Future<void> _applyBudgetOrderSyncChange(BeeCountCloudSyncChange change) async {
    if (change.action == 'delete') return;
    final payload = change.payload ?? const <String, dynamic>{};
    final localLedgerId =
        await _resolveLedgerIdBySyncId(payload['ledgerSyncId'] as String?);
    if (localLedgerId == null) return;
    final rawIds = payload['budgetIds'];
    final localIds = <int>[];
    if (rawIds is List) {
      for (final item in rawIds) {
        if (item is! String) continue;
        final id = await _customBudgetLocalId(item);
        if (id != null) localIds.add(id);
      }
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        'budget_order_$localLedgerId', [for (final id in localIds) '$id']);
    await bindCustomSyncId(
        db, _kBudgetOrderEntity, localLedgerId, change.entitySyncId);
    logger.debug('SyncEngine', 'pull: 应用预算排序 ${localIds.length} 项');
  }

  Future<void> _applyRefundLinkSyncChange(
      BeeCountCloudSyncChange change) async {
    final refundSyncId = change.entitySyncId;
    final refundTx = await (db.select(db.transactions)
          ..where((t) => t.syncId.equals(refundSyncId)))
        .getSingleOrNull();

    if (change.action == 'delete') {
      if (refundTx != null && refundTx.refundOfTxId != null) {
        await (db.update(db.transactions)
              ..where((t) => t.id.equals(refundTx.id)))
            .write(const TransactionsCompanion(
          refundOfTxId: d.Value(null),
        ));
        logger.debug('SyncEngine', 'pull: 清除退款关联 $refundSyncId');
      }
      return;
    }

    final payload = change.payload ?? const <String, dynamic>{};
    final originalSyncId =
        payload['originalTransactionSyncId'] as String?;
    if (refundTx == null ||
        originalSyncId == null ||
        originalSyncId.isEmpty) {
      logger.info('SyncEngine', 'pull: 退款关联 $refundSyncId 的流水未就绪,跳过');
      return;
    }
    final originalTx = await (db.select(db.transactions)
          ..where((t) => t.syncId.equals(originalSyncId)))
        .getSingleOrNull();
    if (originalTx == null) {
      logger.info('SyncEngine', 'pull: 退款关联 $refundSyncId 的原账单未就绪,跳过');
      return;
    }
    await (db.update(db.transactions)
          ..where((t) => t.id.equals(refundTx.id)))
        .write(TransactionsCompanion(
      refundOfTxId: d.Value(originalTx.id),
    ));
    await bindCustomSyncId(
        db, kRefundLinkSyncEntity, refundTx.id, refundSyncId);
    await changeTracker.recordPulledFromServer(
      entityType: kRefundLinkSyncEntity,
      entityId: refundTx.id,
      entitySyncId: refundSyncId,
      ledgerId: refundTx.ledgerId,
    );
    logger.debug('SyncEngine', 'pull: 写入退款关联 $refundSyncId');
  }

  Future<void> _applyReimbursementLinkSyncChange(
      BeeCountCloudSyncChange change) async {
    final incomeSyncId = change.entitySyncId;
    final incomeTx = await (db.select(db.transactions)
          ..where((t) => t.syncId.equals(incomeSyncId)))
        .getSingleOrNull();

    if (change.action == 'delete') {
      if (incomeTx != null && incomeTx.reimbursementOfTxId != null) {
        await (db.update(db.transactions)
              ..where((t) => t.id.equals(incomeTx.id)))
            .write(const TransactionsCompanion(
          reimbursementOfTxId: d.Value(null),
        ));
        logger.debug('SyncEngine', 'pull: 清除报销关联 $incomeSyncId');
      }
      return;
    }

    final payload = change.payload ?? const <String, dynamic>{};
    final originalSyncId =
        payload['originalTransactionSyncId'] as String?;
    if (incomeTx == null ||
        originalSyncId == null ||
        originalSyncId.isEmpty) {
      logger.info('SyncEngine', 'pull: 报销关联 $incomeSyncId 的流水未就绪,跳过');
      return;
    }
    final originalTx = await (db.select(db.transactions)
          ..where((t) => t.syncId.equals(originalSyncId)))
        .getSingleOrNull();
    if (originalTx == null) {
      logger.info('SyncEngine', 'pull: 报销关联 $incomeSyncId 的原账单未就绪,跳过');
      return;
    }
    await (db.update(db.transactions)
          ..where((t) => t.id.equals(incomeTx.id)))
        .write(TransactionsCompanion(
      reimbursementOfTxId: d.Value(originalTx.id),
    ));
    await bindCustomSyncId(
        db, kReimbursementLinkSyncEntity, incomeTx.id, incomeSyncId);
    await changeTracker.recordPulledFromServer(
      entityType: kReimbursementLinkSyncEntity,
      entityId: incomeTx.id,
      entitySyncId: incomeSyncId,
      ledgerId: incomeTx.ledgerId,
    );
    logger.debug('SyncEngine', 'pull: 写入报销关联 $incomeSyncId');
  }

  Future<void> _applyBudgetTrackConfigSyncChange(
      BeeCountCloudSyncChange change) async {
    if (change.action == 'delete') return;
    final payload = change.payload ?? const <String, dynamic>{};
    final localLedgerId =
        await _resolveLedgerIdBySyncId(payload['ledgerSyncId'] as String?);
    if (localLedgerId == null) {
      logger.info('SyncEngine', 'pull: 预算追踪配置的账本未就绪,跳过');
      return;
    }

    final hidden = <int>{};
    final hiddenRaw = payload['hiddenCategoryBudgetSyncIds'];
    if (hiddenRaw is List) {
      for (final item in hiddenRaw) {
        if (item is! String || item.isEmpty) continue;
        final id = await _customBudgetLocalId(item);
        if (id != null) hidden.add(id);
      }
    }

    final custom = <Map<String, dynamic>>[];
    final customRaw = payload['customBudgets'];
    if (customRaw is List) {
      for (final e in customRaw) {
        if (e is! Map) continue;
        final item = Map<String, dynamic>.from(e);
        final id = (item['id'] ?? '').toString();
        final name = (item['name'] ?? '').toString().trim();
        final rawAmount = item['amount'];
        final amount = rawAmount is num
            ? rawAmount.toDouble()
            : double.tryParse('${rawAmount ?? ''}');
        if (id.isEmpty || name.isEmpty || amount == null || amount <= 0) {
          continue;
        }
        final categorySyncId = item['categorySyncId'] as String?;
        final categoryName = (item['categoryName'] as String?)?.trim();
        var categoryId = await _resolveCategoryIdBySyncId(categorySyncId);
        if (categoryId == null &&
            categoryName != null &&
            categoryName.isNotEmpty) {
          categoryId = await _resolveCategoryId(categoryName: categoryName);
        }
        custom.add({
          'id': id,
          'name': name,
          'amount': amount,
          'period': item['period'] == 'monthly' ? 'monthly' : 'daily',
          'categoryId': categoryId,
          'categoryName': categoryName,
        });
      }
    }

    final prefs = await SharedPreferences.getInstance();
    final localConfig = {
      'showDaily': payload['showDaily'] != false,
      'hiddenCategoryBudgetIds': hidden.toList()..sort(),
      'customBudgets': custom,
    };
    await prefs.setString(
      '$_kBudgetTrackConfigPrefPrefix$localLedgerId',
      jsonEncode(localConfig),
    );
    await bindCustomSyncId(db, kBudgetTrackConfigSyncEntity, localLedgerId,
        change.entitySyncId);
    await changeTracker.recordPulledFromServer(
      entityType: kBudgetTrackConfigSyncEntity,
      entityId: localLedgerId,
      entitySyncId: change.entitySyncId,
      ledgerId: localLedgerId,
    );
    logger.debug('SyncEngine',
        'pull: 应用预算追踪配置 (隐藏 ${hidden.length}, 自定义 ${custom.length})');
  }

  Future<void> _applyMerchantMemorySyncChange(
      BeeCountCloudSyncChange change) async {
    final payload = change.payload ?? const <String, dynamic>{};
    final localLedgerId =
        await _resolveLedgerIdBySyncId(payload['ledgerSyncId'] as String?);
    if (localLedgerId == null) {
      logger.info('SyncEngine', 'pull: 商家分类记忆的账本未就绪,跳过');
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    Map<String, dynamic> data = <String, dynamic>{};
    final raw = prefs.getString(_kMerchantMemoryPrefsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) data = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }

    if (change.action == 'delete') {
      data.remove('$localLedgerId');
      await prefs.setString(_kMerchantMemoryPrefsKey, jsonEncode(data));
      return;
    }

    final ledgerMap = <String, dynamic>{};
    final entries = payload['entries'];
    if (entries is Map) {
      for (final entry in entries.entries) {
        final value = entry.value;
        if (value is! Map) continue;
        final categorySyncId = value['categorySyncId'] as String?;
        final name = (value['name'] ?? '').toString().trim();
        var categoryId = await _resolveCategoryIdBySyncId(categorySyncId);
        if (categoryId == null && name.isNotEmpty) {
          categoryId = await _resolveCategoryId(categoryName: name);
        }
        if (categoryId == null || categoryId <= 0) continue;
        final tsRaw = value['ts'];
        ledgerMap[entry.key.toString()] = {
          'id': categoryId,
          'name': name,
          'ts': tsRaw is num ? tsRaw.toInt() : 0,
        };
      }
    }
    data['$localLedgerId'] = ledgerMap;
    await prefs.setString(_kMerchantMemoryPrefsKey, jsonEncode(data));
    await bindCustomSyncId(db, kMerchantMemorySyncEntity, localLedgerId,
        change.entitySyncId);
    await changeTracker.recordPulledFromServer(
      entityType: kMerchantMemorySyncEntity,
      entityId: localLedgerId,
      entitySyncId: change.entitySyncId,
      ledgerId: localLedgerId,
    );
    logger.debug(
        'SyncEngine', 'pull: 应用商家分类记忆 ${ledgerMap.length} 条');
  }

  // ==================== 旧数据补登（升级后首次同步） ====================

  /// 老版本（v0.6 及以前）的本地预算转移 / 借贷记录 / 预算排序没有 syncId
  /// 映射，也没有 local_changes。升级后首次 push 前补登一条 upsert，让云端
  /// 事件日志拿到完整数据。已映射（含从云端拉回）的实体跳过，不会重复推。
  Future<void> _backfillCustomEntities(int ledgerIdInt) async {
    if (ledgerIdInt <= 0) return;
    try {
      final transfers = await db.customSelect(
        'SELECT t.id FROM budget_transfers t '
        'LEFT JOIN sync_entity_ids s ON s.entity_type = ? AND s.local_id = t.id '
        'WHERE t.ledger_id = ? AND s.sync_id IS NULL',
        variables: [
          d.Variable<String>(_kBudgetTransferEntity),
          d.Variable<int>(ledgerIdInt),
        ],
      ).get();
      for (final row in transfers) {
        final id = (row.data['id'] as num).toInt();
        final syncId = await ensureCustomSyncId(db, _kBudgetTransferEntity, id);
        await changeTracker.recordLedgerChange(
          entityType: _kBudgetTransferEntity,
          entityId: id,
          entitySyncId: syncId,
          ledgerId: ledgerIdInt,
          action: 'create',
        );
      }
    } catch (e, st) {
      logger.warning('SyncEngine', '预算转移补登失败(降级跳过): $e', st);
    }

    try {
      final loans = await db.customSelect(
        'SELECT l.id FROM loan_records l '
        'LEFT JOIN sync_entity_ids s ON s.entity_type = ? AND s.local_id = l.id '
        'WHERE l.ledger_id = ? AND s.sync_id IS NULL',
        variables: [
          d.Variable<String>(_kLoanRecordEntity),
          d.Variable<int>(ledgerIdInt),
        ],
      ).get();
      for (final row in loans) {
        final id = (row.data['id'] as num).toInt();
        final syncId = await ensureCustomSyncId(db, _kLoanRecordEntity, id);
        await changeTracker.recordLedgerChange(
          entityType: _kLoanRecordEntity,
          entityId: id,
          entitySyncId: syncId,
          ledgerId: ledgerIdInt,
          action: 'create',
        );
      }
    } catch (e, st) {
      logger.warning('SyncEngine', '借贷记录补登失败(降级跳过): $e', st);
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final order = prefs.getStringList('budget_order_$ledgerIdInt');
      if (order != null && order.isNotEmpty) {
        final existing = await lookupCustomSyncId(
            db, _kBudgetOrderEntity, ledgerIdInt);
        if (existing == null) {
          final syncId =
              await ensureCustomSyncId(db, _kBudgetOrderEntity, ledgerIdInt);
          await changeTracker.recordLedgerChange(
            entityType: _kBudgetOrderEntity,
            entityId: ledgerIdInt,
            entitySyncId: syncId,
            ledgerId: ledgerIdInt,
            action: 'upsert',
          );
        }
      }
    } catch (e, st) {
      logger.warning('SyncEngine', '预算排序补登失败(降级跳过): $e', st);
    }

    // v0.9.16：V0.9.15 的退款关联只存本地 refund_of_tx_id，升级后补登。
    try {
      final links = await db.customSelect(
        'SELECT t.id, t.sync_id FROM transactions t '
        'LEFT JOIN sync_entity_ids s ON s.entity_type = ? AND s.local_id = t.id '
        'WHERE t.ledger_id = ? AND t.refund_of_tx_id IS NOT NULL '
        'AND t.sync_id IS NOT NULL AND s.sync_id IS NULL '
        'AND EXISTS (SELECT 1 FROM transactions o WHERE o.id = t.refund_of_tx_id)',
        variables: [
          d.Variable<String>(kRefundLinkSyncEntity),
          d.Variable<int>(ledgerIdInt),
        ],
      ).get();
      for (final row in links) {
        final id = (row.data['id'] as num).toInt();
        final syncId = row.data['sync_id'] as String;
        await bindCustomSyncId(db, kRefundLinkSyncEntity, id, syncId);
        await changeTracker.recordLedgerChange(
          entityType: kRefundLinkSyncEntity,
          entityId: id,
          entitySyncId: syncId,
          ledgerId: ledgerIdInt,
          action: 'upsert',
        );
      }
    } catch (e, st) {
      logger.warning('SyncEngine', '退款关联补登失败(降级跳过): $e', st);
    }

    // v44：报销到账关联同理补登。
    try {
      final links = await db.customSelect(
        'SELECT t.id, t.sync_id FROM transactions t '
        'LEFT JOIN sync_entity_ids s ON s.entity_type = ? AND s.local_id = t.id '
        'WHERE t.ledger_id = ? AND t.reimbursement_of_tx_id IS NOT NULL '
        'AND t.sync_id IS NOT NULL AND s.sync_id IS NULL '
        'AND EXISTS (SELECT 1 FROM transactions o WHERE o.id = t.reimbursement_of_tx_id)',
        variables: [
          d.Variable<String>(kReimbursementLinkSyncEntity),
          d.Variable<int>(ledgerIdInt),
        ],
      ).get();
      for (final row in links) {
        final id = (row.data['id'] as num).toInt();
        final syncId = row.data['sync_id'] as String;
        await bindCustomSyncId(db, kReimbursementLinkSyncEntity, id, syncId);
        await changeTracker.recordLedgerChange(
          entityType: kReimbursementLinkSyncEntity,
          entityId: id,
          entitySyncId: syncId,
          ledgerId: ledgerIdInt,
          action: 'upsert',
        );
      }
    } catch (e, st) {
      logger.warning('SyncEngine', '报销关联补登失败(降级跳过): $e', st);
    }

    // V0.9 预算追踪配置：以前只存本机 prefs，升级后补登。
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(
          '$_kBudgetTrackConfigPrefPrefix$ledgerIdInt');
      if (raw != null && raw.isNotEmpty) {
        final existing = await lookupCustomSyncId(
            db, kBudgetTrackConfigSyncEntity, ledgerIdInt);
        if (existing == null) {
          final syncId = await ensureCustomSyncId(
              db, kBudgetTrackConfigSyncEntity, ledgerIdInt);
          await changeTracker.recordLedgerChange(
            entityType: kBudgetTrackConfigSyncEntity,
            entityId: ledgerIdInt,
            entitySyncId: syncId,
            ledgerId: ledgerIdInt,
            action: 'upsert',
          );
        }
      }
    } catch (e, st) {
      logger.warning('SyncEngine', '预算追踪配置补登失败(降级跳过): $e', st);
    }

    // V0.9.5 商家 → 分类记忆：以前只存本机 prefs，升级后补登。
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kMerchantMemoryPrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        final ledgerRaw =
            decoded is Map ? decoded['$ledgerIdInt'] : null;
        if (ledgerRaw is Map && ledgerRaw.isNotEmpty) {
          final existing = await lookupCustomSyncId(
              db, kMerchantMemorySyncEntity, ledgerIdInt);
          if (existing == null) {
            final syncId = await ensureCustomSyncId(
                db, kMerchantMemorySyncEntity, ledgerIdInt);
            await changeTracker.recordLedgerChange(
              entityType: kMerchantMemorySyncEntity,
              entityId: ledgerIdInt,
              entitySyncId: syncId,
              ledgerId: ledgerIdInt,
              action: 'upsert',
            );
          }
        }
      }
    } catch (e, st) {
      logger.warning('SyncEngine', '商家分类记忆补登失败(降级跳过): $e', st);
    }
  }

  // ==================== 手动全量下载后的自定义实体回放 ====================

  /// `/sync/full` 快照不含自定义实体；手动「从云端下载」水合完快照后，从
  /// 事件日志补放这些类型（幂等）。普通新设备登录的 pull(since=0) 本身就会
  /// 应用它们，不需要再走这里。
  Future<int> _replayCustomEntitiesFromLog() async {
    // 本地已有自定义实体/映射时无需回放：新设备在 pull(0) 时已恢复；已有
    // 设备本地本来就有。只有“本地没有、但云端事件日志可能有”（例如旧版
    // 本机同步时忽略了自定义类型）才需要从事件日志补放一次。
    final local = await db.customSelect(
      'SELECT '
      '(SELECT COUNT(*) FROM sync_entity_ids '
      '  WHERE entity_type IN (?, ?, ?)) AS maps, '
      '(SELECT COUNT(*) FROM budget_transfers) AS transfers, '
      '(SELECT COUNT(*) FROM loan_records) AS loans',
      variables: [
        d.Variable<String>(_kBudgetTransferEntity),
        d.Variable<String>(_kLoanRecordEntity),
        d.Variable<String>(_kBudgetOrderEntity),
      ],
    ).getSingle();
    final prefs = await SharedPreferences.getInstance();
    final hasOrder = prefs
        .getKeys()
        .any((k) => k.startsWith('budget_order_') && (prefs.getStringList(k)?.isNotEmpty ?? false));
    final oldCustomPresent =
        ((local.data['maps'] as num?)?.toInt() ?? 0) > 0 ||
            ((local.data['transfers'] as num?)?.toInt() ?? 0) > 0 ||
            ((local.data['loans'] as num?)?.toInt() ?? 0) > 0 ||
            hasOrder;
    // v0.9.16 新增类型：已有旧自定义数据的设备升级后，如果本地还没有这些
    // 新数据的映射/偏好，也要回放一次事件日志把它们补回来。
    final newMaps = await db.customSelect(
      'SELECT COUNT(*) AS c FROM sync_entity_ids '
      'WHERE entity_type IN (?, ?, ?)',
      variables: [
        d.Variable<String>(kRefundLinkSyncEntity),
        d.Variable<String>(kBudgetTrackConfigSyncEntity),
        d.Variable<String>(kMerchantMemorySyncEntity),
      ],
    ).getSingle();
    final hasRefundLink = await db.customSelect(
      'SELECT COUNT(*) AS c FROM transactions WHERE refund_of_tx_id IS NOT NULL',
    ).getSingle();
    final hasReimbursementLink = await db.customSelect(
      'SELECT COUNT(*) AS c FROM transactions WHERE reimbursement_of_tx_id IS NOT NULL',
    ).getSingle();
    final hasBudgetTrack = prefs.getKeys().any((k) =>
        k.startsWith(_kBudgetTrackConfigPrefPrefix) &&
        (prefs.getString(k)?.isNotEmpty ?? false));
    final merchantRaw = prefs.getString(_kMerchantMemoryPrefsKey);
    final hasMerchant = merchantRaw != null && merchantRaw.isNotEmpty;
    final newCustomPresent =
        ((newMaps.data['c'] as num?)?.toInt() ?? 0) > 0 ||
            ((hasRefundLink.data['c'] as num?)?.toInt() ?? 0) > 0 ||
            ((hasReimbursementLink.data['c'] as num?)?.toInt() ?? 0) > 0 ||
            hasBudgetTrack ||
            hasMerchant;
    if (oldCustomPresent && newCustomPresent) {
      return 0;
    }
    var since = 0;
    var applied = 0;
    var pages = 0;
    while (true) {
      final page = await provider.pullRestorePage(since: since, limit: 500);
      for (final change in page.changes) {
        if (!_isCustomSyncEntity(change.entityType)) continue;
        try {
          await _applyCustomEntity(change);
          applied++;
        } catch (e, st) {
          logger.warning('SyncEngine',
              '自定义实体回放失败 ${change.entityType}/${change.entitySyncId}: $e', st);
        }
      }
      pages++;
      if (!page.hasMore || page.changes.isEmpty || pages > 2000) break;
      final next = page.serverCursor;
      if (next <= since) break;
      since = next;
    }
    if (applied > 0) {
      logger.info('SyncEngine', '手动下载后回放自定义实体 $applied 条');
    }
    return applied;
  }


  /// 已有设备新增账本（或共享加入）时只走 /sync/full 快照，可能跳过该账本
  /// 的历史原始 change。快照只有旧 projection 字段，这里对目标账本补放
  /// 携带扩展信息的原始 change：预算扩展字段 / 交易报销字段 / 自定义实体。
  /// 仅由 bootstrap 的“新账本水合”调用，按事件顺序重放到最终状态。
  Future<int> replayLedgerExtras(Set<String> ledgerSyncIds) async {
    if (ledgerSyncIds.isEmpty) return 0;
    const sensitiveTypes = {
      'budget',
      'transaction',
      'budget_transfer',
      'loan_record',
      'budget_order',
      kRefundLinkSyncEntity,
      kReimbursementLinkSyncEntity,
      kBudgetTrackConfigSyncEntity,
      kMerchantMemorySyncEntity,
      kProjectSyncEntity,
      kSlipSyncEntity,
      kTxRelationSyncEntity,
      kTxLinkSyncEntity,
    };
    var since = 0;
    var applied = 0;
    var pages = 0;
    while (true) {
      final page = await provider.pullRestorePage(since: since, limit: 500);
      for (final change in page.changes) {
        if (!sensitiveTypes.contains(change.entityType)) continue;
        if (!ledgerSyncIds.contains(change.ledgerId)) continue;
        try {
          final ok = await applyRemoteChange(change, authoritative: true);
          if (ok) applied++;
        } catch (e, st) {
          logger.warning('SyncEngine',
              '新账本原始 change 补放失败 ${change.entityType}/${change.entitySyncId}: $e', st);
        }
      }
      pages++;
      if (!page.hasMore || page.changes.isEmpty || pages > 2000) break;
      final next = page.serverCursor;
      if (next <= since) break;
      since = next;
    }
    if (applied > 0) {
      logger.info('SyncEngine', '新账本水合后补放原始 change $applied 条');
    }
    return applied;
  }
}
