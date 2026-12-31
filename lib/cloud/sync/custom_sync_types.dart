/// 通过 BeeCount Cloud `sync_changes` 事件日志同步的自定义实体类型。
///
/// 这些类型在服务端没有 projection 表，但 `/sync/push` 会把任意
/// ledger-scoped `entity_type` 原样写进事件日志，`/sync/pull` 再原样返回，
/// 所以客户端可以在不改服务端的前提下扩展新的同步数据类型。
library;

/// 退款收入 → 原支出账单的关联。entitySyncId 复用退款流水的 syncId，
/// payload 里同时带原账单 syncId；apply 时把退款流水的 refund_of_tx_id
/// 指到原账单在本机的 id。
const String kRefundLinkSyncEntity = 'transaction_refund_link';

/// v44 报销到账收入 → 原支出账单的关联。entitySyncId 复用报销收入流水的
/// syncId，payload 带原支出 syncId；apply 时把收入流水的
/// reimbursement_of_tx_id 指回原账单在本机的 id。
const String kReimbursementLinkSyncEntity = 'transaction_reimbursement_link';

/// 首页「预算追踪」配置（按账本一份）。localId = 本地账本 id。
const String kBudgetTrackConfigSyncEntity = 'budget_track_config';

/// 商家 → 分类手动记忆（按账本一份）。localId = 本地账本 id。
const String kMerchantMemorySyncEntity = 'merchant_category_memory';

/// v45 项目（跨账本场景维度）。entitySyncId = 项目自己的 syncId。
const String kProjectSyncEntity = 'project';

/// v45 报销单（多笔归集 / 分次收款 / 结清）。entitySyncId = 报销单自己的 syncId。
const String kSlipSyncEntity = 'reimbursement_slip';

/// v45 交易关联与优惠（项目 / 报销单 / 父子关系 / 优惠金额）。entitySyncId 复用
/// 该流水自己的 syncId，作为流水投影之外的 sidecar（服务端 projection 没有
/// 这些列，只能走事件日志透传）。
const String kTxRelationSyncEntity = 'transaction_relation';

/// v45 通用关联（任意两笔交易之间的无向关联）。entitySyncId = 关联行自己的 syncId。
const String kTxLinkSyncEntity = 'transaction_link';