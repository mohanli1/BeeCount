part of 'sync_engine.dart';

/// v45：项目 / 报销单 / 交易关联 / 通用关联 的云端事件日志序列化与落库。
///
/// 服务端没有这些实体的 projection 列，全部走 `sync_changes` 事件日志透传
/// （与退款关联、报销关联同一套机制），因此服务端无需改表结构。
extension SyncEngineV45Ext on SyncEngine {
  // ==================== 序列化（push） ====================

  Future<Map<String, dynamic>> serializeProjectV45(int entityId) async {
    final p = await (db.select(db.projects)
          ..where((x) => x.id.equals(entityId)))
        .getSingleOrNull();
    if (p == null) return <String, dynamic>{};
    return {
      'syncId': p.syncId,
      'ledgerSyncId': await _customLedgerSyncId(p.ledgerId),
      'name': p.name,
      'color': p.color,
      'icon': p.icon,
      'sortOrder': p.sortOrder,
      'archived': p.archived,
      'createdAt': p.createdAt.toUtc().toIso8601String(),
      'updatedAt': p.updatedAt.toUtc().toIso8601String(),
    };
  }

  Future<Map<String, dynamic>> serializeSlipV45(int entityId) async {
    final s = await (db.select(db.reimbursementSlips)
          ..where((x) => x.id.equals(entityId)))
        .getSingleOrNull();
    if (s == null) return <String, dynamic>{};
    return {
      'syncId': s.syncId,
      'ledgerSyncId': await _customLedgerSyncId(s.ledgerId),
      'name': s.name,
      'status': s.status,
      'createdAt': s.createdAt.toUtc().toIso8601String(),
      'updatedAt': s.updatedAt.toUtc().toIso8601String(),
      'settledAt': s.settledAt?.toUtc().toIso8601String(),
    };
  }

  Future<Map<String, dynamic>> serializeTxRelationV45(int txId) async {
    final tx = await (db.select(db.transactions)
          ..where((t) => t.id.equals(txId)))
        .getSingleOrNull();
    if (tx == null) return <String, dynamic>{};
    String? projectSyncId;
    if (tx.projectId != null) {
      final p = await (db.select(db.projects)
            ..where((x) => x.id.equals(tx.projectId!)))
          .getSingleOrNull();
      projectSyncId = p?.syncId;
    }
    String? slipSyncId;
    if (tx.slipId != null) {
      final s = await (db.select(db.reimbursementSlips)
            ..where((x) => x.id.equals(tx.slipId!)))
          .getSingleOrNull();
      slipSyncId = s?.syncId;
    }
    String? parentSyncId;
    if (tx.parentTxId != null) {
      final parent = await (db.select(db.transactions)
            ..where((t) => t.id.equals(tx.parentTxId!)))
          .getSingleOrNull();
      parentSyncId = parent?.syncId;
    }
    return {
      'txSyncId': tx.syncId,
      'projectSyncId': projectSyncId,
      'slipSyncId': slipSyncId,
      'parentTxSyncId': parentSyncId,
      'relationKind': tx.relationKind,
      'discount': tx.discountAmount,
    };
  }

  Future<Map<String, dynamic>> serializeTxLinkV45(int linkId) async {
    final l = await (db.select(db.transactionLinks)
          ..where((x) => x.id.equals(linkId)))
        .getSingleOrNull();
    if (l == null) return <String, dynamic>{};
    final source = await (db.select(db.transactions)
          ..where((t) => t.id.equals(l.sourceTxId)))
        .getSingleOrNull();
    final target = await (db.select(db.transactions)
          ..where((t) => t.id.equals(l.targetTxId)))
        .getSingleOrNull();
    return {
      'syncId': l.syncId,
      'ledgerSyncId': await _customLedgerSyncId(l.ledgerId),
      'sourceTxSyncId': source?.syncId,
      'targetTxSyncId': target?.syncId,
    };
  }

  // ==================== 落库（pull） ====================

  DateTime? _v45Date(dynamic v) {
    if (v is String && v.isNotEmpty) return DateTime.tryParse(v)?.toLocal();
    return null;
  }

  Future<int?> _v45ProjectLocalId(String? syncId) async {
    if (syncId == null || syncId.isEmpty) return null;
    final row = await (db.select(db.projects)
          ..where((p) => p.syncId.equals(syncId)))
        .getSingleOrNull();
    return row?.id;
  }

  Future<int?> _v45SlipLocalId(String? syncId) async {
    if (syncId == null || syncId.isEmpty) return null;
    final row = await (db.select(db.reimbursementSlips)
          ..where((s) => s.syncId.equals(syncId)))
        .getSingleOrNull();
    return row?.id;
  }

  Future<int?> _v45TxLocalId(String? syncId) async {
    if (syncId == null || syncId.isEmpty) return null;
    final row = await (db.select(db.transactions)
          ..where((t) => t.syncId.equals(syncId)))
        .getSingleOrNull();
    return row?.id;
  }

  Future<void> applyProjectV45(BeeCountCloudSyncChange change) async {
    final syncId = change.entitySyncId;
    final localId = await lookupCustomLocalId(db, kProjectSyncEntity, syncId);
    if (change.action == 'delete') {
      if (localId != null) {
        final txs = await (db.select(db.transactions)
              ..where((t) => t.projectId.equals(localId)))
            .get();
        await (db.update(db.transactions)..where((t) => t.projectId.equals(localId)))
            .write(const TransactionsCompanion(projectId: d.Value(null)));
        for (final tx in txs) {
          final fresh = await (db.select(db.transactions)
                ..where((t) => t.id.equals(tx.id)))
              .getSingleOrNull();
          if (fresh != null) await markTxRelationChanged(db, fresh);
        }
        await (db.delete(db.projects)..where((p) => p.id.equals(localId))).go();
        logger.debug('SyncEngine', 'pull: 删除项目 $syncId');
      }
      return;
    }
    final payload = change.payload ?? const <String, dynamic>{};
    final ledgerId = await _resolveLedgerIdBySyncId(
        payload['ledgerSyncId'] as String?);
    if (ledgerId == null) {
      logger.info('SyncEngine', 'pull: 项目 $syncId 的账本未就绪,跳过');
      return;
    }
    final name = (payload['name'] as String?)?.trim() ?? '';
    if (name.isEmpty) return;
    final color = (payload['color'] as num?)?.toInt();
    final icon = payload['icon'] as String?;
    final sortOrder = (payload['sortOrder'] as num?)?.toInt() ?? 0;
    final archived = payload['archived'] == true;
    final updatedAt = _v45Date(payload['updatedAt']) ?? DateTime.now();
    int local;
    if (localId != null) {
      await (db.update(db.projects)..where((p) => p.id.equals(localId))).write(
        ProjectsCompanion(
          name: d.Value(name),
          color: d.Value(color),
          icon: d.Value(icon),
          sortOrder: d.Value(sortOrder),
          archived: d.Value(archived),
          updatedAt: d.Value(updatedAt),
        ),
      );
      local = localId;
    } else {
      local = await db.into(db.projects).insert(
            ProjectsCompanion.insert(
              ledgerId: ledgerId,
              name: name,
              color: d.Value(color),
              icon: d.Value(icon),
              sortOrder: d.Value(sortOrder),
              archived: d.Value(archived),
              syncId: d.Value(syncId),
              updatedAt: d.Value(updatedAt),
            ),
          );
    }
    await bindCustomSyncId(db, kProjectSyncEntity, local, syncId);
    await changeTracker.recordPulledFromServer(
      entityType: kProjectSyncEntity,
      entityId: local,
      entitySyncId: syncId,
      ledgerId: ledgerId,
    );
  }

  Future<void> applySlipV45(BeeCountCloudSyncChange change) async {
    final syncId = change.entitySyncId;
    final localId = await lookupCustomLocalId(db, kSlipSyncEntity, syncId);
    if (change.action == 'delete') {
      if (localId != null) {
        final txs = await (db.select(db.transactions)
              ..where((t) => t.slipId.equals(localId)))
            .get();
        await (db.update(db.transactions)..where((t) => t.slipId.equals(localId)))
            .write(const TransactionsCompanion(slipId: d.Value(null)));
        for (final tx in txs) {
          // 与本地删单同口径：被解绑的普通支出恢复计入收支/预算；
          // 收款/结清流水由各自的 transaction delete 变更删除，这里不改它们。
          if (tx.type == 'expense' && tx.relationKind != 'slip_settle') {
            await (db.update(db.transactions)..where((t) => t.id.equals(tx.id)))
                .write(const TransactionsCompanion(
              excludeFromStats: d.Value(false),
              excludeFromBudget: d.Value(false),
            ));
          }
          final fresh = await (db.select(db.transactions)
                ..where((t) => t.id.equals(tx.id)))
              .getSingleOrNull();
          if (fresh != null) await markTxRelationChanged(db, fresh);
        }
        await (db.delete(db.reimbursementSlips)
              ..where((s) => s.id.equals(localId)))
            .go();
        logger.debug('SyncEngine', 'pull: 删除报销单 $syncId');
      }
      return;
    }
    final payload = change.payload ?? const <String, dynamic>{};
    final ledgerId = await _resolveLedgerIdBySyncId(
        payload['ledgerSyncId'] as String?);
    if (ledgerId == null) {
      logger.info('SyncEngine', 'pull: 报销单 $syncId 的账本未就绪,跳过');
      return;
    }
    final name = (payload['name'] as String?)?.trim() ?? '';
    if (name.isEmpty) return;
    final status = (payload['status'] as num?)?.toInt() ?? 0;
    final settledAt = _v45Date(payload['settledAt']);
    final createdAt = _v45Date(payload['createdAt']);
    final updatedAt = _v45Date(payload['updatedAt']) ?? DateTime.now();
    int local;
    if (localId != null) {
      await (db.update(db.reimbursementSlips)
            ..where((s) => s.id.equals(localId)))
          .write(
        ReimbursementSlipsCompanion(
          name: d.Value(name),
          status: d.Value(status),
          settledAt: d.Value(settledAt),
          updatedAt: d.Value(updatedAt),
        ),
      );
      local = localId;
    } else {
      local = await db.into(db.reimbursementSlips).insert(
            ReimbursementSlipsCompanion.insert(
              ledgerId: ledgerId,
              name: name,
              status: d.Value(status),
              syncId: d.Value(syncId),
              createdAt: d.Value(createdAt ?? DateTime.now()),
              updatedAt: d.Value(updatedAt),
              settledAt: d.Value(settledAt),
            ),
          );
    }
    await bindCustomSyncId(db, kSlipSyncEntity, local, syncId);
    await changeTracker.recordPulledFromServer(
      entityType: kSlipSyncEntity,
      entityId: local,
      entitySyncId: syncId,
      ledgerId: ledgerId,
    );
  }

  Future<void> applyTxRelationV45(BeeCountCloudSyncChange change) async {
    final txSyncId = change.entitySyncId;
    final tx = await (db.select(db.transactions)
          ..where((t) => t.syncId.equals(txSyncId)))
        .getSingleOrNull();
    if (tx == null) {
      logger.info('SyncEngine', 'pull: 交易关联 $txSyncId 的流水未就绪,跳过');
      return;
    }
    if (change.action == 'delete') {
      // 对端解除了报销单关联：被解绑的支出要同步恢复计入收支/预算，
      // 否则本机会残留“隐形支出”。
      final restoreSlipExclusion = tx.type == 'expense' && tx.slipId != null;
      await (db.update(db.transactions)..where((t) => t.id.equals(tx.id))).write(
        TransactionsCompanion(
          projectId: const d.Value<int?>(null),
          slipId: const d.Value<int?>(null),
          parentTxId: const d.Value<int?>(null),
          relationKind: const d.Value<String?>(null),
          discountAmount: const d.Value<double?>(null),
          excludeFromStats:
              restoreSlipExclusion ? const d.Value(false) : const d.Value.absent(),
          excludeFromBudget:
              restoreSlipExclusion ? const d.Value(false) : const d.Value.absent(),
        ),
      );
    } else {
      final payload = change.payload ?? const <String, dynamic>{};
      final projectId = await _v45ProjectLocalId(
          payload['projectSyncId'] as String?);
      final slipId = await _v45SlipLocalId(payload['slipSyncId'] as String?);
      final parentTxId =
          await _v45TxLocalId(payload['parentTxSyncId'] as String?);
      final relationKind = payload['relationKind'] as String?;
      final discount = (payload['discount'] as num?)?.toDouble();
      await (db.update(db.transactions)..where((t) => t.id.equals(tx.id)))
          .write(
        TransactionsCompanion(
          projectId: d.Value(projectId),
          slipId: d.Value(slipId),
          parentTxId: d.Value(parentTxId),
          relationKind: d.Value(relationKind),
          discountAmount: d.Value(discount),
        ),
      );
    }
    await bindCustomSyncId(db, kTxRelationSyncEntity, tx.id, txSyncId);
    await changeTracker.recordPulledFromServer(
      entityType: kTxRelationSyncEntity,
      entityId: tx.id,
      entitySyncId: txSyncId,
      ledgerId: tx.ledgerId,
    );
  }

  Future<void> applyTxLinkV45(BeeCountCloudSyncChange change) async {
    final syncId = change.entitySyncId;
    final localId = await lookupCustomLocalId(db, kTxLinkSyncEntity, syncId);
    if (change.action == 'delete') {
      if (localId != null) {
        await (db.delete(db.transactionLinks)
              ..where((l) => l.id.equals(localId)))
            .go();
      }
      return;
    }
    final payload = change.payload ?? const <String, dynamic>{};
    final sourceId = await _v45TxLocalId(payload['sourceTxSyncId'] as String?);
    final targetId = await _v45TxLocalId(payload['targetTxSyncId'] as String?);
    if (sourceId == null || targetId == null) {
      logger.info('SyncEngine', 'pull: 通用关联 $syncId 的流水未就绪,跳过');
      return;
    }
    int local;
    if (localId != null) {
      await (db.update(db.transactionLinks)..where((l) => l.id.equals(localId)))
          .write(TransactionLinksCompanion(
        sourceTxId: d.Value(sourceId),
        targetTxId: d.Value(targetId),
      ));
      local = localId;
    } else {
      local = await db.into(db.transactionLinks).insert(
            TransactionLinksCompanion.insert(
              ledgerId: payload['ledgerSyncId'] != null
                  ? (await _resolveLedgerIdBySyncId(
                          payload['ledgerSyncId'] as String?)) ??
                      0
                  : 0,
              sourceTxId: sourceId,
              targetTxId: targetId,
              syncId: d.Value(syncId),
            ),
          );
    }
    await bindCustomSyncId(db, kTxLinkSyncEntity, local, syncId);
    await changeTracker.recordPulledFromServer(
      entityType: kTxLinkSyncEntity,
      entityId: local,
      entitySyncId: syncId,
      ledgerId: 0,
    );
  }
}
