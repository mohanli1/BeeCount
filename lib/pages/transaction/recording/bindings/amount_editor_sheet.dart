import 'dart:async';
import 'dart:io';
import 'package:intl/intl.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:beecount_ui/beecount_ui.dart';
import 'package:beecount_business_ui/beecount_business_ui.dart';
import 'package:flutter/services.dart';
import 'package:decimal/decimal.dart';
import 'package:flutter_cloud_sync/flutter_cloud_sync.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:beecount/pages/shared/pickers/wheel_date_picker.dart';
import 'recording_category_section.dart';
import '../../../../data/db.dart';
import '../../../../data/payment_channels.dart';
import '../../../../data/recording_category_usage.dart';
import '../../../../utils/payment_channel_label.dart';
import '../../../../providers/recording_category_sort_provider.dart';
import '../../../../providers/shared_ledger_providers.dart';
import '../../../../styles/tokens.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../services/data/note_history_service.dart';
import '../../../../models/note_history.dart';
import '../../../../services/attachment_service.dart';
import '../../../../providers.dart';
import '../../../../utils/ui_scale_extensions.dart';
import '../../../../utils/currencies.dart';
import '../../../../utils/format_money.dart';
import '../../../../widgets/payment_route_logos.dart';
import '../../../../utils/account_type_utils.dart';
import '../../../tag/widgets/tag_selector.dart';
import 'note_picker_dialog.dart';
import 'reimbursement_chain_row.dart';
import '../../../shared/selectors/account_selector.dart';
import '../../../../services/transaction/relation_service.dart';
import '../../../../data/repositories/local/local_repository.dart';
import '../../../shared/selectors/reimbursement_account_picker.dart';
import '../../../shared/selectors/currency_picker_sheet.dart';
import '../../../shared/currency/currency_flag.dart';
import '../../../shared/appearance/page_skin_scope.dart';
import '../../../attachment/attachment_preview_page.dart';
import '../../../attachment/bindings/attachment_source.dart';
import '../../reimbursement/reimbursement_slip_page.dart';
import '../../transaction_detail_page.dart';

/// 共享账本 tx 作者信息(创建人 + 最后编辑人)— 编辑器底部 sheet 用。
/// editingTransactionId=null(新建 tx)或非共享账本 → 返 null,widget 不渲染。
class _TxAuthorInfo {
  const _TxAuthorInfo({
    required this.creatorUserId,
    required this.lastEditedByUserId,
    required this.currentUserId,
    required this.members,
  });

  final String? creatorUserId;
  final String? lastEditedByUserId;
  final String? currentUserId;
  final List<BeeCountCloudLedgerMember> members;

  BeeCountCloudLedgerMember? memberOf(String? userId) {
    if (userId == null || userId.isEmpty) return null;
    for (final m in members) {
      if (m.userId == userId) return m;
    }
    return null;
  }
}

final _txAuthorInfoProvider =
    FutureProvider.autoDispose.family<_TxAuthorInfo?, int>((ref, txId) async {
  final repo = ref.watch(repositoryProvider);
  final tx = await repo.getTransactionById(txId);
  if (tx == null) return null;
  final ledger = await repo.getLedgerById(tx.ledgerId);
  if (ledger == null || !ledger.isShared) return null;
  final ledgerSyncId = ledger.syncId;
  if (ledgerSyncId == null || ledgerSyncId.isEmpty) return null;
  if (tx.createdByUserId == null && tx.lastEditedByUserId == null) return null;

  final cloud = await ref.watch(beecountCloudProviderInstance.future);
  if (cloud == null) return null;
  ref.watch(sharedResourceRefreshProvider);
  final me = await cloud.auth.currentUser;
  final members = await cloud.listMembers(ledgerId: ledgerSyncId);
  return _TxAuthorInfo(
    creatorUserId: tx.createdByUserId,
    lastEditedByUserId: tx.lastEditedByUserId,
    currentUserId: me?.id,
    members: members,
  );
});

/// 紧凑头像组 — UX 规则(用户指定):
///   - 创建人 != 编辑人:展示两个头像(long-press tooltip 区分"创建" / "最后编辑")
///   - 创建人 == 编辑人 == 自己:不展示(自己的 tx 看自己头像无意义)
///   - 创建人 == 编辑人 != 自己:展示一个头像(long-press tooltip "X 创建并编辑")
class _TxAuthorAvatars extends ConsumerWidget {
  const _TxAuthorAvatars({required this.editingTransactionId});

  final int editingTransactionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final infoAsync = ref.watch(_txAuthorInfoProvider(editingTransactionId));
    final info = infoAsync.valueOrNull;
    if (info == null) return const SizedBox.shrink();

    final creatorId = info.creatorUserId;
    final editorId = info.lastEditedByUserId;
    final meId = info.currentUserId;
    final sameUser = creatorId != null && creatorId == editorId;

    // 单人(创建 == 编辑)且就是自己 → 整体不显示
    if (sameUser && creatorId == meId) return const SizedBox.shrink();

    final cloud = ref.watch(beecountCloudProviderInstance).valueOrNull;
    final baseUrl = cloud?.baseUrl;

    final authors = <RecordingAuthor>[];
    if (sameUser) {
      // 同一人(非自己):展示一个头像,tooltip 提示"创建并编辑"
      authors.add(_author(
        member: info.memberOf(creatorId),
        userIdFallback: creatorId,
        baseUrl: baseUrl,
        tooltipBuilder: (name) => l10n.sharedTxCreatedAndEditedBy(name),
      ));
    } else {
      // 创建人 + 编辑人是两个人:两个头像都展示
      if (creatorId != null) {
        authors.add(_author(
          member: info.memberOf(creatorId),
          userIdFallback: creatorId,
          baseUrl: baseUrl,
          tooltipBuilder: (name) => l10n.sharedTxCreatedBy(name),
        ));
      }
      if (editorId != null && editorId != creatorId) {
        authors.add(_author(
          member: info.memberOf(editorId),
          userIdFallback: editorId,
          baseUrl: baseUrl,
          tooltipBuilder: (name) => l10n.sharedTxEditedBy(name),
        ));
      }
    }
    if (authors.isEmpty) return const SizedBox.shrink();
    return RecordingAuthors(authors: authors);
  }
}

// Resolve membership and URL semantics in the host; the package draws the avatars.
RecordingAuthor _author(
    {required BeeCountCloudLedgerMember? member,
    required String userIdFallback,
    required String? baseUrl,
    required String Function(String) tooltipBuilder}) {
  final name = member != null
      ? (member.displayName?.isNotEmpty == true
          ? member.displayName!
          : member.email.split('@').first)
      : userIdFallback;
  final relative = member?.avatarUrl;
  final absolute = relative != null && relative.isNotEmpty
      ? (relative.startsWith('http')
          ? relative
          : baseUrl == null
              ? null
              : '$baseUrl$relative')
      : null;
  return RecordingAuthor(
      name: name,
      tooltip: tooltipBuilder(name),
      image: absolute == null ? null : NetworkImage(absolute));
}

class _RecordingCategoryPreferenceControl<T> extends ConsumerStatefulWidget {
  const _RecordingCategoryPreferenceControl({
    required this.heading,
    required this.headingStyle,
    required this.hint,
    required this.items,
    required this.preference,
    required this.defaultValue,
    required this.save,
  });

  final String heading;
  final TextStyle headingStyle;
  final String hint;
  final List<BeeSegment<T>> items;
  final ProviderListenable<AsyncValue<T>> preference;
  final T defaultValue;
  final Future<void> Function(WidgetRef, T) save;

  @override
  ConsumerState<_RecordingCategoryPreferenceControl<T>> createState() =>
      _RecordingCategoryPreferenceControlState<T>();
}

class _RecordingCategoryPreferenceControlState<T>
    extends ConsumerState<_RecordingCategoryPreferenceControl<T>> {
  bool _saving = false;
  bool _saveFailed = false;

  Future<void> _select(T value) async {
    if (_saving || ref.read(widget.preference).valueOrNull == value) {
      return;
    }
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    var failed = false;
    try {
      await widget.save(ref, value);
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _saveFailed = failed;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final preference = ref.watch(widget.preference);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(widget.heading, style: widget.headingStyle),
        const SizedBox(height: 8),
        BeeSegmented<T>(
          items: widget.items,
          value: preference.valueOrNull ?? widget.defaultValue,
          onChanged: _saving || preference.isLoading ? null : _select,
        ),
        const SizedBox(height: 6),
        Text(widget.hint),
        if (_saveFailed) ...[
          const SizedBox(height: 8),
          BeeStatus(label: l10n.v4RecordingSaveFailed, tone: BeeTone.error),
        ],
      ],
    );
  }
}

typedef AmountEditorResult = ({
  double amount,
  bool continueAdding,
  String? note,
  DateTime date,
  int? accountId,
  List<int> tagIds,
  List<File> pendingAttachments,
  bool excludeFromStats,
  bool excludeFromBudget,
  // v30 交易级多币种:交易币种(有账户=账户币种;无账户=手选,默认本位币)
  // 与折本位币快照(同币种 == amount;外币 = amount × 汇率,缺汇率已在提交前阻断)。
  String? currencyCode,
  double? nativeAmount,
  // v39 报销:0=非报销 1=报销中 2=已报销。仅支出有效。
  // reimbursedAmount 在"已报销"快捷路径下记全额(视为公司已全报)。
  int reimbursementStatus,
  double reimbursedAmount,
  // v44 报销到账账户（跨账户报销时选收款账户）。
  int? reimbursementAccountId,
  // v45 报销到账日期（默认今天；可补记历史报销）。
  DateTime? reimbursementDate,
  // v46 支付渠道稳定 key（见 PaymentChannels）；null = 未记录/不记录。
  String? paymentChannel,
  // v49 优惠金额（原价 − 实付；仅支出；0 = 无优惠）。
  double discountAmount,
});

/// v47 支出侧「已报销」链路（已落库的报销单 / 旧报销到账收入）。
class _ExpenseChainData {
  const _ExpenseChainData({
    required this.amount,
    required this.type,
    required this.when,
    this.accountName,
    this.slipId,
    this.targetTxId,
    this.receiptCount = 0,
  });

  final double amount;
  final String type;
  final String? accountName;
  final DateTime when;
  final int? slipId;

  /// 单笔收款 / 结清差额流水 id；多笔收款时为空，点击进入报销单。
  final int? targetTxId;
  final int receiptCount;
}

/// v47 收入侧「报销收款」→ 原账单链路。
class _OriginBillData {
  const _OriginBillData({
    required this.amount,
    required this.when,
    required this.count,
    this.accountName,
    this.originTxId,
    this.originLedgerId,
    this.slipId,
  });

  final double amount;
  final String? accountName;
  final DateTime when;
  final int count;
  final int? originTxId;
  final int? originLedgerId;
  final int? slipId;
}

class AmountEditorSheet extends ConsumerStatefulWidget {
  final String categoryName; // 仅用于上层提交，不在UI展示
  final int? categoryId; // 当前本地分类ID，用于筛选历史备注
  final String? categorySyncId; // 共享账本分类同步ID，用于筛选历史备注
  final DateTime initialDate;
  final double? initialAmount;
  final String? initialNote;
  final int? initialAccountId;
  final List<int>? initialTagIds; // 初始标签ID列表
  final bool showAccountPicker; // 是否显示账户选择
  final bool allowContinueAdding; // 双击完成后回到分类选择继续新建
  final FutureOr<void> Function(AmountEditorResult) onSubmit;
  final bool cardLayout;
  // The page reads this above Scaffold, which removes handled keyboard insets.
  final bool systemKeyboardVisible;
  final Widget? categorySection;
  final ValueListenable<VoidCallback?>? moreCategoriesFallback;
  final bool canSubmit;
  /// 借贷必须选择资金账户（其它类型沿用「账户可空」的旧行为）。
  final bool requireAccount;
  final bool externalDraftChanged;
  final Future<void> Function(int ledgerId)? onLedgerChanged;
  final int ledgerId;
  final int? editingTransactionId; // 编辑模式时的交易ID，用于显示已有附件
  final String transactionKind; // 'expense' / 'income' / 'transfer'，决定标记开关可见性
  final bool initialExcludeFromStats; // 不计入收支，编辑模式回显
  final bool initialExcludeFromBudget; // 不计入预算，编辑模式回显
  /// v39 报销状态回显(0/1/2)。仅支出可见。
  final int initialReimbursementStatus;
  /// v39 已收回金额回显；"已报销"且未登记到账时等于支出金额。
  final double initialReimbursedAmount;
  /// 已结清报销单回显实收金额时的币种（收款流水原币或本位币），仅用于展示。
  final String? initialReimbursedCurrency;
  // v30 编辑模式回显:该笔的原币种与折算快照(用于推隐含汇率,只改备注时
  // 折算基准不漂移,.docs/multi-currency-ledger 01 §4.2)。
  final String? initialCurrencyCode;
  final double? initialNativeAmount;
  /// v46 支付渠道回显（null = 未记录/自动识别）。
  final String? initialPaymentChannel;

  /// v49 优惠金额回显（编辑支出时回填原 discountAmount；null/0 = 无优惠）。
  final double? initialDiscountAmount;
  // Controlled transfer currency. Changing it preserves all draft fields while
  // invalidating only the previous currency's rate / conversion snapshot.
  final String? fixedCurrencyCode;
  final String? blockedSubmitLabel;

  const AmountEditorSheet({
    super.key,
    required this.categoryName,
    this.categoryId,
    this.categorySyncId,
    required this.initialDate,
    this.initialAmount,
    this.initialNote,
    this.initialAccountId,
    this.initialTagIds,
    this.showAccountPicker = false,
    this.allowContinueAdding = false,
    required this.onSubmit,
    this.cardLayout = false,
    this.systemKeyboardVisible = false,
    this.categorySection,
    this.moreCategoriesFallback,
    this.canSubmit = true,
    this.requireAccount = false,
    this.externalDraftChanged = false,
    this.onLedgerChanged,
    required this.ledgerId,
    this.editingTransactionId,
    this.transactionKind = 'expense',
    this.initialExcludeFromStats = false,
    this.initialExcludeFromBudget = false,
    this.initialReimbursementStatus = 0,
    this.initialReimbursedAmount = 0,
    this.initialReimbursedCurrency,
    this.initialCurrencyCode,
    this.initialNativeAmount,
    this.initialPaymentChannel,
    this.initialDiscountAmount,
    this.fixedCurrencyCode,
    this.blockedSubmitLabel,
  });

  @override
  ConsumerState<AmountEditorSheet> createState() => AmountEditorSheetState();
}

class AmountEditorSheetState extends ConsumerState<AmountEditorSheet> {
  late String _amountStr;
  late DateTime _date;
  int? _selectedAccountId;
  bool _accountChoiceTouched = false;

  // v46 支付渠道：null + !_channelTouched = 自动识别；_channelTouched 后 null = 不记录。
  String? _paymentChannel;
  bool _channelTouched = false;
  String? _selectedAccountName;

  // v49 支出优惠金额（原价 − 实付；0 = 未填）。金额输入框始终是实付净额。
  double _discountAmount = 0;

  bool get hasDraftChanges => _hasCardDraft;

  // Switching into/out of transfer destroys the other editor. Prefilled copy
  // and historical values need protection even before they have been edited.
  bool get hasContentToDiscard =>
      _hasCardDraft ||
      (double.tryParse(_amountStr) ?? 0) != 0 ||
      _noteCtrl.text.trim().isNotEmpty ||
      _selectedTagIds.isNotEmpty ||
      _excludeFromStats ||
      _excludeFromBudget;

  /// A blank new editor can follow the income/expense default. User choices,
  /// including explicitly choosing no account, remain part of the draft.
  bool applyDefaultAccountIfUntouched(int? accountId) {
    if (_isSubmitting || _accountChoiceTouched || _hasCardDraft) return false;
    setState(() {
      _selectedAccountId = accountId;
      _selectedAccountCurrency = null;
    });
    if (accountId != null) {
      _loadAccountCurrency(accountId);
      // v49：切换支出/收入默认账户时同步刷新账户名（链路胶囊/渠道提示用）。
      _loadAccountName(accountId, autoFillChannel: false);
    } else {
      setState(() => _selectedAccountName = null);
    }
    return true;
  }

  final TextEditingController _noteCtrl = TextEditingController();
  // 运算缓存：支持简单 + / - 键入累计
  double _acc = 0;
  String? _op; // 最近一次运算符，null 表示尚未进入运算模式
  // 两个运算符键各自独立的模式(false=加/减,true=乘/除),长按各自切换,互不影响。
  bool _mulKey1 = false; // 键1:+ ↔ ×
  bool _mulKey2 = false; // 键2:− ↔ ÷

  // 高频备注列表（包含使用次数）
  List<NoteHistoryEntry> _frequentNotes = [];

  // 备注框焦点节点
  final FocusNode _noteFocusNode = FocusNode();
  bool _noteFieldHasFocus = false;
  bool _cardNoteExpanded = false;

  // 防重复提交标志
  bool _isSubmitting = false;
  Timer? _finishTapTimer;
  bool _discardConfirmed = false;

  // 已选标签ID列表
  late List<int> _selectedTagIds;

  // 待上传的附件列表（新建交易时）
  List<File> _pendingAttachments = [];

  // 交易标记（旗标弹窗）
  bool _excludeFromStats = false;
  bool _excludeFromBudget = false;

  // v39 报销三态：0=非报销 1=报销中 2=已报销（仅支出可见）
  int _reimbursementStatus = 0;
  double _reimbursedAmount = 0;
  int? _reimbursementAccountId;
  String? _reimbursementAccountName;
  DateTime? _reimbursementDate;

  // v47 链路：支出侧已报销 → 已报销流水；收入侧报销收款 → 原账单。
  _ExpenseChainData? _expenseChain;
  bool _expenseChainLoading = false;
  _OriginBillData? _originBill;

  // v30 交易级多币种(L7 自动探测 + L12 无账户手选)
  String? _pickedCurrency; // 无账户时手选的币种;null = 本位币
  String? _selectedAccountCurrency; // 所选账户的币种(异步查,null = 未选/未知)
  String? _rateStr; // 本笔汇率(字符串);编辑模式初值=隐含汇率,用户可改
  bool _rateManuallySet = false; // 手改/隐含汇率后不再被有效汇率覆盖
  bool _fetchingRate = false; // 正在自动拉取汇率(汇率行显示获取中)
  String? _rateFetchAttemptedFor; // 已自动拉过的币种(防循环重试)

  @override
  void initState() {
    super.initState();
    _date = widget.initialDate;
    _excludeFromStats = widget.initialExcludeFromStats;
    _excludeFromBudget = widget.initialExcludeFromBudget;
    _reimbursementStatus = widget.initialReimbursementStatus;
    _reimbursedAmount = widget.initialReimbursedAmount;
    _selectedAccountId = widget.initialAccountId;
    _paymentChannel = PaymentChannels.normalize(widget.initialPaymentChannel);
    final initDiscount = widget.initialDiscountAmount ?? 0;
    _discountAmount =
        initDiscount.isFinite && initDiscount > 0 ? initDiscount : 0;
    // 编辑态回显已选账户名（仅用于链路预览，不自动补渠道——旧数据不回填）。
    if (widget.initialAccountId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadAccountName(widget.initialAccountId, autoFillChannel: false);
      });
    }
    _selectedTagIds = List.from(widget.initialTagIds ?? []);
    _pickedCurrency = widget.initialCurrencyCode?.toUpperCase();
    // 编辑外币交易:汇率行初值 = 该笔隐含汇率(nativeAmount / amount),
    // 只改备注/分类时折算基准不漂移(01 §4.2)。
    final initAmount = widget.initialAmount ?? 0;
    final initNative = widget.initialNativeAmount;
    if (initNative != null && initAmount > 0) {
      // Equal amounts can be a valid historical foreign-currency rate of 1.
      // Keep the full double precision when changing only metadata.
      _rateStr = (initNative / initAmount).toString();
      _rateManuallySet = true;
    }
    if (widget.initialAccountId != null) {
      _loadAccountCurrency(widget.initialAccountId!);
    }
    // 保留原始小数（最多两位），避免编辑已有记录时小数被截断为整数
    final init = widget.initialAmount ?? 0;
    final s = init.toStringAsFixed(2);
    // 去除多余 0 和结尾的小数点
    final trimmed = s.contains('.')
        ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '')
        : s;
    _amountStr = trimmed.isEmpty ? '0' : trimmed;
    _noteCtrl.text = widget.initialNote ?? '';

    // 监听焦点变化
    _noteFocusNode.addListener(() {
      setState(() {
        _noteFieldHasFocus = _noteFocusNode.hasFocus;
      });
    });

    // 加载最近使用的备注
    _loadRecentNotes();
    if (widget.editingTransactionId != null) {
      if (widget.initialReimbursementStatus == 2 &&
          widget.transactionKind == 'expense') {
        _expenseChainLoading = true;
        _loadLinkedReimbursementAccount(widget.editingTransactionId!);
      } else if (widget.transactionKind == 'income') {
        _loadOriginBill(widget.editingTransactionId!);
      }
    }
  }

  @override
  void dispose() {
    _finishTapTimer?.cancel();
    _noteFocusNode.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant AmountEditorSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.transactionKind == 'transfer' &&
        oldWidget.fixedCurrencyCode?.toUpperCase() !=
            widget.fixedCurrencyCode?.toUpperCase()) {
      _rateStr = null;
      _rateManuallySet = false;
      _rateFetchAttemptedFor = null;
    }
    if (oldWidget.categoryId != widget.categoryId ||
        oldWidget.transactionKind != widget.transactionKind) {
      _loadRecentNotes();
    }
    // v40：从支出/收入切入借贷时，借贷金额锁定账本本位币；若刚选中的账户
    // 币种不匹配，清空选中，避免「按钮可保存但 createLoan 失败」。
    if (widget.transactionKind == 'loan' &&
        oldWidget.transactionKind != 'loan' &&
        _selectedAccountId != null) {
      final expected = (widget.fixedCurrencyCode ?? '').toUpperCase();
      if (expected.isNotEmpty &&
          (_selectedAccountCurrency ?? '').toUpperCase() != expected) {
        _selectedAccountId = null;
        _selectedAccountCurrency = null;
        _selectedAccountName = null;
      }
    }
  }

  Future<void> _loadRecentNotes() async {
    final requestedCategory = widget.categoryId;
    final requestedKind = widget.transactionKind;
    final repo = ref.read(repositoryProvider);
    final notes = await NoteHistoryService.getHistoryNotes(
      repository: repo,
      ledgerId: widget.ledgerId,
      scope: ref.read(noteHistoryScopeProvider),
      sort: ref.read(noteHistorySortProvider),
      categoryId: widget.categoryId,
      categorySyncId: widget.categorySyncId,
      limit: ref.read(noteHistoryLimitProvider),
    ).catchError((_) => <NoteHistoryEntry>[]);
    if (!mounted ||
        requestedCategory != widget.categoryId ||
        requestedKind != widget.transactionKind) {
      return;
    }
    setState(() {
      _frequentNotes = notes;
    });
  }

  Future<void> _loadLinkedReimbursementAccount(int expenseId) async {
    try {
      final repo = ref.read(repositoryProvider);
      int? accId;
      DateTime? when;
      _ExpenseChainData? chain;
      // v46：统一模型下「已报销」的到账信息来自报销单的收款流水。
      if (repo is LocalRepository) {
        final tx = await repo.getTransactionById(expenseId);
        if (tx?.slipId != null) {
          final sum = await SlipService.summary(repo, tx!.slipId!);
          final receipts = sum.receipts;
          final settles = sum.settles;
          final voucher = receipts.isNotEmpty
              ? receipts.first
              : (settles.isNotEmpty ? settles.first : null);
          if (voucher != null) {
            accId = voucher.accountId;
            when = voucher.happenedAt;
          }
          // v0.9.26：只有真实收款才回退到支出账户展示；补贴/坏账差额用自身账户。
          if (receipts.isNotEmpty) accId ??= tx.accountId;
          when ??= tx.happenedAt;
          final acc = accId == null ? null : await repo.getAccount(accId);
          final double amount;
          final String type;
          int? targetTxId;
          if (receipts.isNotEmpty) {
            amount = receipts.length == 1
                ? receipts.first.amount.abs()
                : sum.receiptTotal;
            type = '报销收款';
            if (receipts.length == 1) targetTxId = receipts.first.id;
          } else if (settles.isNotEmpty) {
            final s = settles.first;
            amount = s.amount.abs();
            type = s.type == 'income' ? '报销补贴' : '报销坏账';
            targetTxId = s.id;
          } else {
            final reimb = tx.reimbursedAmount ?? 0;
            amount = reimb > 0 ? reimb : tx.amount.abs();
            type = '报销收款';
          }
          chain = _ExpenseChainData(
            amount: amount,
            type: type,
            accountName: acc?.name,
            when: when,
            slipId: tx.slipId,
            targetTxId: targetTxId,
            receiptCount: receipts.length,
          );
        }
      }
      // 兼容尚未迁移的旧数据：取单笔报销关联的到账收入。
      if (chain == null) {
        final income = await repo.getReimbursementIncomeForExpense(expenseId);
        if (income != null) {
          accId = income.accountId;
          when = income.happenedAt;
          final acc = accId == null ? null : await repo.getAccount(accId);
          chain = _ExpenseChainData(
            amount: income.amount.abs(),
            type: '报销收款',
            accountName: acc?.name,
            when: income.happenedAt,
            targetTxId: income.id,
            receiptCount: 1,
          );
        }
      }
      if (chain == null && accId == null) {
        if (mounted) setState(() => _expenseChainLoading = false);
        return;
      }
      final account = accId == null ? null : await repo.getAccount(accId);
      if (!mounted) return;
      setState(() {
        _reimbursementAccountId = accId;
        _reimbursementAccountName = account?.name ?? _reimbursementAccountName;
        _reimbursementDate = when;
        _expenseChain = chain;
        _expenseChainLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _expenseChainLoading = false);
    }
  }

  /// v47：收入侧「报销收款」流水 → 原账单链路（来自所属报销单的支出 / 旧报销关联）。
  Future<void> _loadOriginBill(int incomeId) async {
    try {
      final repo = ref.read(repositoryProvider);
      if (repo is! LocalRepository) return;
      final tx = await repo.getTransactionById(incomeId);
      if (tx == null || tx.type != 'income') return;
      // 报销收款 / 报销补贴（均为收入）展示原账单；普通收入不挂。
      final isReceipt = tx.relationKind == TxRelationKind.slipReceipt ||
          tx.relationKind == TxRelationKind.slipSettle ||
          tx.reimbursementOfTxId != null;
      if (!isReceipt) return;
      var origins = <Transaction>[];
      int? slipId;
      if (tx.reimbursementOfTxId != null) {
        final origin = await repo.getTransactionById(tx.reimbursementOfTxId!);
        if (origin != null) origins = [origin];
      } else if (tx.slipId != null) {
        slipId = tx.slipId;
        final sum = await SlipService.summary(repo, tx.slipId!);
        origins = sum.expenses;
      }
      if (origins.isEmpty) return;
      final first = origins.first;
      final acc =
          first.accountId == null ? null : await repo.getAccount(first.accountId!);
      if (!mounted) return;
      setState(() {
        _originBill = _OriginBillData(
          amount: origins.fold<double>(0, (s, t) => s + t.amount.abs()),
          accountName: acc?.name,
          when: first.happenedAt,
          count: origins.length,
          originTxId: origins.length == 1 ? first.id : null,
          originLedgerId: first.ledgerId,
          slipId: slipId,
        );
      });
    } catch (_) {}
  }

  /// 点击支出侧链路：跳到已报销流水（单笔收款 → 收款流水详情；多笔 → 报销单）。
  void _openExpenseChain() {
    final chain = _expenseChain;
    if (chain == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final targetTxId = chain.targetTxId;
    final slipId = chain.slipId;
    if (targetTxId != null && (slipId == null || chain.receiptCount <= 1)) {
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => TransactionDetailPage(
              transactionId: targetTxId, ledgerId: widget.ledgerId)));
      return;
    }
    if (slipId != null) {
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ReimbursementSlipPage(slipId: slipId)));
    }
  }

  /// 点击收入侧「原账单」链路：单笔原支出 → 原流水详情；多笔 → 报销单。
  void _openOriginBill() {
    final origin = _originBill;
    if (origin == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final originTxId = origin.originTxId;
    if (origin.count == 1 && originTxId != null) {
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => TransactionDetailPage(
              transactionId: originTxId,
              ledgerId: origin.originLedgerId ?? widget.ledgerId)));
      return;
    }
    if (origin.slipId != null) {
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ReimbursementSlipPage(slipId: origin.slipId!)));
    }
  }

  /// v45：报销到账账户统一走共享账户选择器（图标 + 搜索），并排除借贷往来
  /// 虚拟账户与隐藏账户；支持跨账户到账（信用卡支出 → 微信/银行卡收款）。
  Future<void> _pickReimbursementAccount() async {
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final repo = ref.read(repositoryProvider);
    final accounts = await repo.getAllAccounts();
    if (!mounted) return;
    final picked = await pickReimbursementAccount(
      context,
      accounts: accounts,
      selectedId: _reimbursementAccountId,
      title: '报销到账账户',
    );
    if (picked == null || !mounted) return;
    final pickedAccount = accounts.where((a) => a.id == picked).firstOrNull;
    setState(() {
      _reimbursementAccountId = picked;
      _reimbursementAccountName = pickedAccount?.name;
    });
  }

  Future<void> _loadAccountCurrency(int accountId) async {
    final repo = ref.read(repositoryProvider);
    // getAccountCurrencyByAnyId:正数查主表;负数是共享账本 Owner 资源的
    // synthetic id(§7),查镜像表 —— 否则成员选 Owner 外币账户会被静默
    // 解析成本位币(审查发现)。
    final currency =
        await repo.getAccountCurrencyByAnyId(accountId).catchError((_) => null);
    if (!mounted || _selectedAccountId != accountId) return;
    setState(() {
      _selectedAccountCurrency = currency;
    });
  }

  /// 交易币种(币种优先联动,第 6 条):手选币种 → 账户列表按它过滤,所选账户
  /// 币种必然一致。有账户但其币种尚在异步加载时,fallback 手选币种(而非本位
  /// 币,避免加载窗口内汇率行闪没)。
  String _txCurrency() {
    if ((widget.transactionKind == 'transfer' ||
            widget.transactionKind == 'loan') &&
        widget.fixedCurrencyCode != null) {
      return widget.fixedCurrencyCode!.toUpperCase();
    }
    if (_selectedAccountId != null) {
      return _selectedAccountCurrency ??
          _pickedCurrency ??
          ref.read(currentLedgerCurrencyProvider);
    }
    return _pickedCurrency ?? ref.read(currentLedgerCurrencyProvider);
  }

  /// 本笔汇率:手改/隐含 > 有效汇率(effectiveRatesForLedgerProvider)。
  double? _currentRate() {
    if (_rateManuallySet) {
      final rate = double.tryParse(_rateStr ?? '');
      return rate != null && rate.isFinite && rate > 0 ? rate : null;
    }
    final rates = ref.read(effectiveRatesForLedgerProvider).valueOrNull;
    final er = rates?[_txCurrency()];
    final rate = er == null ? null : double.tryParse(er.rate);
    return rate != null && rate.isFinite && rate > 0 ? rate : null;
  }

  /// 外币且本地无该币种汇率时,自动拉一次(v30:记账页是汇率的新消费场景,
  /// 用户可能从没进过资产页/汇率页 → exchange_rates 表为空;且手选币种不在
  //// usedCurrencies 里,常规 refresh 不会带上它 → extraQuotes 显式传入)。
  /// 同一币种只自动试一次,失败后由用户手填(L8 缺失阻断仍兜底)。
  void _maybeAutoFetchRate() {
    final base = ref.read(currentLedgerCurrencyProvider);
    final txCurrency = _txCurrency();
    if (txCurrency == base || _rateManuallySet || _fetchingRate) return;
    if (_rateFetchAttemptedFor == txCurrency) return;
    final ratesAsync = ref.read(effectiveRatesForLedgerProvider);
    final rates = ratesAsync.valueOrNull;
    if (rates == null) return; // provider 尚未解析,等它先出结果
    if (rates.containsKey(txCurrency)) return; // 已有汇率
    _rateFetchAttemptedFor = txCurrency;
    setState(() => _fetchingRate = true);
    refreshExchangeRatesFromUi(ref, force: true, extraQuotes: {txCurrency})
        .whenComplete(() {
      if (mounted) setState(() => _fetchingRate = false);
    });
  }

  Future<void> _pickCurrency() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final l10n = AppLocalizations.of(context);
    final base = ref.read(currentLedgerCurrencyProvider);
    final picked = await showCurrencyPickerSheet(
      context,
      selected: _txCurrency(),
      primaryColor: Theme.of(context).colorScheme.primary,
      title: l10n.txCurrencyPickerTitle,
      rateBase: base, // 展示各币种对账本主币种的汇率
    );
    if (picked == null || !mounted) return;
    setState(() {
      _pickedCurrency =
          picked.toUpperCase() == base ? null : picked.toUpperCase();
      // 换币种后隐含/手改汇率作废,重新带有效汇率
      _rateStr = null;
      _rateManuallySet = false;
      // 币种优先联动(第 6 条):切币种 → 账户重置为不选,账户列表按新币种刷新
      // (AccountSelector.filterCurrency 变化触发重载)
      _selectedAccountId = null;
      _selectedAccountCurrency = null;
      _selectedAccountName = null;
    });
  }

  Widget _editorDialog(
          {required Widget title,
          required Widget content,
          required List<Widget> actions,
          Color? backgroundColor}) =>
      widget.cardLayout
          ? BeeDialog(title: title, content: content, actions: actions)
          : AlertDialog(
              title: title,
              content: content,
              actions: actions,
              backgroundColor: backgroundColor);

  Future<void> _editRate() async {
    final l10n = AppLocalizations.of(context);
    if (widget.cardLayout) {
      final entered = await showBeeDialog<String>(context,
          title: l10n.txRateLabel,
          child: BeeValidatedInput(
              label: l10n.txRateLabel,
              initial: _rateStr ?? _currentRate()?.toStringAsPrecision(6) ?? '',
              helper:
                  '1 ${_txCurrency()} = ? ${ref.read(currentLedgerCurrencyProvider)}',
              confirmLabel: l10n.commonConfirm,
              cancelLabel: l10n.commonCancel,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              validate: (text) {
                final value = double.tryParse(text);
                return value != null && value.isFinite && value > 0
                    ? null
                    : l10n.v4RateInvalid;
              },
              onCancel: () => Navigator.pop(context),
              onConfirm: (value) => Navigator.pop(context, value)));
      if (entered != null && mounted) {
        setState(() {
          _rateStr = entered;
          _rateManuallySet = true;
        });
      }
      return;
    }
    final ctrl = TextEditingController(
        text: _rateStr ?? _currentRate()?.toStringAsPrecision(6) ?? '');
    final entered = await showDialog<String>(
      context: context,
      builder: (dctx) => _editorDialog(
        title: Text(l10n.txRateLabel),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            hintText:
                '1 ${_txCurrency()} = ? ${ref.read(currentLedgerCurrencyProvider)}',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: Text(AppLocalizations.of(dctx).commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dctx, ctrl.text.trim()),
            child: Text(AppLocalizations.of(dctx).commonConfirm),
          ),
        ],
      ),
    );
    if (entered == null || !mounted) return;
    final v = double.tryParse(entered);
    if (v == null || !v.isFinite || v <= 0) return;
    setState(() {
      _rateStr = entered;
      _rateManuallySet = true;
    });
  }

  /// 币种标(金额表达式最左):点开即选(币种优先联动:选后账户重置、账户
  /// 列表按新币种过滤)。转账不显示:转账币种恒=账户币种,选了也会被忽略。
  Widget _buildCurrencyChip(BuildContext context) {
    // 转账与借贷的币种由资金账户/账本本位币决定，不提供手选币种。
    final transfer = widget.transactionKind == 'transfer' ||
        widget.transactionKind == 'loan';
    if (transfer && !widget.cardLayout) return const SizedBox.shrink();
    ref.watch(currentLedgerCurrencyProvider);
    final currency = _txCurrency();
    return RecordingCurrencyControl(
        currency: currency,
        onTap: transfer ? null : _pickCurrency,
        legacy: !widget.cardLayout,
        leading: widget.cardLayout
            ? null
            : currencyFlag(context, currency,
                width: 19, height: 14, radius: 4));
  }

  /// 折算预览(仅外币时出现,金额下方右对齐一行,反馈9):`≈ 86.40 CNY`。
  /// 汇率数字不展示(自动拉取内部使用);获取失败时本行变错误提示,可点手填(L8)。
  Widget _buildCurrencySection(BuildContext context) {
    if (widget.transactionKind == 'transfer' && !widget.cardLayout) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    final ledgerBase = ref.watch(currentLedgerCurrencyProvider);
    ref.watch(effectiveRatesForLedgerProvider);
    final txCurrency = _txCurrency();
    final isForeign = txCurrency != ledgerBase;
    if (!isForeign) return const SizedBox.shrink();

    final rate = _currentRate();
    if (rate == null && !_fetchingRate) {
      // 外币无汇率 → 自动拉一次(post-frame 防 build 中副作用;方法内幂等防重)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeAutoFetchRate();
      });
    }
    final current = double.tryParse(_amountStr) ?? 0.0;
    final amount = _op == null ? current : _compute(_acc, _op!, current).abs();
    final preview = (rate != null && rate > 0) ? (amount * rate) : null;
    final rateMissing = rate == null && !_fetchingRate;

    if (widget.cardLayout) {
      return RecordingConversionSummary(
          key: const ValueKey('recording-conversion'),
          label: l10n.v4RecordingConvertedLabel(ledgerBase),
          value: preview != null
              ? '≈ ${getCurrencySymbol(ledgerBase)}${preview.toStringAsFixed(2)}'
              : _fetchingRate
                  ? '…'
                  : l10n.txRateMissingHint,
          isError: rateMissing,
          onTap: _editRate);
    }

    return RecordingConversionHint(
        text: preview != null
            ? l10n.txConvertedPreview(preview.toStringAsFixed(2), ledgerBase)
            : _fetchingRate
                ? '≈ … $ledgerBase'
                : l10n.txRateMissingHint,
        error: rateMissing,
        onTap: rateMissing ? _editRate : null);
  }

  void _append(String s) {
    setState(() {
      if (s == '.') {
        if (_amountStr.contains('.')) return;
      }
      // 限制两位小数
      if (_amountStr.contains('.')) {
        final dot = _amountStr.indexOf('.');
        final decimals = _amountStr.length - dot - 1;
        if (s != '.' && decimals >= 2) return;
      }
      // 去除前导 0
      if (_amountStr == '0' && s != '.') {
        _amountStr = s;
      } else if (_amountStr == '-0' && s != '.') {
        _amountStr = '-$s';
      } else {
        _amountStr += s;
      }
    });
    SystemSound.play(SystemSoundType.click);
  }

  /// 数字格式化：最多两位小数，去掉末尾多余的 0 和小数点（用于回填操作数/结果）。
  String _fmtNumber(double v) {
    final s = v.abs().toStringAsFixed(2);
    final trimmed = s.contains('.')
        ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '')
        : s;
    return trimmed.isEmpty ? '0' : trimmed;
  }

  void _backspace() {
    setState(() {
      if (_op != null) {
        // 运算模式：当前操作数为 0/空 ⇒ 先删运算符，并把运算符前的数字还原
        // 到输入区，之后可继续逐位删除该数字（不再只能按 = 才能解除运算态）。
        if (_amountStr.isEmpty || _amountStr == '0') {
          _amountStr = _fmtNumber(_acc);
          _op = null;
          _acc = 0;
          return;
        }
        // 正在输入运算符后的操作数：删当前操作数的最后一位
        if (_amountStr.isEmpty) return;
        _amountStr = _amountStr.substring(0, _amountStr.length - 1);
        if (_amountStr.isEmpty || _amountStr == '-') _amountStr = '0';
        return;
      }
      if (_amountStr.isEmpty) return;
      _amountStr = _amountStr.substring(0, _amountStr.length - 1);
      if (_amountStr.isEmpty) _amountStr = '0';
    });
    SystemSound.play(SystemSoundType.click);
  }

  Future<void> _submit({required bool continueAdding}) async {
    if (_isSubmitting || !mounted || !widget.canSubmit) return;
    if (widget.cardLayout &&
        _selectedAccountId != null &&
        _selectedAccountCurrency == null) {
      return;
    }

    final current = double.tryParse(_amountStr) ?? 0.0;
    final total = _op == null ? current : _compute(_acc, _op!, current);
    if (!total.isFinite || total.abs() <= 0) return;

    setState(() => _isSubmitting = true);

    // v30:折本位币快照。外币且汇率无效 → 阻断(L8)。
    final txCurrency = _txCurrency();
    final ledgerBase = ref.read(currentLedgerCurrencyProvider);
    double? nativeAmount;
    if (txCurrency == ledgerBase) {
      nativeAmount = total.abs();
    } else {
      final rate = _currentRate();
      if (rate == null || rate <= 0) {
        if (mounted) {
          setState(() => _isSubmitting = false);
          showBeeToast(context, AppLocalizations.of(context).txRateMissingHint,
              tone: BeeTone.warning);
        }
        return;
      }
      nativeAmount = total.abs() * rate;
    }
    if (!nativeAmount.isFinite) {
      setState(() => _isSubmitting = false);
      showBeeToast(context, AppLocalizations.of(context).v4RecordingSaveFailed,
          tone: BeeTone.error);
      return;
    }

    HapticFeedback.lightImpact();
    SystemSound.play(SystemSoundType.click);
    try {
      await widget.onSubmit((
        amount: total.abs(), // 始终正数
        continueAdding: continueAdding,
        note: _noteCtrl.text.isEmpty ? null : _noteCtrl.text,
        date: _date,
        accountId: _selectedAccountId,
        tagIds: _selectedTagIds,
        pendingAttachments: _pendingAttachments,
        excludeFromStats: _excludeFromStats,
        excludeFromBudget: (widget.transactionKind == 'expense' ||
                widget.transactionKind == 'transfer') &&
            _excludeFromBudget,
        currencyCode: txCurrency,
        nativeAmount: nativeAmount,
        // 报销只对支出生效;选"已报销"且没有手填实收时传 0,由
        // ReimburseFlow.applyFromEditor 按收款账户/净值口径补默认全额。
        // 不能在这里填 total.abs():那是支出原币金额,外币支出会被当成
        // 本位币实收,凭空生成坏账(如 10 USD 支出记成实收 10 CNY)。
        reimbursementStatus:
            widget.transactionKind == 'expense' ? _reimbursementStatus : 0,
        reimbursedAmount: widget.transactionKind != 'expense'
            ? 0
            : (_reimbursementStatus == 2 ? _reimbursedAmount : 0),
        reimbursementAccountId: widget.transactionKind == 'expense' &&
                _reimbursementStatus == 2
            ? _reimbursementAccountId
            : null,
        reimbursementDate: widget.transactionKind == 'expense' &&
                _reimbursementStatus == 2
            ? _reimbursementDate
            : null,
        // 转账不写渠道；其余按用户选择（自动识别时由选钱包账户时补全）。
        paymentChannel:
            widget.transactionKind == 'transfer' ? null : _paymentChannel,
        // v49 优惠：仅支出可填；收入/转账恒 0。
        discountAmount:
            widget.transactionKind == 'expense' ? _discountAmount : 0,
      ));
    } catch (e) {
      if (mounted) {
        final base = AppLocalizations.of(context).v4RecordingSaveFailed;
        final msg = e is StateError ? e.message : null;
        showBeeToast(context, (msg == null || msg.isEmpty) ? base : msg,
            tone: BeeTone.error);
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  // 旧 _toggleSign 已废弃，符号由类别含义决定

  // _setToday 移除，改为点击日历按钮选择日期

  void _pickDate() async {
    // 关闭键盘，避免选择日期后键盘重新弹出
    FocusManager.instance.primaryFocus?.unfocus();

    // 等待键盘完全关闭
    await Future.delayed(const Duration(milliseconds: 100));

    if (!mounted) return;

    final showTime = ref.read(showTransactionTimeProvider);

    if (showTime) {
      // 显示时间功能开启时，使用两步选择器（先日期后时间）
      final res = await showWheelDateTimePicker(
        context,
        initial: _date,
        maxDate: DateTime.now(),
      );
      if (res != null && mounted) setState(() => _date = res);
    } else {
      // 普通模式，只选择日期
      final res = await showWheelDatePicker(
        context,
        initial: _date,
        mode: WheelDatePickerMode.ymd,
        maxDate: DateTime.now(),
      );
      if (res != null && mounted) setState(() => _date = res);
    }
  }

  /// 用 Decimal 精确运算(避免浮点漂移,如 0.1+0.2),左到右无运算符优先级,
  /// 除零保护;结果四舍五入到最多两位小数(金额精度)。
  double _compute(double a, String op, double b) {
    final da = Decimal.parse(a.toStringAsFixed(2));
    final db = Decimal.parse(b.toStringAsFixed(2));
    final Decimal r;
    switch (op) {
      case '+':
        r = da + db;
        break;
      case '-':
        r = da - db;
        break;
      case '×':
        r = da * db;
        break;
      case '÷':
        if (db == Decimal.zero) return a; // 除零保护:保持被除数不变
        r = (da.toRational() / db.toRational())
            .toDecimal(scaleOnInfinitePrecision: 12);
        break;
      default:
        return b;
    }
    return r.round(scale: 2).toDouble();
  }

  /// 运算符显示字形(减号用真减号 −,而非连字符 -)。
  String _opGlyph(String op) {
    switch (op) {
      case '-':
        return '−';
      case '×':
        return '×';
      case '÷':
        return '÷';
      default:
        return '+';
    }
  }

  @override
  Widget build(BuildContext context) {
    final keyboardHeight = MediaQuery.of(context).viewInsets.bottom;

    // 如果备注框有焦点且键盘弹出，固定增加100的padding
    final extraPadding =
        (_noteFieldHasFocus && keyboardHeight > 0) ? 100.0 : 0.0;

    double parsed() => double.tryParse(_amountStr) ?? 0.0;

    void applyOp(String op) {
      final cur = parsed();
      if (_op == null) {
        // 首次点击运算符，将当前值存入累加器
        _acc = cur;
      } else {
        // 左到右:先把上一个运算符算掉
        _acc = _compute(_acc, _op!, cur);
      }
      _op = op;
      _amountStr = '0';
      HapticFeedback.selectionClick();
      SystemSound.play(SystemSoundType.click);
      setState(() {});
    }

    // 计算等号：完成当前运算，将结果存入 _amountStr，清空运算状态
    void applyEquals() {
      if (_op == null) return; // 没有运算符，不执行
      final cur = parsed();
      final total = _compute(_acc, _op!, cur);
      // 格式化结果
      final s = total.abs().toStringAsFixed(2);
      final trimmed = s.contains('.')
          ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '')
          : s;
      _amountStr = trimmed.isEmpty ? '0' : trimmed;
      _acc = 0;
      _op = null;
      HapticFeedback.selectionClick();
      SystemSound.play(SystemSoundType.click);
      setState(() {});
    }

    String fmtDate(DateTime d) => '${d.year}/${d.month}/${d.day}';
    String fmtTime(DateTime d) =>
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}:${d.second.toString().padLeft(2, '0')}';
    final showTime = ref.watch(showTransactionTimeProvider);

    if (widget.cardLayout) {
      // v0.5：四个 Tab（支出/收入/转账/借贷）统一使用参考稿布局：
      // 顶部业务区（分类宫格 / 转账账户对 / 借贷表单）→ 备注+金额 →
      // 两行胶囊 → 左侧样式键盘（再记 / 保存）。
      return _buildReplicaLayout(context, applyOp, applyEquals);
    }

    return SafeArea(
      top: false,
      child: AnimatedPadding(
        duration: const Duration(milliseconds: 100),
        padding: EdgeInsets.fromLTRB(
          16,
          12,
          16,
          16 + extraPadding,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            RecordingLegacyAmount(
                amount: _amountStr,
                currency: _buildCurrencyChip(context),
                authors: widget.editingTransactionId == null
                    ? null
                    : _TxAuthorAvatars(
                        editingTransactionId: widget.editingTransactionId!),
                accumulated: _acc
                    .abs()
                    .toStringAsFixed(2)
                    .replaceFirst(RegExp(r'\.?0+$'), ''),
                operator: _op == null ? null : _opGlyph(_op!),
                result: _op == null
                    ? null
                    : _compute(_acc, _op!, parsed())
                        .abs()
                        .toStringAsFixed(2)
                        .replaceFirst(RegExp(r'\.?0+$'), ''),
                conversion: _buildCurrencySection(context)),
            const SizedBox(height: 10),
            RecordingNoteField(
                focusNode: _noteFocusNode,
                controller: _noteCtrl,
                hint: AppLocalizations.of(context).commonNoteHint,
                inline: false,
                historyLabel:
                    AppLocalizations.of(context).appearanceNoteHistory,
                onHistory: _frequentNotes.isEmpty
                    ? null
                    : () async {
                        await showDialog(
                            context: context,
                            builder: (context) => NotePickerDialog(
                                ledgerId: widget.ledgerId,
                                categoryId: widget.categoryId,
                                categorySyncId: widget.categorySyncId,
                                onNotePicked: (note) => setState(() {
                                      _noteCtrl.text = note;
                                      _noteCtrl.selection =
                                          TextSelection.collapsed(
                                              offset: note.length);
                                    })));
                      }),
            // 账户选择（仅在启用时显示）
            if (widget.showAccountPicker) ...[
              const SizedBox(height: 8),
              Consumer(
                builder: (context, ref, child) {
                  // 检查账户功能是否启用
                  final accountFeatureAsync =
                      ref.watch(accountFeatureEnabledProvider);
                  return accountFeatureAsync.when(
                    data: (enabled) {
                      if (!enabled) return const SizedBox.shrink();

                      // 使用新的横滑账户选择器
                      return AccountSelector(
                        key: const ValueKey('recording-account'),
                        selectedAccountId: _selectedAccountId,
                        ledgerId: widget.ledgerId,
                        // 币种优先联动:账户列表只显示当前所选币种的账户
                        filterCurrency: _txCurrency(),
                        // 账户隐藏(#240)E1 钉住:该笔交易本来挂的账户(编辑
                        // 态)若已被隐藏,选择器补回并打灰标,可原样保存。
                        pinnedAccountId: widget.initialAccountId,
                        onAccountSelected: (accountId) {
                          setState(() {
                            _accountChoiceTouched = true;
                            _selectedAccountId = accountId;
                            _selectedAccountCurrency = null; // 异步刷新
                          });
                          if (accountId != null) {
                            _loadAccountCurrency(accountId);
                          }
                          _loadAccountName(accountId,
                              autoFillChannel: true);
                        },
                      );
                    },
                    loading: () => const SizedBox.shrink(),
                    error: (_, __) => const SizedBox.shrink(),
                  );
                },
              ),
            ],
            // v46 支付渠道（转账不写渠道，不显示该行）
            if (widget.showAccountPicker &&
                widget.transactionKind != 'transfer') ...[
              const SizedBox(height: 8),
              _buildPaymentChannelRow(context),
            ],
            // 标签和附件选择区域（一行）
            const SizedBox(height: 8),
            _buildTagAndAttachmentRow(),
            const SizedBox(height: 10),
            RecordingLegacyKeypad(
                onDigit: _append,
                onBackspace: _backspace,
                onOperator: applyOp,
                firstMultiplies: _mulKey1,
                secondDivides: _mulKey2,
                onToggleFirst: () => setState(() => _mulKey1 = !_mulKey1),
                onToggleSecond: () => setState(() => _mulKey2 = !_mulKey2),
                onDate: () {
                  SystemSound.play(SystemSoundType.click);
                  _pickDate();
                },
                dateLabel: fmtDate(_date),
                timeLabel: showTime ? fmtTime(_date) : null,
                calculating: _op != null,
                saving: _isSubmitting,
                enabled: (_op != null || parsed().abs() > 0) && !_isSubmitting,
                continueAdding: widget.allowContinueAdding,
                finishLabel: AppLocalizations.of(context).commonFinish,
                doubleTapLabel:
                    AppLocalizations.of(context).transactionDoubleTapHint,
                onFinish: () {
                  if (_op != null) {
                    applyEquals();
                    return;
                  }
                  if (!widget.allowContinueAdding) {
                    _submit(continueAdding: false);
                    return;
                  }
                  if (_finishTapTimer != null) {
                    _finishTapTimer!.cancel();
                    _finishTapTimer = null;
                    _submit(continueAdding: true);
                    return;
                  }
                  _finishTapTimer =
                      Timer(const Duration(milliseconds: 300), () {
                    _finishTapTimer = null;
                    _submit(continueAdding: false);
                  });
                }),
          ],
        ),
      ),
    );
  }

  /// 读取账户名用于链路预览；[autoFillChannel]=true 表示用户主动选择账户，
  /// 此时若渠道仍为「自动识别」且账户是钱包账户（微信/支付宝/云闪付），自动补渠道。
  /// 绝不新建账户、不动余额；初始加载 autoFillChannel=false（旧数据不回填）。
  Future<void> _loadAccountName(int? accountId,
      {required bool autoFillChannel}) async {
    if (accountId == null) {
      if (mounted) setState(() => _selectedAccountName = null);
      return;
    }
    try {
      final acc = await ref.read(repositoryProvider).getAccount(accountId);
      if (!mounted) return;
      setState(() => _selectedAccountName = acc?.name);
      if (autoFillChannel && !_channelTouched) {
        final auto = PaymentChannels.fromWalletAccountName(acc?.name);
        if (auto != null && mounted) {
          setState(() => _paymentChannel = auto);
        }
      }
    } catch (_) {}
  }

  /// 当前渠道控件展示文案：已选渠道 → 链路预览（如 `微信支付 → 微信零钱`）；
  /// 未选时区分「自动识别」与显式「不记录」。
  String _paymentChannelDisplay(AppLocalizations l10n) {
    if (_paymentChannel != null) {
      return paymentChannelRouteText(l10n,
          channel: _paymentChannel, accountName: _selectedAccountName);
    }
    return _channelTouched ? l10n.paymentChannelNone : l10n.paymentChannelAuto;
  }

  /// 应用渠道选择（旧布局下拉与卡片布局选择弹层共用同一套语义）：
  /// `__auto__` 回到自动识别（按当前钱包账户补渠道），`__none__` 显式不记录。
  void _applyPaymentChannelChoice(String? v) {
    setState(() {
      if (v == '__auto__') {
        _channelTouched = false;
        _paymentChannel =
            PaymentChannels.fromWalletAccountName(_selectedAccountName);
      } else if (v == '__none__' || v == null) {
        _channelTouched = true;
        _paymentChannel = null;
      } else {
        _channelTouched = true;
        _paymentChannel = v;
      }
    });
  }

  /// 卡片布局·点「支付渠道」行：底部弹层选择
  /// （自动识别 / 微信支付 / 支付宝 / 云闪付 / 美团支付 / 京东支付 / 不记录）。
  Future<void> _pickCardPaymentChannel() async {
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final l10n = AppLocalizations.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final current =
        _paymentChannel ?? (_channelTouched ? '__none__' : '__auto__');
    final options = <(String, String)>[
      ('__auto__', l10n.paymentChannelAuto),
      for (final k in PaymentChannels.selectable)
        (k, paymentChannelLabel(l10n, k) ?? k),
      ('__none__', l10n.paymentChannelNone),
    ];
    await showBeeSheet<void>(
      context,
      title: l10n.paymentChannelLabelTitle,
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final (value, label) in options)
            ListTile(
              key: ValueKey('recording-payment-channel-option-$value'),
              title: Text(label),
              trailing: current == value
                  ? Icon(Icons.check, size: 20, color: primary)
                  : null,
              onTap: () {
                _applyPaymentChannelChoice(value);
                Navigator.pop(context);
              },
            ),
        ]),
      ),
    );
  }

  /// v49 支出优惠输入弹层：填的是**优惠额**（原价 = 实付 + 优惠）；
  /// 清空输入再确定 = 不优惠(0)；取消不改动；非法输入不允许确认。
  Future<void> _pickDiscount() async {
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final l10n = AppLocalizations.of(context);
    final result = await showDialog<double>(
      context: context,
      builder: (_) => _DiscountInputDialog(
        initialText: _discountAmount > 0 ? _fmtNumber(_discountAmount) : '',
        currencySymbol: getCurrencySymbol(_txCurrency()),
        l10n: l10n,
      ),
    );
    if (result != null && mounted) {
      setState(() => _discountAmount = result <= 0 ? 0 : result);
    }
  }

  /// v49 金额卡片右下角优惠小胶囊：未填「优惠」，已填「已优惠 ¥X」。
  /// 仅支出显示（收入/转账返回 null）。
  Widget? _buildDiscountChip(BuildContext context, AppLocalizations l10n) {
    if (widget.transactionKind != 'expense') return null;
    final theme = Theme.of(context);
    final has = _discountAmount > 0;
    final text = has
        ? l10n.transactionDiscountBadge(
            '${getCurrencySymbol(_txCurrency())}${_fmtNumber(_discountAmount)}')
        : l10n.recordingDiscountLabel;
    return Semantics(
      button: true,
      label: text,
      child: InkWell(
        key: const ValueKey('recording-discount'),
        borderRadius: BorderRadius.circular(9),
        onTap: _pickDiscount,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: (has ? theme.colorScheme.primary : theme.hintColor)
                .withValues(alpha: has ? .14 : .08),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            text,
            maxLines: 1,
            style: TextStyle(
              fontSize: 10,
              height: 1.0,
              fontWeight: has ? FontWeight.w600 : FontWeight.w500,
              color: has
                  ? theme.colorScheme.primary
                  : theme.colorScheme.onSurface.withValues(alpha: .6),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPaymentChannelRow(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final value =
        _paymentChannel ?? (_channelTouched ? '__none__' : '__auto__');
    final route = paymentChannelRouteText(l10n,
        channel: _paymentChannel, accountName: _selectedAccountName);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Text(l10n.paymentChannelLabelTitle,
              style: theme.textTheme.bodyMedium),
          const SizedBox(width: 12),
          Expanded(
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: const ValueKey('recording-payment-channel'),
                value: value,
                isExpanded: true,
                items: [
                  DropdownMenuItem(
                      value: '__auto__',
                      child: Text(l10n.paymentChannelAuto)),
                  for (final k in PaymentChannels.selectable)
                    DropdownMenuItem(
                        value: k,
                        child: Text(paymentChannelLabel(l10n, k) ?? k)),
                  DropdownMenuItem(
                      value: '__none__',
                      child: Text(l10n.paymentChannelNone)),
                ],
                onChanged: _applyPaymentChannelChoice,
              ),
            ),
          ),
        ]),
        if (route.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(route,
                textAlign: TextAlign.right,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.primary)),
          ),
      ],
    );
  }

  bool get _hasCardDraft =>
      widget.externalDraftChanged ||
      _op != null ||
      (double.tryParse(_amountStr) ?? 0) != (widget.initialAmount ?? 0) ||
      _noteCtrl.text != (widget.initialNote ?? '') ||
      _selectedAccountId != widget.initialAccountId ||
      _paymentChannel !=
          PaymentChannels.normalize(widget.initialPaymentChannel) ||
      _discountAmount != (widget.initialDiscountAmount ?? 0) ||
      _pickedCurrency != widget.initialCurrencyCode?.toUpperCase() ||
      _date != widget.initialDate ||
      _pendingAttachments.isNotEmpty ||
      _excludeFromStats != widget.initialExcludeFromStats ||
      _excludeFromBudget != widget.initialExcludeFromBudget ||
      // v40：报销状态/实收金额也是草稿的一部分，改动后返回不能静默丢失。
      _reimbursementStatus != widget.initialReimbursementStatus ||
      _reimbursedAmount != widget.initialReimbursedAmount ||
      _selectedTagIds.length != (widget.initialTagIds?.length ?? 0) ||
      !_selectedTagIds.toSet().containsAll(widget.initialTagIds ?? []);

  Future<void> _confirmCardDiscard() async {
    if (_isSubmitting || _discardConfirmed) return;
    // Android may deliver the same back action after hiding the IME. Dismiss
    // inline editing first, keeping the draft and custom keypad in place.
    if (_noteFocusNode.hasFocus) {
      _noteFocusNode.unfocus();
      return;
    }
    final l10n = AppLocalizations.of(context);
    final discard = await showDialog<bool>(
        context: context,
        builder: (context) => _editorDialog(
              title: Text(l10n.v4RecordingDiscardTitle),
              content: Text(l10n.v4RecordingDiscardMessage),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(l10n.commonCancel)),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(l10n.commonConfirm)),
              ],
            ));
    if (discard != true || !mounted) return;
    setState(() => _discardConfirmed = true);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) Navigator.of(context).pop();
  }

  void _clearCardAmount() => setState(() {
        _amountStr = '0';
        _acc = 0;
        _op = null;
      });

  Future<void> showRecordingOptions() =>
      _showFlagsDialog(showCategoryPreferences: true);

  Future<void> _pickCardHistory() async {
    FocusManager.instance.primaryFocus?.unfocus();
    await showDialog<void>(
        context: context,
        builder: (_) => NotePickerDialog(
            useV4: true,
            ledgerId: widget.ledgerId,
            categoryId: widget.categoryId,
            categorySyncId: widget.categorySyncId,
            onNotePicked: (note) => setState(() {
                  _noteCtrl.text = note;
                  _noteCtrl.selection =
                      TextSelection.collapsed(offset: note.length);
                })));
  }

  Future<void> _pickCardTags() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final result =
        await TagSelector.show(context, selectedTagIds: _selectedTagIds);
    if (result != null && mounted) setState(() => _selectedTagIds = result);
  }

  Future<void> _pickCardLedger() async {
    if (widget.onLedgerChanged == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final l10n = AppLocalizations.of(context);
    final selected = await showBeeSheet<int>(
      context,
      title: l10n.homeSwitchLedger,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .55,
        child: Consumer(
            builder: (context, ref, _) => ref.watch(ledgersStreamProvider).when(
                  skipLoadingOnReload: true,
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (_, __) => Center(child: Text(l10n.commonFailed)),
                  data: (ledgers) => BeeLedgerPicker(
                      ledgers: ledgers
                          .map((ledger) => BeeLedgerChoice(
                              id: '${ledger.id}',
                              name: ledger.name,
                              currency: ledger.currency))
                          .toList(),
                      currentId: '${widget.ledgerId}',
                      searchLabel: l10n.commonSearch,
                      emptyLabel: l10n.ledgersEmpty,
                      currentLabel: l10n.commonCurrent,
                      onSelected: (id) =>
                          Navigator.pop(context, int.parse(id))),
                )),
      ),
    );
    if (!mounted || selected == null || selected == widget.ledgerId) return;
    if (_hasCardDraft) {
      final discard = await showDialog<bool>(
          context: context,
          builder: (context) => _editorDialog(
                  title: Text(
                      AppLocalizations.of(context).v4RecordingDiscardTitle),
                  content: Text(
                      AppLocalizations.of(context).v4RecordingDiscardMessage),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: Text(AppLocalizations.of(context).commonCancel)),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child:
                            Text(AppLocalizations.of(context).commonConfirm)),
                  ]));
      if (discard != true || !mounted) return;
    }
    await widget.onLedgerChanged!(selected);
  }

  // ---------------------------------------------------------------------
  // v0.4 支出/收入记账页：参考稿布局
  // 顶部标签 → 分类 → 「备注 + 金额」 → 两行记一笔胶囊 → 左侧样式键盘。
  // 转账/借贷仍走共享的旧卡片布局（`_buildCardLayout`）。
  // ---------------------------------------------------------------------

  /// 点「账户」胶囊：打开选择账户弹层（参考稿的「选择账户」）。
  /// 用 `expandedPicker` 复用 AccountSelector 的加载/过滤/隐藏钉住逻辑，
  /// 返回 -1 代表「不选择账户」，null 代表取消关闭弹层。
  Future<void> _pickCardAccount() async {
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final l10n = AppLocalizations.of(context);
    final picked = await showBeeSheet<int>(
      context,
      title: l10n.accountSelectTitle,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .62,
        child: Builder(
          builder: (sheetContext) => AccountSelector(
            expandedPicker: true,
            selectedAccountId: _selectedAccountId,
            ledgerId: widget.ledgerId,
            filterCurrency: _txCurrency(),
            pinnedAccountId: widget.initialAccountId,
            onAccountSelected: (accountId) =>
                Navigator.of(sheetContext).pop(accountId ?? -1),
          ),
        ),
      ),
    );
    if (!mounted || picked == null) return;
    final accountId = picked == -1 ? null : picked;
    setState(() {
      _accountChoiceTouched = true;
      _selectedAccountId = accountId;
      _selectedAccountCurrency = null;
    });
    if (accountId != null) _loadAccountCurrency(accountId);
    // v46.1：卡片布局在用户主动选账户后同样补链路预览，并仅在渠道仍为
    // 「自动识别」时按钱包账户自动补渠道（初始加载/编辑旧数据不回填）。
    _loadAccountName(accountId, autoFillChannel: true);
  }

  Widget _buildReplicaLayout(BuildContext context, ValueChanged<String> applyOp,
      VoidCallback applyEquals) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = BeeCardTheme.of(context);
    final current = double.tryParse(_amountStr) ?? 0;
    final total = _op == null ? current : _compute(_acc, _op!, current);
    final valid = widget.canSubmit &&
        total.isFinite &&
        total.abs() > 0 &&
        !_isSubmitting &&
        (!widget.requireAccount || _selectedAccountId != null) &&
        (_selectedAccountId == null || _selectedAccountCurrency != null);
    final ledger = ref.watch(ledgerByIdProvider(widget.ledgerId)).valueOrNull;
    final accountsEnabled = widget.showAccountPicker &&
        (ref.watch(accountFeatureEnabledProvider).valueOrNull ?? false);
    final selectedAccount = _selectedAccountId == null
        ? null
        : ref.watch(accountByIdProvider(_selectedAccountId!)).valueOrNull;
    final tags =
        (ref.watch(tagsForCurrentLedgerProvider).valueOrNull ?? <Tag>[])
            .where((tag) => _selectedTagIds.contains(tag.id))
            .toList();
    final savedAttachments = widget.editingTransactionId == null
        ? <TransactionAttachment>[]
        : ref
                .watch(transactionAttachmentsProvider(
                    widget.editingTransactionId!))
                .valueOrNull ??
            <TransactionAttachment>[];
    final attachmentCount =
        savedAttachments.length + _pendingAttachments.length;
    final amount = _op == null
        ? (_amountStr.contains('.') ? _amountStr : current.toStringAsFixed(2))
        : '${_acc.toStringAsFixed(2)} ${_opGlyph(_op!)} $_amountStr';
    final availableHeight = MediaQuery.sizeOf(context).height -
        MediaQuery.viewPaddingOf(context).vertical;
    final compact = availableHeight < 720;
    final narrow = MediaQuery.sizeOf(context).width <= 340;
    // 极端矮屏（例如 320x445 的回归用例）只保留一行胶囊，避免固定区挤出屏幕。
    final ultra = availableHeight < 500;
    final editingText = widget.systemKeyboardVisible;
    final gap = compact && narrow ? 5.0 : (compact ? 6.0 : 8.0);
    final dateLabel =
        '${narrow ? '${_date.month}.${_date.day.toString().padLeft(2, '0')}' : DateFormat.MMMd(l10n.localeName).format(_date)}${ref.watch(showTransactionTimeProvider) ? ' ${_date.hour.toString().padLeft(2, '0')}:${_date.minute.toString().padLeft(2, '0')}' : ''}';

    // ---- 备注 + 金额 ----------------------------------------------------
    final noteWidget = Row(children: [
      Expanded(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.recordingNoteLabel,
                style: TextStyle(
                    fontSize: 10.5,
                    height: 1.1,
                    fontWeight: FontWeight.w500,
                    color: theme.hintColor)),
            RecordingNoteField(
              fieldKey: const ValueKey('recording-note'),
              focusNode: _noteFocusNode,
              controller: _noteCtrl,
              hint: l10n.commonNoteHint,
              onChanged: (_) => setState(() {}),
              inline: true,
              fontSize: 14,
              contentPadding: const EdgeInsets.symmetric(vertical: 2),
            ),
          ],
        ),
      ),
      Tooltip(
        message: l10n.appearanceNoteHistory,
        child: Semantics(
          label: l10n.appearanceNoteHistory,
          button: true,
          child: InkWell(
            key: const ValueKey('recording-note-history'),
            onTap: _pickCardHistory,
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: BeeLineIcon('History', size: 17, color: theme.hintColor),
            ),
          ),
        ),
      ),
    ]);

    final conversion = _txCurrency() == ref.watch(currentLedgerCurrencyProvider)
        ? null
        : _buildCurrencySection(context);
    final equalsChip = _op == null
        ? null
        : Material(
            key: const ValueKey('recording-equals'),
            color: Color.alphaBlend(
                theme.colorScheme.primary.withValues(alpha: .12),
                colors.surface),
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              onTap: applyEquals,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                child: Text(
                  '= ${total.isFinite ? total.abs().toStringAsFixed(2) : '—'}',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color.lerp(theme.colorScheme.primary,
                          theme.colorScheme.onSurface, .42)),
                ),
              ),
            ),
          );
    final noteAmountCard = RecordingNoteAmountCard(
      compact: compact,
      note: noteWidget,
      symbol:
          _txCurrency() == 'USD' ? 'US\$' : getCurrencySymbol(_txCurrency()),
      amount: amount,
      hint: ultra
          ? null
          : Text(l10n.v4RecordingCalculationHint,
              maxLines: 1, overflow: TextOverflow.ellipsis),
      equals: equalsChip,
      conversion: conversion,
      discount: _buildDiscountChip(context, l10n),
    );

    // ---- 两行「记一笔胶囊」 ---------------------------------------------
    final dateCapsule = RecordingCapsule(
      key: const ValueKey('recording-date'),
      icon: 'CalendarDays',
      label: dateLabel,
      maxWidth: narrow ? 90 : 120,
      onTap: _pickDate,
    );
    // v46.2 标签区：全部已选标签按顺序展示为紧凑 chip，不再折叠成 +N。
    // v49 标签行改为「日期固定在最左，右侧整块横向滚动（标签 → 附件 → 币种）」，
    // 标签以自然宽度完整展示，不再挤在中间的小滚动窗口里。
    Widget tagsCapsule() => RecordingCapsule(
          key: const ValueKey('recording-tags'),
          icon: tags.isEmpty ? 'Tag' : null,
          label: tags.isEmpty ? l10n.tagSelectTitle : null,
          onTap: _pickCardTags,
          child: tags.isEmpty
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < tags.length; i++) ...[
                      if (i > 0) const SizedBox(width: 4),
                      BeeTag(tag: _tagPresentation(tags[i]), compact: true),
                    ],
                  ],
                ),
        );
    final attachmentCapsule = RecordingCapsule(
      key: const ValueKey('recording-attachments'),
      icon: 'ImagePlus',
      label: attachmentCount == 0
          ? l10n.recordingAttachmentLabel
          : '${l10n.recordingAttachmentLabel} · $attachmentCount',
      maxWidth: narrow ? 62 : 84,
      onTap: () => _handleAttachmentTap(savedAttachments),
    );
    final ledgerCapsule = RecordingCapsule(
      key: const ValueKey('recording-ledger'),
      icon: 'BookOpen',
      label: ledger?.name ?? '',
      maxWidth: narrow ? 130 : 190,
      onTap: widget.onLedgerChanged == null ? null : _pickCardLedger,
    );
    // 账单标记（不计入收支/预算）与渠道/账户链路仅支出/收入展示；
    // 转账/借贷沿用原账户胶囊（图标+文字），不显示渠道。
    final showFlags = widget.transactionKind == 'expense' ||
        widget.transactionKind == 'income';
    final accountLabel = selectedAccount?.name ??
        (_selectedAccountId == null && _accountChoiceTouched
            ? l10n.accountNone
            : l10n.transferSelectAccount);
    // v46.2 转账/借贷的账户胶囊（支出/收入改用下面的「渠道 logo · 账户 logo」合并胶囊）。
    final accountCapsule = accountsEnabled && !showFlags
        ? RecordingCapsule(
            key: const ValueKey('recording-account'),
            leading: selectedAccount == null
                ? null
                : AccountTypeIcon(
                    type: selectedAccount.type,
                    icon: selectedAccount.icon,
                    size: 16),
            icon: selectedAccount == null ? 'Wallet' : null,
            label: accountLabel,
            active: _selectedAccountId != null,
            maxWidth: narrow ? 150 : 200,
            onTap: _pickCardAccount,
          )
        : null;
    final reimbursementLabel = switch (_reimbursementStatus) {
      1 => l10n.reimbursementPending,
      2 => l10n.reimbursementDone,
      _ => l10n.reimbursement,
    };
    final reimbursementCapsule = widget.transactionKind == 'expense'
        ? RecordingCapsule(
            key: const ValueKey('recording-reimbursement'),
            icon: 'ReceiptText',
            label: reimbursementLabel,
            active: _reimbursementStatus != 0,
            onTap: _pickCardReimbursement,
          )
        : null;
    // v49 支付渠道 + 账户合并胶囊：仅支出/收入且账户功能启用时显示（转账/借贷
    // 不显示渠道，仍用上面的账户胶囊）。胶囊内只显示 `[渠道图标] · [账户图标]`，
    // 不显示「支付渠道」/渠道文字/账户全名；左侧渠道可点开渠道弹层，右侧账户
    // 可点开账户弹层，中间圆点不响应点击；两区各 40×40dp 点击区。
    final routeAccountName = _selectedAccountId == null
        ? null
        : (selectedAccount?.name ?? _selectedAccountName);
    final routeCapsule = showFlags && accountsEnabled
        ? Material(
            key: const ValueKey('recording-payment-route'),
            color: colors.soft,
            borderRadius: BorderRadius.circular(18),
            clipBehavior: Clip.antiAlias,
            child: PaymentRouteLogos(
              channel: _paymentChannel,
              accountName: routeAccountName,
              accountType: selectedAccount?.type,
              accountIcon: selectedAccount?.icon,
              iconSize: 20,
              showChannelPlaceholder: true,
              showAccountPlaceholder: true,
              accountFallbackIcon: selectedAccount == null
                  ? null
                  : AccountTypeIcon(
                      type: selectedAccount.type,
                      icon: selectedAccount.icon,
                      size: 20),
              onChannelTap: _pickCardPaymentChannel,
              onAccountTap: _pickCardAccount,
              // v49 触区 40×36（≥36×36），胶囊总高 36 与同排其它胶囊一致，
              // 不改变参考稿几何（行高不变）。
              tapTargetWidth: 40,
              tapTargetHeight: 36,
              channelTooltip: '${l10n.paymentChannelLabelTitle} · '
                  '${_paymentChannelDisplay(l10n)}',
              accountTooltip: '${l10n.accountSelectTitle} · $accountLabel',
              channelTapKey: const ValueKey('recording-payment-channel'),
              accountTapKey: const ValueKey('recording-account'),
              channelLogoKey: const ValueKey('recording-payment-channel-logo'),
              accountLogoKey: const ValueKey('recording-account-logo'),
              dotKey: const ValueKey('recording-payment-route-dot'),
            ),
          )
        : null;
    final excludeStatsCapsule = showFlags
        ? RecordingCapsule(
            key: const ValueKey('recording-exclude-stats'),
            icon: _excludeFromStats ? 'Check' : 'EyeOff',
            label: l10n.txFlagExcludeFromStats,
            active: _excludeFromStats,
            onTap: () => setState(() => _excludeFromStats = !_excludeFromStats),
          )
        : null;
    final excludeBudgetCapsule = widget.transactionKind == 'expense'
        ? RecordingCapsule(
            key: const ValueKey('recording-exclude-budget'),
            icon: _excludeFromBudget ? 'Check' : 'PiggyBank',
            label: l10n.txFlagExcludeFromBudget,
            active: _excludeFromBudget,
            onTap: () => setState(() => _excludeFromBudget = !_excludeFromBudget),
          )
        : null;

    // 支出/收入：币种可点下拉（沿用原 RecordingCurrencyControl）；转账/借贷
    // 的币种由资金账户 / 账本本位币决定，只展示为同样的胶囊样式。
    final currencyControl = showFlags
        ? _buildCurrencyChip(context)
        : RecordingCapsule(
            key: const ValueKey('recording-currency'),
            icon: 'Coins',
            label: _txCurrency(),
          );
    // v49 第一行：日期固定在最左侧，右侧整块一个横向滚动区，顺序固定为
    // 标签… → 附件 → 币种；标签以自然宽度完整展示，超出时整块一起滑动。
    // 币种在极窄屏/大字号时整体等比缩小（限宽 74/96），末尾留 6px 右侧呼吸位。
    final fixedCurrency = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: narrow ? 74 : 96),
      child: FittedBox(fit: BoxFit.scaleDown, child: currencyControl),
    );
    final fixedRow1 = Row(children: [
      dateCapsule,
      const SizedBox(width: 6),
      Expanded(
        child: SingleChildScrollView(
          key: const ValueKey('recording-tags-scroll'),
          scrollDirection: Axis.horizontal,
          physics: const ClampingScrollPhysics(),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            tagsCapsule(),
            const SizedBox(width: 6),
            attachmentCapsule,
            const SizedBox(width: 6),
            fixedCurrency,
            const SizedBox(width: 6),
          ]),
        ),
      ),
    ]);
    // 极端矮屏（ultra）合并单行胶囊时整行横向滚动。
    final ultraRow1 = <Widget>[
      dateCapsule,
      tagsCapsule(),
      attachmentCapsule,
      currencyControl,
    ];
    final row2 = <Widget>[
      ledgerCapsule,
      if (routeCapsule != null) routeCapsule,
      if (accountCapsule != null) accountCapsule,
      if (reimbursementCapsule != null) reimbursementCapsule,
      if (excludeStatsCapsule != null) excludeStatsCapsule,
      if (excludeBudgetCapsule != null) excludeBudgetCapsule,
    ];

    // ---- v47 报销链路（图二样式：金额 · 类型 · 链路 · 时间） ---------------
    // 支出侧：已保存的「已报销」支出显示已报销流水链路，点击跳转已报销流水；
    // 新建草稿 / 未落库时仍显示可编辑的「已收金额」。
    // 收入侧：编辑「报销收款」流水时在下方显示原账单链路，点击跳回原流水。
    final chain = _expenseChain;
    Widget? reimbursementSlot;
    if (widget.transactionKind == 'expense' && _reimbursementStatus == 2) {
      if (chain != null) {
        reimbursementSlot = Align(
          alignment: Alignment.centerLeft,
          child: ReimbursementChainRow(
            key: const ValueKey('recording-reimbursement-chain'),
            icon: 'ReceiptText',
            segments: [
              formatMoneyCompact(chain.amount),
              chain.type,
              chain.receiptCount > 1
                  ? '报销 → ${chain.accountName ?? '无账户'} 等 ${chain.receiptCount} 笔'
                  : '报销 → ${chain.accountName ?? '无账户'}',
              reimbursementChainTime(chain.when),
            ],
            onTap: _openExpenseChain,
          ),
        );
      } else if (_expenseChainLoading) {
        reimbursementSlot = const SizedBox(height: 36);
      } else {
        reimbursementSlot = Align(
          alignment: Alignment.centerLeft,
          child: _buildReimbursedAmountControl(total.abs()),
        );
      }
    }
    final origin = widget.transactionKind == 'income' ? _originBill : null;
    final originSlot = origin == null
        ? null
        : Align(
            alignment: Alignment.centerLeft,
            child: ReimbursementChainRow(
              key: const ValueKey('recording-origin-bill'),
              icon: 'ReceiptText',
              segments: [
                formatMoneyCompact(origin.amount),
                '原账单',
                origin.count == 1
                    ? '${origin.accountName ?? '无账户'} → 报销'
                    : '${origin.count} 笔支出 → 报销',
                reimbursementChainTime(origin.when),
              ],
              onTap: _openOriginBill,
            ),
          );

    final fallback = widget.moreCategoriesFallback;
    final detailsBlock = Column(
      key: const ValueKey('recording-details'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (fallback != null)
          ValueListenableBuilder<VoidCallback?>(
            valueListenable: fallback,
            builder: (context, action, _) => action == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: RecordingMoreCategoriesButton(onPressed: action),
                    ),
                  ),
          ),
        if (ultra)
          RecordingCapsuleRow(children: [...ultraRow1, ...row2])
        else ...[
          fixedRow1,
          const SizedBox(height: 6),
          RecordingCapsuleRow(children: row2),
        ],
        if (reimbursementSlot != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: reimbursementSlot,
          ),
        if (originSlot != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: originSlot,
          ),
      ],
    );

    // ---- 键盘 + 保存（参考稿：最后一行 . 0 再记 保存） ------------------
    final saveLabel = widget.canSubmit
        ? l10n.commonSave
        : widget.blockedSubmitLabel ?? l10n.v4RecordingSelectCategory;
    final keypad = RecordingReplicaKeypad(
      compact: compact,
      rowHeight: ultra ? 40 : null,
      onDigit: _append,
      onOperator: applyOp,
      onBackspace: _backspace,
      onClear: _clearCardAmount,
      deleteLabel: l10n.commonDelete,
      showSaveNext: widget.allowContinueAdding,
      saveNextLabel: l10n.recordingSaveNextShort,
      onSaveNext: valid ? () => _submit(continueAdding: true) : null,
      saving: _isSubmitting,
      saveLabel: saveLabel,
      onSave: valid ? () => _submit(continueAdding: false) : null,
    );
    final fallbackActions = RecordingReplicaActions(
      saveLabel: saveLabel,
      onSave: valid ? () => _submit(continueAdding: false) : null,
      saveNextLabel: l10n.recordingSaveNextShort,
      onSaveNext: valid ? () => _submit(continueAdding: true) : null,
      showSaveNext: widget.allowContinueAdding,
      saving: _isSubmitting,
      height: compact ? 44 : 46,
    );

    final authors = widget.editingTransactionId == null
        ? null
        : _TxAuthorAvatars(
            editingTransactionId: widget.editingTransactionId!);

    return PopScope(
      canPop: !_isSubmitting && (_discardConfirmed || !_hasCardDraft),
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _confirmCardDiscard();
      },
      child: AbsorbPointer(
        absorbing: _isSubmitting,
        child: Column(children: [
          SizedBox(
              key: const ValueKey('recording-header-gap'), height: gap),
          // 参考稿：分类宫格紧贴顶栏，备注/金额与胶囊依次在其下。
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ClipRRect(
                key: const ValueKey('recording-content'),
                borderRadius: BorderRadius.circular(22),
                child: ColoredBox(
                  color: colors.surface,
                  child: Column(children: [
                    Expanded(
                      child: (widget.transactionKind == 'transfer' ||
                              widget.transactionKind == 'loan')
                          ? SingleChildScrollView(
                              key: const ValueKey('recording-type-scroll'),
                              physics: const ClampingScrollPhysics(),
                              child: widget.categorySection ??
                                  const SizedBox.shrink(),
                            )
                          : (widget.categorySection ??
                              const SizedBox.shrink()),
                    ),
                    if (authors != null) authors,
                  ]),
                ),
              ),
            ),
          ),
          SizedBox(height: gap),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: noteAmountCard),
          SizedBox(height: gap),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: detailsBlock),
          SizedBox(height: gap),
          Material(
            color: PageSkinBackdropScope.contains(context)
                ? Colors.transparent
                : colors.canvas,
            child: Padding(
              key: const ValueKey('recording-dock'),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [if (!editingText) keypad else fallbackActions],
              ),
            ),
          ),
        ]),
      ),
    );
  }

  // v0.5 起四个 Tab 都走 _buildReplicaLayout；保留旧卡片布局作回退参考。
  // ignore: unused_element
  Widget _buildCardLayout(BuildContext context, ValueChanged<String> applyOp,
      VoidCallback applyEquals) {
    final l10n = AppLocalizations.of(context);
    final current = double.tryParse(_amountStr) ?? 0;
    final total = _op == null ? current : _compute(_acc, _op!, current);
    // 借贷金额锁定账本本位币：即使账户币种异步加载晚于切换，也必须一致。
    final fixedCurrency = widget.transactionKind == 'loan'
        ? (widget.fixedCurrencyCode ?? '').toUpperCase()
        : '';
    final valid = widget.canSubmit &&
        total.isFinite &&
        total.abs() > 0 &&
        !_isSubmitting &&
        (!widget.requireAccount || _selectedAccountId != null) &&
        (_selectedAccountId == null || _selectedAccountCurrency != null) &&
        (fixedCurrency.isEmpty ||
            _selectedAccountCurrency?.toUpperCase() == fixedCurrency);
    final ledger = ref.watch(ledgerByIdProvider(widget.ledgerId)).valueOrNull;
    final accountsEnabled = widget.showAccountPicker &&
        (ref.watch(accountFeatureEnabledProvider).valueOrNull ?? false);
    final tags =
        (ref.watch(tagsForCurrentLedgerProvider).valueOrNull ?? <Tag>[])
            .where((tag) => _selectedTagIds.contains(tag.id))
            .toList();
    final savedAttachments = widget.editingTransactionId == null
        ? <TransactionAttachment>[]
        : ref
                .watch(transactionAttachmentsProvider(
                    widget.editingTransactionId!))
                .valueOrNull ??
            <TransactionAttachment>[];
    final attachmentCount =
        savedAttachments.length + _pendingAttachments.length;
    final amount = _op == null
        ? (_amountStr.contains('.') ? _amountStr : current.toStringAsFixed(2))
        : '${_acc.toStringAsFixed(2)} ${_opGlyph(_op!)} $_amountStr';
    Widget meta(String key, String icon, String label, VoidCallback onTap,
            {Widget? child}) =>
        RecordingMetaControl(
            key: ValueKey(key),
            label: label,
            icon: icon,
            onTap: onTap,
            fontSize: MediaQuery.sizeOf(context).width <= 340 ? 11 : 12,
            child: child);
    final editingText = widget.systemKeyboardVisible;
    // Use the full safe viewport, so opening the IME never switches density and
    // removes a focused inline field on a tall phone.
    final compact = MediaQuery.sizeOf(context).height -
            MediaQuery.viewPaddingOf(context).vertical <
        720;
    final amountCard = RecordingAmountCard(
        compact: compact,
        currency: _buildCurrencyChip(context),
        symbol:
            _txCurrency() == 'USD' ? 'US\$' : getCurrencySymbol(_txCurrency()),
        action: widget.transactionKind == 'expense'
            ? _buildReimbursementChip(compact: compact)
            : null,
        ledger: RecordingLedgerControl(
            key: const ValueKey('recording-ledger'),
            name: ledger?.name ?? '',
            onTap: widget.onLedgerChanged == null ? null : _pickCardLedger),
        amount: amount,
        hint: _op == null
            ? l10n.v4RecordingCalculationHint
            : '= ${total.abs().toStringAsFixed(2)}',
        conversion: _txCurrency() == ref.watch(currentLedgerCurrencyProvider)
            ? null
            : _buildCurrencySection(context));
    final noteExpanded = !compact || _cardNoteExpanded;
    final narrow = MediaQuery.sizeOf(context).width <= 340;
    final dateLabel =
        '${narrow ? '${_date.month}.${_date.day.toString().padLeft(2, '0')}' : DateFormat.MMMd(l10n.localeName).format(_date)}${ref.watch(showTransactionTimeProvider) ? ' ${_date.hour.toString().padLeft(2, '0')}:${_date.minute.toString().padLeft(2, '0')}' : ''}';
    Widget metadata(Widget? categoryAction) => RecordingDetailsCard(
          categoryAction: categoryAction,
          noteExpanded: noteExpanded,
          // v40：报销入口已常驻金额卡（「报销」胶囊），未设置时不再额外占行；
          // 设置状态后详情卡内显示状态行/实收金额行方便查看与修改。
          extraRows: widget.transactionKind == 'expense' &&
                  (_reimbursementStatus != 0 || _reimbursedAmount > 0)
              ? [
                  _buildReimbursementControl(),
                  if (_reimbursementStatus == 2)
                    _buildReimbursedAmountControl(total.abs()),
                  if (_reimbursementStatus == 2)
                    _buildReimbursementAccountControl(),
                  if (_reimbursementStatus == 2)
                    _buildReimbursementDateControl(),
                ]
              : const [],
          noteToggle: compact
              ? RecordingNoteToggle(
                  key: const ValueKey('recording-note-compact'),
                  label: l10n.commonNoteHint,
                  expanded: noteExpanded,
                  onTap: () {
                    if (noteExpanded) _noteFocusNode.unfocus();
                    setState(() => _cardNoteExpanded = !noteExpanded);
                    if (!noteExpanded) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _noteFocusNode.requestFocus();
                      });
                    }
                  })
              : null,
          note: RecordingNoteField(
              fieldKey: const ValueKey('recording-note'),
              focusNode: _noteFocusNode,
              controller: _noteCtrl,
              hint: l10n.commonNoteHint,
              onChanged: (_) => setState(() {}),
              historyLabel: l10n.appearanceNoteHistory,
              historyKey: const ValueKey('recording-note-history'),
              onHistory: _pickCardHistory),
          attachment: RecordingAttachmentControl(
              key: const ValueKey('recording-attachments'),
              label:
                  '${l10n.attachmentAdd}${attachmentCount == 0 ? '' : ' · $attachmentCount'}',
              count: attachmentCount,
              onTap: () => _handleAttachmentTap(savedAttachments)),
          account: accountsEnabled
              ? AccountSelector(
                  key: const ValueKey('recording-account'),
                  selectedAccountId: _selectedAccountId,
                  ledgerId: widget.ledgerId,
                  filterCurrency: _txCurrency(),
                  pinnedAccountId: widget.initialAccountId,
                  onAccountSelected: (accountId) {
                    setState(() {
                      _accountChoiceTouched = true;
                      _selectedAccountId = accountId;
                      _selectedAccountCurrency = null;
                    });
                    if (accountId != null) _loadAccountCurrency(accountId);
                  })
              : null,
          date: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: narrow ? 83 : 115),
              child: meta('recording-date', narrow ? '' : 'CalendarDays',
                  dateLabel, _pickDate)),
          tags: Align(
              alignment: Alignment.centerRight,
              widthFactor: noteExpanded ? null : 1,
              child: meta(
                  'recording-tags',
                  tags.isEmpty ? 'Tag' : '',
                  compact && !noteExpanded ? '' : l10n.tagSelectTitle,
                  _pickCardTags,
                  child: tags.isEmpty
                      ? null
                      : RecordingTagSummary(
                          count: tags.length,
                          first: BeeTag(
                              tag: _tagPresentation(tags.first),
                              compact: true)))),
        );

    final fallback = widget.moreCategoriesFallback;
    final details = fallback == null
        ? metadata(null)
        : ValueListenableBuilder<VoidCallback?>(
            valueListenable: fallback,
            builder: (context, action, child) => metadata(action == null
                ? null
                : RecordingMoreCategoriesButton(onPressed: action)));
    return PopScope(
      canPop: !_isSubmitting && (_discardConfirmed || !_hasCardDraft),
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _confirmCardDiscard();
      },
      child: AbsorbPointer(
        absorbing: _isSubmitting,
        child: RecordingFrame(
            amount: amountCard,
            details: details,
            category: widget.categorySection ?? const SizedBox.shrink(),
            fitCategory: fallback != null,
            authors: widget.editingTransactionId == null
                ? null
                : _TxAuthorAvatars(
                    editingTransactionId: widget.editingTransactionId!),
            compact: compact,
            narrow: narrow,
            transfer: widget.transactionKind == 'transfer',
            keyboardVisible: editingText,
            transparentDock: PageSkinBackdropScope.contains(context),
            keypad: RecordingKeypad(
                compact: compact,
                onDigit: _append,
                onOperator: applyOp,
                onBackspace: _backspace,
                onClear: _clearCardAmount,
                deleteLabel: l10n.commonDelete),
            actions: RecordingActions(
                showSaveNext: widget.allowContinueAdding,
                saveNextLabel: l10n.v4RecordingSaveNext,
                onSaveNext: valid ? () => _submit(continueAdding: true) : null,
                onEquals: applyEquals,
                saving: _isSubmitting,
                saveLabel: widget.canSubmit
                    ? l10n.commonSave
                    : widget.blockedSubmitLabel ??
                        l10n.v4RecordingSelectCategory,
                onSave: valid ? () => _submit(continueAdding: false) : null)),
      ),
    );
  }

  /// 报销状态行（仅已设置报销状态后出现在详情卡内）。
  Widget _buildReimbursementControl() {
    final l10n = AppLocalizations.of(context);
    final label = switch (_reimbursementStatus) {
      1 => l10n.reimbursementPending,
      2 => l10n.reimbursementDone,
      _ => l10n.reimbursementNone,
    };
    return Align(
      alignment: Alignment.centerLeft,
      child: RecordingAccountControl(
        key: const ValueKey('recording-reimbursement-status'),
        label: label,
        onTap: _pickCardReimbursement,
        fontSize: 12,
        icon: const BeeLineIcon('ReceiptText', size: 18),
      ),
    );
  }

  /// v40 报销入口：常驻金额卡顶行的「报销」胶囊按钮（仅支出）。
  /// 未设置报销状态时也可见、可点；状态在详情卡的状态行中展示。
  /// 紧凑版 + 大字号（辅助功能放大）时只显示图标并保留 Tooltip，避免挤爆
  /// 金额行；常规布局显示「报销」文字。
  Widget _buildReimbursementChip({required bool compact}) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final hint = theme.hintColor;
    final active = _reimbursementStatus != 0;
    final color = active ? primary : hint;
    final iconOnly =
        compact && MediaQuery.textScalerOf(context).scale(1) > 1.15;
    return Tooltip(
      message: l10n.reimbursement,
      child: Material(
        key: const ValueKey('recording-reimbursement'),
        color: active
            ? primary.withValues(alpha: .12)
            : BeeCardTheme.of(context).soft,
        borderRadius: BorderRadius.circular(9),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _pickCardReimbursement,
          child: Padding(
            padding: EdgeInsets.symmetric(
                horizontal: compact ? 6 : 8, vertical: compact ? 4 : 5),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              BeeLineIcon('ReceiptText',
                  size: iconOnly ? 16 : (compact ? 13 : 15), color: color),
              if (!iconOnly) ...[
                const SizedBox(width: 3),
                Text(l10n.reimbursement,
                    style: TextStyle(
                        fontSize: compact ? 10 : 11,
                        height: 1.1,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                        color: color)),
              ],
              if (active) ...[
                const SizedBox(width: 3),
                Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                        color: primary, shape: BoxShape.circle)),
              ],
            ]),
          ),
        ),
      ),
    );
  }
  /// 已报销时的实收金额行：默认等于全额，点开手动登记；允许超过原额（超额报销）。
  Widget _buildReimbursedAmountControl(double total) {
    final l10n = AppLocalizations.of(context);
    final shown = _reimbursedAmount > 0 ? _reimbursedAmount : total;
    // 已结清报销单回显的是收款流水口径，带上币种避免「金额 10 USD、已报 70」。
    final suffix = _reimbursedAmount > 0 && widget.initialReimbursedCurrency != null
        ? ' ${widget.initialReimbursedCurrency}'
        : '';
    return Align(
      alignment: Alignment.centerLeft,
      child: RecordingAccountControl(
        key: const ValueKey('recording-reimbursed-amount'),
        label: '${l10n.reimbursementReceivedAmount} '
            '${shown.toStringAsFixed(2)}$suffix',
        onTap: () => _pickReimbursedAmount(total),
        fontSize: 12,
        icon: const BeeLineIcon('CircleDollarSign', size: 18),
      ),
    );
  }

  Widget _buildReimbursementAccountControl() {
    return Align(
      alignment: Alignment.centerLeft,
      child: RecordingAccountControl(
        key: const ValueKey('recording-reimbursement-account'),
        label: '报销到账账户：${_reimbursementAccountName ?? (_reimbursementAccountId != null ? '已选择' : '选择账户')}',
        onTap: _pickReimbursementAccount,
        fontSize: 12,
        icon: const BeeLineIcon('Wallet', size: 18),
      ),
    );
  }

  /// v45：报销到账日期行（默认今天，可补记历史日期）。
  Widget _buildReimbursementDateControl() {
    final d = _reimbursementDate ?? DateTime.now();
    final label =
        '报销到账日期 ${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return Align(
      alignment: Alignment.centerLeft,
      child: RecordingAccountControl(
        key: const ValueKey('recording-reimbursement-date'),
        label: label,
        onTap: _pickReimbursementDate,
        fontSize: 12,
        icon: const BeeLineIcon('Calendar', size: 18),
      ),
    );
  }

  Future<void> _pickReimbursementDate() async {
    final now = DateTime.now();
    final res = await showWheelDatePicker(
      context,
      initial: _reimbursementDate ?? now,
      mode: WheelDatePickerMode.ymd,
      maxDate: now,
    );
    if (res != null && mounted) setState(() => _reimbursementDate = res);
  }

  Future<void> _pickReimbursedAmount(double total) async {
    final l10n = AppLocalizations.of(context);
    final initial = _reimbursedAmount > 0 ? _reimbursedAmount : total;
    final ctrl = TextEditingController(text: initial.toStringAsFixed(2));
    final entered = await showDialog<String>(
      context: context,
      builder: (dctx) => _editorDialog(
        title: Text(l10n.reimbursementReceivedAmount),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            hintText: '请输入实收金额（可大于原额）',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: Text(AppLocalizations.of(dctx).commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dctx, ctrl.text.trim()),
            child: Text(AppLocalizations.of(dctx).commonConfirm),
          ),
        ],
      ),
    );
    if (entered == null || !mounted) return;
    final parsed = double.tryParse(entered);
    if (parsed == null || !parsed.isFinite || parsed <= 0) return;
    // v45：允许超额报销（实收 > 原额），个人支出按净额可为负。
    setState(() => _reimbursedAmount = parsed);
  }

  /// 报销三态弹窗：底部弹窗单选 + 当前项打勾。
  Future<void> _pickCardReimbursement() async {
    final l10n = AppLocalizations.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final options = <(int, String)>[
      (0, l10n.reimbursementNone),
      (1, l10n.reimbursementPending),
      (2, l10n.reimbursementDone),
    ];
    await showBeeSheet<void>(
      context,
      title: l10n.reimbursement,
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final (value, label) in options)
            ListTile(
              title: Text(label),
              trailing: _reimbursementStatus == value
                  ? Icon(Icons.check, size: 20, color: primary)
                  : null,
              onTap: () {
                setState(() {
                  _reimbursementStatus = value;
                  // "已报销"未登记到账时按全额报销，提交时兜底。
                  if (value != 2) _reimbursedAmount = 0;
                });
                Navigator.pop(context);
              },
            ),
        ]),
      ),
    );
  }

  /// 构建标签和附件选择行（一行显示）
  Widget _buildTagAndAttachmentRow() {
    // §7 共享账本:用按当前 ledger 过滤后的 tags(Editor 视角下走 SharedLedgerTags,
    // synthetic id 跟 tag picker 一致),否则编辑模式 tx 已选的 synthetic id 在
    // 主表里找不到,显示"无标签"。
    final allTagsAsync = ref.watch(tagsForCurrentLedgerProvider);
    final allTags = allTagsAsync.valueOrNull ?? [];

    // 获取已选中的标签详情
    final selectedTags =
        allTags.where((t) => _selectedTagIds.contains(t.id)).toList();

    // 获取附件数量
    if (widget.editingTransactionId != null) {
      final attachmentsAsync = ref
          .watch(transactionAttachmentsProvider(widget.editingTransactionId!));
      // 同样使用 valueOrNull 避免闪烁
      final attachments = attachmentsAsync.valueOrNull ?? [];
      final totalCount = attachments.length + _pendingAttachments.length;
      return _buildRowContent(selectedTags, totalCount, attachments);
    }
    return _buildRowContent(selectedTags, _pendingAttachments.length, []);
  }

  Future<void> _showFlagsDialog({bool showCategoryPreferences = false}) async {
    if (widget.transactionKind == 'transfer' ||
        widget.transactionKind == 'loan') {
      return;
    }
    final l10n = AppLocalizations.of(context);
    final primary = ref.read(displaySkinPrimaryColorProvider);
    final showBudget = widget.transactionKind == 'expense';

    bool stats = _excludeFromStats;
    bool budget = _excludeFromBudget;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final titleSize = 15.0.scaled(context, ref);
            final headingStyle = TextStyle(
              color: BeeTokens.textPrimary(context),
              fontSize: titleSize,
              fontWeight: FontWeight.w600,
            );
            final reimburse = widget.transactionKind != 'expense'
                ? null
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                        const Divider(height: 24),
                        Text(l10n.reimbursement, style: headingStyle),
                        const SizedBox(height: 8),
                        Wrap(spacing: 8, runSpacing: 6, children: [
                          for (final (value, label) in [
                            (0, l10n.reimbursementNone),
                            (1, l10n.reimbursementPending),
                            (2, l10n.reimbursementDone),
                          ])
                            BeeChoiceChip(
                                label: label,
                                compact: true,
                                selected: _reimbursementStatus == value,
                                onSelected: (_) {
                                  setState(() {
                                    _reimbursementStatus = value;
                                    if (value != 2) _reimbursedAmount = 0;
                                  });
                                  setDialogState(() {});
                                }),
                        ]),
                      ]);
            final flags = RecordingFlagsForm(
              titleSize: titleSize,
              hintSize: 12.0.scaled(context, ref),
              options: [
                RecordingFlagOption(
                  title: l10n.txFlagExcludeFromStats,
                  hint: l10n.txFlagExcludeFromStatsHint,
                  value: stats,
                  onChanged: (value) {
                    setDialogState(() => stats = value);
                    setState(() => _excludeFromStats = value);
                  },
                ),
                if (showBudget)
                  RecordingFlagOption(
                    title: l10n.txFlagExcludeFromBudget,
                    hint: l10n.txFlagExcludeFromBudgetHint,
                    value: budget,
                    onChanged: (value) {
                      setDialogState(() => budget = value);
                      setState(() => _excludeFromBudget = value);
                    },
                  ),
              ],
            );
            return _editorDialog(
              backgroundColor: BeeTokens.surface(context),
              title: Text(
                showCategoryPreferences
                    ? l10n.txFlagMoreOptions
                    : l10n.txFlagDialogTitle,
                style:
                    headingStyle.copyWith(fontSize: 17.0.scaled(context, ref)),
              ),
              content: showCategoryPreferences
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _RecordingCategoryPreferenceControl<int>(
                          heading: l10n.v4RecordingCategoryColumns,
                          headingStyle: headingStyle,
                          hint: l10n.v4RecordingCategoryColumnsScope,
                          items: [
                            BeeSegment(4, l10n.v4RecordingCategoryColumnsFour),
                            BeeSegment(5, l10n.v4RecordingCategoryColumnsFive),
                          ],
                          preference: recordingCategoryColumnsProvider,
                          defaultValue: 4,
                          save: (ref, value) => ref
                              .read(recordingCategoryColumnsProvider.notifier)
                              .setColumns(value),
                        ),
                        const SizedBox(height: 14),
                        _RecordingCategoryPreferenceControl<
                            RecordingCategorySort>(
                          heading: l10n.v4RecordingCategorySort,
                          headingStyle: headingStyle,
                          hint: l10n.v4RecordingCategorySortHint,
                          items: [
                            BeeSegment(RecordingCategorySort.custom,
                                l10n.v4RecordingCategorySortCustom),
                            BeeSegment(RecordingCategorySort.count,
                                l10n.v4RecordingCategorySortCount),
                            BeeSegment(RecordingCategorySort.recent,
                                l10n.v4RecordingCategorySortRecent),
                          ],
                          preference: recordingCategorySortProvider,
                          defaultValue: RecordingCategorySort.custom,
                          save: (ref, value) => ref
                              .read(recordingCategorySortProvider.notifier)
                              .setSort(value),
                        ),
                        const Divider(height: 24),
                        Text(l10n.txFlagDialogTitle, style: headingStyle),
                        flags,
                        if (reimburse != null) reimburse,
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [flags, if (reimburse != null) reimburse],
                    ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text(
                    l10n.commonConfirm,
                    style: TextStyle(color: primary),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  BeeTagData _tagPresentation(Tag tag) {
    final hex = tag.color?.replaceFirst('#', '');
    final parsed = hex == null
        ? null
        : int.tryParse(hex.length == 6 ? 'ff$hex' : hex, radix: 16);
    return BeeTagData('${tag.id}', tag.name,
        parsed == null ? Theme.of(context).colorScheme.primary : Color(parsed));
  }

  Widget _buildRowContent(List<Tag> selectedTags, int attachmentCount,
      List<TransactionAttachment> savedAttachments) {
    final l10n = AppLocalizations.of(context);
    return RecordingTagAttachmentBar(
      tags: selectedTags
          .map((tag) => BeeTag(tag: _tagPresentation(tag), compact: true))
          .toList(),
      emptyLabel: l10n.tagSelectTitle,
      onTags: () async {
        final result =
            await TagSelector.show(context, selectedTagIds: _selectedTagIds);
        if (result != null) setState(() => _selectedTagIds = result);
      },
      attachmentCount: attachmentCount,
      onAttachments: () => _handleAttachmentTap(savedAttachments),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: _buildFlagIcon()),
    );
  }

  /// 账单标记旗标图标:点击打开标记弹窗。
  /// 可见性:转账(income/expense 均不适用)时整体不渲染。
  /// active 态(任一标记为真)用主题色 + 实心旗;否则与附件图标一致的次级灰 + 空心旗。
  List<Widget> _buildFlagIcon() {
    final kind = widget.transactionKind;
    final showStats = kind != 'transfer';
    final showBudget = kind == 'expense';
    // 两个开关都不适用(转账)→ 不显示旗标触发器
    if (!showStats && !showBudget) return const [];

    final active = _excludeFromStats || _excludeFromBudget;
    return [
      const SizedBox(width: 16),
      RecordingFlagControl(
          active: active,
          label: AppLocalizations.of(context).txFlagDialogTitle,
          onTap: _showFlagsDialog),
    ];
  }

  Future<void> _handleAttachmentTap(
      List<TransactionAttachment> savedAttachments) async {
    final totalCount = savedAttachments.length + _pendingAttachments.length;

    if (totalCount == 0) {
      // 没有附件，直接添加
      await _showAddAttachmentOptions();
    } else {
      // 有附件，打开预览页（支持添加和删除）
      final result = await Navigator.push<List<File>?>(
        context,
        MaterialPageRoute(
          builder: (_) => AttachmentPreviewPage(
            attachments: savedAttachments,
            initialIndex: 0,
            allowDelete: true,
            allowAdd: totalCount < AttachmentService.maxAttachments,
            pendingFiles: _pendingAttachments,
            onPendingFilesChanged: (files) {
              if (mounted) setState(() => _pendingAttachments = files);
            },
            transactionId: widget.editingTransactionId,
          ),
        ),
      );
      // 如果返回了新的待上传文件列表，更新状态
      if (result != null) {
        setState(() {
          _pendingAttachments = result;
        });
      }
    }
  }

  Future<void> _showAddAttachmentOptions() async {
    final l10n = AppLocalizations.of(context);
    final service = ref.read(attachmentServiceProvider);
    if (widget.cardLayout) {
      final savedCount = widget.editingTransactionId == null
          ? 0
          : await ref.read(
              attachmentCountProvider(widget.editingTransactionId!).future);
      if (!mounted) return;
      final files = await pickAttachmentFiles(context, ref,
          remaining: AttachmentService.maxAttachments -
              savedCount -
              _pendingAttachments.length);
      if (files.isEmpty || !mounted) return;
      if (widget.editingTransactionId != null) {
        await service.saveAttachments(
            transactionId: widget.editingTransactionId!,
            sourceFiles: files,
            startIndex: savedCount);
        ref.read(attachmentListRefreshProvider.notifier).state++;
      } else {
        setState(
            () => _pendingAttachments = [..._pendingAttachments, ...files]);
      }
      return;
    }
    Future<void> camera() async {
      Navigator.pop(context);
      final file = await service.takePhoto();
      if (file != null && mounted) {
        if (widget.editingTransactionId != null) {
          await service.saveAttachment(
              transactionId: widget.editingTransactionId!,
              sourceFile: file,
              index: 0);
          ref.read(attachmentListRefreshProvider.notifier).state++;
        } else {
          setState(() => _pendingAttachments = [..._pendingAttachments, file]);
        }
      }
    }

    Future<void> gallery() async {
      Navigator.pop(context);
      final files = await service.pickFromGallery(
          maxCount: 9 - _pendingAttachments.length);
      if (files.isNotEmpty && mounted) {
        if (widget.editingTransactionId != null) {
          await service.saveAttachments(
              transactionId: widget.editingTransactionId!,
              sourceFiles: files,
              startIndex: 0);
          ref.read(attachmentListRefreshProvider.notifier).state++;
        } else {
          setState(
              () => _pendingAttachments = [..._pendingAttachments, ...files]);
        }
      }
    }

    await showModalBottomSheet<void>(
        context: context,
        builder: (_) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                  leading: const Icon(Icons.camera_alt),
                  title: Text(l10n.attachmentTakePhoto),
                  onTap: camera),
              ListTile(
                  leading: const Icon(Icons.photo_library),
                  title: Text(l10n.attachmentChooseFromGallery),
                  onTap: gallery),
            ])));
  }
}


/// v49 优惠金额输入弹窗。
/// 控制器由 State 持有并随路由退场后 dispose —— 不能在 showDialog 返回后立刻
/// dispose，否则退场动画期间 TextField 重建会触发「controller used after dispose」。
class _DiscountInputDialog extends StatefulWidget {
  const _DiscountInputDialog({
    required this.initialText,
    required this.currencySymbol,
    required this.l10n,
  });

  final String initialText;
  final String currencySymbol;
  final AppLocalizations l10n;

  @override
  State<_DiscountInputDialog> createState() => _DiscountInputDialogState();
}

class _DiscountInputDialogState extends State<_DiscountInputDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initialText);
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _confirm() {
    final raw = _ctrl.text.trim().replaceAll(',', '');
    if (raw.isEmpty) {
      Navigator.of(context).pop(0.0);
      return;
    }
    final v = double.tryParse(raw);
    if (v == null || !v.isFinite || v < 0 || v > 999999999) {
      setState(() => _error = widget.l10n.recordingDiscountInvalid);
      return;
    }
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n;
    return AlertDialog(
      title: Text(l10n.recordingDiscountLabel),
      content: TextField(
        key: const ValueKey('recording-discount-input'),
        controller: _ctrl,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          hintText: l10n.recordingDiscountHint,
          errorText: _error,
          prefixText: widget.currencySymbol,
        ),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _confirm(),
      ),
      actions: [
        TextButton(
          key: const ValueKey('recording-discount-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonCancel),
        ),
        FilledButton(
          key: const ValueKey('recording-discount-confirm'),
          onPressed: _confirm,
          child: Text(l10n.commonConfirm),
        ),
      ],
    );
  }
}
