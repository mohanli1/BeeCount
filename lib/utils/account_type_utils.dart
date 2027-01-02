import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../l10n/app_localizations.dart';

/// 账户分类：资产 vs 负债
enum AccountClassification { asset, liability }

/// 获取账户的资产/负债分类
AccountClassification getAccountClassification(String type) {
  if (isLiabilityType(type)) return AccountClassification.liability;
  return AccountClassification.asset;
}

/// 是否为资产类型
bool isAssetType(String type) => !isLiabilityType(type);

/// Credit-card overpayments are assets, without offsetting another card's debt.
bool isAssetBalance(String type, double balance) =>
    isAssetType(type) || (type == 'credit_card' && balance > 0);

/// Composition shows positive positions, not absolute negative balances.
String? positiveAssetCompositionType(String type, double balance) {
  if (balance <= 0 || !isAssetBalance(type, balance)) return null;
  return type == 'credit_card' ? 'credit_card_overpayment' : type;
}

/// 是否为负债类型
bool isLiabilityType(String type) {
  return type == 'credit_card' || type == 'loan' || type == 'payable';
}

/// 估值账户类型（资产类）
const valuationOnlyAssetTypes = [
  'real_estate', 'vehicle', 'investment', 'insurance', 'social_fund',
];

/// 估值账户类型（负债类）
const valuationOnlyLiabilityTypes = ['loan'];

/// 所有估值账户类型
const valuationOnlyTypes = [
  ...valuationOnlyAssetTypes,
  ...valuationOnlyLiabilityTypes,
];

/// 是否为估值账户类型（不参与日常记账）
bool isValuationOnlyType(String type) => valuationOnlyTypes.contains(type);

/// 是否为可交易账户类型（参与日常记账）
bool isTradableType(String type) => !isValuationOnlyType(type);

/// 账户类型常量（完整排序）
const accountTypeOrder = [
  'cash', 'bank_card', 'credit_card', 'alipay', 'wechat', 'other',
  'receivable', 'payable',
  'real_estate', 'vehicle', 'investment', 'insurance', 'social_fund', 'loan',
];

/// 资产类型排序（receivable = 借出待收的往来资产，由「借入借出」自动创建）
const assetTypeOrder = [
  'cash', 'bank_card', 'alipay', 'wechat', 'other', 'receivable',
  'real_estate', 'vehicle', 'investment', 'insurance', 'social_fund',
];

/// 负债类型排序（payable = 借入待还的往来负债，由「借入借出」自动创建）
const liabilityTypeOrder = ['credit_card', 'payable', 'loan'];

/// 获取账户类型的 Material 图标（备用，用于无 SVG 的场景）
IconData getIconForAccountType(String type) {
  switch (type) {
    case 'cash':
      return Icons.payments_outlined;
    case 'bank_card':
      return Icons.credit_card;
    case 'credit_card':
      return Icons.credit_score;
    case 'alipay':
      return Icons.currency_yuan;
    case 'wechat':
      return Icons.chat;
    case 'investment':
      return Icons.trending_up;
    case 'loan':
      return Icons.house_outlined;
    case 'receivable':
      return Icons.call_received;
    case 'payable':
      return Icons.call_made;
    case 'real_estate':
      return Icons.home_outlined;
    case 'vehicle':
      return Icons.directions_car_outlined;
    case 'insurance':
      return Icons.health_and_safety_outlined;
    case 'social_fund':
      return Icons.account_balance_outlined;
    case 'other':
      return Icons.account_balance_outlined;
    default:
      return Icons.account_balance_wallet_outlined;
  }
}

/// 获取账户类型名称
String getAccountTypeLabel(BuildContext context, String type) {
  final l10n = AppLocalizations.of(context);
  switch (type) {
    case 'credit_card_overpayment':
      return l10n.creditCardOverpayment;
    case 'cash':
      return l10n.accountTypeCash;
    case 'bank_card':
      return l10n.accountTypeBankCard;
    case 'credit_card':
      return l10n.accountTypeCreditCard;
    case 'alipay':
      return l10n.accountTypeAlipay;
    case 'wechat':
      return l10n.accountTypeWechat;
    case 'investment':
      return l10n.accountTypeInvestment;
    case 'loan':
      return l10n.accountTypeLoan;
    case 'receivable':
      return l10n.accountTypeReceivable;
    case 'payable':
      return l10n.accountTypePayable;
    case 'real_estate':
      return l10n.accountTypeRealEstate;
    case 'vehicle':
      return l10n.accountTypeVehicle;
    case 'insurance':
      return l10n.accountTypeInsurance;
    case 'social_fund':
      return l10n.accountTypeSocialFund;
    case 'other':
      return l10n.accountTypeOther;
    default:
      return type;
  }
}

/// 获取账户类型的品牌颜色
Color getColorForAccountType(String type, Color primaryColor) {
  switch (type) {
    case 'alipay':
      return const Color(0xFF1677FF);
    case 'wechat':
      return const Color(0xFF07C160);
    case 'cash':
      return Colors.orange;
    case 'bank_card':
      return const Color(0xFF1890FF);
    case 'credit_card':
      return Colors.purple;
    case 'investment':
      return const Color(0xFFFF9800);
    case 'loan':
      return const Color(0xFFE91E63);
    case 'receivable':
      return const Color(0xFF009688);
    case 'payable':
      return const Color(0xFFFF9500);
    case 'real_estate':
      return const Color(0xFF795548);
    case 'vehicle':
      return const Color(0xFF607D8B);
    case 'insurance':
      return const Color(0xFF4CAF50);
    case 'social_fund':
      return const Color(0xFF3F51B5);
    default:
      return primaryColor;
  }
}

/// 获取 SVG 路径（所有类型均有彩色 SVG）
String _getSvgPath(String type) {
  switch (type) {
    case 'cash':
      return 'assets/icons/cash.svg';
    case 'bank_card':
      return 'assets/icons/bank_card.svg';
    case 'credit_card':
      return 'assets/icons/credit_card.svg';
    case 'alipay':
      return 'assets/icons/alipay.svg';
    case 'wechat':
      return 'assets/icons/wechat.svg';
    case 'investment':
      return 'assets/icons/investment.svg';
    case 'loan':
      return 'assets/icons/loan.svg';
    case 'receivable':
      return 'assets/icons/receivable.svg';
    case 'payable':
      return 'assets/icons/payable.svg';
    case 'real_estate':
      return 'assets/icons/real_estate.svg';
    case 'vehicle':
      return 'assets/icons/vehicle.svg';
    case 'insurance':
      return 'assets/icons/insurance.svg';
    case 'social_fund':
      return 'assets/icons/social_fund.svg';
    case 'other':
      return 'assets/icons/other_account.svg';
    default:
      return 'assets/icons/other_account.svg';
  }
}

/// 统一的账户类型图标 Widget
/// 所有类型均使用彩色 SVG 图标
/// 设置 [monochrome] 为 true + [color] 可将图标渲染为单色（用于渐变卡片上的白色图标）
///
/// [icon] 为账户自定义图标（`accounts.icon` 列），取值：
/// - `svg:<内置类型>` —— 复用内置彩色 SVG（如 `svg:bank_card`）
/// - `md:<图标名>`   —— Material 图标（如 `md:savings`），见 [accountMaterialIcons]
/// - null / 无法识别 —— 回落到 [type] 的内置图标
class AccountTypeIcon extends StatelessWidget {
  final String type;
  final double size;
  final Color? color;
  /// 是否以单色模式渲染（忽略 SVG 原始颜色，统一用 [color] 着色）
  final bool monochrome;
  /// 自定义图标（`svg:` / `md:` 前缀）；null = 按 [type] 走
  final String? icon;

  const AccountTypeIcon({
    super.key,
    required this.type,
    this.size = 20,
    this.color,
    this.monochrome = false,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    // 与 [resolveAccountIcon] 保持一致：先 trim，避免 ' md:savings ' 这类带
    // 首尾空白的值在尺寸/背景判定处被识别、到渲染处却认不出的不一致。
    final custom = icon?.trim();
    if (custom != null && custom.startsWith(_kBrandPrefix)) {
      final key = custom.substring(_kBrandPrefix.length);
      if (accountBrandIcons.containsKey(key)) {
        return Image.asset(
          'assets/account_icons/$key.png',
          width: size,
          height: size,
          filterQuality: FilterQuality.high,
          errorBuilder: (_, __, ___) => _typeIcon(context, type),
        );
      }
    }
    if (custom != null && custom.startsWith(_kMaterialPrefix)) {
      final data = accountMaterialIcons[custom.substring(_kMaterialPrefix.length)];
      if (data != null) {
        final fg = color ?? Theme.of(context).colorScheme.primary;
        return Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: fg.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(size * 0.3),
          ),
          alignment: Alignment.center,
          child: Icon(data, size: size * 0.62, color: fg),
        );
      }
    }
    final svgType = custom != null && custom.startsWith(_kSvgPrefix)
        ? custom.substring(_kSvgPrefix.length)
        : type;
    return _typeIcon(context, svgType);
  }

  Widget _typeIcon(BuildContext context, String svgType) {
    return SvgPicture.asset(
      _getSvgPath(svgType),
      width: size,
      height: size,
      colorFilter: monochrome && color != null
          ? ColorFilter.mode(color!, BlendMode.srcIn)
          : null,
    );
  }
}

const String _kBrandPrefix = 'brand:';

/// 内置品牌图标（银行 / 支付 / 电商）—— 键是 `assets/account_icons/` 下的文件名，
/// 值是中文名。`accounts.icon` 里存 `brand:<key>`。
const Map<String, String> accountBrandIcons = {
  'icbc': '工商银行',
  'abc': '农业银行',
  'boc': '中国银行',
  'ccb': '建设银行',
  'bocom': '交通银行',
  'psbc': '邮储银行',
  'cmb': '招商银行',
  'citic': '中信银行',
  'spdb': '浦发银行',
  'cmbc': '民生银行',
  'cib': '兴业银行',
  'ceb': '光大银行',
  'pab': '平安银行',
  'hxb': '华夏银行',
  'cgb': '广发银行',
  'bob': '北京银行',
  'bosc': '上海银行',
  'mybank': '网商银行',
  'czbank': '浙商银行',
  'cbhb': '渤海银行',
  'hfbank': '恒丰银行',
  'nbbank': '宁波银行',
  'hzbank': '杭州银行',
  'njcb': '南京银行',
  'hsbank': '徽商银行',
  'qdccb': '青岛银行',
  'zzbank': '郑州银行',
  'shengjing': '盛京银行',
  'srcb': '上海农商银行',
  'gzrcb': '广州农商银行',
  'dongguan': '东莞银行',
  'wzbank': '温州银行',
  'hebbank': '河北银行',
  'csbank': '长沙银行',
  'jsbank': '江苏银行',
  'alipay': '支付宝',
  'wechat': '微信',
  'unionpay': '云闪付',
  'palm_life': '掌上生活',
  'jd': '京东',
  'taobao': '淘宝',
  'pdd': '拼多多',
  'meituan': '美团',
  'didi': '滴滴',
  'ctrip': '携程',
  'huabei': '花呗',
  'baitiao': '京东白条',
  'fenfu': '微信分付',
  'meituan_monthly': '美团月付',
  'douyin_monthly': '抖音月付',
  'jiebei': '借呗',
};

const String _kSvgPrefix = 'svg:';
const String _kMaterialPrefix = 'md:';

/// 内置彩色 SVG 图标可用于自定义的账户类型（值是 [accountTypeOrder] 的子集）。
const accountSvgIconTypes = [
  'cash', 'bank_card', 'credit_card', 'alipay', 'wechat', 'other',
  'receivable', 'payable',
  'real_estate', 'vehicle', 'investment', 'insurance', 'social_fund', 'loan',
];

/// 账户可选的 Material 图标表。`accounts.icon` 里存 `md:<key>`。
/// 只在渲染端按 key 查表 —— Flutter 的 icon tree-shaking 要求 IconData 是
/// 编译期常量，不能按字符串动态反射。
const Map<String, IconData> accountMaterialIcons = {
  'savings': Icons.savings_outlined,
  'account_balance': Icons.account_balance_outlined,
  'payments': Icons.payments_outlined,
  'wallet': Icons.account_balance_wallet_outlined,
  'currency_yuan': Icons.currency_yuan,
  'qr_code': Icons.qr_code_2_outlined,
  'phone': Icons.phone_android_outlined,
  'receipt': Icons.receipt_long_outlined,
  'store': Icons.storefront_outlined,
  'local_atm': Icons.local_atm_outlined,
  'restaurant': Icons.restaurant_outlined,
  'cafe': Icons.local_cafe_outlined,
  'shopping_cart': Icons.shopping_cart_outlined,
  'shopping_bag': Icons.shopping_bag_outlined,
  'fuel': Icons.local_gas_station_outlined,
  'car': Icons.directions_car_outlined,
  'scooter': Icons.two_wheeler_outlined,
  'flight': Icons.flight_outlined,
  'hotel': Icons.hotel_outlined,
  'home': Icons.home_outlined,
  'pets': Icons.pets_outlined,
  'school': Icons.school_outlined,
  'fitness': Icons.fitness_center_outlined,
  'movie': Icons.movie_outlined,
  'medical': Icons.medical_services_outlined,
  'trending_up': Icons.trending_up,
  'show_chart': Icons.show_chart,
  'pie_chart': Icons.pie_chart_outline,
  'real_estate': Icons.real_estate_agent_outlined,
  'diamond': Icons.diamond_outlined,
  'work': Icons.work_outline,
  'business': Icons.business_center_outlined,
  'gift_card': Icons.card_giftcard_outlined,
  'star': Icons.star_outline,
  'favorite': Icons.favorite_outline,
  'travel': Icons.travel_explore_outlined,
  'game': Icons.sports_esports_outlined,
  'subscription': Icons.subscriptions_outlined,
};

/// Material 图标的中文短名，用于图标选择器。
const Map<String, String> accountMaterialIconLabels = {
  'savings': '储蓄',
  'account_balance': '银行',
  'payments': '现金',
  'wallet': '钱包',
  'currency_yuan': '人民币',
  'qr_code': '扫码',
  'phone': '手机',
  'receipt': '账单',
  'store': '商户',
  'local_atm': '取现',
  'restaurant': '餐饮',
  'cafe': '咖啡',
  'shopping_cart': '购物车',
  'shopping_bag': '网购',
  'fuel': '加油',
  'car': '汽车',
  'scooter': '电动车',
  'flight': '机票',
  'hotel': '酒店',
  'home': '住房',
  'pets': '宠物',
  'school': '教育',
  'fitness': '健身',
  'movie': '娱乐',
  'medical': '医疗',
  'trending_up': '投资',
  'show_chart': '股票',
  'pie_chart': '基金',
  'real_estate': '房产',
  'diamond': '珠宝',
  'work': '工作',
  'business': '商务',
  'gift_card': '礼品卡',
  'star': '常用',
  'favorite': '收藏',
  'travel': '旅行',
  'game': '游戏',
  'subscription': '订阅',
};

/// 账户自定义图标的解析形态（供布局判断用，不改变 [AccountTypeIcon] 的渲染结果）。
enum AccountIconKind {
  /// `brand:<key>` 品牌位图（自带底色）。
  brand,

  /// `md:<key>` Material 图标（自带圆角底色）。
  material,

  /// `svg:<type>` 内置彩色 SVG（无自带底色）。
  svg,

  /// 无自定义或无法识别，回落到 [AccountTypeIcon.type] 的内置图标。
  builtin,
}

/// [resolveAccountIcon] 的结果：图标形态 + 规范化 key（brand/md 的 key、svg 的 type）。
class AccountIconSpec {
  final AccountIconKind kind;
  final String? key;
  const AccountIconSpec(this.kind, [this.key]);

  /// 是否为有效的显式自定义图标（`brand:` / `md:` / `svg:` 且 key 可识别）。
  bool get isExplicit => kind != AccountIconKind.builtin;

  /// 图标是否自带背景（品牌位图 / Material 圆角底色），外层不应再套浅色容器。
  bool get ownsBackground =>
      kind == AccountIconKind.brand || kind == AccountIconKind.material;

  /// 显式品牌图标的 key（非品牌图标为 null）。
  String? get brandKey => kind == AccountIconKind.brand ? key : null;

  /// 规范化后的 `accounts.icon` 值（去空白、未知值已归一为 null）。
  String? get canonicalIcon => switch (kind) {
        AccountIconKind.brand => '$_kBrandPrefix$key',
        AccountIconKind.material => '$_kMaterialPrefix$key',
        AccountIconKind.svg => '$_kSvgPrefix$key',
        AccountIconKind.builtin => null,
      };
}

/// 解析 `accounts.icon`：只认可真实存在的品牌/Material key 与内置 SVG 类型；
/// 空值、未知前缀或未知 key 一律视为 [AccountIconKind.builtin]。
///
/// 与 [AccountTypeIcon] 的回落规则保持一致：未知 brand/md 最终画 type 内置图标。
AccountIconSpec resolveAccountIcon(String? icon) {
  final raw = icon?.trim();
  if (raw == null || raw.isEmpty) {
    return const AccountIconSpec(AccountIconKind.builtin);
  }
  if (raw.startsWith(_kBrandPrefix)) {
    final key = raw.substring(_kBrandPrefix.length);
    if (accountBrandIcons.containsKey(key)) {
      return AccountIconSpec(AccountIconKind.brand, key);
    }
    return const AccountIconSpec(AccountIconKind.builtin);
  }
  if (raw.startsWith(_kMaterialPrefix)) {
    final key = raw.substring(_kMaterialPrefix.length);
    if (accountMaterialIcons.containsKey(key)) {
      return AccountIconSpec(AccountIconKind.material, key);
    }
    return const AccountIconSpec(AccountIconKind.builtin);
  }
  if (raw.startsWith(_kSvgPrefix)) {
    final type = raw.substring(_kSvgPrefix.length);
    if (accountSvgIconTypes.contains(type)) {
      return AccountIconSpec(AccountIconKind.svg, type);
    }
    return const AccountIconSpec(AccountIconKind.builtin);
  }
  return const AccountIconSpec(AccountIconKind.builtin);
}
