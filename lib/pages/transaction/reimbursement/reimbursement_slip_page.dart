import 'package:beecount_ui/beecount_ui.dart';
import 'package:drift/drift.dart' as d;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/db.dart';
import '../../../data/repositories/local/local_repository.dart';
import '../../../l10n/app_localizations.dart';
import '../../../providers.dart';
import '../../../providers/budget_providers.dart';
import '../../../services/billing/post_processor.dart';
import '../../../services/transaction/relation_service.dart';
import '../../../utils/currencies.dart';
import '../../../utils/format_money.dart';
import '../../../utils/reimbursement_amounts.dart';
import '../../shared/dialogs/app_dialogs.dart';
import '../../shared/pickers/wheel_date_picker.dart';
import '../../shared/selectors/reimbursement_account_picker.dart';
import '../../shared/scaffold/widgets/page_scaffold.dart';
import '../transaction_detail_page.dart';

/// 报销单详情页（v45）：多笔支出归集 + 分次收款 + 结清差额。
class ReimbursementSlipPage extends ConsumerStatefulWidget {
  const ReimbursementSlipPage({super.key, required this.slipId});
  final int slipId;
  @override
  ConsumerState<ReimbursementSlipPage> createState() =>
      _ReimbursementSlipPageState();
}

class _ReimbursementSlipPageState
    extends ConsumerState<ReimbursementSlipPage> {
  ReimbursementSlip? _slip;
  SlipSummary? _summary;
  bool _busy = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = ref.read(repositoryProvider);
    if (repo is! LocalRepository) return;
    final slip = await SlipService.get(repo, widget.slipId);
    final sum = slip == null
        ? null
        : await SlipService.summary(repo, widget.slipId);
    if (!mounted) return;
    setState(() {
      _slip = slip;
      _summary = sum;
      _loading = false;
    });
  }

  Future<void> _run(Future<void> Function(LocalRepository repo) action) async {
    final repo = ref.read(repositoryProvider);
    if (repo is! LocalRepository || _busy) return;
    setState(() => _busy = true);
    try {
      await action(repo);
      if (!mounted) return;
      ref.read(statsRefreshProvider.notifier).state++;
      ref.read(budgetRefreshProvider.notifier).state++;
      if (_slip != null) {
        ref.invalidate(countsForLedgerProvider(_slip!.ledgerId));
        PostProcessor.sync(ref, ledgerId: _slip!.ledgerId);
      }
      await _load();
    } catch (e) {
      if (mounted) showBeeToast(context, '$e', tone: BeeTone.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addExpense() async {
    final repo = ref.read(repositoryProvider);
    if (repo is! LocalRepository) return;
    final db = repo.db;
    final rows = await (db.select(db.transactions)
          ..where((t) =>
              t.ledgerId.equals(_slip!.ledgerId) &
              t.type.equals('expense') &
              t.slipId.isNull() &
              t.reimbursementOfTxId.isNull())
          ..orderBy([
            (t) => d.OrderingTerm(expression: t.happenedAt, mode: d.OrderingMode.desc),
          ])
          ..limit(200))
        .get();
    if (!mounted) return;
    final pickedId = await showBeeSheet<int>(
      context,
      title: '选择要加入报销单的支出',
      child: _PickExpenseSheet(expenses: rows),
    );
    if (pickedId == null || !mounted) return;
    await _run((repo) => SlipService.bindExpense(repo, widget.slipId, pickedId));
  }

  Future<void> _addReceipt() async {
    final repo = ref.read(repositoryProvider);
    if (repo is! LocalRepository) return;
    final accounts = reimbursementTargetAccounts(await repo.getAllAccounts());
    if (!mounted) return;
    final res = await showBeeSheet<_ReceiptResult>(
      context,
      title: '添加收款',
      child: _ReceiptSheet(accounts: accounts),
    );
    if (res == null || !mounted) return;
    await _run((repo) => SlipService.addReceipt(
          repo,
          widget.slipId,
          amount: res.amount,
          accountId: res.accountId,
          date: res.date,
          note: res.note,
        ));
  }

  Future<void> _settle() async {
    final repo = ref.read(repositoryProvider);
    if (repo is! LocalRepository) return;
    final sum = _summary;
    if (sum == null || sum.expenses.isEmpty) {
      showBeeToast(context, '报销单里还没有支出', tone: BeeTone.warning);
      return;
    }
    final diff = sum.diff;
    final res = await showBeeSheet<_SettleResult>(
      context,
      title: '结清报销单',
      child: _SettleSheet(diff: diff),
    );
    if (res == null || !mounted) return;
    await _run((repo) =>
        SlipService.settle(repo, widget.slipId, date: res.date));
  }

  Future<void> _deleteSlip() async {
    final confirmed = await AppDialog.confirm<bool>(context,
        title: '删除报销单？', message: '只删除单据与收款/结清流水，支出流水会保留并解除绑定。');
    if (confirmed != true || !mounted) return;
    final repo = ref.read(repositoryProvider);
    if (repo is! LocalRepository) return;
    try {
      await SlipService.delete(repo, widget.slipId);
      if (mounted) Navigator.of(context).maybePop();
    } catch (e) {
      if (mounted) showBeeToast(context, '$e', tone: BeeTone.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final slip = _slip;
    return V4PageScaffold(
      body: Column(children: [
        BeePageHeader(
          title: slip?.name ?? '报销单',
          leading: const BackButton(),
          actions: [
            if (slip != null)
              BeeIconButton(
                  label: '删除',
                  icon: const BeeLineIcon('Trash2'),
                  onPressed: _busy ? null : _deleteSlip),
          ],
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : slip == null
                  ? BeeEmptyState(title: '报销单不存在')
                  : _body(context, slip, _summary!, l),
        ),
      ]),
    );
  }

  Widget _body(BuildContext context, ReimbursementSlip slip,
      SlipSummary sum, AppLocalizations l) {
    // H-3：汇总（支出合计/已收款/差额）统一按账本本位币，符号取当前账本币种；
    // 单行金额仍是流水原币，外币行用区分符号（US$/JP¥）标注，避免与合计混淆。
    final ledgerCcy = ref.watch(currentLedgerCurrencyProvider);
    final sym = getCurrencySymbol(ledgerCcy);
    final settled = slip.status == SlipStatus.settled;
    String m(double v) => '$sym${formatMoneyCompact(v.abs(), trimZeros: false)}';
    final hint = Theme.of(context).hintColor;

    Widget rowTile(Transaction t, {String? trailing}) {
      final d = t.happenedAt;
      final date = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final txCcy = (t.currencyCode ?? '').toUpperCase();
      final rowSym = (txCcy.isEmpty || txCcy == ledgerCcy.toUpperCase())
          ? sym
          : getDistinctCurrencySymbol(txCcy);
      return ListTile(
        dense: true,
        title: Text(
            (t.note?.trim().isNotEmpty == true ? t.note!.trim() : t.type),
            maxLines: 1,
            overflow: TextOverflow.ellipsis),
        subtitle: Text(date),
        trailing: Text(
            '${t.type == 'expense' ? '-' : '+'}$rowSym${formatMoneyCompact(t.amount.abs(), trimZeros: false)}',
            style: const TextStyle(fontWeight: FontWeight.w600)),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => TransactionDetailPage(
                transactionId: t.id, ledgerId: t.ledgerId))),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(17, 4, 17, 32),
      children: [
        BeeSurface(
          child: Column(children: [
            Row(children: [
              Expanded(child: Text('支出合计', style: TextStyle(color: hint))),
              Text(m(sum.expenseTotal),
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(child: Text('已收款', style: TextStyle(color: hint))),
              Text(m(sum.receiptTotal),
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(
                  child: Text(sum.diff >= 0 ? '多收（结清转补贴）' : '少收（结清记坏账）',
                      style: TextStyle(color: hint))),
              Text('${sum.diff < 0 ? '-' : '+'}${m(sum.diff)}',
                  style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: sum.diff.abs() < 0.005
                          ? null
                          : (sum.diff > 0
                              ? const Color(0xFF16A34A)
                              : const Color(0xFFDC2626)))),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              BeeChoiceChip(
                  label: settled ? '已结清' : '报销中',
                  compact: true,
                  selected: true,
                  onSelected: null),
              const Spacer(),
              if (!settled) ...[
                OutlinedButton(
                    onPressed: _busy ? null : _addExpense,
                    child: const Text('添加支出')),
                const SizedBox(width: 8),
                OutlinedButton(
                    onPressed: _busy ? null : _addReceipt,
                    child: const Text('添加收款')),
                const SizedBox(width: 8),
                FilledButton(
                    onPressed: _busy ? null : _settle,
                    child: const Text('结清')),
              ],
            ]),
          ]),
        ),
        const SizedBox(height: 12),
        Text('支出（${sum.expenses.length}）', style: TextStyle(color: hint, fontSize: 12)),
        for (final t in sum.expenses)
          rowTile(t),
        if (sum.expenses.isEmpty)
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(settled ? '无' : '把需要报销的支出加进来',
                  style: TextStyle(color: hint, fontSize: 12))),
        const SizedBox(height: 12),
        Text('收款（${sum.receipts.length}）', style: TextStyle(color: hint, fontSize: 12)),
        for (final t in sum.receipts) rowTile(t),
        if (sum.receipts.isEmpty)
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(settled ? '无' : '公司/个人打款时在这里登记',
                  style: TextStyle(color: hint, fontSize: 12))),
        if (sum.settles.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('结清差额', style: TextStyle(color: hint, fontSize: 12)),
          for (final t in sum.settles) rowTile(t),
        ],
      ],
    );
  }
}

class _PickExpenseSheet extends StatefulWidget {
  const _PickExpenseSheet({required this.expenses});
  final List<Transaction> expenses;
  @override
  State<_PickExpenseSheet> createState() => _PickExpenseSheetState();
}

class _PickExpenseSheetState extends State<_PickExpenseSheet> {
  String _q = '';
  @override
  Widget build(BuildContext context) {
    final list = _q.isEmpty
        ? widget.expenses
        : widget.expenses
            .where((t) => (t.note ?? '').contains(_q))
            .toList();
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.55,
      child: Column(children: [
        TextField(
          decoration: const InputDecoration(hintText: '搜索备注'),
          onChanged: (v) => setState(() => _q = v),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: list.isEmpty
              ? const Center(child: Text('没有可选的支出'))
              : ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (context, i) {
                    final t = list[i];
                    final d = t.happenedAt;
                    return ListTile(
                      dense: true,
                      title: Text(
                          t.note?.trim().isNotEmpty == true
                              ? t.note!.trim()
                              : '支出',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}'),
                      trailing: Text(t.amount.toStringAsFixed(2)),
                      onTap: () => Navigator.pop(context, t.id),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}

class _ReceiptResult {
  const _ReceiptResult(this.amount, this.accountId, this.date, this.note);
  final double amount;
  final int accountId;
  final DateTime date;
  final String? note;
}

class _ReceiptSheet extends StatefulWidget {
  const _ReceiptSheet({required this.accounts});
  final List<Account> accounts;
  @override
  State<_ReceiptSheet> createState() => _ReceiptSheetState();
}

class _ReceiptSheetState extends State<_ReceiptSheet> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  int? _accountId;
  DateTime _date = DateTime.now();
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.accounts.isNotEmpty) _accountId = widget.accounts.first.id;
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  String? get _accountName {
    if (_accountId == null) return null;
    for (final a in widget.accounts) {
      if (a.id == _accountId) return a.name;
    }
    return null;
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showWheelDatePicker(context,
        initial: _date, mode: WheelDatePickerMode.ymd, maxDate: now);
    if (picked != null && mounted) setState(() => _date = picked);
  }

  void _submit() {
    final v = double.tryParse(_amount.text.trim());
    if (v == null || v <= 0) {
      setState(() => _error = '请输入收款金额');
      return;
    }
    if (_accountId == null) {
      setState(() => _error = '请选择收款账户');
      return;
    }
    Navigator.pop(
        context,
        _ReceiptResult(
            v,
            _accountId!,
            _date,
            _note.text.trim().isEmpty ? null : _note.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _amount,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
          decoration: InputDecoration(hintText: '收款金额', errorText: _error),
        ),
        const SizedBox(height: 10),
        InputDecorator(
          decoration: const InputDecoration(
              labelText: '收款账户',
              contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4)),
          child: InkWell(
            key: const ValueKey('slip-pick-receipt-account'),
            onTap: () async {
              final picked = await pickReimbursementAccount(
                context,
                accounts: widget.accounts,
                selectedId: _accountId,
                title: '收款账户',
              );
              if (picked != null && mounted) {
                setState(() => _accountId = picked);
              }
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(children: [
                Expanded(
                  child: Text(
                    _accountName ?? '选择收款账户',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Icon(Icons.chevron_right, size: 18),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 10),
        InputDecorator(
          decoration: const InputDecoration(
              labelText: '收款日期', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4)),
          child: InkWell(
            onTap: _pickDate,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                  '${_date.year}-${_date.month.toString().padLeft(2, '0')}-${_date.day.toString().padLeft(2, '0')}'),
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _note,
          decoration: const InputDecoration(hintText: '备注（可选）'),
        ),
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消')),
          const SizedBox(width: 8),
          FilledButton(onPressed: _submit, child: const Text('添加')),
        ]),
      ],
    );
  }
}

class _SettleResult {
  const _SettleResult(this.date);
  final DateTime date;
}

class _SettleSheet extends StatefulWidget {
  const _SettleSheet({required this.diff});
  final double diff;
  @override
  State<_SettleSheet> createState() => _SettleSheetState();
}

class _SettleSheetState extends State<_SettleSheet> {
  final DateTime _date = DateTime.now();

  @override
  Widget build(BuildContext context) {
    final diff = widget.diff;
    final isZero = diff.abs() < 0.005;
    final title = isZero
        ? '收支一致，结清后不会生成差额流水'
        : diff > 0
            ? '多收 ${diff.toStringAsFixed(2)}：报销收款只留支出本金，多收部分拆出记为「报销补贴」收入并进收款账户'
            : '少收 ${(-diff).toStringAsFixed(2)}，结清自动生成「报销坏账」支出（只计入收支统计，不扣账户余额）';
    final hint = Theme.of(context).hintColor;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: TextStyle(fontSize: 13, color: hint)),
        const SizedBox(height: 14),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消')),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: () => Navigator.pop(context, _SettleResult(_date)),
            child: const Text('确认结清'),
          ),
        ]),
      ],
    );
  }
}

/// 从流水详情把一笔支出加入某个报销单（没有就新建）。
Future<bool> showBindSlipSheet(
    BuildContext context, WidgetRef ref, Transaction tx) async {
  final repo = ref.read(repositoryProvider);
  if (repo is! LocalRepository) return false;
  if (tx.type != 'expense') {
    showBeeToast(context, '只有支出可以加入报销单', tone: BeeTone.warning);
    return false;
  }
  final slips = await SlipService.list(repo, tx.ledgerId);
  final open = slips.where((s) => s.status == SlipStatus.open).toList();
  if (!context.mounted) return false;
  final picked = await showBeeSheet<Object>(
    context,
    title: '加入报销单',
    child: _BindSlipSheet(slips: open),
  );
  if (picked == null || !context.mounted) return false;
  try {
    int slipId;
    if (picked is int) {
      slipId = picked;
    } else {
      slipId = await SlipService.create(repo, tx.ledgerId, picked as String);
    }
    await SlipService.bindExpense(repo, slipId, tx.id);
    return true;
  } catch (e) {
    if (context.mounted) showBeeToast(context, '$e', tone: BeeTone.error);
    return false;
  }
}

class _BindSlipSheet extends StatefulWidget {
  const _BindSlipSheet({required this.slips});
  final List<ReimbursementSlip> slips;
  @override
  State<_BindSlipSheet> createState() => _BindSlipSheetState();
}

class _BindSlipSheetState extends State<_BindSlipSheet> {
  final _name = TextEditingController();
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.slips.isNotEmpty) ...[
          Text('选择报销单', style: TextStyle(fontSize: 12, color: hint)),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 6, children: [
            for (final s in widget.slips)
              BeeChoiceChip(
                  label: s.name,
                  compact: true,
                  selected: false,
                  onSelected: (_) => Navigator.pop(context, s.id)),
          ]),
        ],
        const SizedBox(height: 12),
        TextField(
          controller: _name,
          decoration: const InputDecoration(hintText: '新建报销单（输入名称）'),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: () {
              final name = _name.text.trim();
              if (name.isEmpty) return;
              Navigator.pop(context, name);
            },
            child: const Text('新建并加入'),
          ),
        ),
      ],
    );
  }
}
