import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/db.dart';
import '../data/repositories/local/local_repository.dart';
import '../data/repositories/local/loan_store.dart';
import '../utils/account_type_utils.dart';
import '../utils/shared_ledger_picker_filter.dart';
import '../services/transaction/relation_service.dart';
import 'database_providers.dart';
import 'shared_ledger_providers.dart';
import 'statistics_providers.dart';
import 'sync_providers.dart';

/// 借入借出本机刷新 tick（修改元数据等不产生流水的场景也靠它刷新）。
final loanRefreshProvider = StateProvider<int>((ref) => 0);

/// 当前仓储对应的 LoanStore；仓储不是 LocalRepository 时为 null。
final loanStoreProvider = Provider<LoanStore?>((ref) {
  final repo = ref.watch(repositoryProvider);
  return repo is LocalRepository ? LoanStore(repo) : null;
});

/// 某账本的借贷记录实时流。
final loansForLedgerProvider = StreamProvider.autoDispose
    .family<List<LoanRecord>, int>((ref, ledgerId) {
  ref.watch(loanRefreshProvider);
  ref.watch(sharedResourceRefreshProvider);
  ref.watch(syncGenerationProvider);
  final store = ref.watch(loanStoreProvider);
  if (store == null) return Stream.value(const <LoanRecord>[]);
  return store.watchLoans(ledgerId);
});

typedef LoanSummary = ({double toCollect, double toRepay, int openCount});

/// 待收 / 待还汇总（仅未结清）。
final loanSummaryProvider = Provider.autoDispose
    .family<LoanSummary, int>((ref, ledgerId) {
  final loans =
      ref.watch(loansForLedgerProvider(ledgerId)).valueOrNull ?? const [];
  double toCollect = 0, toRepay = 0;
  int open = 0;
  for (final loan in loans) {
    if (loan.isSettled) continue;
    open++;
    if (loan.isLend) {
      toCollect += loan.outstanding;
    } else {
      toRepay += loan.outstanding;
    }
  }
  return (toCollect: toCollect, toRepay: toRepay, openCount: open);
});

/// 首页 / 报销页使用的全量待报销汇总（不限定月份）。
typedef ReimbursementSummary = ({int count, double amount});

/// v46：改为按「未结清报销单」汇总待收金额（旧单笔报销字段迁移后归零）。
final reimbursementPendingSummaryProvider = FutureProvider.autoDispose
    .family<ReimbursementSummary, int>((ref, ledgerId) async {
  ref.watch(statsRefreshProvider);
  ref.watch(syncGenerationProvider);
  ref.watch(loanRefreshProvider);
  final repo = ref.watch(repositoryProvider);
  if (repo is! LocalRepository) return (count: 0, amount: 0.0);
  final slips = await SlipService.list(repo, ledgerId);
  var amount = 0.0;
  var count = 0;
  for (final s in slips) {
    if (s.status != SlipStatus.open) continue;
    final sum = await SlipService.summary(repo, s.id);
    final left = sum.expenseTotal - sum.receiptTotal;
    if (left > 0.005) {
      amount += left;
      count++;
    }
  }
  return (count: count, amount: amount);
});

/// 可作借贷资金账户 / 收还款账户的列表：当前账本可见、可交易、账本本位币。
final loanFundsAccountsProvider = FutureProvider.autoDispose
    .family<List<Account>, int>((ref, ledgerId) async {
  ref.watch(loanRefreshProvider);
  ref.watch(sharedResourceRefreshProvider);
  ref.watch(syncGenerationProvider);
  final repo = ref.watch(repositoryProvider);
  final ledger = await repo.getLedgerById(ledgerId);
  if (ledger == null) return const <Account>[];
  var accounts = await repo.getAllAccounts();
  if (repo is LocalRepository) {
    final ctx = await repo.db.loadLedgerPickerContext(ledgerId);
    accounts = await repo.db.filterAccountsForLedger(accounts, ctx);
  } else {
    accounts = accounts.where((account) => !account.hidden).toList();
  }
  final currency = ledger.currency.toUpperCase();
  final result = accounts
      .where((account) =>
          isTradableType(account.type) &&
          account.currency.toUpperCase() == currency)
      .toList()
    ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
  return result;
});
