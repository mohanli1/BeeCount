import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../db.dart';

const _uuid = Uuid();

/// v42 本地实体 ↔ 云端 syncId 映射（仅用于 v0.6 后新增的本地原生实体：
/// `budget_transfer` / `loan_record`）。
///
/// 这些实体在云端没有 projection 表，直接借 BeeCount Cloud 的 `sync_changes`
/// 事件日志做备份：push 时用这里的 syncId 作为 `entity_sync_id`，pull/replay
/// 时再按 syncId 找回（或新建）本地行。映射独立成表，避免改动既有 raw 表
/// 结构，也让旧库升级无需回填原始表字段。
Future<String> ensureCustomSyncId(
  BeeDatabase db,
  String entityType,
  int localId,
) async {
  final rows = await db.customSelect(
    'SELECT sync_id FROM sync_entity_ids '
    'WHERE entity_type = ? AND local_id = ?',
    variables: [Variable<String>(entityType), Variable<int>(localId)],
  ).get();
  if (rows.isNotEmpty) {
    final existing = rows.first.data['sync_id'] as String?;
    if (existing != null && existing.isNotEmpty) return existing;
  }
  final syncId = _uuid.v4();
  await bindCustomSyncId(db, entityType, localId, syncId);
  return syncId;
}

/// 用 syncId 查本地行 id；未映射返回 null。
Future<int?> lookupCustomLocalId(
  BeeDatabase db,
  String entityType,
  String syncId,
) async {
  final rows = await db.customSelect(
    'SELECT local_id FROM sync_entity_ids '
    'WHERE entity_type = ? AND sync_id = ?',
    variables: [Variable<String>(entityType), Variable<String>(syncId)],
  ).get();
  if (rows.isEmpty) return null;
  return (rows.first.data['local_id'] as num?)?.toInt();
}

/// 用本地行 id 查 syncId；未映射返回 null。
Future<String?> lookupCustomSyncId(
  BeeDatabase db,
  String entityType,
  int localId,
) async {
  final rows = await db.customSelect(
    'SELECT sync_id FROM sync_entity_ids '
    'WHERE entity_type = ? AND local_id = ?',
    variables: [Variable<String>(entityType), Variable<int>(localId)],
  ).get();
  if (rows.isEmpty) return null;
  return rows.first.data['sync_id'] as String?;
}

/// 写入/更新映射（同一 syncId 或同一 localId 只保留一条）。
Future<void> bindCustomSyncId(
  BeeDatabase db,
  String entityType,
  int localId,
  String syncId,
) async {
  await db.customUpdate(
    'DELETE FROM sync_entity_ids '
    'WHERE entity_type = ? AND (sync_id = ? OR local_id = ?)',
    variables: [
      Variable<String>(entityType),
      Variable<String>(syncId),
      Variable<int>(localId),
    ],
    updates: const {},
  );
  await db.customInsert(
    'INSERT INTO sync_entity_ids (entity_type, local_id, sync_id) '
    'VALUES (?, ?, ?)',
    variables: [
      Variable<String>(entityType),
      Variable<int>(localId),
      Variable<String>(syncId),
    ],
    updates: const {},
  );
}
