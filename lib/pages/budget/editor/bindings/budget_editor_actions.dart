part of '../../budget_edit_page.dart';

mixin _BudgetEditorActions on ConsumerState<BudgetEditPage> {
  late final TextEditingController _amount, _name, _minAmount, _maxAmount;
  late final int _ledgerId;
  late String _type;
  late String _statType;
  late DateTime _startMonth, _endMonth;
  final List<Category> _selectedCategories = [];
  final List<Project> _selectedProjects = [];
  List<Project> _allProjects = [];
  // v45：账户/标签过滤 + 上期结余结转
  final List<Account> _selectedAccounts = [];
  List<Account> _allAccounts = [];
  final List<Tag> _selectedTags = [];
  List<Tag> _allTags = [];
  bool _carryOver = false;
  bool _loading = true, _saving = false, _totalUnavailable = false;
  bool _txRangeEnabled = false, _repeatEnabled = false;
  int _repeatCount = 1;
  String? _loadError, _amountError, _rangeError, _periodError;
  List<Category> _categories = [];

  List<String> get _categoryDisplayNames => _selectedCategories
      .map((c) => CategoryUtils.getDisplayName(c.name, context))
      .toList();

  static DateTime _monthOnly(DateTime m) => DateTime(m.year, m.month);

  static DateTime _parseMonth(String? raw, DateTime fallback) {
    if (raw == null) return fallback;
    final parts = raw.split('-');
    if (parts.length != 2) return fallback;
    final y = int.tryParse(parts[0]), m = int.tryParse(parts[1]);
    if (y == null || m == null || m < 1 || m > 12) return fallback;
    return DateTime(y, m);
  }

  static String _monthKey(DateTime m) =>
      '${m.year.toString().padLeft(4, '0')}-${m.month.toString().padLeft(2, '0')}';

  static DateTime _addMonths(DateTime m, int delta) =>
      DateTime(m.year, m.month + delta);

  static int _monthsBetween(DateTime a, DateTime b) =>
      (b.year - a.year) * 12 + (b.month - a.month);

  static List<int> _budgetCategoryIds(Budget b) {
    final out = <int>[];
    final raw = b.categoryIds;
    if (raw != null && raw.trim().isNotEmpty) {
      for (final part in raw.split(',')) {
        final v = int.tryParse(part.trim());
        if (v != null) out.add(v);
      }
    }
    if (out.isEmpty && b.type == 'category' && b.categoryId != null) {
      out.add(b.categoryId!);
    }
    return out;
  }

  String _resolveType() => _selectedCategories.isNotEmpty ||
          _totalUnavailable ||
          (widget.isCategory && widget.budget == null)
      ? 'category'
      : 'total';

  @override
  void initState() {
    super.initState();
    _ledgerId = ref.read(currentLedgerIdProvider);
    final now = _monthOnly(DateTime.now());
    final existing = widget.budget;
    _type = existing?.type ?? (widget.isCategory ? 'category' : 'total');
    _statType = existing?.statType == 'income' ? 'income' : 'expense';
    _startMonth = _parseMonth(existing?.startMonth, now);
    _endMonth = _parseMonth(existing?.endMonth, _startMonth);
    if (_endMonth.isBefore(_startMonth)) _endMonth = _startMonth;
    _amount = TextEditingController(text: existing?.amount.toString() ?? '');
    _name = TextEditingController(text: existing?.name ?? '');
    _minAmount =
        TextEditingController(text: existing?.minAmount?.toString() ?? '');
    _maxAmount =
        TextEditingController(text: existing?.maxAmount?.toString() ?? '');
    _txRangeEnabled =
        existing != null && (existing.minAmount != null || existing.maxAmount != null);
    _carryOver = existing?.carryOver ?? false;
    _load();
  }

  @override
  void dispose() {
    _amount.dispose();
    _name.dispose();
    _minAmount.dispose();
    _maxAmount.dispose();
    super.dispose();
  }

  /// 指定月份是否已有别的总预算生效（编辑当前记录自身时不算冲突）。
  Future<bool> _totalExistsFor(DateTime month) async {
    final total = await ref
        .read(repositoryProvider)
        .getTotalBudgetForMonth(_ledgerId, month);
    if (total == null) return false;
    final existing = widget.budget;
    return existing == null || total.id != existing.id;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final repo = ref.read(repositoryProvider);
      final categories = await repo.getAllCategories();
      final totalUnavailable = await _totalExistsFor(_startMonth);
      final projects = repo is LocalRepository
          ? await ProjectService.list(repo, _ledgerId)
          : <Project>[];
      final accounts = repo is LocalRepository
          ? await repo.getAvailableAccountsForLedger(_ledgerId)
          : <Account>[];
      final tags = repo is LocalRepository ? await repo.getAllTags() : <Tag>[];
      Set<int> parseIdSet(String? raw) => (raw ?? '')
          .split(',')
          .map((s) => int.tryParse(s.trim()))
          .whereType<int>()
          .toSet();
      if (!mounted) return;
      final existing = widget.budget;
      final ids = existing == null ? const <int>[] : _budgetCategoryIds(existing);
      final projIdSet = parseIdSet(existing?.projectIds);
      final accIdSet = parseIdSet(existing?.accountIds);
      final tagIdSet = parseIdSet(existing?.tagIds);
      setState(() {
        _categories = categories;
        _allProjects = projects;
        _allAccounts = accounts;
        _allTags = tags;
        _selectedProjects
          ..clear()
          ..addAll(projects.where((p) => projIdSet.contains(p.id)));
        _selectedAccounts
          ..clear()
          ..addAll(accounts.where((a) => accIdSet.contains(a.id)));
        _selectedTags
          ..clear()
          ..addAll(tags.where((t) => tagIdSet.contains(t.id)));
        _selectedCategories
          ..clear()
          ..addAll(ids
              .map((id) => categories.where((c) => c.id == id).firstOrNull)
              .whereType<Category>());
        _totalUnavailable = totalUnavailable;
        _type = _resolveType();
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loadError = error.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _changeStartMonth(DateTime month) async {
    if (_saving || _loading || !mounted) return;
    final target = _monthOnly(month);
    final end = _endMonth.isBefore(target) ? target : _endMonth;
    setState(() {
      _startMonth = target;
      _endMonth = end;
      _periodError = null;
    });
    try {
      final totalUnavailable = await _totalExistsFor(target);
      if (!mounted || _startMonth != target) return;
      setState(() {
        _totalUnavailable = totalUnavailable;
        _type = _resolveType();
      });
    } catch (_) {
      // 读取失败时保持原可用性判断，保存前仍会走写入守卫。
    }
  }

  void _changeEndMonth(DateTime month) {
    if (_saving || _loading) return;
    final target = _monthOnly(month);
    final l = AppLocalizations.of(context);
    setState(() {
      _endMonth = target;
      _periodError =
          target.isBefore(_startMonth) ? l.budgetPeriodInvalid : null;
    });
  }

  void _changeStatType(String value) {
    if (_saving || _loading || value == _statType) return;
    setState(() {
      _statType = value == 'income' ? 'income' : 'expense';
      _selectedCategories.removeWhere((c) => c.kind != _statType);
      _type = _resolveType();
    });
  }

  void _removeCategoryAt(int index) {
    if (_saving || _loading) return;
    if (index < 0 || index >= _selectedCategories.length) return;
    setState(() {
      _selectedCategories.removeAt(index);
      _type = _resolveType();
    });
  }

  Future<void> _pickCategory() async {
    if (_saving || _loading) return;
    final l = AppLocalizations.of(context);
    final options = _categories
        .where((c) => c.kind == _statType && c.parentId == null)
        .toList();
    final picked = await showBeeSheet<List<int>>(context,
        title: l.budgetCategoryTitle,
        child: _BudgetCategoryPicker(
            categories: options,
            initialIds: _selectedCategories.map((c) => c.id).toSet(),
            searchLabel: l.commonSearch,
            emptyLabel: l.budgetCategoryHint,
            selectAllLabel: l.budgetSelectAll,
            doneLabel: l.budgetDone));
    if (picked == null || !mounted) return;
    setState(() {
      _selectedCategories
        ..clear()
        ..addAll(options.where((c) => picked.contains(c.id)));
      _type = _resolveType();
    });
  }

  Future<void> _guardWrite() async {
    if (ref.read(currentLedgerIdProvider) != _ledgerId ||
        widget.budget != null && widget.budget!.ledgerId != _ledgerId) {
      throw StateError('Budget ledger changed');
    }
    final ledger = await ref.read(currentLedgerProvider.future);
    if (ledger != null && ledger.isShared && ledger.myRole != 'owner') {
      throw StateError('Budget is owner-only');
    }
    if (ref.read(currentLedgerIdProvider) != _ledgerId) {
      throw StateError('Budget ledger changed');
    }
  }

  void _saved(String message) {
    ref.read(budgetRefreshProvider.notifier).state++;
    unawaited(PostProcessor.sync(ref, ledgerId: _ledgerId));
    showBeeToast(context, message, tone: BeeTone.success);
    Navigator.pop(context);
  }

  Future<void> _save() async {
    if (_saving || _loading) return;
    final l = AppLocalizations.of(context),
        raw = BeeDecimalInputFormatter.normalize(_amount.text.trim()),
        value = double.tryParse(raw);
    if (value == null || !value.isFinite || value <= 0) {
      setState(() => _amountError = l.budgetAmountHint);
      return;
    }
    if (_endMonth.isBefore(_startMonth)) {
      setState(() => _periodError = l.budgetPeriodInvalid);
      return;
    }
    if (_type == 'category' && _selectedCategories.isEmpty) {
      showBeeToast(context, l.budgetCategoryHint, tone: BeeTone.error);
      return;
    }
    double? min, max;
    if (_txRangeEnabled) {
      final minRaw = BeeDecimalInputFormatter.normalize(_minAmount.text.trim());
      final maxRaw = BeeDecimalInputFormatter.normalize(_maxAmount.text.trim());
      final minV = minRaw.isEmpty ? null : double.tryParse(minRaw);
      final maxV = maxRaw.isEmpty ? null : double.tryParse(maxRaw);
      final minOk = minRaw.isEmpty || (minV != null && minV.isFinite && minV >= 0);
      final maxOk = maxRaw.isEmpty || (maxV != null && maxV.isFinite && maxV >= 0);
      final ordered = minV == null || maxV == null || minV <= maxV;
      if (!minOk || !maxOk || !ordered || (minV == null && maxV == null)) {
        setState(() => _rangeError = l.budgetAmountRangeInvalid);
        return;
      }
      min = minV;
      max = maxV;
    }
    setState(() {
      _saving = true;
      _rangeError = null;
    });
    try {
      await _guardWrite();
      if (!mounted) return;
      final repo = ref.read(repositoryProvider), existing = widget.budget;
      final ids = _selectedCategories.map((c) => c.id).toList();
      final typeStr = ids.isEmpty ? 'total' : 'category';
      final firstId = ids.isEmpty ? null : ids.first;
      final catIds = ids.join(',');
      final projIds = _selectedProjects.map((p) => p.id).join(',');
      final accIds = _selectedAccounts.map((a) => a.id).join(',');
      final tagIds = _selectedTags.map((t) => t.id).join(',');
      final nameStr = _name.text.trim();
      final startKey = _monthKey(_startMonth), endKey = _monthKey(_endMonth);
      if (existing != null) {
        await repo.updateBudgetAdvanced(existing.id,
            type: typeStr,
            categoryId: firstId,
            amount: value,
            name: nameStr,
            startMonth: startKey,
            endMonth: endKey,
            statType: _statType,
            minAmount: min,
            maxAmount: max,
            setRange: true,
            setCategoryId: true,
            categoryIds: catIds,
            projectIds: projIds,
            accountIds: accIds,
            tagIds: tagIds,
            carryOver: _carryOver);
      } else {
        final repeat = _repeatEnabled ? _repeatCount.clamp(1, 24) : 1;
        final spanMonths = _monthsBetween(_startMonth, _endMonth) + 1;
        for (var i = 0; i < repeat; i++) {
          final s = _addMonths(_startMonth, spanMonths * i);
          final e = _addMonths(_endMonth, spanMonths * i);
          await repo.createBudgetAdvanced(
              ledgerId: _ledgerId,
              type: typeStr,
              categoryId: firstId,
              amount: value,
              name: nameStr.isEmpty ? null : nameStr,
              startMonth: _monthKey(s),
              endMonth: _monthKey(e),
              statType: _statType,
              minAmount: min,
              maxAmount: max,
              categoryIds: catIds.isEmpty ? null : catIds,
              projectIds: projIds.isEmpty ? null : projIds,
              accountIds: accIds.isEmpty ? null : accIds,
              tagIds: tagIds.isEmpty ? null : tagIds,
              carryOver: _carryOver,
              startDay: 1);
        }
      }
      if (mounted) _saved(l.budgetSaveSuccess);
    } catch (error) {
      if (mounted) {
        showBeeToast(context, '${l.commonError}: $error', tone: BeeTone.error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    if (_saving || _loading || widget.budget == null) return;
    final l = AppLocalizations.of(context);
    final confirmed = await showBeeDialog<bool>(context,
        title: l.commonDelete,
        child: Text(l.budgetDeleteConfirm),
        actions: [
          BeeButton(
              label: l.commonCancel,
              kind: BeeButtonKind.secondary,
              onPressed: () => Navigator.pop(context, false)),
          BeeButton(
              label: l.commonDelete,
              kind: BeeButtonKind.danger,
              onPressed: () => Navigator.pop(context, true))
        ]);
    if (confirmed != true || !mounted || _saving) return;
    setState(() => _saving = true);
    try {
      await _guardWrite();
      if (!mounted) return;
      await ref.read(repositoryProvider).deleteBudget(widget.budget!.id);
      if (mounted) _saved(l.budgetDeleteSuccess);
    } catch (error) {
      if (mounted) {
        showBeeToast(context, '${l.commonError}: $error', tone: BeeTone.error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

/// 预算分类多选面板：草稿态保存在面板内，点「完成」才回传宿主。
class _BudgetCategoryPicker extends StatefulWidget {
  const _BudgetCategoryPicker(
      {required this.categories,
      required this.initialIds,
      required this.searchLabel,
      required this.emptyLabel,
      required this.selectAllLabel,
      required this.doneLabel});
  final List<Category> categories;
  final Set<int> initialIds;
  final String searchLabel, emptyLabel, selectAllLabel, doneLabel;
  @override
  State<_BudgetCategoryPicker> createState() => _BudgetCategoryPickerState();
}

class _BudgetCategoryPickerState extends State<_BudgetCategoryPicker> {
  late final Set<int> _draft = {...widget.initialIds};
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.categories.where((c) {
      final title = CategoryUtils.getDisplayName(c.name, context);
      return '$title ${c.name}'
          .toLowerCase()
          .contains(_query.trim().toLowerCase());
    }).toList();
    final allSelected =
        filtered.isNotEmpty && filtered.every((c) => _draft.contains(c.id));
    return Column(mainAxisSize: MainAxisSize.min, children: [
      BeeSearchField(
          hint: widget.searchLabel,
          onChanged: (value) => setState(() => _query = value)),
      const SizedBox(height: 8),
      Flexible(
          child: filtered.isEmpty
              ? BeeEmptyState(title: widget.emptyLabel)
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final c in filtered)
                      BeeMenuRow(
                          title: CategoryUtils.getDisplayName(c.name, context),
                          leading: RecordingCategoryIcon(category: c, size: 24),
                          selected: _draft.contains(c.id),
                          divider: true,
                          onTap: () => setState(() {
                                _draft.contains(c.id)
                                    ? _draft.remove(c.id)
                                    : _draft.add(c.id);
                              }))
                  ])),
      const SizedBox(height: 8),
      Row(children: [
        TextButton(
            style: TextButton.styleFrom(
                minimumSize: const Size(0, 44),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            onPressed: filtered.isEmpty
                ? null
                : () => setState(() {
                      if (allSelected) {
                        for (final c in filtered) {
                          _draft.remove(c.id);
                        }
                      } else {
                        for (final c in filtered) {
                          _draft.add(c.id);
                        }
                      }
                    }),
            child: Text(widget.selectAllLabel)),
        const Spacer(),
        BeeButton(
            label: widget.doneLabel,
            onPressed: () => Navigator.pop(context, _draft.toList()))
      ])
    ]);
  }
}
