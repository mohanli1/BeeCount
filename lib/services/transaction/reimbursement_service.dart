import '../../data/repositories/base_repository.dart';
import '../../data/repositories/local/local_repository.dart';

/// v44 跨账户报销：标记「已报销」时自动生成一笔关联的「报销到账」收入流水，
/// 进入用户选择的到账账户（如信用卡付款、报销到微信），同时原支出继续通过
/// `reimbursedAmount` 扣减个人支出统计。
///
/// 报销收入流水设置 `excludeFromStats = true` / `excludeFromBudget = true`，
/// 只影响账户余额，不重复计入收支统计。
class ReimbursementService {
  static const String categoryName = '报销';
  static const String notePrefix = '报销 · ';

  /// 按原支出当前的报销状态/实收金额同步关联的报销收入流水。
  ///
  /// [accountId] 为报销到账账户；编辑场景不传时沿用已有的到账账户，若还没有
  /// 关联收入则回退到原支出账户。
  /// [happenedAt] 为报销到账日期；不传时新建用当前时间、更新保持原日期。
  static Future<void> syncIncome({
    required BaseRepository repo,
    required int expenseId,
    int? accountId,
    DateTime? happenedAt,
  }) async {
    final expense = await repo.getTransactionById(expenseId);
    if (expense == null || expense.type != 'expense') return;

    final existing = await repo.getReimbursementIncomeForExpense(expenseId);
    final status = expense.reimbursementStatus ?? 0;
    final done = status == 2;
    if (!done) {
      if (existing != null) {
        await _deleteLinkedIncome(repo, existing.id);
      }
      return;
    }

    final rawReimbursed = expense.reimbursedAmount ?? 0;
    final amount = rawReimbursed > 0 ? rawReimbursed : expense.amount.abs();
    // 允许超额报销（实收 > 原支出额，例如差旅补贴/包干），不再按原额封顶。
    if (amount <= 0) {
      if (existing != null) {
        await _deleteLinkedIncome(repo, existing.id);
      }
      return;
    }

    final targetAccountId =
        accountId ?? existing?.accountId ?? expense.accountId;
    if (targetAccountId == null || targetAccountId <= 0) return;

    final categoryId = await _ensureCategory(repo);
    final originalNote = expense.note?.trim() ?? '';
    final note =
        '$notePrefix${originalNote.isEmpty ? categoryName : originalNote}';

    if (existing != null) {
      final sameAmount = (existing.amount - amount).abs() < 0.005;
      final sameAccount = existing.accountId == targetAccountId;
      final sameType = existing.type == 'income';
      final sameDate =
          happenedAt == null || _sameDay(existing.happenedAt, happenedAt);
      if (sameAmount && sameAccount && sameType && sameDate) return;
      if (repo is LocalRepository) {
        await repo.updateTransaction(
          id: existing.id,
          type: 'income',
          amount: amount,
          categoryId: categoryId,
          accountId: targetAccountId,
          happenedAt: happenedAt,
          note: note,
          excludeFromStats: true,
          excludeFromBudget: true,
          allowReimbursementLinked: true,
        );
      } else {
        await repo.updateTransaction(
          id: existing.id,
          type: 'income',
          amount: amount,
          categoryId: categoryId,
          accountId: targetAccountId,
          happenedAt: happenedAt,
          note: note,
          excludeFromStats: true,
          excludeFromBudget: true,
        );
      }
      return;
    }

    await repo.addTransaction(
      ledgerId: expense.ledgerId,
      type: 'income',
      amount: amount,
      categoryId: categoryId,
      accountId: targetAccountId,
      happenedAt: happenedAt ?? DateTime.now(),
      note: note,
      excludeFromStats: true,
      excludeFromBudget: true,
      reimbursementOfTxId: expense.id,
    );
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static Future<void> _deleteLinkedIncome(
      BaseRepository repo, int incomeId) async {
    if (repo is LocalRepository) {
      await repo.deleteTransaction(incomeId, allowReimbursementLinked: true);
    } else {
      await repo.deleteTransaction(incomeId);
    }
  }

  static Future<int> _ensureCategory(BaseRepository repo) async {
    final categories = await repo.getUsableCategories('income');
    for (final c in categories) {
      if (c.id > 0 && c.name == categoryName) return c.id;
    }
    return repo.upsertCategory(
      name: categoryName,
      kind: 'income',
      icon: 'receipt_long',
    );
  }
}