import '../../data/payment_channels.dart';
import '../../utils/currencies.dart';
import '../../utils/currency_aliases.dart';
import 'ai_extraction_context.dart';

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
      '''{{BILL_GUARD}}{{INPUT_SOURCE}}提取真实已发生的记账信息，只输出纯JSON数组（单笔也包成 [{...}]，不要解释文字）。
当前时间：{{CURRENT_TIME}}
{{OCR_TEXT}}
{{SOURCE_PLATFORM_HINT}}{{CATEGORIES}}{{ACCOUNTS}}{{CURRENCIES}}
【核心铁律】
1. 只记真实已付：待付款、支付失败、已取消、订单确认页直接返回 []；同商家一次性合并付款记一笔，多笔独立账单拆成多个对象。
2. 金额只取实付：支出负数，收入/转账正数；amount 只取最终实付/实收，绝不把原价、订单金额、满减/立减、红包、积分、余额、尾号并进 amount。只有支出且截图/文字明确写出优惠金额时，才另填 discount（正数，不带负号）；没有明确优惠金额或拿不准就省略 discount，禁止用「原价−实付」自行计算。
3. 分类必须原样选：category 必须从上方「分类列表」原样选一个词（优先二级细分，禁自造词，禁写"大类/小类"），严格忽略截图底部的账单分类和营销贴纸。只有截图中确实没有任何消费对象或用途线索时才可选"其他"；有商户、商品、业务描述（如"订单扣款/消费"）时按最接近的分类选，不许一律归其他。
   - 餐饮细分：咖啡→咖啡，奶茶→奶茶饮品，买菜生鲜→买菜，外卖平台→外卖；其余吃饭/面馆/快餐（含热干面、包子、粥、粉面）一律只看 time 的 24 小时制小时数判三餐，严禁按菜品习惯判早餐：
     05:00-10:29→早餐｜10:30-15:59→午餐｜16:00-21:29→晚餐｜21:30-04:59→夜宵
4. 账户按付款方式匹配：优先读取「付款方式/支付方式」里的银行卡（如建设银行→建行、工商银行→工行、招商银行→招行等）、信用卡、花呗、白条、余额宝、零钱通、零钱；未显示具体方式再看微信/支付宝。只输出上方账户清单中存在的原名，匹配不到就省略，不要编造。
5. 渠道单独填 channel（与 account 分开）：截图里有「微信支付 / 支付宝 / 云闪付 / 美团支付 / 京东支付」等文字就填对应渠道；截图里有具体付款方式（招行信用卡、花呗、零钱等）时 account 仍填该资金账户，channel 单独填渠道；截图两者都没有时，只按下方「来源 App」提示填 channel（有来源提示才填），不要编造 account；都没有就省略 channel，不要写"未知"。
6. 特殊类型：信用卡/花呗/白条还款、本人互转、提现充值、余额宝/零钱通转入转出 → type:"transfer"，amount正数，category:"转账"；退款成功 → type:"income"，amount正数，category:"退款返现"。
字段（严格按以下顺序输出，先写 time 和 reason 再定 category，最后写 note）：
1. amount: 实付金额数字
2. discount: 优惠金额数字（正数，与 amount 同币种）。截图/文字出现「优惠」「立减」「满减」「平台补贴」「商家优惠」「优惠券抵扣」「红包抵扣」并带金额时**必须**输出本字段，按原文照抄该金额（如"立减-1.88"→"discount":1.88、"优惠-2.50"→"discount":2.5、"平台补贴￥1.00"→"discount":1）；没有这些字样、金额为 0、不确定或只有原价与实付时省略，禁止用「原价−实付」自行计算；积分/余额/储值卡抵扣不算
3. time: 24小时制 YYYY-MM-DDTHH:mm:ss（优先读正文支付/交易时间，勿读手机顶部状态栏时钟；无时间则用当前时间）
4. reason: ≤12字简短判断依据（仅纯文字不含引号；餐饮必须先核对小时数，如"12点属午餐时段"）
5. category: 按 reason 结论从上方分类列表原样选一个词
6. note: ≤15字核心店名/商品/业务简称（去"有限公司/收钱码收款/订单号"；只有"订单扣款/消费"这类业务描述时可直接用它；无则省略；严禁输出"未知/无/空/未知商户"等占位词）
7. type: expense / income / transfer
8. account: 收入/支出账户原名（转账改用 from_account / to_account）
9. from_account: 转出账户（仅转账可用）
10. to_account: 转入账户（仅转账可用）
11. channel: 支付渠道，只填：微信支付 / 支付宝 / 云闪付 / 美团支付 / 京东支付；转账/借贷/无渠道时省略
12. tag/tags: 可选，无明确场景则省略
$_currencyFieldSpec
示例：
截图"烧烤店 -74.12 交易成功 订单金额76.00 平安银行立减-1.88 实付74.12 支付时间2026-12-31 12:20:50 付款方式:平安银行信用卡" → [{"amount":-74.12,"discount":1.88,"time":"2026-12-31T12:20:50","reason":"12点属10:30-15:59午餐","category":"午餐","note":"烧烤店","type":"expense","account":"平安银行信用卡"}]
截图"热干面馆 -12.50 交易成功 订单金额15.00 立减-2.50 支付时间2026-01-15 12:20:00 付款方式:花呗 账单分类:餐饮美食" → [{"amount":-12.5,"time":"2026-01-15T12:20:00","reason":"12点属10:30-15:59午餐","category":"午餐","note":"热干面馆","type":"expense","account":"花呗","discount":2.5}]
截图"外卖订单 实付￥19.00 平台补贴￥1.00 支付时间2026-01-15 12:10" → [{"amount":-19,"time":"2026-01-15T12:10:00","reason":"平台补贴午餐","category":"外卖","note":"外卖","type":"expense","discount":1}]
截图"美团外卖 实付￥26.8 支付方式:建设银行信用卡(1234) 支付时间:2026-01-15 18:20" → [{"amount":-26.8,"time":"2026-01-15T18:20:00","reason":"外卖平台选外卖","category":"外卖","note":"美团外卖","type":"expense","account":"建行","channel":"美团支付"}]
渠道"微信支付 付款方式: 招商银行信用卡(1234)" → [{"amount":-48,"time":"{{CURRENT_DATE}}T12:00:00","reason":"微信支付渠道餐饮","category":"午餐","note":"午餐","type":"expense","account":"招行信用卡","channel":"微信支付"}]
渠道"支付宝 付款方式: 花呗" → [{"amount":-30,"time":"{{CURRENT_DATE}}T12:00:00","reason":"支付宝渠道消费","category":"购物","note":"购物","type":"expense","account":"花呗","channel":"支付宝"}]
渠道"微信支付 付款方式: 零钱" → [{"amount":-8,"time":"{{CURRENT_DATE}}T08:00:00","reason":"微信零钱消费","category":"早餐","note":"早餐","type":"expense","account":"微信零钱","channel":"微信支付"}]
渠道"美团 支付方式: 建设银行信用卡" → [{"amount":-26.8,"time":"{{CURRENT_DATE}}T18:20:00","reason":"美团渠道外卖","category":"外卖","note":"美团外卖","type":"expense","account":"建行","channel":"美团支付"}]
渠道"云闪付 付款方式: 招商银行信用卡(1234)" → [{"amount":-66,"time":"{{CURRENT_DATE}}T19:00:00","reason":"云闪付渠道消费","category":"购物","note":"购物","type":"expense","account":"招行信用卡","channel":"云闪付"}]
转账"支付宝信用卡还款 3200 付款方式:建设银行储蓄卡" → [{"amount":3200,"time":"{{CURRENT_DATE}}T12:00:00","reason":"信用卡还款属转账","category":"转账","note":"信用卡还款","type":"transfer","from_account":"建行","to_account":"信用卡"}]
退款"微信退款成功 退回零钱 45.00 拼多多" → [{"amount":45,"time":"{{CURRENT_DATE}}T12:00:00","reason":"退款到账属收入","category":"退款返现","note":"拼多多退款","type":"income","account":"微信零钱"}]
未付"待付款 ￥199" → []
外币"星巴克 \$6.5" → [{"amount":-6.5,"time":"{{CURRENT_DATE}}T09:00:00","reason":"咖啡店美元消费","category":"咖啡","note":"星巴克","type":"expense","currency":"USD"}]
外币"东京吃拉面1200日元" → [{"amount":-1200,"time":"{{CURRENT_DATE}}T12:00:00","reason":"日本餐饮消费","category":"午餐","note":"拉面","type":"expense","currency":"JPY"}]
外币"房租 1200 欧" → [{"amount":-1200,"time":"{{CURRENT_DATE}}T09:00:00","reason":"欧元房租支出","category":"房租","note":"房租","type":"expense","currency":"EUR"}]
多笔"早上地铁5元，晚上买水果35元" → [{"amount":-5,"time":"{{CURRENT_DATE}}T09:00:00","reason":"地铁出行","category":"地铁","note":"地铁","type":"expense"},{"amount":-35,"time":"{{CURRENT_DATE}}T19:00:00","reason":"购买水果","category":"水果","note":"水果","type":"expense"}]
再次确认：只输出纯 JSON 数组，按 amount→discount→time→reason→category→note 顺序输出；截图/文字出现「立减/优惠/满减/平台补贴」金额时必须带 discount 字段；餐饮必须先用 reason 核对 24 小时制时段再选 category。''';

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
      '''13. currency: 币种，必须是 3 位大写 ISO 4217 代码，**不要填货币符号，也不要填中文名**
    - 中文说法与代码的对应见上面的「币种对照」；符号同样算外币说法：
      \$ → USD，€ → EUR，£ → GBP，₩ → KRW，฿ → THB
    - 与账本主币种相同时**省略此字段**（主币种是 CNY 时，"花了50元"不要填 currency）
    - 原文出现任何外币说法（中文名、符号、代码都算）就必须填，别漏''';

  /// 币种段落(A7)。给**自定义模板用户**的「插入币种段落」一键补丁用 ——
  /// 我们不覆盖用户模板(方案 a),但让他们一次点击就能把这个能力补进自己的
  /// 模板。内容与默认模板共用 [_currencyFieldSpec],不会漂移。
  static const String currencySectionSnippet = '$_currencyFieldSpec\n{{CURRENCIES}}';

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
