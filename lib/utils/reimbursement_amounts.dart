import '../data/db.dart';
import 'account_type_utils.dart';

/// 报销三态常量。
///
/// 只对支出有意义；收入与转账恒为 [none]，不做约束。
class ReimbursementStatus {
  const ReimbursementStatus._();

  /// 普通消费，全额计入个人支出。
  static const int none = 0;

  /// 已垫付，等待公司还款。个人支出为 0，单列"垫付待报销"。
  static const int pending = 1;

  /// 已到账(或直接标记已报销)。个人支出 = 原金额 - 实收，允许为负（超额报销
  /// 时表示净收益，例如支出 100 实收 120 → 个人支出 -20）。
  static const int done = 2;

  static bool isValid(int v) => v == none || v == pending || v == done;
}

/// 该笔交易计入"个人支出"的金额（账本本位币口径）。
///
/// 这是全 App 唯一的支出统计口径入口：统计、预算、AI 分析都必须走这里，
/// 否则会出现"明细对、报表错"。账户余额与本函数无关，永远按流水算。
double personalExpenseAmount(Transaction t) {
  // v46 报销单统一模型：已绑单/结清差额等标记「不计收支」的流水个人支出为 0
  // （真正的个人成本由报销单结清时生成的差额流水承担）。
  if (t.excludeFromStats) return 0;
  final base = t.nativeAmount ?? t.amount;
  if (t.type != 'expense') return base;
  switch (t.reimbursementStatus) {
    case ReimbursementStatus.pending:
      return 0;
    case ReimbursementStatus.done:
      // 允许超额报销：实收 > 原额时返回负值（净收益），统计层按净额计。
      return base - (t.reimbursedAmount ?? 0);
    default:
      return base;
  }
}

/// 该笔的"垫付待报销"金额（仅报销中的支出）。
///
/// 这部分既不算支出也不算收入，月报单列展示。
double advancePendingAmount(Transaction t) {
  if (t.type != 'expense' ||
      t.reimbursementStatus != ReimbursementStatus.pending) {
    return 0;
  }
  return t.nativeAmount ?? t.amount;
}

/// 可否作为「报销到账 / 报销收款 / 结清差额」的目标账户。
///
/// 排除三类：
/// - 估值类账户（[isTradableType] = false）
/// - 借贷往来虚拟账户：receivable（借出待收）/ payable（借入待还）——
///   这些是「借入借出」自动创建、随借贷余额变动的内部账户，不是真实资金去处
/// - 隐藏账户（借贷账户默认隐藏，用户手动隐藏的也不应出现在报销目标里）
bool isReimbursementTargetAccount(Account a) {
  if (a.hidden) return false;
  if (!isTradableType(a.type)) return false;
  if (a.type == 'receivable' || a.type == 'payable') return false;
  return true;
}

/// 过滤出可用于报销目标的账户列表。
List<Account> reimbursementTargetAccounts(Iterable<Account> all) =>
    all.where(isReimbursementTargetAccount).toList();
