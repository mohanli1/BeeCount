import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/db.dart';
import '../../../data/repositories/local/local_repository.dart';
import '../../../l10n/app_localizations.dart';
import '../../../providers.dart';
import '../../../services/transaction/relation_service.dart';
import '../../../utils/currencies.dart';
import '../../../utils/format_money.dart';
import '../../shared/scaffold/widgets/page_scaffold.dart';
import 'reimbursement_slip_page.dart';

/// 报销管理页（v46 统一模型）：唯一数据模型 = 报销单。
///
/// 「报销中 / 已报销」不再是独立状态，而是同一张报销单的「未结清 / 已结清」；
/// 记账页的单笔报销只是只含一笔支出的报销单。
class ReimbursementPage extends ConsumerStatefulWidget {
  const ReimbursementPage({super.key});

  @override
  ConsumerState<ReimbursementPage> createState() => _ReimbursementPageState();
}

class _ReimbursementPageState extends ConsumerState<ReimbursementPage> {
  /// 0 = 报销中（未结清），1 = 已结清，2 = 全部。
  int _filter = 0;
  int? _ledgerId;
  List<ReimbursementSlip> _slips = const [];
  Map<int, SlipSummary> _sums = const {};
  bool _loading = true;

  Future<void> _ensure(int ledgerId) async {
    if (_ledgerId == ledgerId) return;
    _ledgerId = ledgerId;
    await _refresh(ledgerId);
  }

  Future<void> _refresh(int ledgerId) async {
    final repo = ref.read(repositoryProvider);
    if (repo is! LocalRepository) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final slips = await SlipService.list(repo, ledgerId);
      final sums = <int, SlipSummary>{};
      for (final s in slips) {
        sums[s.id] = await SlipService.summary(repo, s.id);
      }
      if (!mounted || _ledgerId != ledgerId) return;
      setState(() {
        _slips = slips;
        _sums = sums;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _newSlip() async {
    final ledgerId = ref.read(currentLedgerIdProvider);
    final repo = ref.read(repositoryProvider);
    if (repo is! LocalRepository) return;
    final name = await showBeeSheet<String>(
      context,
      title: '新建报销单',
      child: const _NewSlipSheet(),
    );
    if (name == null || !mounted) return;
    try {
      final id = await SlipService.create(repo, ledgerId, name);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ReimbursementSlipPage(slipId: id)));
      if (!mounted) return;
      _ledgerId = null;
      await _ensure(ledgerId);
    } catch (e) {
      if (mounted) showBeeToast(context, '$e', tone: BeeTone.error);
    }
  }

  Future<void> _open(ReimbursementSlip slip) async {
    final ledgerId = slip.ledgerId;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ReimbursementSlipPage(slipId: slip.id)));
    if (!mounted) return;
    _ledgerId = null;
    await _ensure(ledgerId);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final ledgerId = ref.watch(currentLedgerIdProvider);
    final hidden = ref.watch(hideAmountsProvider);
    final ledger = ref.watch(currentLedgerProvider).valueOrNull;
    final symbol = getCurrencySymbol(ledger?.currency ?? 'CNY');
    _ensure(ledgerId);

    String money(double v) => hidden
        ? '••••'
        : '$symbol${formatMoneyCompact(v.abs(), trimZeros: false)}';

    final filtered = _slips.where((s) {
      if (_filter == 2) return true;
      return _filter == 0
          ? s.status == SlipStatus.open
          : s.status == SlipStatus.settled;
    }).toList();

    // 报销中待收合计（未结清单据的 支出合计 − 已收款，负数按 0 计）。
    double pendingTotal = 0;
    for (final s in _slips) {
      if (s.status != SlipStatus.open) continue;
      final sum = _sums[s.id];
      if (sum == null) continue;
      final left = sum.expenseTotal - sum.receiptTotal;
      if (left > 0) pendingTotal += left;
    }

    return V4PageScaffold(
      body: Column(children: [
        BeePageHeader(title: l.reimbursementTitle, leading: const BackButton()),
        Padding(
          padding: const EdgeInsets.fromLTRB(17, 0, 17, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              BeeSegmented<int>(
                dense: true,
                items: const [
                  BeeSegment(0, '报销中'),
                  BeeSegment(1, '已结清'),
                  BeeSegment(2, '全部'),
                ],
                value: _filter,
                onChanged: (v) => setState(() => _filter = v),
              ),
              if (pendingTotal > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: BeeSurface(
                    child: Row(children: [
                      const BeeLineIcon('ReceiptText', size: 18),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('报销中待收')),
                      Text(money(pendingTotal),
                          style: const TextStyle(
                              fontSize: 15, fontWeight: FontWeight.w600)),
                    ]),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(17, 0, 17, 10),
          child: Row(children: [
            Expanded(
              child: Text('报销单（${filtered.length}）',
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600)),
            ),
            FilledButton.icon(
              onPressed: _newSlip,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('新建报销单'),
            ),
          ]),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : filtered.isEmpty
                  ? BeeEmptyState(
                      title: _filter == 0 ? '没有报销中的报销单' : '还没有报销单',
                      message:
                          '记账时把支出设为「报销中 / 已报销」，或在报销单里把多笔支出归到一起，分次收款后一键结清差额',
                      icon: const BeeLineIcon('ReceiptText', size: 44),
                      action: BeeButton(
                        label: '新建报销单',
                        icon: const Icon(Icons.add_rounded, size: 18),
                        onPressed: _newSlip,
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(17, 0, 17, 24),
                      itemCount: filtered.length,
                      itemBuilder: (context, i) {
                        final s = filtered[i];
                        final sum = _sums[s.id];
                        final settled = s.status == SlipStatus.settled;
                        final left = sum == null
                            ? 0.0
                            : sum.expenseTotal - sum.receiptTotal;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: BeeSurface(
                            child: InkWell(
                              onTap: () => _open(s),
                              child: Row(children: [
                                const BeeLineIcon('ReceiptText', size: 20),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(s.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 14)),
                                      const SizedBox(height: 3),
                                      Text(
                                        sum == null
                                            ? ''
                                            : settled
                                                ? '支出 ${money(sum.expenseTotal)} · 已收 ${money(sum.receiptTotal)}'
                                                : '支出 ${money(sum.expenseTotal)} · 已收 ${money(sum.receiptTotal)}'
                                                    '${left > 0 ? ' · 待收 ${money(left)}' : ''}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 12,
                                            color: Theme.of(context)
                                                .hintColor),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                BeeChoiceChip(
                                    label: settled ? '已结清' : '报销中',
                                    compact: true,
                                    selected: true,
                                    onSelected: null),
                              ]),
                            ),
                          ),
                        );
                      },
                    ),
        ),
      ]),
    );
  }
}

class _NewSlipSheet extends StatefulWidget {
  const _NewSlipSheet();

  @override
  State<_NewSlipSheet> createState() => _NewSlipSheetState();
}

class _NewSlipSheetState extends State<_NewSlipSheet> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _ctrl.text.trim();
    if (v.isEmpty) return;
    Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          decoration: const InputDecoration(hintText: '报销单名称（如 12月差旅）'),
        ),
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消')),
          const SizedBox(width: 8),
          FilledButton(onPressed: _submit, child: const Text('创建')),
        ]),
      ],
    );
  }
}
