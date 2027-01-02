import '../../data/payment_channels.dart';
import '../../utils/currencies.dart';
import '../../utils/currency_aliases.dart';
import 'ai_extraction_context.dart';
import 'stock_prompt_templates.dart';

/// 模板占位符登记表的一项。
///
/// 存在的意义:自定义 prompt 是**整段替换**默认模板的(A7 方案 a,我们不覆盖
/// 用户模板),所以默认模板新增占位符时,老自定义模板拿不到对应能力。把占位符
/// 登记成数据,编辑页就能算出「用户模板缺哪些能力」并给出提示 —— 而不是每加
/// 一个占位符就写一遍 bespoke 检测 + bespoke 文案。
class PromptPlaceholder {
  /// 占位符本体,如 `{{CURRENCIES}}`。
  final String token;

  /// 缺失时是否值得提示用户。
  ///
  /// `false` 给**纯观感**的占位符:少了它 prompt 只是措辞怪一点,能力不受影响
  /// (`{{INPUT_SOURCE}}` 少个前缀、`{{CURRENT_DATE}}` 只出现在示例里)。
  /// 这条区分很重要 —— 把「不影响能力的差异」也报成警告,自定义模板用户就会
  /// 看到一条永远消不掉的黄条,然后学会无视它。
  final bool warnIfMissing;

  /// 可**安全追加到模板末尾**的补丁片段;`null` = 位置有语义,不能自动插入。
  ///
  /// 例:`{{BILL_GUARD}}` 必须在最前面、`{{OCR_TEXT}}` 要在「文本:」之后,
  /// 盲目追加会出错,这类只提示不代劳。
  final String? appendSnippet;

  const PromptPlaceholder(
    this.token, {
    this.warnIfMissing = true,
    this.appendSnippet,
  });
}

/// Prompt 模板拼装。纯函数,无副作用,易于单测。
///
/// 默认模板要求 AI 返回 JSON 数组(单笔也包成 `[{...}]`),通过占位符
/// `{{INPUT_SOURCE}}` / `{{CURRENT_TIME}}` / `{{OCR_TEXT}}` /
/// `{{BILL_GUARD}}` / `{{CATEGORIES}}` / `{{ACCOUNTS}}` 注入运行时变量。
class PromptBuilder {
  const PromptBuilder();

  /// 默认模板。强制 JSON 数组 + 完整字段说明 + 多笔示例。
  ///
  /// 调用方可通过 [build] 的 [billGuard] 参数决定是否注入前置过滤段
  /// （如 `[billGuardForImage]`），避免误伤聊天记账等主动输入路径。
  static const String defaultTemplate =
      '''{{BILL_GUARD}}{{INPUT_SOURCE}}提取真实已发生账单，只输出纯 JSON 数组（单笔也包成 [{...}]，不解释）。
当前时间：{{CURRENT_TIME}}
{{OCR_TEXT}}
{{SOURCE_PLATFORM_HINT}}{{CATEGORIES}}{{ACCOUNTS}}{{CURRENCIES}}
规则：
1. 只记真实账单：待付款/失败/取消/订单确认页 → []；同商家一次付款（多件商品）合并一笔；文字里 AA/拆开报销/拼单等各笔独立支付或收款各记一笔；截图只按各笔独立订单/付款结果拆，一条付款或收款结果只记一笔。
2. 红包/收款：「已存入零钱/已收款/已领取」的红包按页面大号金额记 1 笔收入（type income、amount 正数，分类从列表选红包/礼金类，无则选最接近的，禁自造词）；只有明确「我发出的/已发送」才记支出；群红包「领取记录/成员金额」不是账单，不逐人记、不编造金额。
3. amount 只取最终实付（支出负数，收入/转账正数），不把原价、订单金额、立减、红包、积分、余额并进。amount 和 discount 先按截图原文的金额字符串逐字识别，再转成数字，必须保留小数点和所有小数位；原文 11.4 写成 -11.4，禁止写成 114。
4. discount（正数，同币种）：仅支出且原文明确有「优惠/立减/立减金/满减/平台补贴/商家优惠/优惠券抵扣/红包抵扣」金额时必填并照抄；没有/为0/不确定/只有原价与实付时省略；禁按「原价−实付」自算；积分/余额/储值卡抵扣不算。
5. category 从上方分类列表原样选一个词（优先二级细分，禁自造词）；忽略截图底部分类与营销贴纸；有商户/商品/业务描述时不许选"其他"；餐饮：咖啡→咖啡、奶茶→奶茶饮品、买菜→买菜、外卖平台→外卖；其余面馆/快餐只看 time 小时数：05:00-10:29 早餐｜10:30-15:59 午餐｜16:00-21:29 晚餐｜21:30-04:59 夜宵。
6. account 只填截图原文明确写出的具体付款方式或资金账户（银行卡、信用卡、花呗、白条、余额宝、零钱、零钱通等）。能唯一对应账户列表中的原名时，输出该列表原名；对应不上或不唯一时，不要省略，保留截图原文的具体付款方式。截图没有具体付款方式时才省略 account。禁止根据来源、习惯、商家或订单平台猜测微信/支付宝；禁止把“微信支付”“支付宝”等泛渠道名填进 account。
7. channel 单独填（与 account 分开）：只在截图原文明确出现支付渠道词（微信支付/支付宝/云闪付/美团支付/京东支付），或上方来源提示明确写出支付渠道名称时填写；两者都没有就省略。不能把来源 App 名当 channel；原文写了“微信支付”但没有写具体资金账户时，只填 channel，不填 account；有具体付款方式时 account 仍填资金账户；不编造；无则省略，不写"未知"。
8. 还款、互转、提现充值、余额宝/零钱通转入转出 → type:"transfer"、amount 正数、category:"转账"；退款成功 → type:"income"、amount 正数、category:"退款返现"。
字段（按顺序）：
1. amount: 实付金额（严格照抄原文并保留小数点，如 -11.4）
2. discount: 优惠金额（正数，保留小数点）
3. time: YYYY-MM-DDTHH:mm:ss，读正文时间勿读状态栏；「昨天/前天/上周」按当前时间推算，「早上/中午/晚上」用 09:00/12:00/19:00；无则用当前时间
4. category: 分类列表原词
5. note: ≤15字，按 商户名→商品名→用户描述 取（长标题精简，去"有限公司/收钱码收款/订单号"；无则省略；不写"未知/无/空"）
6. type: expense/income/transfer
7. account: 账户原名（仅截图原文明确写出具体付款方式/资金账户时；对应不上或不够明确的保留截图原文；无则省略）
8. channel: 上述 5 个渠道之一；仅截图原文出现渠道词或上方来源提示明确写出时填；无则省略
9. from_account: 转出账户（仅转账）
10. to_account: 转入账户（仅转账）
11. tags: 可选，单个字符串或字符串数组，无则省略
$_currencyFieldSpec
示例：
截图"微信支付 烧烤店 订单金额76.00 平安银行立减-1.88 实付74.12 支付时间2026-12-31 12:20:50 付款方式:平安银行信用卡" → [{"amount":-74.12,"discount":1.88,"time":"2026-12-31T12:20:50","category":"午餐","note":"烧烤店","type":"expense","account":"平安银行信用卡","channel":"微信支付"}]
转账"支付宝信用卡还款 3200 付款方式:建设银行储蓄卡" → [{"amount":3200,"time":"{{CURRENT_DATE}}T12:00:00","category":"转账","note":"信用卡还款","type":"transfer","from_account":"建行","to_account":"信用卡"}]
退款"微信退款成功 退回零钱 45.00 拼多多" → [{"amount":45,"time":"{{CURRENT_DATE}}T12:00:00","category":"退款返现","note":"拼多多退款","type":"income","account":"微信零钱"}]
红包"谢的红包 4.93元 已存入零钱（下有成员领取记录）" → [{"amount":4.93,"time":"{{CURRENT_DATE}}T00:03:00","category":"红包","type":"income","account":"微信零钱"}]
淘宝"实付 ¥9.90 已优惠 ¥0.50"（订单页无付款方式） → [{"amount":-9.9,"discount":0.5,"time":"{{CURRENT_DATE}}T12:00:00","category":"购物","note":"淘宝订单","type":"expense"}]
未付"待付款 ￥199" → []
多笔外币"星巴克 \$6.5；东京拉面1200日元" → [{"amount":-6.5,"category":"咖啡","note":"星巴克","type":"expense","currency":"USD"},{"amount":-1200,"category":"午餐","note":"拉面","type":"expense","currency":"JPY"}]
再次确认：只输出纯 JSON 数组，按 amount→discount→time→category→note 顺序；有「立减/优惠/满减/平台补贴」金额必须带 discount；原文有渠道词必须带 channel；红包只记页面主金额 1 笔、领取记录不是账单；餐饮按 24 小时制核时段；金额必须保留原文小数点；截图未写具体付款方式、也没有来源支付渠道提示时，省略 account 和 channel（禁止把微信/支付宝等泛渠道名填进 account）。''';

  /// 币种字段说明。**默认模板与「插入币种段落」补丁共用同一份**,避免两处漂移。
  ///
  /// 写法上刻意做了三件事(2026-08-12 实测「日元能识别、美元不行」后调整):
  /// 1. 显式列出中文名/符号 → ISO 代码的对应表 —— 只靠"填 ISO 代码"这句话,
  ///    模型对没见过样例的币种容易漏填
  /// 2. 明确禁止填符号或中文名 —— 原先字段说明里把 `\$45` 当输入例子写在紧邻
  ///    位置,模型会直接把 `\$` 当**字段值**回来
  /// 3. 强调"出现任何外币说法都要填",对冲其余示例(都没有 currency)带来的
  ///    few-shot 偏置
  static const String _currencyFieldSpec =
      '''12. currency: 币种，必须是 3 位大写 ISO 4217 代码，**不要填货币符号，也不要填中文名**
    - 中文说法与代码的对应见上面的「币种对照」；符号同样算外币说法：
      \$ → USD，€ → EUR，£ → GBP，₩ → KRW，฿ → THB
    - 与账本主币种相同时**省略此字段**（主币种是 CNY 时，"花了50元"不要填 currency）
    - 原文出现任何外币说法（中文名、符号、代码都算）就必须填，别漏''';

  /// 币种段落(A7)。给**自定义模板用户**的「插入币种段落」一键补丁用 ——
  /// 我们不覆盖用户模板(方案 a),但让他们一次点击就能把这个能力补进自己的
  /// 模板。内容与默认模板共用 [_currencyFieldSpec],不会漂移。
  static const String currencySectionSnippet = '$_currencyFieldSpec\n{{CURRENCIES}}';

  /// 当前默认模板的内容指纹（与 `StockPromptTemplates` 登记表同源，供测试锁定）。
  static String get defaultTemplateFingerprint =>
      StockPromptTemplates.fingerprintOf(defaultTemplate);

  /// 默认模板用到的全部占位符。**新增占位符必须在此登记** ——
  /// [placeholdersMatchDefaultTemplate] 会双向校验,漏登记或登记了模板里没有的
  /// 都会让单测红。
  static const List<PromptPlaceholder> placeholders = [
    // 位置有语义(必须在最前),不能自动插入
    PromptPlaceholder('{{BILL_GUARD}}'),
    // 纯观感:少了只是少个「从以下支付账单文本中」前缀
    PromptPlaceholder('{{INPUT_SOURCE}}', warnIfMissing: false),
    // 时间锚点:少了「昨天」「上周」这类相对日期会算错
    PromptPlaceholder('{{CURRENT_TIME}}'),
    // 只出现在示例里,少了不影响能力
    PromptPlaceholder('{{CURRENT_DATE}}', warnIfMissing: false),
    // v46 来源 App 提示(仅分享/自动截图路径有值):老自定义模板少了只是拿不到
    // 来源包名兜底,不报错不提示
    PromptPlaceholder('{{SOURCE_PLATFORM_HINT}}', warnIfMissing: false),
    // 待识别文本本体:文本类路径少了它 AI 根本看不到内容
    PromptPlaceholder('{{OCR_TEXT}}'),
    PromptPlaceholder('{{CATEGORIES}}'),
    PromptPlaceholder('{{ACCOUNTS}}'),
    PromptPlaceholder('{{CURRENCIES}}', appendSnippet: currencySectionSnippet),
  ];

  /// [template] 里缺失的、**值得提示**的占位符(即能力会失效的那些)。
  /// 用默认模板调用应恒为空。
  static List<PromptPlaceholder> missingPlaceholdersIn(String template) =>
      placeholders
          .where((p) => p.warnIfMissing && !template.contains(p.token))
          .toList();

  /// 登记表与默认模板是否一致(双向)。给单测当锁用。
  static bool get placeholdersMatchDefaultTemplate {
    final inTemplate = RegExp(r'\{\{[A-Z_]+\}\}')
        .allMatches(defaultTemplate)
        .map((m) => m.group(0)!)
        .toSet();
    final registered = placeholders.map((p) => p.token).toSet();
    return inTemplate.difference(registered).isEmpty &&
        registered.difference(inTemplate).isEmpty;
  }

  /// 截图/自动路径使用的账单过滤段。
  ///
  /// 拼在默认模板最前面，让 AI 先判断输入是否为真实账单，非账单直接返回 []。
  /// 聊天记账、语音记账等主动输入路径不应注入此段（传空字符串即可）。
  static const String billGuardForImage = '请先判断输入图片是否为账单。'
      '以下情况通常不属于账单（仅供参考，不仅限于此）：\n'
      '- 电脑/手机桌面截图\n'
      '- 聊天记录、朋友圈、微博等社交页面\n'
      '- 新闻、文章、网页浏览页\n'
      '- 照片、自拍、风景图\n'
      '- 应用主界面、设置页面\n'
      '\n'
      '判断后，不是账单则返回JSON空数组[]，是账单则继续。\n';

  /// Hardcoded fallback 分类(context 不提供时使用)
  static const String _hardcodedCategoryHint = '分类列表：\n'
      '支出：餐饮、交通、购物、娱乐、居家、通讯、水电、医疗、教育\n'
      '收入：工资、理财、红包、奖金、报销、兼职';

  /// 拼装最终 prompt。
  ///
  /// [inputSource] 输入源描述(如 "从以下支付账单文本中" / "分析支付账单截图，从中")
  /// [billGuard] 前置过滤段，截图/自动路径传入 [billGuardForImage]，聊天等主动输入传空字符串。
  /// [ocrText] 文本输入(图片场景留空)
  /// [now] 时间锚点,默认 `DateTime.now()` (测试可注入固定时间)
  String build({
    required AiExtractionContext context,
    required String inputSource,
    String billGuard = '',
    String ocrText = '',
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    final currentDate = '${ts.year}-${_pad(ts.month)}-${_pad(ts.day)}';
    final currentTime = '$currentDate ${_pad(ts.hour)}:${_pad(ts.minute)}';

    final custom = context.customPromptTemplate;
    final useCustom = custom != null && custom.trim().isNotEmpty;
    final template = useCustom ? custom : defaultTemplate;

    return template
        .replaceAll('{{BILL_GUARD}}', billGuard)
        .replaceAll('{{INPUT_SOURCE}}', inputSource)
        .replaceAll('{{CURRENT_TIME}}', currentTime)
        .replaceAll('{{CURRENT_DATE}}', currentDate)
        .replaceAll('{{OCR_TEXT}}', ocrText)
        .replaceAll('{{SOURCE_PLATFORM_HINT}}', _buildSourceHint(context))
        .replaceAll('{{CATEGORIES}}',
            _buildCategoryHint(context, flat: useCustom))
        .replaceAll('{{ACCOUNTS}}', _buildAccountHint(context))
        .replaceAll('{{CURRENCIES}}', _buildCurrencyHint(context));
  }

  /// 来源 App 提示（v46 支付链路）。仅当调用方给出 sourcePackage/sourceChannelHint
  /// 时输出；普通文本/相册选图路径无来源 → 空串（prompt 与之前逐字兼容）。
  String _buildSourceHint(AiExtractionContext ctx) {
    final pkg = ctx.sourcePackage?.trim();
    var key = ctx.sourceChannelHint?.trim();
    if (key == null || key.isEmpty) {
      key = PaymentChannels.channelFromSourcePackage(pkg);
    }
    if (key == null || key.isEmpty) return '';
    const zhNames = {
      'wechat': '微信支付',
      'alipay': '支付宝',
      'unionpay': '云闪付',
      'meituan': '美团支付',
      'jd': '京东支付',
    };
    final name = zhNames[key] ?? key;
    final from = (pkg == null || pkg.isEmpty) ? '' : '（来源包名 $pkg）';
    return '来源 App：$name$from。截图里没有任何渠道文字时，channel 填「$name」；'
        '不要凭来源编造 account。\n';
  }

  String _buildCategoryHint(AiExtractionContext ctx, {required bool flat}) {
    String labels(List<String> names, List<AiCategoryGroup> groups) {
      if (flat || groups.isEmpty) return names.join('、');
      return groups.map((group) {
        if (group.children.isEmpty) return group.name;
        return '${group.name}（二级：${group.children.join('、')}）';
      }).join('；');
    }
    final expense = labels(ctx.expenseCategories, ctx.expenseHierarchy);
    final income = labels(ctx.incomeCategories, ctx.incomeHierarchy);
    final parts = <String>[];
    if (expense.isNotEmpty) parts.add('支出：$expense');
    if (income.isNotEmpty) parts.add('收入：$income');
    if (parts.isEmpty) return _hardcodedCategoryHint;
    if (!flat && (ctx.expenseHierarchy.isNotEmpty || ctx.incomeHierarchy.isNotEmpty)) {
      parts.add('有明确明细时选匹配的二级分类，只涉及大类时直接选一级分类。category 只填所选分类的名称。');
    }
    return '分类列表：\n${parts.join('\n')}';
  }

  /// 账户清单。**只有币种 ≠ 账本本位币的账户才标注币种** —— 单币种账本渲染出
  /// 的字符串与加多币种之前逐字相同(零噪声、零回归)。
  String _buildAccountHint(AiExtractionContext ctx) {
    if (ctx.accounts.isEmpty) return '';
    final base = ctx.ledgerCurrency.toUpperCase();
    final parts = ctx.accounts.map((a) {
      final code = a.currency.toUpperCase();
      return (code.isEmpty || code == base) ? a.name : '${a.name}($code)';
    });
    return '\n账户列表：${parts.join('、')}';
  }

  /// 币种提示 = 主币种 + 账本内的外币账户币种 + **「中文说法 → ISO 代码」对照表**。
  ///
  /// 对照表从 [zhAliasesForCode] 生成(与解析器同一份别名表),覆盖:
  /// ① 账本自己在用的币种 —— 哪怕是 KES 这种长尾也带上,它对这个用户最相关;
  /// ② [kCommonCurrencyCodes] 常用币种 —— 用户在单币种账本里说「花了 45 美元」
  ///    同样要认得,所以不按「有没有外币账户」裁剪。
  ///
  /// 只靠一句「填 ISO 代码」是不够的:实测「日元」能识别而「美元」漏填,就是
  /// 因为示例里只有 JPY 一个样例、模型没有可套的模式(见 [_currencyFieldSpec])。
  String _buildCurrencyHint(AiExtractionContext ctx) {
    final base = ctx.ledgerCurrency.toUpperCase();
    final ledgerOthers = ctx.availableCurrencies
        .map((c) => c.toUpperCase())
        .where((c) => c.isNotEmpty && c != base)
        .toSet()
        .toList()
      ..sort();

    final buf = StringBuffer('\n账本主币种：$base');
    if (ledgerOthers.isNotEmpty) {
      buf.write('；账本内已有外币账户：${ledgerOthers.join('、')}');
    }

    // 账本在用的排前面(更相关),再补常用币种;主币种不需要(相同就省略字段)
    final codes = <String>{
      ...ledgerOthers,
      ...kCommonCurrencyCodes.map((c) => c.toUpperCase()),
    }..remove(base);
    final rows = <String>[];
    for (final code in codes) {
      // limit:1 —— 对照表只给**一个规范名**。别名表里还登记了繁体变体(歐元/
      // 港幣)和口语(美金/美刀),那些是给**解析**用的,写进 prompt 只是白烧
      // token:模型自己就知道美金=美元,输出的都是 code。
      final names = zhAliasesForCode(code, limit: 1);
      rows.add(names.isEmpty ? code : '${names.first}=$code');
    }
    if (rows.isNotEmpty) {
      buf.write('\n币种对照（原文出现左边说法时，currency 填右边代码）：'
          '${rows.join('、')}');
    }
    return buf.toString();
  }

  static String _pad(int n) => n.toString().padLeft(2, '0');
}
