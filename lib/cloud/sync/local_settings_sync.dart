import '../../data/db.dart';
import '../../data/repositories/local/custom_sync_ids.dart';
import 'change_tracker.dart';
import 'custom_sync_types.dart';

/// 本地异步保存的“非表数据”（预算追踪配置 / 商家分类记忆 / 退款关联）需要
/// 在改动时登记一条 ledger-scoped 自定义实体变更，交给 SyncEngine 通过
/// `sync_changes` 事件日志备份。纯本地写失败不应该影响主流程，调用方负责
/// try/catch。

/// 预算追踪配置已改：按账本登记 upsert。
Future<void> markBudgetTrackConfigChanged(
  BeeDatabase db,
  int ledgerId,
) async {
  final syncId = await ensureCustomSyncId(
    db,
    kBudgetTrackConfigSyncEntity,
    ledgerId,
  );
  await ChangeTracker(db).recordLedgerChange(
    entityType: kBudgetTrackConfigSyncEntity,
    entityId: ledgerId,
    entitySyncId: syncId,
    ledgerId: ledgerId,
    action: 'upsert',
  );
}

/// 商家 → 分类记忆已改：按账本登记 upsert（整个账本的记忆表一起同步）。
Future<void> markMerchantMemoryChanged(
  BeeDatabase db,
  int ledgerId,
) async {
  final syncId = await ensureCustomSyncId(
    db,
    kMerchantMemorySyncEntity,
    ledgerId,
  );
  await ChangeTracker(db).recordLedgerChange(
    entityType: kMerchantMemorySyncEntity,
    entityId: ledgerId,
    entitySyncId: syncId,
    ledgerId: ledgerId,
    action: 'upsert',
  );
}

/// 新建退款收入：登记退款关联 upsert。entitySyncId 直接复用退款流水自己的
/// syncId，省掉额外的本地映射表；退款流水删除时用同一个 syncId 登记 delete。
Future<void> markRefundLinkChanged(
  BeeDatabase db,
  Transaction refundTx,
) async {
  final syncId = refundTx.syncId;
  if (syncId == null || syncId.isEmpty) return;
  await bindCustomSyncId(db, kRefundLinkSyncEntity, refundTx.id, syncId);
  await ChangeTracker(db).recordLedgerChange(
    entityType: kRefundLinkSyncEntity,
    entityId: refundTx.id,
    entitySyncId: syncId,
    ledgerId: refundTx.ledgerId,
    action: 'upsert',
  );
}

/// 退款收入被删除：登记退款关联 delete，让其他设备清掉 refund_of_tx_id。
Future<void> markRefundLinkDeleted(
  BeeDatabase db,
  Transaction refundTx,
) async {
  final syncId = refundTx.syncId;
  if (syncId == null || syncId.isEmpty) return;
  await ChangeTracker(db).recordLedgerChange(
    entityType: kRefundLinkSyncEntity,
    entityId: refundTx.id,
    entitySyncId: syncId,
    ledgerId: refundTx.ledgerId,
    action: 'delete',
  );
}

/// v44 新建/更新报销到账收入：登记报销关联 upsert。entitySyncId 复用该收入
/// 流水自己的 syncId。
Future<void> markReimbursementLinkChanged(
  BeeDatabase db,
  Transaction incomeTx,
) async {
  final syncId = incomeTx.syncId;
  if (syncId == null || syncId.isEmpty) return;
  await bindCustomSyncId(db, kReimbursementLinkSyncEntity, incomeTx.id, syncId);
  await ChangeTracker(db).recordLedgerChange(
    entityType: kReimbursementLinkSyncEntity,
    entityId: incomeTx.id,
    entitySyncId: syncId,
    ledgerId: incomeTx.ledgerId,
    action: 'upsert',
  );
}

/// 报销到账收入被删除：登记报销关联 delete，让其他设备清掉关联列。
Future<void> markReimbursementLinkDeleted(
  BeeDatabase db,
  Transaction incomeTx,
) async {
  final syncId = incomeTx.syncId;
  if (syncId == null || syncId.isEmpty) return;
  await ChangeTracker(db).recordLedgerChange(
    entityType: kReimbursementLinkSyncEntity,
    entityId: incomeTx.id,
    entitySyncId: syncId,
    ledgerId: incomeTx.ledgerId,
    action: 'delete',
  );
}

// ==================== v45：项目 / 报销单 / 交易关联 / 通用关联 ====================

/// 项目新建或修改：登记 project upsert。
Future<void> markProjectChanged(BeeDatabase db, int projectId) async {
  final row = await (db.select(db.projects)
        ..where((p) => p.id.equals(projectId)))
      .getSingleOrNull();
  final syncId = row?.syncId;
  if (row == null || syncId == null || syncId.isEmpty) return;
  await bindCustomSyncId(db, kProjectSyncEntity, projectId, syncId);
  await ChangeTracker(db).recordLedgerChange(
    entityType: kProjectSyncEntity,
    entityId: projectId,
    entitySyncId: syncId,
    ledgerId: row.ledgerId,
    action: 'upsert',
  );
}

/// 项目被删除：登记 delete，让其他设备从列表移除（流水保留，projectId 由对端
/// 在 apply delete 时清空）。
Future<void> markProjectDeleted(
    BeeDatabase db, int projectId, String syncId, int ledgerId) async {
  if (syncId.isEmpty) return;
  await ChangeTracker(db).recordLedgerChange(
    entityType: kProjectSyncEntity,
    entityId: projectId,
    entitySyncId: syncId,
    ledgerId: ledgerId,
    action: 'delete',
  );
}

/// 报销单新建或修改：登记 reimbursement_slip upsert。
Future<void> markSlipChanged(BeeDatabase db, int slipId) async {
  final row = await (db.select(db.reimbursementSlips)
        ..where((s) => s.id.equals(slipId)))
      .getSingleOrNull();
  final syncId = row?.syncId;
  if (row == null || syncId == null || syncId.isEmpty) return;
  await bindCustomSyncId(db, kSlipSyncEntity, slipId, syncId);
  await ChangeTracker(db).recordLedgerChange(
    entityType: kSlipSyncEntity,
    entityId: slipId,
    entitySyncId: syncId,
    ledgerId: row.ledgerId,
    action: 'upsert',
  );
}

/// 报销单被删除：登记 delete。
Future<void> markSlipDeleted(
    BeeDatabase db, int slipId, String syncId, int ledgerId) async {
  if (syncId.isEmpty) return;
  await ChangeTracker(db).recordLedgerChange(
    entityType: kSlipSyncEntity,
    entityId: slipId,
    entitySyncId: syncId,
    ledgerId: ledgerId,
    action: 'delete',
  );
}

/// 交易的项目 / 报销单 / 父子关系 / 优惠发生变化：登记 transaction_relation upsert。
/// entitySyncId 复用该流水自己的 syncId（与退款/报销关联同一套思路）。
Future<void> markTxRelationChanged(BeeDatabase db, Transaction tx) async {
  final syncId = tx.syncId;
  if (syncId == null || syncId.isEmpty) return;
  await bindCustomSyncId(db, kTxRelationSyncEntity, tx.id, syncId);
  await ChangeTracker(db).recordLedgerChange(
    entityType: kTxRelationSyncEntity,
    entityId: tx.id,
    entitySyncId: syncId,
    ledgerId: tx.ledgerId,
    action: 'upsert',
  );
}

/// 通用关联新建 / 删除。
Future<void> markTxLinkChanged(BeeDatabase db, int linkId, String action) async {  final row = await (db.select(db.transactionLinks)
        ..where((l) => l.id.equals(linkId)))
      .getSingleOrNull();
  final syncId = row?.syncId;
  if (row == null || syncId == null || syncId.isEmpty) return;
  await bindCustomSyncId(db, kTxLinkSyncEntity, linkId, syncId);
  await ChangeTracker(db).recordLedgerChange(
    entityType: kTxLinkSyncEntity,
    entityId: linkId,
    entitySyncId: syncId,
    ledgerId: row.ledgerId,
    action: action,
  );
}
/// 带关联/优惠信息的流水被删除：登记 transaction_relation delete，让其他设备
/// 清掉无主关系记录。
Future<void> markTxRelationDeleted(BeeDatabase db, Transaction tx) async {
  final syncId = tx.syncId;
  if (syncId == null || syncId.isEmpty) return;
  await ChangeTracker(db).recordLedgerChange(
    entityType: kTxRelationSyncEntity,
    entityId: tx.id,
    entitySyncId: syncId,
    ledgerId: tx.ledgerId,
    action: 'delete',
  );
}
