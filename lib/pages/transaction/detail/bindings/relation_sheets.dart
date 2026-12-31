import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:drift/drift.dart' as d;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../data/db.dart';
import '../../../../data/repositories/local/local_repository.dart';
import '../../../../providers.dart';
import '../../../../services/transaction/relation_service.dart';
import '../../../../utils/account_type_utils.dart';

/// 详情页「项目 / 优惠 / 拆分 / 手续费 / 关联」的统一弹层实现。
/// 每个函数自己完成写库，返回 true 表示有改动（调用方负责刷新）。

// ==================== 项目 ====================

class _ProjectPick {
  const _ProjectPick.id(this.projectId) : newName = null;
  const _ProjectPick.create(this.newName) : projectId = null;
  final int? projectId;
  final String? newName;
}

Future<bool> showProjectSheet(
    BuildContext context, WidgetRef ref, Transaction tx) async {
  final repo = ref.read(repositoryProvider);
  if (repo is! LocalRepository) return false;
  final projects = await ProjectService.list(repo, tx.ledgerId);
  if (!context.mounted) return false;
  final picked = await showBeeSheet<_ProjectPick>(
    context,
    title: '项目',
    child: _ProjectSheet(projects: projects, currentId: tx.projectId),
  );
  if (picked == null || !context.mounted) return false;
  try {
    int? targetId = picked.projectId;
    if (picked.newName != null) {
      targetId =
          await ProjectService.create(repo, tx.ledgerId, picked.newName!);
    }
    await ProjectService.setForTransaction(repo, tx.id, targetId);
    return true;
  } catch (e) {
    if (context.mounted) {
      showBeeToast(context, '$e', tone: BeeTone.error);
    }
    return false;
  }
}

class _ProjectSheet extends StatefulWidget {
  const _ProjectSheet({required this.projects, this.currentId});
  final List<Project> projects;
  final int? currentId;
  @override
  State<_ProjectSheet> createState() => _ProjectSheetState();
}

class _ProjectSheetState extends State<_ProjectSheet> {
  final _nameCtrl = TextEditingController();

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(spacing: 8, runSpacing: 6, children: [
          BeeChoiceChip(
              label: '不设项目',
              compact: true,
              selected: widget.currentId == null,
              onSelected: (_) => Navigator.pop(context, const _ProjectPick.id(null))),
          for (final p in widget.projects)
            BeeChoiceChip(
                label: p.name,
                compact: true,
                selected: widget.currentId == p.id,
                onSelected: (_) =>
                    Navigator.pop(context, _ProjectPick.id(p.id))),
        ]),
        const SizedBox(height: 14),
        TextField(
          controller: _nameCtrl,
          decoration: const InputDecoration(hintText: '新建项目（如 旅游 / 装修）'),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: () {
              final name = _nameCtrl.text.trim();
              if (name.isEmpty) return;
              Navigator.pop(context, _ProjectPick.create(name));
            },
            child: const Text('新建并选中'),
          ),
        ),
      ],
    );
  }
}

// ==================== 优惠 ====================

Future<bool> showDiscountSheet(
    BuildContext context, WidgetRef ref, Transaction tx) async {
  final repo = ref.read(repositoryProvider);
  if (repo is! LocalRepository) return false;
  final current = tx.discountAmount ?? 0;
  final gross = tx.amount + current;
  final result = await showBeeSheet<double>(
    context,
    title: '优惠',
    child: _DiscountSheet(gross: gross, current: current),
  );
  if (result == null || !context.mounted) return false;
  try {
    await TxRelationService.setDiscount(repo, tx.id, result);
    return true;
  } catch (e) {
    if (context.mounted) {
      showBeeToast(context, '$e', tone: BeeTone.error);
    }
    return false;
  }
}

class _DiscountSheet extends StatefulWidget {
  const _DiscountSheet({required this.gross, required this.current});
  final double gross, current;
  @override
  State<_DiscountSheet> createState() => _DiscountSheetState();
}

class _DiscountSheetState extends State<_DiscountSheet> {
  late final _ctrl = TextEditingController(
      text: widget.current > 0 ? widget.current.toStringAsFixed(2) : '');
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final v = double.tryParse(_ctrl.text.trim());
    if (v == null || v < 0 || v >= widget.gross) {
      setState(() => _error = '优惠需在 0 ~ 原价之间');
      return;
    }
    Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
            widget.current > 0
                ? '原价 ${widget.gross.toStringAsFixed(2)}（优惠后实付 = 原价 − 优惠）；'
                    '填 0 清空优惠后实付恢复原价 ${widget.gross.toStringAsFixed(2)}'
                : '原价 ${widget.gross.toStringAsFixed(2)}（优惠后实付 = 原价 − 优惠）',
            style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
        const SizedBox(height: 8),
        TextField(
          controller: _ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
          decoration: InputDecoration(hintText: '优惠金额（填 0 清空优惠，实付恢复原价）', errorText: _error),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消')),
          const SizedBox(width: 8),
          FilledButton(onPressed: _submit, child: const Text('确定')),
        ]),
      ],
    );
  }
}

// ==================== 拆分 ====================

class _SplitResult {
  const _SplitResult(this.amount, this.categoryId, this.accountId, this.note);
  final double amount;
  final int categoryId;
  final int? accountId;
  final String? note;
}

Future<bool> showSplitSheet(
    BuildContext context, WidgetRef ref, Transaction tx) async {
  final repo = ref.read(repositoryProvider);
  if (repo is! LocalRepository) return false;
  if (tx.type == 'transfer') {
    showBeeToast(context, '转账暂不支持拆分', tone: BeeTone.warning);
    return false;
  }
  final categories = await repo.getUsableCategories(tx.type);
  final accounts = (await repo.getAllAccounts())
      .where((a) => isTradableType(a.type))
      .toList();
  if (!context.mounted) return false;
  final result = await showBeeSheet<_SplitResult>(
    context,
    title: '拆分',
    child: _SplitSheet(
      maxAmount: tx.amount,
      categories: categories.where((c) => c.id > 0).toList(),
      accounts: accounts,
      initialAccountId: tx.accountId,
      initialCategoryId: tx.categoryId,
    ),
  );
  if (result == null || !context.mounted) return false;
  try {
    await TxRelationService.split(
      repo,
      parentTxId: tx.id,
      amount: result.amount,
      categoryId: result.categoryId,
      accountId: result.accountId,
      note: result.note,
    );
    return true;
  } catch (e) {
    if (context.mounted) {
      showBeeToast(context, '$e', tone: BeeTone.error);
    }
    return false;
  }
}

class _SplitSheet extends StatefulWidget {
  const _SplitSheet({
    required this.maxAmount,
    required this.categories,
    required this.accounts,
    this.initialAccountId,
    this.initialCategoryId,
  });
  final double maxAmount;
  final List<Category> categories;
  final List<Account> accounts;
  final int? initialAccountId;
  final int? initialCategoryId;
  @override
  State<_SplitSheet> createState() => _SplitSheetState();
}

class _SplitSheetState extends State<_SplitSheet> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  int? _categoryId;
  int? _accountId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _categoryId = widget.categories.any((c) => c.id == widget.initialCategoryId)
        ? widget.initialCategoryId
        : (widget.categories.isNotEmpty ? widget.categories.first.id : null);
    _accountId = widget.initialAccountId;
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  void _submit() {
    final v = double.tryParse(_amount.text.trim());
    if (v == null || v <= 0) {
      setState(() => _error = '请输入金额');
      return;
    }
    if (v > widget.maxAmount - 0.005) {
      setState(() => _error = '最大可拆分 ${widget.maxAmount.toStringAsFixed(2)}（需小于原金额）');
      return;
    }
    if (_categoryId == null) {
      setState(() => _error = '请选择分类');
      return;
    }
    Navigator.pop(
        context,
        _SplitResult(
            v,
            _categoryId!,
            _accountId,
            _note.text.trim().isEmpty ? null : _note.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('最大可拆分 ${widget.maxAmount.toStringAsFixed(2)}',
            style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
        const SizedBox(height: 8),
        TextField(
          controller: _amount,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
          decoration: InputDecoration(hintText: '拆分金额', errorText: _error),
        ),
        const SizedBox(height: 10),
        DropdownButtonFormField<int>(
          value: _categoryId,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '拆到分类'),
          items: [
            for (final c in widget.categories)
              DropdownMenuItem<int>(
                  value: c.id,
                  child: Text(c.name, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) => setState(() => _categoryId = v),
        ),
        const SizedBox(height: 10),
        DropdownButtonFormField<int>(
          value: _accountId,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '拆到账户'),
          items: [
            for (final a in widget.accounts)
              DropdownMenuItem<int>(
                  value: a.id,
                  child: Text(a.name, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) => setState(() => _accountId = v),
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
          FilledButton(onPressed: _submit, child: const Text('确定')),
        ]),
      ],
    );
  }
}

// ==================== 手续费 ====================

class _FeeResult {
  const _FeeResult(this.amount, this.accountId, this.note);
  final double amount;
  final int? accountId;
  final String? note;
}

Future<bool> showFeeSheet(
    BuildContext context, WidgetRef ref, Transaction tx) async {
  final repo = ref.read(repositoryProvider);
  if (repo is! LocalRepository) return false;
  final accounts = (await repo.getAllAccounts())
      .where((a) => isTradableType(a.type))
      .toList();
  if (!context.mounted) return false;
  final result = await showBeeSheet<_FeeResult>(
    context,
    title: '手续费',
    child: _FeeSheet(accounts: accounts, initialAccountId: tx.accountId),
  );
  if (result == null || !context.mounted) return false;
  try {
    await TxRelationService.addFee(repo,
        parentTxId: tx.id,
        amount: result.amount,
        accountId: result.accountId,
        note: result.note);
    return true;
  } catch (e) {
    if (context.mounted) {
      showBeeToast(context, '$e', tone: BeeTone.error);
    }
    return false;
  }
}

class _FeeSheet extends StatefulWidget {
  const _FeeSheet({required this.accounts, this.initialAccountId});
  final List<Account> accounts;
  final int? initialAccountId;
  @override
  State<_FeeSheet> createState() => _FeeSheetState();
}

class _FeeSheetState extends State<_FeeSheet> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  int? _accountId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _accountId = widget.initialAccountId;
    if (_accountId != null && !widget.accounts.any((a) => a.id == _accountId)) {
      _accountId = null;
    }
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  void _submit() {
    final v = double.tryParse(_amount.text.trim());
    if (v == null || v.abs() <= 0.004) {
      setState(() => _error = '请输入金额（负数记为收入）');
      return;
    }
    Navigator.pop(
        context,
        _FeeResult(v, _accountId,
            _note.text.trim().isEmpty ? null : _note.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('正数记支出，负数记收入（如手续费返还）',
            style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
        const SizedBox(height: 8),
        TextField(
          controller: _amount,
          autofocus: true,
          keyboardType:
              const TextInputType.numberWithOptions(decimal: true, signed: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[-0-9.]'))],
          decoration: InputDecoration(hintText: '手续费金额', errorText: _error),
        ),
        const SizedBox(height: 10),
        DropdownButtonFormField<int>(
          value: _accountId,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '手续费账户'),
          items: [
            for (final a in widget.accounts)
              DropdownMenuItem<int>(
                  value: a.id,
                  child: Text(a.name, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) => setState(() => _accountId = v),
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
          FilledButton(onPressed: _submit, child: const Text('确定')),
        ]),
      ],
    );
  }
}

// ==================== 通用关联 ====================

Future<bool> showLinkSheet(BuildContext context, WidgetRef ref, Transaction tx,
    {required String Function(Transaction) titleOf}) async {
  final repo = ref.read(repositoryProvider);
  if (repo is! LocalRepository) return false;
  var changed = false;
  await showBeeSheet<void>(
    context,
    title: '关联',
    child: _LinkSheet(
      initial: tx,
      titleOf: titleOf,
      onChanged: () => changed = true,
    ),
  );
  return changed;
}

class _LinkSheet extends ConsumerStatefulWidget {
  const _LinkSheet(
      {required this.initial, required this.titleOf, required this.onChanged});
  final Transaction initial;
  final String Function(Transaction) titleOf;
  final VoidCallback onChanged;
  @override
  ConsumerState<_LinkSheet> createState() => _LinkSheetState();
}

class _LinkSheetState extends ConsumerState<_LinkSheet> {
  List<({int linkId, Transaction other})> _links = const [];
  List<Transaction> _candidates = const [];
  bool _loading = true;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = ref.read(repositoryProvider);
    if (repo is! LocalRepository) return;
    final db = repo.db;
    final rows = await (db.select(db.transactionLinks)
          ..where((l) =>
              l.sourceTxId.equals(widget.initial.id) |
              l.targetTxId.equals(widget.initial.id)))
        .get();
    final links = <({int linkId, Transaction other})>[];
    for (final l in rows) {
      final otherId =
          l.sourceTxId == widget.initial.id ? l.targetTxId : l.sourceTxId;
      final other = await (db.select(db.transactions)
            ..where((t) => t.id.equals(otherId)))
          .getSingleOrNull();
      if (other != null) links.add((linkId: l.id, other: other));
    }
    final recent = await (db.select(db.transactions)
          ..where((t) => t.ledgerId.equals(widget.initial.ledgerId))
          ..orderBy([
            (t) => d.OrderingTerm(
                expression: t.happenedAt, mode: d.OrderingMode.desc),
          ])
          ..limit(120))
        .get();
    final linkedIds = links.map((e) => e.other.id).toSet();
    final cands = recent
        .where((t) =>
            t.id != widget.initial.id && !linkedIds.contains(t.id))
        .toList();
    if (!mounted) return;
    setState(() {
      _links = links;
      _candidates = cands;
      _loading = false;
    });
  }

  Future<void> _add(Transaction other) async {
    final repo = ref.read(repositoryProvider);
    if (repo is! LocalRepository) return;
    try {
      await TxRelationService.addLink(repo, widget.initial.id, other.id);
      widget.onChanged();
      await _load();
    } catch (e) {
      if (mounted) showBeeToast(context, '$e', tone: BeeTone.error);
    }
  }

  Future<void> _remove(int linkId) async {
    final repo = ref.read(repositoryProvider);
    if (repo is! LocalRepository) return;
    try {
      await TxRelationService.removeLink(repo, linkId);
      widget.onChanged();
      await _load();
    } catch (e) {
      if (mounted) showBeeToast(context, '$e', tone: BeeTone.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()));
    }
    final q = _query.trim();
    final filtered = q.isEmpty
        ? _candidates
        : _candidates
            .where((t) => (t.note ?? '').contains(q))
            .toList();
    final hint = Theme.of(context).hintColor;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.55,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_links.isNotEmpty) ...[
            Text('已关联', style: TextStyle(fontSize: 12, color: hint)),
            const SizedBox(height: 6),
            for (final e in _links)
              Row(children: [
                Expanded(
                    child: Text(
                        '${widget.titleOf(e.other)}  ${e.other.amount.toStringAsFixed(2)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis)),
                TextButton(
                    onPressed: () => _remove(e.linkId),
                    child: const Text('解除')),
              ]),
            const Divider(height: 18),
          ],
          Text('添加关联', style: TextStyle(fontSize: 12, color: hint)),
          const SizedBox(height: 6),
          TextField(
            decoration: const InputDecoration(hintText: '搜索备注关键字'),
            onChanged: (v) => setState(() => _query = v),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: filtered.isEmpty
                ? Center(child: Text('没有可关联的流水', style: TextStyle(color: hint)))
                : ListView.builder(
                    itemCount: filtered.length,
                    itemBuilder: (context, i) {
                      final t = filtered[i];
                      final d = t.happenedAt;
                      final date =
                          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
                      return ListTile(
                        dense: true,
                        title: Text(widget.titleOf(t),
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text('$date · ${t.type}'),
                        trailing: Text(t.amount.toStringAsFixed(2)),
                        onTap: () => _add(t),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
