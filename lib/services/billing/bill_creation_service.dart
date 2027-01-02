import 'package:shared_preferences/shared_preferences.dart';
import 'package:collection/collection.dart';

import '../../ai/core/bill_info.dart';
import '../../cloud/sync/local_settings_sync.dart';
import '../../data/db.dart';
import '../../data/repositories/base_repository.dart';
import '../../data/repositories/local/local_repository.dart';
import '../../data/category_node.dart';
import '../../data/payment_channels.dart';
import '../../l10n/app_localizations.dart';
import '../data/tag_seed_service.dart';
import '../system/logger_service.dart';
import 'category_matcher.dart';
import 'merchant_category_memory.dart';

/// 账单交易创建服务。
///
/// 把 [BillInfo](AI 提取 + sanitize 后的统一表达)落库成 `transactions` 表
/// 记录,同时挂上分类/账户/标签。被以下渠道复用:
/// - [AiBookkeeper] 的 5 条路径(对话/图片/语音/自动截图/自动文本)
/// - 后续可能接入的手动录入(目前手动走 `repository.addTransaction` 直接落库)
/// 确保某币种 → 账本本位币的汇率在本地可用;返回是否可用。
///
/// 由 provider 层注入(见 `aiBookkeeperProvider` 装配),这样 service 层不必
/// 依赖 Riverpod,后台自动记账也能复用同一条汇率预拉路径(A6)。
typedef EnsureRate = Future<bool> Function(String currencyCode);

class BillCreationService {
  static const _tag = 'BillCreation';

  final BaseRepository repo;

  /// 见 [EnsureRate]。未注入(单测 / 老调用方)时跳过预拉,行为与改动前一致。
  final EnsureRate? ensureRate;

  BillCreationService(this.repo, {this.ensureRate});

  /// 从 [BillInfo] 创建账单交易。入参的 [bill] 经过 sanitize,
  /// **保证 amount 非空且 abs > 0、time 非空**,内部无需再做兜底。
  ///
  /// 返回创建的交易 ID,失败(数据库异常)返回 null。
  /// [sourceText] 可补充当前这一笔的子分类线索。
  Future<int?> createFromBill({
    required BillInfo bill,
    required int ledgerId,
    String? sourceText,
    List<String>? billingTypes,
    List<String>? customTagNames,
    AppLocalizations? l10n,
    bool autoAddTags = true,
  }) async {
    final amount = bill.amount;
    if (amount == null || amount.abs() <= 0) {
      logger.warning(_tag, '[校验] amount 无效,跳过: ${bill.toJson()}');
      return null;
    }

    // 1. 确定交易类型
    final transactionType = _resolveType(bill);
    logger.debug(_tag,
        '[类型判断] type=${bill.type?.name} amount=$amount → $transactionType');

    // 1.5 v49 优惠：仅支出且为正的有限数才入库；收入/退款/转账一律不写。
    //     amount 仍是实付，绝不从 amount 里减优惠。
    final discountAmount = transactionType == 'expense'
        ? (bill.discountAmount != null &&
                bill.discountAmount!.isFinite &&
                bill.discountAmount! > 0
            ? bill.discountAmount
            : null)
        : null;

    // 2. 查询对应类型的所有可用分类
    final ledger = await repo.getLedgerById(ledgerId);
    final categories = (await CategoryHierarchy.forLedger(repo, ledger))
        .where((category) => category.kind == transactionType)
        .toList();

    // 3. 匹配分类(手动商家记忆 → AI 名称完全/模糊匹配 → 同商家历史 → 规则匹配 → 兜底"其他")
    final categoryId = await _matchCategory(
          ledgerId: ledgerId,
          transactionType: transactionType,
          aiCategoryName: bill.category,
          note: bill.note ?? '',
          categories: categories,
          sourceText: sourceText,
          occurredAt: bill.time,
        ) ??
        _fallbackCategoryId(categories);
    final category = categories.firstWhereOrNull((c) => c.id == categoryId);
    final sharedCategory = category != null && category.id < 0;

    // 3.5 账本本位币 + AI 给的币种(.docs/multi-currency-ai A1/A2)
    final ledgerCurrency = ledger?.currency;
    final ledgerBase = ledgerCurrency == null || ledgerCurrency.isEmpty
        ? 'CNY'
        : ledgerCurrency.toUpperCase();
    final requestedCurrency = bill.currency?.trim().toUpperCase();

    // 3.6 v46 支付渠道：稳定 key（见 PaymentChannels）。转账/借贷不写渠道；
    //     收入/支出保留（退款到账等也可能带渠道）。只描述支付入口，不动 accountId。
    final paymentChannel = transactionType == 'transfer'
        ? null
        : PaymentChannels.normalize(bill.paymentChannel);
    if (paymentChannel != null) {
      logger.debug(_tag, '[渠道] "${bill.paymentChannel}" → $paymentChannel');
    }

    // 4. 匹配账户。**账户候选池按这笔的币种筛**(A3,与手动记账
    //    AccountSelector.filterCurrency 同构):AI 给了币种就只在该币种的账户
    //    里找;没给币种则全币种可选,由命中的账户反过来决定币种(L7)。
    //    v46 优先级：截图里的具体付款方式 > 渠道对应的钱包账户 > 默认账户。
    //    v46.1：具体付款方式匹配不到本地账户 → 账户留空（待补选），绝不落到
    //    渠道钱包或默认账户；只有未给账户 / 泛渠道名才走渠道钱包 → 默认账户。
    int? accountId;
    int? toAccountId;
    if (transactionType == 'transfer') {
      final source = bill.fromAccount ?? bill.account;
      if (source != null && source.trim().isNotEmpty) {
        accountId = await _matchAccountByName(source, requestedCurrency);
      }
      if (bill.toAccount != null && bill.toAccount!.trim().isNotEmpty) {
        // **跨币种转账守卫**(.docs/multi-currency-ledger 01 §4.4):转入账户必须
        // 与这笔转账的币种一致。手动路径(transfer_form)会 toast 报错并重置转入
        // 账户;AI 是无人值守,所以退化成「匹配不到转入账户」—— 这与 AI 本来
        // 就没说转入账户时的落库形态一致,不会造出一笔币种错乱的转账。
        //
        // 这里**必须兜到 ledgerBase**,不能留 null:留 null 池就全币种开放,
        // 于是「转出账户没匹配上 + AI 没给币种」时,转入账户可能是 USD 账户而
        // 这笔按 CNY 落库(下面 4.5 算出的 txCurrency=ledgerBase)—— 账户余额读
        // 的是原币 amount,800 会当成 800 美元加到 USD 账户上,余额直接错。
        final fromCurrency = accountId == null
            ? null
            : (await repo.getAccount(accountId))?.currency.toUpperCase();
        final transferCurrency =
            fromCurrency ?? requestedCurrency ?? ledgerBase;
        toAccountId =
            await _matchAccountByName(bill.toAccount!, transferCurrency);
      }
      if (accountId != null && accountId == toAccountId) {
        toAccountId = null;
      }
    } else {
      accountId = await _matchAccount(
        bill.account,
        ledgerId,
        transactionType: transactionType,
        requestedCurrency: requestedCurrency,
        ledgerBase: ledgerBase,
        channel: paymentChannel,
      );
    }

    // 4.5 定交易币种:命中账户 → 随账户(账户内不混币,L7/L12 的不变量);
    //     否则用 AI 给的;都没有 → 账本本位币。
    final matchedAccount = accountId == null ? null : await repo.getAccount(accountId);
    final accountCurrency = (matchedAccount?.currency.isNotEmpty ?? false)
        ? matchedAccount!.currency.toUpperCase()
        : null;
    final txCurrency = accountCurrency ?? requestedCurrency ?? ledgerBase;
    if (requestedCurrency != null &&
        accountCurrency != null &&
        requestedCurrency != accountCurrency) {
      // 池已按币种筛过,正常走不到这里;留日志防未来改动引入静默错币种
      logger.warning(_tag,
          '[币种] AI 给 $requestedCurrency 但命中账户是 $accountCurrency,以账户为准');
    }
    // 外币且**本地还没有**有效汇率时才拉(A6)。本地已有就直接用 —— 否则
    // 多笔外币账单(一张图 10 笔)会各打一次 force 网络请求,后台自动记账
    // 同样受害;先查本地也让同一批里的后续账单命中第一笔刚落库的汇率。
    if (txCurrency != ledgerBase &&
        !await _hasLocalRate(ledgerBase, txCurrency)) {
      await _ensureRateAvailable(txCurrency);
    }

    // 5. 落库。nativeAmount 不传 —— 交给 LocalRepository._resolveTxCurrency
    //    按有效汇率折算;缺汇率时它会退化成 =amount 并被 L11 检测捞回。
    final happenedAt = bill.time ?? DateTime.now();
    final transactionId = await repo.addTransaction(
      ledgerId: ledgerId,
      type: transactionType,
      amount: amount.abs(),
      categoryId: sharedCategory ? null : categoryId,
      categorySyncIdOverride: sharedCategory ? category.syncId : null,
      accountId: accountId,
      toAccountId: toAccountId,
      happenedAt: happenedAt,
      note: bill.note,
      currencyCode: txCurrency,
      paymentChannel: paymentChannel,
      discountAmount: discountAmount,
    );

    // 5.1 v49 云同步登记：优惠走 v45 的 transaction_relation 实体。直接
    //     addTransaction 不会登记关系，必须在落库后取最新交易调用
    //     markTxRelationChanged，否则优惠在后续同步中可能被遗漏。
    if (discountAmount != null && repo is LocalRepository) {
      final localRepo = repo as LocalRepository;
      final fresh = await localRepo.getTransactionById(transactionId);
      if (fresh != null) {
        await markTxRelationChanged(localRepo.db, fresh);
      }
    }

    // 6. 自动标签:受「智能记账自动关联标签」开关控制(默认开启,关闭后不挂任何标签)。
    //    与账户功能开关一致直接读 prefs;入参 autoAddTags 作为代码级强制开关,二者取「与」。
    if (autoAddTags) {
      final prefs = await SharedPreferences.getInstance();
      final autoTagsEnabled = prefs.getBool('smartBillingAutoTags') ?? true;
      if (autoTagsEnabled) {
        await _addTags(
          transactionId,
          billingTypes: billingTypes,
          customTagNames: customTagNames ?? bill.tags,
          l10n: l10n,
        );
      }
    }

    // 7. 汇总日志
    final categoryName = category?.name;
    String? accountName;
    if (accountId != null) {
      accountName = (await repo.getAccount(accountId))?.name;
    }
    final typeStr = transactionType == 'income'
        ? '收入'
        : (transactionType == 'transfer' ? '转账' : '支出');
    final tagSources = <String>[
      ...?billingTypes,
      ...?(customTagNames ?? bill.tags),
    ];
    logger.info(
      _tag,
      '[自动记账] 成功 | ID:$transactionId | ${amount.abs()}元 | $typeStr | '
      '分类:${categoryName ?? '未设置'} | 账户:${accountName ?? '未设置'} | '
      '时间:${_formatDateTime(happenedAt)} | 备注:${bill.note ?? '无'} | '
      '标签:${tagSources.isNotEmpty ? tagSources.join(',') : '无'} | '
      '渠道:${paymentChannel ?? '无'} | '
      '优惠:${discountAmount ?? '无'}',
    );

    return transactionId;
  }

  // ============================================================
  // 内部实现
  // ============================================================

  /// 决定 transaction.type:
  /// 1. BillInfo.type 显式 → 直接用
  /// 2. category 是「转账」字样 → transfer
  /// 3. 默认 expense(AI 模式下 amount 负值代表支出,prompt 已要求 AI 自行标
  ///    type;若 type 漏了我们保守按 expense 处理,避免误记成收入)
  String _resolveType(BillInfo bill) {
    if (bill.type == BillType.transfer) return 'transfer';
    if (bill.type == BillType.expense) return 'expense';
    if (bill.type == BillType.income) return 'income';
    final cat = bill.category?.trim();
    if (cat == '转账' || cat == '轉帳' || cat?.toLowerCase() == 'transfer') {
      return 'transfer';
    }
    return 'expense';
  }

  /// 匹配本地分类。
  ///
  /// 优先级：
  /// 1. 用户手动给该商家选过的分类（商家记忆，最高优先级）
  /// 2. AI 给的分类名精确 / 模糊匹配，以及一级下的二级细分
  /// 3. AI 没给出有效分类或只给了「其他」时，回退到本账本最近同商家的历史分类
  /// 4. 规则关键词匹配
  Future<int?> _matchCategory({
    required int ledgerId,
    required String transactionType,
    required String? aiCategoryName,
    required String note,
    required List<Category> categories,
    String? sourceText,
    DateTime? occurredAt,
  }) async {
    if (categories.isEmpty) return null;

    // 1. 用户手动设定过这个商家的分类 → 以后同商家自动沿用。
    final rememberedId =
        await MerchantCategoryMemory.lookup(ledgerId: ledgerId, note: note);
    if (rememberedId != null) {
      final remembered =
          categories.firstWhereOrNull((c) => c.id == rememberedId);
      if (remembered != null &&
          !MerchantCategoryMemory.isNeutralName(remembered.name)) {
        logger.debug(_tag,
            '[分类匹配-商家记忆] "$note" → ${remembered.name}(ID:${remembered.id})');
        return (_applyDiningMeal(
                    categories: categories,
                    resolved: remembered,
                    transactionType: transactionType,
                    occurredAt: occurredAt) ??
                remembered)
            .id;
      }
    }

    // 2. AI 分类名 → 完全匹配 → 模糊匹配
    Category? aiResolved;
    final name = aiCategoryName?.trim().toLowerCase();
    if (name != null && name.isNotEmpty) {
      final exact =
          categories.firstWhereOrNull((c) => c.name.trim().toLowerCase() == name);
      if (exact != null) {
        logger.debug(_tag,
            '[分类匹配-完全] AI 分类"$aiCategoryName" → ${exact.name}(ID:${exact.id})');
        if (exact.level != 1) {
          aiResolved = exact;
        } else {
          final children = CategoryHierarchy.getSubCategoriesOf(categories, exact.id);
          final child = CategoryMatcher.matchChild(
              parent: exact.name,
              children: children,
              note: note,
              sourceText: sourceText);
          aiResolved = child ?? exact;
        }
      } else {
        Category? best;
        var bestScore = 0;
        for (final c in categories) {
          final candidate = c.name.trim().toLowerCase();
          if (candidate.isEmpty) continue;
          var score = 0;
          if (candidate.contains(name)) {
            score = name.length;
          } else if (name.contains(candidate)) {
            score = candidate.length;
          }
          if (score > bestScore) {
            bestScore = score;
            best = c;
          }
        }
        if (best != null) {
          logger.debug(_tag,
              '[分类匹配-模糊] AI 分类"$aiCategoryName" → ${best.name}(ID:${best.id})');
          aiResolved = best;
        } else {
          logger.debug(_tag, '[分类匹配] AI 分类"$aiCategoryName" 未匹配,降级规则匹配');
        }
      }
    }

    if (aiResolved != null &&
        !MerchantCategoryMemory.isNeutralName(aiResolved.name)) {
      return (_applyDiningMeal(
                  categories: categories,
                  resolved: aiResolved,
                  transactionType: transactionType,
                  occurredAt: occurredAt) ??
              aiResolved)
          .id;
    }

    // 3. AI 没给出有效分类或只给了「其他/杂项」→ 看本账本最近同商家的历史分类。
    final historical = await _matchHistoricalMerchantCategory(
      ledgerId: ledgerId,
      transactionType: transactionType,
      note: note,
      categories: categories,
    );
    if (historical != null) {
      return (_applyDiningMeal(
                  categories: categories,
                  resolved: historical,
                  transactionType: transactionType,
                  occurredAt: occurredAt) ??
              historical)
          .id;
    }

    // 4. AI 明确给了中性分类时保留它；否则再用关键词规则匹配。
    if (aiResolved != null) return aiResolved.id;

    final smartId = CategoryMatcher.smartMatch(
      merchant: note,
      fullText: note,
      categories: categories,
    );
    if (smartId != null) {
      final smart = categories.firstWhereOrNull((c) => c.id == smartId);
      if (smart != null) {
        final meal = _applyDiningMeal(
            categories: categories,
            resolved: smart,
            transactionType: transactionType,
            occurredAt: occurredAt);
        if (meal != null) return meal.id;
      }
    }
    return smartId;
  }

  /// 餐饮时段纯本地分类：结果属于餐饮分类族且账本有餐次子类时，
  /// 按发生时间改判 早餐/午餐/晚餐/夜宵；不适用或无需改动返回 null。
  Category? _applyDiningMeal({
    required List<Category> categories,
    required Category resolved,
    required String transactionType,
    required DateTime? occurredAt,
  }) {
    if (transactionType != 'expense' || occurredAt == null) return null;
    final meal = CategoryMatcher.matchDiningMealByTime(
      categories: categories,
      resolved: resolved,
      occurredAt: occurredAt,
    );
    if (meal == null || meal.id == resolved.id) return null;
    final hh = occurredAt.hour.toString().padLeft(2, '0');
    final mm = occurredAt.minute.toString().padLeft(2, '0');
    logger.debug(_tag,
        '[分类匹配-餐饮时段] ${resolved.name} @$hh:$mm → ${meal.name}(ID:${meal.id})');
    return meal;
  }

  /// 从最近交易中找同一商家、同一收支类型的分类（覆盖安装前已手动分好类的
  /// 历史交易，无需用户重新编辑一次）。按 happened_at 降序，最近一条优先。
  Future<Category?> _matchHistoricalMerchantCategory({
    required int ledgerId,
    required String transactionType,
    required String note,
    required List<Category> categories,
  }) async {
    final noteKey = MerchantCategoryMemory.normalize(note);
    if (noteKey.isEmpty) return null;
    try {
      final recent = await repo.getRecentTransactions(ledgerId, limit: 800);
      Category? exact;
      Category? partial;
      for (final tx in recent) {
        if (tx.type != transactionType || tx.categoryId == null) continue;
        final txKey = MerchantCategoryMemory.normalize(tx.note);
        if (txKey.isEmpty) continue;
        final cat = categories.firstWhereOrNull((c) => c.id == tx.categoryId);
        if (cat == null) continue;
        if (txKey == noteKey) {
          exact = cat;
          break;
        }
        if (partial == null &&
            MerchantCategoryMemory.keysMatch(txKey, noteKey) &&
            !MerchantCategoryMemory.isNeutralName(cat.name)) {
          partial = cat;
        }
      }
      final hit = exact ?? partial;
      if (hit == null || MerchantCategoryMemory.isNeutralName(hit.name)) {
        return null;
      }
      logger.debug(_tag,
          '[分类匹配-历史商家] "$note" → ${hit.name}(ID:${hit.id})');
      return hit;
    } catch (e) {
      logger.debug(_tag, '[分类匹配-历史商家] 查询失败,忽略: $e');
      return null;
    }
  }
  /// 获取兜底分类("其他"系列或最后一个)
  ///
  /// v0.9.8：优先精确名为「其他/其它」的一级分类；「其他投资亏损」「其他收入」
  /// 这类带明确业务语义的分类只在没有任何通用兜底时才用，避免所有识别失败
  /// 的账单都被塞进投资亏损。
  int? _fallbackCategoryId(List<Category> categories) {
    if (categories.isEmpty) return null;
    const exactNames = ['其他', '其它', 'other'];
    const fuzzyNames = ['其他', '其它', '杂项', 'other', 'misc'];
    Category? best;
    var bestScore = -1;
    for (final c in categories) {
      final name = c.name.trim().toLowerCase();
      var score = -1;
      if (exactNames.contains(name)) {
        score = 100 + (c.level == 1 ? 10 : 0);
      } else if (fuzzyNames.any(name.contains)) {
        score = 20 + (c.level == 1 ? 10 : 0);
        // 带投资/收入等明确语义的“其他”只能垫底。
        if (name.contains('投资') || name.contains('收入') || name.contains('亏损')) {
          score -= 15;
        }
      }
      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }
    if (best != null && bestScore > 0) {
      logger.debug(_tag, '[分类兜底] 使用"${best.name}"(ID:${best.id})');
      return best.id;
    }
    final last = categories.last;
    logger.debug(_tag, '[分类兜底] 使用"${last.name}"(ID:${last.id})');
    return last.id;
  }

  /// 收入/支出场景的账户匹配。
  Future<int?> _matchAccount(
    String? aiAccountName,
    int ledgerId, {
    required String transactionType,
    required String? requestedCurrency,
    required String ledgerBase,
    String? channel,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool('account_feature_enabled') ?? true;
    if (!enabled) {
      logger.debug(_tag, '[账户匹配] 账户功能未启用,跳过');
      return null;
    }

    // 优先级 1：截图里的具体付款方式（AI 给出的 account 名）匹配到的账户。
    // 注意"具体付款方式"的语义：AI 只给了渠道名（如"微信支付"）时也会落到
    // account，此时按名称能匹配到"微信"钱包账户，同样命中本分支。
    final aiName = aiAccountName?.trim();
    if (aiName != null && aiName.isNotEmpty) {
      final matched = await _matchAccountByName(aiName, requestedCurrency);
      if (matched != null) return matched;
      // v46.1：AI 明确给了具体付款方式（银行卡/信用卡/花呗/白条/零钱…）却
      // 匹配不到本地账户时，账户必须留空等用户补选。若继续落到渠道钱包或
      // 默认账户，余额会记到错误账户（比留空更糟）。只有泛渠道名（微信支付/
      // 支付宝等）匹配不到钱包时，才允许往渠道钱包 → 默认账户兜底。
      if (!PaymentChannels.isGenericChannelAccountName(aiName)) {
        logger.info(_tag,
            '[账户匹配] 具体付款方式 "$aiName" 未匹配到本地账户，账户留空（不落渠道钱包/默认账户）');
        return null;
      }
      logger.debug(_tag, '[账户匹配] 泛渠道名 "$aiName" 未匹配到钱包账户，继续按渠道兜底');
    } else {
      logger.debug(_tag, '[账户匹配] AI 未识别账户');
    }

    // 优先级 2：渠道对应的钱包账户（微信/支付宝）。绝不新建账户；找不到就往下。
    if (channel != null) {
      final wallet = await _matchWalletAccount(channel, requestedCurrency);
      if (wallet != null) return wallet;
    }

    // 优先级 3：默认账户（currency 不符时 _getDefaultAccountId 返回 null）。
    logger.debug(_tag, '[账户匹配] 回落到默认账户');
    return _getDefaultAccountId(
        transactionType, prefs, requestedCurrency ?? ledgerBase);
  }

  /// 渠道 → 对应钱包账户（微信/支付宝）的关键词匹配。
  /// 只在未隐藏、币种匹配的账户里找；找不到返回 null（不新建、不猜银行卡）。
  Future<int?> _matchWalletAccount(String channel, String? currency) async {
    final keywords = PaymentChannels.walletAccountKeywords(channel);
    if (keywords.isEmpty) return null;
    final wanted = currency?.toUpperCase();
    final pool = (await repo.getAllAccounts())
        .where((a) => !a.hidden && (wanted == null || a.currency.toUpperCase() == wanted))
        .toList();
    // 先精确匹配钱包名，再模糊包含。
    for (final a in pool) {
      final n = a.name.trim().toLowerCase();
      if (keywords.any((k) => n == k.toLowerCase())) {
        logger.debug(_tag,
            '[账户匹配-渠道钱包] $channel → ${a.name}(ID:${a.id})');
        return a.id;
      }
    }
    for (final a in pool) {
      final n = a.name.trim().toLowerCase();
      if (keywords.any((k) => n.contains(k.toLowerCase()))) {
        logger.debug(_tag,
            '[账户匹配-渠道钱包] $channel → ${a.name}(ID:${a.id})');
        return a.id;
      }
    }
    logger.debug(_tag, '[账户匹配-渠道钱包] $channel 未找到对应钱包账户');
    return null;
  }

  /// 按名称匹配账户。尾号精确 → 完全 → 模糊 → 归一名（去括号尾号/银行简称）
  /// → 类型映射。
  ///
  /// [currency] 非空时只在该币种的账户里找(AI 明确说了外币,就不该匹配到本位
  /// 币账户 —— 45 美元记成 45 元是比「没匹配到账户」严重得多的错);为空则全
  /// 币种可选,命中的账户反过来决定这笔的币种(L7)。
  Future<int?> _matchAccountByName(String accountName, String? currency) async {
    final allAccounts = await repo.getAllAccounts();
    // 账户隐藏(#240):AI 自动记账不匹配隐藏账户(隐藏 = 不再作为新交易记账
    // 目标,与手动选择器 / Web AI 候选一致);未匹配由调用方决定兜底。
    final wanted = currency?.toUpperCase();
    final pool = allAccounts
        .where((a) =>
            !a.hidden &&
            (wanted == null || a.currency.toUpperCase() == wanted))
        .toList();
    final target = accountName.toLowerCase().trim();

    // 0) 尾号辅助：AI 给的付款方式带 4 位尾号（"招商银行信用卡(1234)"）且
    //    本地有账户的 cardLastFour 与之相等 → 唯一命中（尾号是最强标识）。
    final tail = _lastFourDigits(accountName);
    if (tail != null) {
      final byTail = pool
          .where((a) => (a.cardLastFour ?? '').trim() == tail)
          .toList();
      if (byTail.length == 1) {
        logger.debug(_tag,
            '[账户匹配-尾号] "$accountName" → ${byTail.first.name}(ID:${byTail.first.id})');
        return byTail.first.id;
      }
    }

    // 完全匹配
    for (final a in pool) {
      if (a.name.toLowerCase().trim() == target) {
        logger.debug(_tag,
            '[账户匹配-完全] "$accountName" → ${a.name}(ID:${a.id})');
        return a.id;
      }
    }
    // 模糊匹配
    for (final a in pool) {
      final n = a.name.toLowerCase().trim();
      if (n.contains(target) || target.contains(n)) {
        logger.debug(_tag,
            '[账户匹配-模糊] "$accountName" → ${a.name}(ID:${a.id})');
        return a.id;
      }
    }
    // 归一名模糊匹配：去掉括号内尾号/尾部 4 位数字，银行简称→全称
    //（"招商银行信用卡(1234)" ↔ "招行信用卡"）。只接受唯一候选，多候选不猜。
    final base = _normalizeAccountMatchName(accountName);
    if (base.length >= 2) {
      final hits = <Account>[];
      for (final a in pool) {
        final n = _normalizeAccountMatchName(a.name);
        if (n.length < 2) continue;
        if (n == base || n.contains(base) || base.contains(n)) hits.add(a);
      }
      if (hits.length == 1) {
        logger.debug(_tag,
            '[账户匹配-归一] "$accountName" → ${hits.first.name}(ID:${hits.first.id})');
        return hits.first.id;
      }
      if (hits.length > 1) {
        logger.debug(_tag,
            '[账户匹配-归一] "$accountName" 命中 ${hits.length} 个账户，不猜: ${hits.map((a) => a.name).join('/')}');
      }
    }
    // 类型映射(余额宝 → 支付宝 等)
    const typeMap = {
      '余额宝': ['支付宝', 'alipay'],
      '花呗': ['支付宝', 'alipay'],
      '微信支付': ['微信', 'wechat'],
      '微信钱包': ['微信', 'wechat'],
      '零钱': ['微信', 'wechat'],
      '零钱通': ['微信', 'wechat'],
    };
    final related = typeMap[target] ?? const [];
    for (final a in pool) {
      final n = a.name.toLowerCase().trim();
      for (final r in related) {
        if (n.contains(r.toLowerCase())) {
          logger.debug(_tag,
              '[账户匹配-类型] "$accountName" → ${a.name}(ID:${a.id})');
          return a.id;
        }
      }
    }
    return null;
  }

  /// 提取付款方式里的 4 位卡尾号：`招商银行信用卡(1234)` / `招行 1234` /
  /// `尾号1234` → `1234`；没有则 null。
  String? _lastFourDigits(String raw) {
    final m = RegExp(
            r'(?:[（(]\s*(?:尾号)?\s*|尾号\s*|\s|^)(\d{4})\s*[）)]?\s*$')
        .firstMatch(raw.trim());
    return m?.group(1);
  }

  /// 账户名归一（仅用于兜底模糊匹配，两侧同规则）：
  /// 小写、去空白、去括号内容、去尾部 4 位数字、银行简称→全称。
  String _normalizeAccountMatchName(String raw) {
    var s = raw.trim().toLowerCase();
    s = s.replaceAll(RegExp(r'\s+'), '');
    s = s.replaceAll(RegExp(r'[（(][^）)]*[）)]'), '');
    s = s.replaceAll(RegExp(r'尾号\d{4}$'), '');
    s = s.replaceAll(RegExp(r'\d{4}$'), '');
    // 常见银行简称 → 全称（"招行" → "招商银行"）；已写成全称的不会被二次替换。
    for (final e in _bankAliases.entries) {
      s = s.replaceAll(RegExp('${e.key}(?!银行)'), e.value);
    }
    return s;
  }

  static const Map<String, String> _bankAliases = {
    '招行': '招商银行',
    '建行': '建设银行',
    '工行': '工商银行',
    '农行': '农业银行',
    '中行': '中国银行',
    '交行': '交通银行',
    '邮储': '邮政储蓄银行',
  };

  /// 默认账户。[txCurrency] 是这笔的币种(AI 给的,没给就是账本本位币)——
  /// 记外币时本位币的默认账户**不适用**,返回 null 让这笔不挂账户(Q3),
  /// 而不是硬塞一个币种不符的账户进去。
  Future<int?> _getDefaultAccountId(
    String transactionType,
    SharedPreferences prefs,
    String txCurrency,
  ) async {
    if (transactionType == 'transfer') return null;
    final key = transactionType == 'income'
        ? 'default_income_account_id'
        : 'default_expense_account_id';
    final defaultId = prefs.getInt(key);
    if (defaultId == null) return null;

    final account = await repo.getAccount(defaultId);
    if (account == null) return null;
    if (account.currency.toUpperCase() != txCurrency.toUpperCase()) {
      logger.debug(_tag,
          '[默认账户] 币种不匹配: ${account.currency} vs $txCurrency');
      return null;
    }
    logger.debug(_tag, '[默认账户] → ${account.name}(ID:${account.id})');
    return defaultId;
  }

  /// 本地是否已有 [quote] → [base] 的有效汇率(手动 override 或最新自动源)。
  /// 判定口径与 `mergeEffectiveRates` 一致:rate 能解析成正数才算有效。
  Future<bool> _hasLocalRate(String base, String quote) async {
    bool valid(String rate) => (double.tryParse(rate) ?? 0) > 0;
    try {
      final overrides = await repo.getOverrides(base);
      if (overrides.any((o) =>
          o.quoteCurrency.toUpperCase() == quote && valid(o.rate))) {
        return true;
      }
      final autos = await repo.getLatestAutoRates(base);
      return autos.any(
          (r) => r.quoteCurrency.toUpperCase() == quote && valid(r.rate));
    } catch (e) {
      // 查不了就当没有,交给 _ensureRateAvailable 兜(它自己也吞异常)
      logger.debug(_tag, '[汇率] 本地汇率检查失败,按「无」处理: $e');
      return false;
    }
  }

  /// 尽力把 [code] → 账本本位币的汇率拉到本地(A6)。
  ///
  /// 拉不到**不阻断**:自动截图/通知记账是无人值守的,阻断等于丢账。落库时
  /// repo 会退化成 `nativeAmount = amount`,恰好命中 L11 检测条件,用户在统计
  /// 页点一次「补折算」即可修正。手动记账那条路径仍然是阻断的(L8)。
  Future<void> _ensureRateAvailable(String code) async {
    final fn = ensureRate;
    if (fn == null) return;
    try {
      final ok = await fn(code);
      if (!ok) {
        logger.info(_tag, '[汇率] $code 拉取未成功,本笔按 1:1 暂记(L11 可补折算)');
      }
    } catch (e, st) {
      logger.warning(_tag, '[汇率] $code 拉取异常,本笔按 1:1 暂记', st);
      logger.debug(_tag, '[汇率] 异常详情: $e');
    }
  }

  /// 自动添加标签(记账方式 + 自定义)
  Future<void> _addTags(
    int transactionId, {
    List<String>? billingTypes,
    List<String>? customTagNames,
    AppLocalizations? l10n,
  }) async {
    try {
      final names = <String>{};
      if (billingTypes != null && billingTypes.isNotEmpty && l10n != null) {
        names.addAll(TagSeedService.getBillingTagNames(billingTypes, l10n));
      }
      if (customTagNames != null && customTagNames.isNotEmpty) {
        names.addAll(customTagNames
            .map((n) => n.trim())
            .where((n) => n.isNotEmpty));
      }
      if (names.isEmpty) return;

      final tagIds = <int>[];
      for (final name in names) {
        var tag = await repo.getTagByName(name);
        if (tag == null) {
          final color = TagSeedService.getRandomColor();
          final id = await repo.createTag(name: name, color: color);
          tagIds.add(id);
        } else {
          tagIds.add(tag.id);
        }
      }
      if (tagIds.isNotEmpty) {
        await repo.addTagsToTransaction(
            transactionId: transactionId, tagIds: tagIds);
      }
    } catch (e, st) {
      logger.error(_tag, '[标签] 添加失败', e, st);
    }
  }

  String _formatDateTime(DateTime dt) {
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${pad(dt.month)}-${pad(dt.day)} ${pad(dt.hour)}:${pad(dt.minute)}';
  }
}
