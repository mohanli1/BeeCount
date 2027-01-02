/// 支付链路 · 渠道稳定 key、归一化与来源包名映射。
///
/// 约定：数据库 `transactions.payment_channel`、导出 JSON `paymentChannel`、
/// 云同步 payload `paymentChannel` 一律存这里的稳定 key，绝不存中文/展示文案；
/// 展示文案按语言映射（见 `lib/utils/payment_channel_label.dart`）。
///
/// `accountId` 语义不变：始终是实际资金账户（银行卡/零钱/花呗/余额宝）。
/// 渠道只是"这笔钱从哪个支付入口付出去"的附加维度，不影响余额口径。
class PaymentChannels {
  PaymentChannels._();

  static const String wechat = 'wechat';
  static const String alipay = 'alipay';
  static const String unionpay = 'unionpay';
  static const String meituan = 'meituan';
  static const String jd = 'jd';
  static const String other = 'other';

  /// 全部合法稳定 key。
  static const List<String> all = [wechat, alipay, unionpay, meituan, jd, other];

  /// 可在界面下拉里手动选择的渠道（不含 other，other 仅 AI 归一化兜底）。
  static const List<String> selectable = [wechat, alipay, unionpay, meituan, jd];

  static bool isValid(String? key) => key != null && all.contains(key);

  /// AI 常把"不知道"写成这些占位词，一律视为未识别。
  static const Set<String> _placeholders = {
    '未知',
    '未知渠道',
    '无',
    '空',
    '暂无',
    '未识别',
    '不记录',
    '自动识别',
    'unknown',
    'n/a',
    'na',
    'none',
    'null',
    '-',
    '--',
    '—',
  };

  /// 归一化：AI 从截图读到的渠道名（中文/英文/已是 key）→ 稳定 key。
  /// 识别不了返回 null，**不猜**。
  static String? normalize(String? raw) {
    if (raw == null) return null;
    final s = raw.trim().toLowerCase();
    if (s.isEmpty) return null;
    if (_placeholders.contains(s)) return null;
    if (all.contains(s)) return s;
    if (s.contains('微信') ||
        s.contains('wechat') ||
        s.contains('weixin')) {
      return wechat;
    }
    if (s.contains('支付宝') || s.contains('alipay')) return alipay;
    if (s.contains('云闪付') || s.contains('unionpay') || s.contains('银联')) {
      return unionpay;
    }
    if (s.contains('美团') || s.contains('meituan')) return meituan;
    if (s.contains('京东') || s.contains('jingdong') || s == 'jd') return jd;
    if (s == '其他' || s.contains('其他支付') || s == 'other') return other;
    return null;
  }

  /// 来源 App 包名 → 稳定 key 的静态映射（不需要 QUERY_ALL_PACKAGES）。
  ///
  /// 系统界面（桌面/相册/文件管理器/SystemUI）不在表里 → 返回 null 忽略。
  static const Map<String, String> sourcePackageChannels = {
    'com.tencent.mm': wechat,
    'com.eg.android.AlipayGphone': alipay,
    'com.unionpay': unionpay,
    'com.sankuai.meituan': meituan,
    'com.jingdong.app.mall': jd,
  };

  /// 来源包名 → 渠道 key；未知/系统包/空 → null。
  static String? channelFromSourcePackage(String? packageName) {
    if (packageName == null) return null;
    final pkg = packageName.trim();
    if (pkg.isEmpty) return null;
    return sourcePackageChannels[pkg];
  }

  /// AI 给出的账户名是否只是「泛渠道名」（微信/微信支付/微信钱包/支付宝/
  /// 云闪付/美团支付/京东支付 等），而不是具体付款方式（银行卡、信用卡、
  /// 花呗、余额宝、零钱、零钱通、白条…）。
  ///
  /// 语义（v46.1 账户匹配铁律）：
  /// - 泛渠道名匹配不到钱包账户 → 允许继续走「渠道钱包 → 默认账户」兜底；
  /// - 具体付款方式匹配不到本地账户 → 账户必须留空等待补选，**禁止**落
  ///   渠道钱包或默认账户（否则余额会记到错误账户，比留空更糟）。
  static bool isGenericChannelAccountName(String? name) {
    if (name == null) return false;
    final s = name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (s.isEmpty) return false;
    return _genericAccountNames.contains(s);
  }

  static const Set<String> _genericAccountNames = {
    '微信',
    '微信支付',
    '微信钱包',
    'wechat',
    'wechatpay',
    'wechat pay',
    'weixin',
    '支付宝',
    '支付宝钱包',
    'alipay',
    '云闪付',
    '银联',
    '银联云闪付',
    'unionpay',
    '美团',
    '美团支付',
    '美团钱包',
    'meituan',
    '京东',
    '京东支付',
    '京东钱包',
    'jd',
    'jd pay',
    '其他',
    '其他支付',
    'other',
  };

  /// 渠道对应的「钱包账户」名称关键词（AI 未给具体付款方式、或只给了
  /// 匹配不到的泛渠道名时，用这些关键词在账户列表里找渠道钱包账户）。
  static List<String> walletAccountKeywords(String? channelKey) {
    switch (channelKey) {
      case wechat:
        return const ['微信', '零钱', '零钱通'];
      case alipay:
        return const ['支付宝', '余额宝'];
      default:
        return const [];
    }
  }

  /// 从用户手动选中的钱包账户名反推渠道（编辑页"自动识别"用）：
  /// 含微信/零钱/分付 → wechat，含支付宝/余额宝/花呗 → alipay，
  /// 含白条（京东白条）→ jd，含美团月付 → meituan，含云闪付 → unionpay；
  /// 抖音月付、借呗无对应渠道 key，返回 null。
  static String? fromWalletAccountName(String? accountName) {
    if (accountName == null) return null;
    final n = accountName.trim();
    if (n.isEmpty) return null;
    if (n.contains('微信') || n.contains('零钱') || n.contains('分付')) {
      return wechat;
    }
    if (n.contains('支付宝') || n.contains('余额宝') || n.contains('花呗')) {
      return alipay;
    }
    if (n.contains('白条')) return jd;
    if (n.contains('美团月付')) return meituan;
    if (n.contains('云闪付')) return unionpay;
    return null;
  }
}
