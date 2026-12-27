import 'dart:convert';
import 'package:drift/drift.dart' as d;
import '../data/db.dart';
import '../data/repositories/base_repository.dart';
import '../data/repositories/local/local_repository.dart';
import '../services/data_import_service.dart';
import '../services/transaction/reimburse_flow.dart';
import '../utils/app_localizations_resolver.dart';
import '../data/payment_channels.dart';
import '../services/system/logger_service.dart';

/// 账本交易数据的 JSON 导入导出工具
///
/// 用于云同步时序列化和反序列化交易数据

// --- 字符串清理 ---

/// 清理字符串中的控制字符，防止 JSON 解析错误
String _sanitizeString(String? input) {
  if (input == null) return '';
  // 移除所有控制字符（ASCII 0-31，除了常见的制表符、换行符等）
  // 并替换换行符和制表符为空格
  return input
      .replaceAll(RegExp(r'[\x00-\x08\x0B-\x0C\x0E-\x1F\x7F]'), '')
      .replaceAll('\n', ' ')
      .replaceAll('\r', ' ')
      .replaceAll('\t', ' ')
      .trim();
}

// --- 导出 ---

/// 导出账本交易数据为 JSON 字符串
///
/// [db] - 数据库实例
/// [ledgerId] - 账本ID
///
/// 返回包含以下字段的 JSON：
/// - version: 数据格式版本（当前为8：v46 增加 paymentChannel）
/// - exportedAt: 导出时间戳
/// - ledgerId: 账本ID
/// - ledgerName: 账本名称
/// - currency: 货币
/// - count: 交易条数
/// - accounts: 账户列表（name, type, currency, initialBalance）
/// - categories: 分类列表（name, kind, level, icon, parentName）
/// - tags: 标签列表（name, color）
/// - items: 交易明细（type, amount, categoryName, categoryKind, happenedAt, note, tags）
Future<String> exportTransactionsJson(BeeDatabase db, int ledgerId) async {
  logger.debug('TransactionsJson', '开始导出账本 $ledgerId');

  final txs = await (db.select(db.transactions)
        ..where((t) => t.ledgerId.equals(ledgerId)))
      .get();

  logger.debug('TransactionsJson', '账本 $ledgerId 共有 ${txs.length} 条交易');

  // 稳定排序，避免不同平台/查询导致顺序差异
  txs.sort((a, b) {
    final c = a.happenedAt.compareTo(b.happenedAt);
    if (c != 0) return c;
    return a.id.compareTo(b.id);
  });

  // 获取所有交易的标签（批量查询）
  final txIds = txs.map((t) => t.id).toList();
  final tagsMap = <int, List<Tag>>{}; // transactionId -> tags
  final allUsedTags = <int, Tag>{}; // tagId -> tag（用于导出标签列表）

  if (txIds.isNotEmpty) {
    // 批量查询所有交易的标签关联
    final tagRelations = await (db.select(db.transactionTags)
          ..where((tt) => tt.transactionId.isIn(txIds)))
        .get();

    // 获取所有使用的标签ID
    final usedTagIds = tagRelations.map((r) => r.tagId).toSet();
    if (usedTagIds.isNotEmpty) {
      final tags = await (db.select(db.tags)
            ..where((t) => t.id.isIn(usedTagIds.toList())))
          .get();
      for (final tag in tags) {
        allUsedTags[tag.id] = tag;
      }

      // 构建 transactionId -> tags 映射
      for (final rel in tagRelations) {
        final tag = allUsedTags[rel.tagId];
        if (tag != null) {
          tagsMap.putIfAbsent(rel.transactionId, () => []).add(tag);
        }
      }
    }
  }

  // Map categoryId -> name/kind for used categories
  final usedCatIds = txs.map((t) => t.categoryId).whereType<int>().toSet();
  final cats = <int, Map<String, dynamic>>{};
  final allCategoriesSet = <int>{}; // 存储所有相关分类ID（包括父分类）

  for (final cid in usedCatIds) {
    final c = await (db.select(db.categories)..where((c) => c.id.equals(cid)))
        .getSingleOrNull();
    if (c != null) {
      final sanitizedName = _sanitizeString(c.name);
      cats[cid] = {"name": sanitizedName, "kind": c.kind};
      allCategoriesSet.add(cid);

      // 如果是二级分类，也需要导出其父分类
      if (c.level == 2 && c.parentId != null) {
        allCategoriesSet.add(c.parentId!);
      }
    }
  }

  // v1.15.0: 导出该账本交易中使用的账户（包括转账的toAccountId）
  // 需要在导出 items 之前查询，以便添加账户名称
  final usedAccountIds = <int>{};
  for (final t in txs) {
    if (t.accountId != null) usedAccountIds.add(t.accountId!);
    if (t.toAccountId != null) usedAccountIds.add(t.toAccountId!);
  }
  final accounts = <Account>[];
  final accountIdToName = <int, String>{}; // 账户ID -> 名称映射
  for (final aid in usedAccountIds) {
    final a = await (db.select(db.accounts)..where((a) => a.id.equals(aid)))
        .getSingleOrNull();
    if (a != null) {
      accounts.add(a);
      accountIdToName[a.id] = _sanitizeString(a.name);
    }
  }
  final accountItems = accounts
      .map((a) => {
            'name': _sanitizeString(a.name),
            'type': a.type,
            'currency': a.currency,
            'initialBalance': a.initialBalance,
          })
      .toList();

  // v45：项目 / 报销单 / 通用关联（随快照一起备份，恢复后按 syncId 重新挂接）
  final projects = await (db.select(db.projects)
        ..where((p) => p.ledgerId.equals(ledgerId)))
      .get();
  final projectById = {for (final p in projects) p.id: p};
  final slips = await (db.select(db.reimbursementSlips)
        ..where((s) => s.ledgerId.equals(ledgerId)))
      .get();
  final slipById = {for (final s in slips) s.id: s};
  final txIdToSyncId = <int, String>{
    for (final t in txs)
      if (t.syncId != null && t.syncId!.isNotEmpty) t.id: t.syncId!
  };

  final items = txs.map((t) {
    // 安全获取分类信息（分类可能已被删除）
    final catInfo = t.categoryId != null ? cats[t.categoryId] : null;

    // 记录分类缺失的交易（用于排查数据问题）
    if (t.categoryId != null && catInfo == null) {
      logger.warning('TransactionsJson',
        '交易 ${t.id} 引用了不存在的分类 ${t.categoryId}, '
        'amount=${t.amount}, note=${t.note}, happenedAt=${t.happenedAt}');
    }

    final item = <String, dynamic>{
      'type': t.type,
      'amount': t.amount,
      'categoryName': catInfo?['name'],
      'categoryKind': catInfo?['kind'],
      'happenedAt': t.happenedAt.toUtc().toIso8601String(),
      'note': _sanitizeString(t.note),
      if (t.syncId != null) 'syncId': t.syncId,
      'reimbursementStatus': t.reimbursementStatus ?? 0,
      'reimbursedAmount': t.reimbursedAmount ?? 0,
      'excludeFromStats': t.excludeFromStats,
      'excludeFromBudget': t.excludeFromBudget,
      // v46 支付渠道：稳定 key；旧数据/未记录不输出该键
      if (t.paymentChannel != null && t.paymentChannel!.isNotEmpty)
        'paymentChannel': t.paymentChannel,
    };

    // v45：项目 / 报销单 / 父子关系 / 优惠
    if (t.projectId != null && projectById[t.projectId]?.syncId != null) {
      item['projectSyncId'] = projectById[t.projectId]!.syncId;
    }
    if (t.slipId != null && slipById[t.slipId]?.syncId != null) {
      item['slipSyncId'] = slipById[t.slipId]!.syncId;
    }
    if (t.parentTxId != null && txIdToSyncId[t.parentTxId] != null) {
      item['parentSyncId'] = txIdToSyncId[t.parentTxId];
    }
    if (t.relationKind != null && t.relationKind!.isNotEmpty) {
      item['relationKind'] = t.relationKind;
    }
    if ((t.discountAmount ?? 0) > 0) {
      item['discountAmount'] = t.discountAmount;
    }

    // 添加账户信息
    if (t.type == 'transfer') {
      // 转账：添加转出账户和转入账户
      if (t.accountId != null) {
        item['fromAccountName'] = accountIdToName[t.accountId];
      }
      if (t.toAccountId != null) {
        item['toAccountName'] = accountIdToName[t.toAccountId];
      }
    } else {
      // 收入或支出：添加账户
      if (t.accountId != null) {
        item['accountName'] = accountIdToName[t.accountId];
      }
    }

    // 添加标签（逗号分隔的标签名称）
    final txTags = tagsMap[t.id];
    if (txTags != null && txTags.isNotEmpty) {
      item['tags'] = txTags.map((tag) => _sanitizeString(tag.name)).join(',');
    }

    return item;
  }).toList();

  // v1.20.0: 导出附件元数据
  final attachmentsMap = <int, List<Map<String, dynamic>>>{}; // transactionId -> attachments
  if (txIds.isNotEmpty) {
    final allAttachments = await (db.select(db.transactionAttachments)
          ..where((a) => a.transactionId.isIn(txIds)))
        .get();
    for (final a in allAttachments) {
      final attMap = <String, dynamic>{
        'fileName': a.fileName,
        'originalName': a.originalName,
        'fileSize': a.fileSize,
        'width': a.width,
        'height': a.height,
        'sortOrder': a.sortOrder,
      };
      if (a.cloudFileId != null) attMap['cloudFileId'] = a.cloudFileId;
      if (a.cloudSha256 != null) attMap['cloudSha256'] = a.cloudSha256;
      attachmentsMap.putIfAbsent(a.transactionId, () => []).add(attMap);
    }
  }

  // 将附件信息添加到对应的交易 item 中
  for (int i = 0; i < txs.length; i++) {
    final txId = txs[i].id;
    if (attachmentsMap.containsKey(txId)) {
      items[i]['attachments'] = attachmentsMap[txId];
    }
  }

  // ledger meta
  final ledger = await (db.select(db.ledgers)
        ..where((l) => l.id.equals(ledgerId)))
      .getSingleOrNull();

  // 构建 categories 数组（包含图标、层级、父分类信息）
  final categoryItems = <Map<String, dynamic>>[];
  final allCategoriesList = await (db.select(db.categories)
        ..where((c) => c.id.isIn(allCategoriesSet.toList())))
      .get();

  // 先导出一级分类，再导出二级分类（便于导入时先创建父分类）
  allCategoriesList.sort((a, b) {
    if (a.level != b.level) return a.level.compareTo(b.level);
    return a.id.compareTo(b.id);
  });

  for (final cat in allCategoriesList) {
    final categoryItem = <String, dynamic>{
      'name': _sanitizeString(cat.name),
      'kind': cat.kind,
      'level': cat.level,
      'sortOrder': cat.sortOrder, // 保存排序顺序
      'iconType': cat.iconType, // 图标类型: material / custom / community
    };

    // 添加图标信息（如果存在）
    if (cat.icon != null && cat.icon!.isNotEmpty) {
      categoryItem['icon'] = cat.icon;
    }

    // 添加自定义图标路径（如果存在）
    if (cat.customIconPath != null && cat.customIconPath!.isNotEmpty) {
      categoryItem['customIconPath'] = cat.customIconPath;
    }

    // 添加社区图标ID（如果存在）
    if (cat.communityIconId != null && cat.communityIconId!.isNotEmpty) {
      categoryItem['communityIconId'] = cat.communityIconId;
    }

    // 添加父分类名称（如果是二级分类）
    if (cat.level == 2 && cat.parentId != null) {
      final parentCat = allCategoriesList.firstWhere(
        (c) => c.id == cat.parentId,
        orElse: () => allCategoriesList.first, // 不应该发生
      );
      categoryItem['parentName'] = _sanitizeString(parentCat.name);
    }

    categoryItems.add(categoryItem);
  }

  // 构建标签列表
  final tagItems = allUsedTags.values.map((tag) {
    final tagItem = <String, dynamic>{
      'name': _sanitizeString(tag.name),
    };
    if (tag.color != null && tag.color!.isNotEmpty) {
      tagItem['color'] = tag.color;
    }
    return tagItem;
  }).toList();

  // 检查账本是否存在
  if (ledger == null) {
    logger.error('TransactionsJson', '账本 $ledgerId 不存在！');
    throw Exception(resolveAppLocalizations(null).ledgerMissing);
  }

  // v45：通用关联（任意两笔交易之间）
  final linkRows = await (db.select(db.transactionLinks)
        ..where((l) => l.ledgerId.equals(ledgerId)))
      .get();
  final linkItems = <Map<String, dynamic>>[];
  for (final l in linkRows) {
    final s = txIdToSyncId[l.sourceTxId];
    final d = txIdToSyncId[l.targetTxId];
    if (s != null && d != null) {
      linkItems.add({'sourceSyncId': s, 'targetSyncId': d});
    }
  }

  // v45：借入借出记录（含利息/手续费/坏账累计），随快照备份。
  final loanItems = <Map<String, dynamic>>[];
  final loanRows = await db.customSelect(
    'SELECT * FROM loan_records WHERE ledger_id = ? ORDER BY id ASC',
    variables: [d.Variable<int>(ledgerId)],
  ).get();
  for (final row in loanRows) {
    final m = row.data;
    final fundsId = (m['account_id'] as num?)?.toInt();
    final loanAccId = (m['loan_account_id'] as num?)?.toInt();
    final fundsAcc = fundsId == null
        ? null
        : await (db.select(db.accounts)..where((a) => a.id.equals(fundsId)))
            .getSingleOrNull();
    final loanAcc = loanAccId == null
        ? null
        : await (db.select(db.accounts)..where((a) => a.id.equals(loanAccId)))
            .getSingleOrNull();
    if (fundsAcc == null || loanAcc == null) continue;
    final openingId = (m['opening_transaction_id'] as num?)?.toInt() ?? 0;
    loanItems.add({
      'direction': m['direction'] as String? ?? 'lend',
      'counterparty': _sanitizeString(m['counterparty'] as String? ?? ''),
      'principal': (m['principal'] as num?)?.toDouble() ?? 0.0,
      'interestTotal': (m['interest_total'] as num?)?.toDouble() ?? 0.0,
      'feeTotal': (m['fee_total'] as num?)?.toDouble() ?? 0.0,
      'badDebt': (m['bad_debt'] as num?)?.toDouble() ?? 0.0,
      'fundsAccountName': fundsAcc.name,
      'loanAccountName': loanAcc.name,
      'openingSyncId': txIdToSyncId[openingId],
      'happenedAt': (m['happened_at'] as num?)?.toInt() ?? 0,
      'dueDate': (m['due_date'] as num?)?.toInt() ?? 0,
      'note': m['note'] as String? ?? '',
      'createdAt': (m['created_at'] as num?)?.toInt() ?? 0,
      'updatedAt': (m['updated_at'] as num?)?.toInt() ?? 0,
    });
  }

  final payload = {
    'version': 8, // v46：新增支付渠道 paymentChannel（v7 为项目/报销单/关联/优惠/借贷）
    'exportedAt': DateTime.now().toUtc().toIso8601String(),
    'ledgerId': ledgerId,
    'ledgerName': ledger.name,
    'currency': ledger.currency,
    'monthStartDay': ledger.monthStartDay,
    'count': items.length,
    'accounts': accountItems,
    'categories': categoryItems,
    'tags': tagItems, // 新增：标签信息
    'projects': [
      for (final p in projects)
        {
          'name': _sanitizeString(p.name),
          'color': p.color,
          'icon': p.icon,
          'sortOrder': p.sortOrder,
          'archived': p.archived,
          'syncId': p.syncId,
        }
    ],
    'reimbursementSlips': [
      for (final s in slips)
        {
          'name': _sanitizeString(s.name),
          'status': s.status,
          'syncId': s.syncId,
          'createdAt': s.createdAt.toUtc().toIso8601String(),
          'updatedAt': s.updatedAt.toUtc().toIso8601String(),
          'settledAt': s.settledAt?.toUtc().toIso8601String(),
        }
    ],
    'transactionLinks': linkItems,
    'loans': loanItems,
    'items': items,
  };

  logger.debug('TransactionsJson', '导出完成: ${items.length} 条交易, ${categoryItems.length} 个分类');
  return jsonEncode(payload);
}

// --- 导入 ---

/// 将 JSON 数据转换为统一的 ImportData 格式
ImportData parseJsonToImportData(String jsonStr) {
  final data = jsonDecode(jsonStr) as Map<String, dynamic>;

  // 解析账户
  final accounts = <ImportAccount>[];
  final jsonAccounts = data['accounts'] as List?;
  if (jsonAccounts != null) {
    for (final acc in jsonAccounts.cast<Map<String, dynamic>>()) {
      accounts.add(ImportAccount(
        name: acc['name'] as String,
        type: acc['type'] as String?,
        currency: acc['currency'] as String?,
        initialBalance: (acc['initialBalance'] as num?)?.toDouble(),
      ));
    }
  }

  // 解析分类
  final categories = <ImportCategory>[];
  final jsonCategories = data['categories'] as List?;
  if (jsonCategories != null) {
    for (final cat in jsonCategories.cast<Map<String, dynamic>>()) {
      categories.add(ImportCategory(
        name: cat['name'] as String,
        kind: cat['kind'] as String,
        level: cat['level'] as int? ?? 1,
        sortOrder: cat['sortOrder'] as int? ?? 0,
        icon: cat['icon'] as String?,
        parentName: cat['parentName'] as String?,
        iconType: cat['iconType'] as String?,
        customIconPath: cat['customIconPath'] as String?,
        communityIconId: cat['communityIconId'] as String?,
      ));
    }
  }

  // 解析标签
  final tags = <ImportTag>[];
  final jsonTags = data['tags'] as List?;
  if (jsonTags != null) {
    for (final tag in jsonTags.cast<Map<String, dynamic>>()) {
      tags.add(ImportTag(
        name: tag['name'] as String,
        color: tag['color']?.toString(),
      ));
    }
  }

  // 解析交易
  final transactions = <ImportTransaction>[];
  final jsonItems = data['items'] as List?;
  if (jsonItems != null) {
    for (final it in jsonItems.cast<Map<String, dynamic>>()) {
      // 解析标签名称列表
      List<String>? tagNames;
      final tagsStr = it['tags'] as String?;
      if (tagsStr != null && tagsStr.trim().isNotEmpty) {
        tagNames = tagsStr.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      }

      // 解析附件元数据
      List<ImportAttachment>? attachments;
      final jsonAttachments = it['attachments'] as List?;
      if (jsonAttachments != null && jsonAttachments.isNotEmpty) {
        attachments = jsonAttachments.cast<Map<String, dynamic>>().map((a) {
          return ImportAttachment(
            fileName: a['fileName'] as String,
            originalName: a['originalName'] as String?,
            fileSize: a['fileSize'] as int?,
            width: a['width'] as int?,
            height: a['height'] as int?,
            sortOrder: a['sortOrder'] as int? ?? 0,
            cloudFileId: a['cloudFileId'] as String?,
            cloudSha256: a['cloudSha256'] as String?,
          );
        }).toList();
      }

      final type = it['type'] as String;
      transactions.add(ImportTransaction(
        type: type,
        amount: (it['amount'] as num).toDouble(),
        categoryName: it['categoryName'] as String?,
        categoryKind: it['categoryKind'] as String?,
        happenedAt: DateTime.parse(it['happenedAt'] as String).toLocal(),
        note: it['note'] as String?,
        // 账户信息：转账用 fromAccountName/toAccountName，其他用 accountName
        accountName: type != 'transfer' ? it['accountName'] as String? : null,
        fromAccountName: type == 'transfer' ? it['fromAccountName'] as String? : null,
        toAccountName: type == 'transfer' ? it['toAccountName'] as String? : null,
        tagNames: tagNames,
        attachments: attachments,
        syncId: it['syncId'] as String?,
        reimbursementStatus: (it['reimbursementStatus'] as num?)?.toInt(),
        reimbursedAmount: (it['reimbursedAmount'] as num?)?.toDouble(),
        // v46 支付渠道：缺键(旧版导出) → null；有值按稳定 key 归一化
        paymentChannel: PaymentChannels.normalize(it['paymentChannel'] as String?),
      ));
    }
  }

  // monthStartDay 在导出 payload 里有,但这里刻意不读 —— 恢复路径由
  // syncLedgersFromServer 收敛(见 .docs/period-start-date/design.md §4)。
  return ImportData(
    accounts: accounts,
    categories: categories,
    tags: tags,
    transactions: transactions,
    ledgerName: data['ledgerName'] as String?,
    currency: data['currency'] as String?,
  );
}

/// 解析 JSON 并增量导入
///
/// [repo] - 数据仓库
/// [ledgerId] - 目标账本ID
/// [jsonStr] - JSON 字符串
/// [onProgress] - 进度回调 (已处理数, 总数)
///
/// 返回 (inserted,) 元组：
/// - inserted: 新增条数
Future<({int inserted})> importTransactionsJson(
  BaseRepository repo,
  int ledgerId,
  String jsonStr, {
  void Function(int done, int total)? onProgress,
  bool recordChanges = true,
}) async {
  // 1. 解析 JSON 为统一格式
  final importData = parseJsonToImportData(jsonStr);

  // 2. 使用统一导入服务
  // [recordChanges] 默认 true 兼容 CSV 导入路径(`data_import_service` 会
  // 通过 LocalRepository 写 local_changes 让本地变更能推到云端)。
  // SyncEngine.runFullPull 走"从云端拉数据"路径,显式传 false 避免反向回流。
  final result = await dataImportService.importData(
    repo,
    ledgerId,
    importData,
    defaultCurrency: importData.currency ?? 'CNY',
    onProgress: onProgress,
    recordChanges: recordChanges,
  );

  // v45：恢复项目 / 报销单 / 关联 / 优惠（快照 v7 起才有这些键，老快照自动跳过）
  await _applyV45Extras(repo, ledgerId, jsonStr, recordChanges: recordChanges);

  // v46：旧快照（含单笔报销状态字段）导入后立即迁成报销单，保证与新模型一致。
  if (repo is LocalRepository) {
    try {
      await ReimburseFlow.migrateLegacy(repo, forceRebalance: true);
    } catch (_) {}
  }

  return (inserted: result.inserted,);
}

/// 把 v7 快照里的项目 / 报销单 / 交易关联字段 / 通用关联落库。
/// 全部按 syncId 关联，缺失或对不上就安全跳过——不阻塞主导入流程。
Future<void> _applyV45Extras(
  BaseRepository repo,
  int ledgerId,
  String jsonStr, {
  required bool recordChanges,
}) async {
  if (repo is! LocalRepository) return;
  final db = repo.db;
  Map<String, dynamic> data;
  try {
    data = jsonDecode(jsonStr) as Map<String, dynamic>;
  } catch (_) {
    return;
  }
  final version = (data['version'] as num?)?.toInt() ?? 0;
  final items = data['items'];
  final hasV45 =
      version >= 7 || data['projects'] != null || data['reimbursementSlips'] != null;
  if (!hasV45 || items is! List) return;

  // 1) 交易 syncId → 本地 id
  final txBySync = <String, Transaction>{};
  for (final t in await (db.select(db.transactions)
        ..where((t) => t.ledgerId.equals(ledgerId)))
      .get()) {
    if (t.syncId != null && t.syncId!.isNotEmpty) txBySync[t.syncId!] = t;
  }

  // 2) 项目 / 报销单：按 syncId upsert
  final projectBySync = <String, int>{};
  final rawProjects = data['projects'];
  if (rawProjects is List) {
    for (final raw in rawProjects) {
      if (raw is! Map) continue;
      final p = Map<String, dynamic>.from(raw);
      final syncId = p['syncId'] as String?;
      final name = (p['name'] as String?)?.trim() ?? '';
      if (syncId == null || syncId.isEmpty || name.isEmpty) continue;
      final existing = await (db.select(db.projects)
            ..where((x) => x.syncId.equals(syncId)))
          .getSingleOrNull();
      int id;
      if (existing != null) {
        id = existing.id;
      } else {
        id = await db.into(db.projects).insert(
              ProjectsCompanion.insert(
                ledgerId: ledgerId,
                name: name,
                color: d.Value((p['color'] as num?)?.toInt()),
                icon: d.Value(p['icon'] as String?),
                sortOrder: d.Value((p['sortOrder'] as num?)?.toInt() ?? 0),
                archived: d.Value(p['archived'] == true),
                syncId: d.Value(syncId),
              ),
            );
      }
      projectBySync[syncId] = id;
    }
  }
  final slipBySync = <String, int>{};
  final rawSlips = data['reimbursementSlips'];
  if (rawSlips is List) {
    for (final raw in rawSlips) {
      if (raw is! Map) continue;
      final s = Map<String, dynamic>.from(raw);
      final syncId = s['syncId'] as String?;
      final name = (s['name'] as String?)?.trim() ?? '';
      if (syncId == null || syncId.isEmpty || name.isEmpty) continue;
      final existing = await (db.select(db.reimbursementSlips)
            ..where((x) => x.syncId.equals(syncId)))
          .getSingleOrNull();
      int id;
      if (existing != null) {
        id = existing.id;
      } else {
        final created = DateTime.tryParse(s['createdAt'] as String? ?? '');
        final updated = DateTime.tryParse(s['updatedAt'] as String? ?? '');
        final settled = DateTime.tryParse(s['settledAt'] as String? ?? '');
        id = await db.into(db.reimbursementSlips).insert(
              ReimbursementSlipsCompanion.insert(
                ledgerId: ledgerId,
                name: name,
                status: d.Value((s['status'] as num?)?.toInt() ?? 0),
                syncId: d.Value(syncId),
                createdAt: d.Value((created ?? DateTime.now()).toLocal()),
                updatedAt: d.Value((updated ?? DateTime.now()).toLocal()),
                settledAt: d.Value(settled?.toLocal()),
              ),
            );
      }
      slipBySync[syncId] = id;
    }
  }

  // 3) 逐条流水写回扩展字段
  for (final raw in items) {
    if (raw is! Map) continue;
    final it = Map<String, dynamic>.from(raw);
    final syncId = it['syncId'] as String?;
    if (syncId == null || syncId.isEmpty) continue;
    final tx = txBySync[syncId];
    if (tx == null) continue;
    final projectSync = it['projectSyncId'] as String?;
    final slipSync = it['slipSyncId'] as String?;
    final parentSync = it['parentSyncId'] as String?;
    final relationKind = it['relationKind'] as String?;
    final discount = (it['discountAmount'] as num?)?.toDouble();
    final projectId = projectSync == null ? null : projectBySync[projectSync];
    final slipId = slipSync == null ? null : slipBySync[slipSync];
    final parentId = parentSync == null ? null : txBySync[parentSync]?.id;
    final exceedExcluded = it['excludeFromStats'];
    final exceedBudget = it['excludeFromBudget'];
    final needWrite = projectId != null ||
        slipId != null ||
        parentId != null ||
        relationKind != null ||
        (discount != null && discount > 0) ||
        exceedExcluded is bool ||
        exceedBudget is bool;
    if (!needWrite) continue;
    await (db.update(db.transactions)..where((t) => t.id.equals(tx.id))).write(
      TransactionsCompanion(
        projectId: projectId != null ? d.Value(projectId) : const d.Value.absent(),
        slipId: slipId != null ? d.Value(slipId) : const d.Value.absent(),
        parentTxId: parentId != null ? d.Value(parentId) : const d.Value.absent(),
        relationKind:
            relationKind != null ? d.Value(relationKind) : const d.Value.absent(),
        discountAmount:
            discount != null && discount > 0 ? d.Value(discount) : const d.Value.absent(),
        excludeFromStats: exceedExcluded is bool
            ? d.Value(exceedExcluded)
            : const d.Value.absent(),
        excludeFromBudget: exceedBudget is bool
            ? d.Value(exceedBudget)
            : const d.Value.absent(),
      ),
    );
  }

  // 4) 通用关联
  final rawLinks = data['transactionLinks'];
  if (rawLinks is List) {
    for (final raw in rawLinks) {
      if (raw is! Map) continue;
      final l = Map<String, dynamic>.from(raw);
      final s = txBySync[l['sourceSyncId'] as String?];
      final t = txBySync[l['targetSyncId'] as String?];
      if (s == null || t == null) continue;
      final exists = await (db.select(db.transactionLinks)
            ..where((x) =>
                x.sourceTxId.equals(s.id) & x.targetTxId.equals(t.id)))
          .get();
      if (exists.isNotEmpty) continue;
      await db.into(db.transactionLinks).insert(
            TransactionLinksCompanion.insert(
              ledgerId: ledgerId,
              sourceTxId: s.id,
              targetTxId: t.id,
            ),
          );
    }
  }

  // 5) 借入借出记录：按隐藏往来账户(账本内唯一名)回填/更新，兼容旧快照(无 loans 键)
  final rawLoans = data['loans'];
  if (rawLoans is List) {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    for (final raw in rawLoans) {
      if (raw is! Map) continue;
      final l = Map<String, dynamic>.from(raw);
      final fundsName = l['fundsAccountName'] as String?;
      final loanName = l['loanAccountName'] as String?;
      if (fundsName == null || loanName == null) continue;
      final fundsAcc = await (db.select(db.accounts)
            ..where((a) =>
                a.ledgerId.equals(ledgerId) & a.name.equals(fundsName)))
          .getSingleOrNull();
      final loanAcc = await (db.select(db.accounts)
            ..where((a) =>
                a.ledgerId.equals(ledgerId) & a.name.equals(loanName)))
          .getSingleOrNull();
      if (fundsAcc == null || loanAcc == null) continue;
      final openingTx = txBySync[l['openingSyncId'] as String?];
      final openingId = openingTx?.id ?? 0;
      final direction = l['direction'] as String? ?? 'lend';
      final counterparty = l['counterparty'] as String? ?? '';
      final principal = (l['principal'] as num?)?.toDouble() ?? 0.0;
      final interestTotal = (l['interestTotal'] as num?)?.toDouble() ?? 0.0;
      final feeTotal = (l['feeTotal'] as num?)?.toDouble() ?? 0.0;
      final badDebt = (l['badDebt'] as num?)?.toDouble() ?? 0.0;
      final happenedAt = (l['happenedAt'] as num?)?.toInt() ?? 0;
      final dueDate = (l['dueDate'] as num?)?.toInt() ?? 0;
      final note = l['note'] as String? ?? '';
      final createdAt = (l['createdAt'] as num?)?.toInt() ?? nowSec;
      final updatedAt = (l['updatedAt'] as num?)?.toInt() ?? nowSec;
      final hit = await db.customSelect(
        'SELECT id FROM loan_records WHERE ledger_id = ? AND loan_account_id = ?',
        variables: [
          d.Variable<int>(ledgerId),
          d.Variable<int>(loanAcc.id),
        ],
      ).get();
      if (hit.isNotEmpty) {
        await db.customUpdate(
          'UPDATE loan_records SET direction = ?, counterparty = ?, principal = ?, '
          'account_id = ?, opening_transaction_id = ?, happened_at = ?, due_date = ?, '
          'note = ?, interest_total = ?, fee_total = ?, bad_debt = ?, updated_at = ? '
          'WHERE id = ?',
          variables: [
            d.Variable<String>(direction),
            d.Variable<String>(counterparty),
            d.Variable<double>(principal),
            d.Variable<int>(fundsAcc.id),
            d.Variable<int>(openingId),
            d.Variable<int>(happenedAt),
            d.Variable<int>(dueDate),
            d.Variable<String>(note),
            d.Variable<double>(interestTotal),
            d.Variable<double>(feeTotal),
            d.Variable<double>(badDebt),
            d.Variable<int>(updatedAt),
            d.Variable<int>((hit.first.data['id'] as num).toInt()),
          ],
          updates: const {},
        );
      } else {
        await db.customInsert(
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
            d.Variable<int>(fundsAcc.id),
            d.Variable<int>(loanAcc.id),
            d.Variable<int>(openingId),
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
    }
  }
}
