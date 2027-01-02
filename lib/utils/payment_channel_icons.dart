// 支付渠道 / 银行账户图标映射（数据源：bee26.12.31/icon_mapping.json，主题 补全计划one_OS4.mtz）。
// 不要手改单条映射；改映射请同步 icon_mapping.json 后重新生成本文件。

/// 39 个主题图标的解析入口：
/// - 支付渠道按稳定 key 直接映射（other/空/未知 → null，由调用方显示通用占位）；
/// - 账户按名称关键词匹配，**长词优先**（「上海农商银行」优先于「上海银行」），
///   全部不命中返回 null（调用方用账户原图标或通用占位兜底）。
class PaymentChannelIcons {
  PaymentChannelIcons._();

  /// 支付渠道稳定 key → 图标资产（5 个）。
  static const Map<String, String> channelAssets = {
    'wechat': 'assets/icons/payment/wechat.png',
    'alipay': 'assets/icons/payment/alipay.png',
    'unionpay': 'assets/icons/payment/unionpay.png',
    'meituan': 'assets/icons/payment/meituan.png',
    'jd': 'assets/icons/payment/jd.png',
  };

  /// 渠道 key → 图标资产；`other`/空/未知返回 null。
  static String? channelAsset(String? channelKey) {
    if (channelKey == null || channelKey.isEmpty) return null;
    return channelAssets[channelKey];
  }

  /// 支付渠道 key → 账户显式品牌图标 key（`brand:` 后部分）。
  /// 仅覆盖 [channelAssets] 的 5 个渠道，保证与渠道图标等价表一致。
  static const Map<String, String> channelBrandKeys = {
    'wechat': 'wechat',
    'alipay': 'alipay',
    'unionpay': 'unionpay',
    'meituan': 'meituan',
    'jd': 'jd',
  };

  /// 渠道 key 与账户显式品牌 key 是否同品牌（支付链路合并 logo 用）。
  static bool isSameChannelBrand(String? channelKey, String? brandKey) {
    if (channelKey == null || brandKey == null) return false;
    return channelBrandKeys[channelKey] == brandKey;
  }

  /// 账户名关键词表（(关键词, 资产)，按关键词长度降序，长词优先）。
  /// 支付渠道的账户别名（微信零钱/支付宝/美团月付…）+ 34 家银行
  /// + 江苏银行 / 掌上生活（指向 assets/account_icons 主题版）。
  static const List<(String, String)> accountMatchers = <(String, String)>[
    ('UnionPay', 'assets/icons/payment/unionpay.png'),
    ('邮政储蓄银行', 'assets/icons/bank/psbc.png'),
    ('上海农商银行', 'assets/icons/bank/srcb.png'),
    ('广州农商银行', 'assets/icons/bank/gzrcb.png'),
    ('招商信用卡', 'assets/icons/bank/cmb.png'),
    ('招行信用卡', 'assets/icons/bank/cmb.png'),
    ('工商信用卡', 'assets/icons/bank/icbc.png'),
    ('工行信用卡', 'assets/icons/bank/icbc.png'),
    ('建设信用卡', 'assets/icons/bank/ccb.png'),
    ('建行信用卡', 'assets/icons/bank/ccb.png'),
    ('农业信用卡', 'assets/icons/bank/abc.png'),
    ('农行信用卡', 'assets/icons/bank/abc.png'),
    ('中行信用卡', 'assets/icons/bank/boc.png'),
    ('交通信用卡', 'assets/icons/bank/bocom.png'),
    ('交行信用卡', 'assets/icons/bank/bocom.png'),
    ('邮储信用卡', 'assets/icons/bank/psbc.png'),
    ('浦发信用卡', 'assets/icons/bank/spdb.png'),
    ('中信信用卡', 'assets/icons/bank/citic.png'),
    ('民生信用卡', 'assets/icons/bank/cmbc.png'),
    ('兴业信用卡', 'assets/icons/bank/cib.png'),
    ('光大信用卡', 'assets/icons/bank/ceb.png'),
    ('平安信用卡', 'assets/icons/bank/pingan.png'),
    ('广发信用卡', 'assets/icons/bank/cgb.png'),
    ('华夏信用卡', 'assets/icons/bank/hxb.png'),
    // 互联网信用付（资金账户品牌图标，非支付渠道）：长词优先，排在短词
    // 微信 / 美团 / 京东 / 支付宝 之前，避免被渠道词抢占；支付宝花呗/借呗
    // 补充组合词，保证「支付宝花呗」优先命中信用付而不是「支付宝」。
    ('支付宝花呗', 'assets/account_icons/huabei.png'),
    ('支付宝借呗', 'assets/account_icons/jiebei.png'),
    ('京东白条', 'assets/account_icons/baitiao.png'),
    ('微信分付', 'assets/account_icons/fenfu.png'),
    ('美团月付', 'assets/account_icons/meituan_monthly.png'),
    ('抖音月付', 'assets/account_icons/douyin_monthly.png'),
    ('微信支付', 'assets/icons/payment/wechat.png'),
    ('微信零钱', 'assets/icons/payment/wechat.png'),
    ('中国银联', 'assets/icons/payment/unionpay.png'),
    ('美团支付', 'assets/icons/payment/meituan.png'),
    ('京东支付', 'assets/icons/payment/jd.png'),
    ('招商银行', 'assets/icons/bank/cmb.png'),
    ('工商银行', 'assets/icons/bank/icbc.png'),
    ('建设银行', 'assets/icons/bank/ccb.png'),
    ('农业银行', 'assets/icons/bank/abc.png'),
    ('中国银行', 'assets/icons/bank/boc.png'),
    ('交通银行', 'assets/icons/bank/bocom.png'),
    ('邮储银行', 'assets/icons/bank/psbc.png'),
    ('邮政银行', 'assets/icons/bank/psbc.png'),
    ('浦发银行', 'assets/icons/bank/spdb.png'),
    ('浦东发展', 'assets/icons/bank/spdb.png'),
    ('中信银行', 'assets/icons/bank/citic.png'),
    ('民生银行', 'assets/icons/bank/cmbc.png'),
    ('兴业银行', 'assets/icons/bank/cib.png'),
    ('光大银行', 'assets/icons/bank/ceb.png'),
    ('平安银行', 'assets/icons/bank/pingan.png'),
    ('广发银行', 'assets/icons/bank/cgb.png'),
    ('华夏银行', 'assets/icons/bank/hxb.png'),
    ('上海银行', 'assets/icons/bank/shbank.png'),
    ('江苏银行', 'assets/account_icons/jsbank.png'),
    ('掌上生活', 'assets/account_icons/palm_life.png'),
    ('北京银行', 'assets/icons/bank/bob.png'),
    ('浙商银行', 'assets/icons/bank/czbank.png'),
    ('渤海银行', 'assets/icons/bank/cbhb.png'),
    ('恒丰银行', 'assets/icons/bank/hfbank.png'),
    ('宁波银行', 'assets/icons/bank/nbbank.png'),
    ('杭州银行', 'assets/icons/bank/hzbank.png'),
    ('南京银行', 'assets/icons/bank/njcb.png'),
    ('徽商银行', 'assets/icons/bank/hsbank.png'),
    ('青岛银行', 'assets/icons/bank/qdccb.png'),
    ('郑州银行', 'assets/icons/bank/zzbank.png'),
    ('盛京银行', 'assets/icons/bank/shengjing.png'),
    ('上海农商', 'assets/icons/bank/srcb.png'),
    ('广州农商', 'assets/icons/bank/gzrcb.png'),
    ('东莞银行', 'assets/icons/bank/dongguan.png'),
    ('温州银行', 'assets/icons/bank/wzbank.png'),
    ('河北银行', 'assets/icons/bank/hebbank.png'),
    ('网商银行', 'assets/icons/bank/mybank.png'),
    ('长沙银行', 'assets/icons/bank/csbank.png'),
    ('财付通', 'assets/icons/payment/wechat.png'),
    ('支付宝', 'assets/icons/payment/alipay.png'),
    ('余额宝', 'assets/icons/payment/alipay.png'),
    ('云闪付', 'assets/icons/payment/unionpay.png'),
    // 信用付短词（2 字）：同长度内排在 微信/银联/美团/京东 之前。
    ('花呗', 'assets/account_icons/huabei.png'),
    ('借呗', 'assets/account_icons/jiebei.png'),
    ('白条', 'assets/account_icons/baitiao.png'),
    ('分付', 'assets/account_icons/fenfu.png'),
    ('微信', 'assets/icons/payment/wechat.png'),
    ('银联', 'assets/icons/payment/unionpay.png'),
    ('美团', 'assets/icons/payment/meituan.png'),
    ('京东', 'assets/icons/payment/jd.png'),
    ('招行', 'assets/icons/bank/cmb.png'),
    ('工行', 'assets/icons/bank/icbc.png'),
    ('建行', 'assets/icons/bank/ccb.png'),
    ('农行', 'assets/icons/bank/abc.png'),
    ('中行', 'assets/icons/bank/boc.png'),
    ('交行', 'assets/icons/bank/bocom.png'),
    ('邮储', 'assets/icons/bank/psbc.png'),
    ('浦发', 'assets/icons/bank/spdb.png'),
    ('中信', 'assets/icons/bank/citic.png'),
    ('民生', 'assets/icons/bank/cmbc.png'),
    ('兴业', 'assets/icons/bank/cib.png'),
    ('光大', 'assets/icons/bank/ceb.png'),
    ('平安', 'assets/icons/bank/pingan.png'),
    ('广发', 'assets/icons/bank/cgb.png'),
    ('华夏', 'assets/icons/bank/hxb.png'),
    ('浙商', 'assets/icons/bank/czbank.png'),
    ('渤海', 'assets/icons/bank/cbhb.png'),
    ('恒丰', 'assets/icons/bank/hfbank.png'),
    ('宁波', 'assets/icons/bank/nbbank.png'),
    ('杭州', 'assets/icons/bank/hzbank.png'),
    ('南京', 'assets/icons/bank/njcb.png'),
    ('徽商', 'assets/icons/bank/hsbank.png'),
    ('青岛', 'assets/icons/bank/qdccb.png'),
    ('盛京', 'assets/icons/bank/shengjing.png'),
    ('网商', 'assets/icons/bank/mybank.png'),
  ];

  /// 账户名 → 主题银行/钱包图标；匹配不到返回 null（不猜）。
  static String? accountAsset(String? accountName) {
    final name = accountName?.trim();
    if (name == null || name.isEmpty) return null;
    for (final (keyword, asset) in accountMatchers) {
      if (name.contains(keyword)) return asset;
    }
    return null;
  }
}
