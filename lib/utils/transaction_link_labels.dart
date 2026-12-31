import '../data/db.dart';
import '../services/transaction/relation_service.dart';
import 'format_money.dart';

/// v44 流水列表直接显示的关联标记：报销中/已报销/报销到账/退款到账/借入借出。
///
/// v0.9.27：报销统一为报销单模型后，报销单相关流水的标签由
/// [buildSlipLinkLabels] 统一生成（薄荷样式：`花呗 → 报销`、`报销 → 微信` + `已报 X`、
/// `报销补贴` / `报销坏账`），通过 `slipLabels` 传入；命中时不再重复输出旧的单笔报销标记。
List<String> transactionLinkLabels(
  Transaction t, {
  Map<int, String> loanLabels = const <int, String>{},
  Map<int, List<String>> slipLabels = const <int, List<String>>{},
}) {
  final slip = slipLabels[t.id];
  if (slip != null) {
    return <String>[
      ...slip,
      if (t.type == 'income' && t.refundOfTxId != null) '退款到账',
      if (loanLabels[t.id] != null) loanLabels[t.id]!,
    ];
  }
  final reimbStatus = t.reimbursementStatus ?? 0;
  return <String>[
    if (t.type == 'expense' && reimbStatus == 1) '报销中',
    if (t.type == 'expense' && reimbStatus == 2) '已报销',
    if (t.type == 'income' && t.reimbursementOfTxId != null) '报销到账',
    if (t.type == 'income' && t.refundOfTxId != null) '退款到账',
    if (loanLabels[t.id] != null) loanLabels[t.id]!,
  ];
}

/// 报销单相关流水的薄荷式标签（纯函数，便于单测）。
///
/// - 绑单支出：[支出账户] → 报销 + 报销中 / 已结清；
/// - 报销收款：报销 → [收款账户] + `已报 X`（X = 该单实际到账总额 = 收款本金 + 补贴）；
/// - 报销补贴 / 报销坏账：类别标签。
Map<int, List<String>> buildSlipLinkLabels({
  required List<Transaction> slipTxs,
  required Map<int, int> slipStatuses,
  required Map<int, String> accountNames,
}) {
  // 每张报销单的实际到账总额（收款本金 + 补贴收入；坏账不涉及资金流入）。
  final receivedBySlip = <int, double>{};
  for (final tx in slipTxs) {
    final slipId = tx.slipId;
    if (slipId == null) continue;
    final kind = tx.relationKind;
    if (kind == TxRelationKind.slipReceipt ||
        (kind == TxRelationKind.slipSettle && tx.type == 'income')) {
      receivedBySlip[slipId] =
          (receivedBySlip[slipId] ?? 0) + (tx.nativeAmount ?? tx.amount).abs();
    }
  }

  final labels = <int, List<String>>{};
  for (final tx in slipTxs) {
    final slipId = tx.slipId;
    if (slipId == null) continue;
    final account = tx.accountId == null ? null : accountNames[tx.accountId!];
    final accName = account ?? '无账户';
    final kind = tx.relationKind;
    if (kind == TxRelationKind.slipReceipt) {
      final received = receivedBySlip[slipId] ?? (tx.nativeAmount ?? tx.amount).abs();
      labels[tx.id] = <String>[
        '报销 → $accName',
        '已报 ${formatMoneyCompact(received)}',
      ];
    } else if (kind == TxRelationKind.slipSettle) {
      labels[tx.id] = <String>[tx.type == 'income' ? '报销补贴' : '报销坏账'];
    } else if (tx.type == 'expense') {
      final settled = (slipStatuses[slipId] ?? 0) == 1;
      labels[tx.id] = <String>[
        '$accName → 报销',
        settled ? '已结清' : '报销中',
      ];
    }
  }
  return labels;
}
