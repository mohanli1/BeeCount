// v49：支付渠道 / 银行账户图标解析（assets/icons/payment|bank）。
// 映射数据源与 bee26.12.31/icon_mapping.json 一致；本测试守住：
// - 5 个渠道 key 直接命中，other/空/未知返回 null（调用方走通用占位）；
// - 账户按名称关键词匹配，长词优先（上海农商银行 ≠ 上海银行）；
// - 关键词按长度降序且无重复；所有映射资产在 pubspec 声明的目录内真实存在。
import 'dart:io';

import 'package:beecount/utils/payment_channel_icons.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('channelAsset', () {
    test('5 个渠道 key → 对应图标资产', () {
      expect(PaymentChannelIcons.channelAssets.length, 5);
      expect(PaymentChannelIcons.channelAsset('wechat'),
          'assets/icons/payment/wechat.png');
      expect(PaymentChannelIcons.channelAsset('alipay'),
          'assets/icons/payment/alipay.png');
      expect(PaymentChannelIcons.channelAsset('unionpay'),
          'assets/icons/payment/unionpay.png');
      expect(PaymentChannelIcons.channelAsset('meituan'),
          'assets/icons/payment/meituan.png');
      expect(PaymentChannelIcons.channelAsset('jd'),
          'assets/icons/payment/jd.png');
    });

    test('other / 空 / 未知 → null（由调用方显示通用占位，不抛错）', () {
      for (final key in [null, '', 'other', 'unknown', 'WECHAT']) {
        expect(PaymentChannelIcons.channelAsset(key), isNull, reason: '$key');
      }
    });

    test('Pubspec 声明了 payment/bank 图标目录且 39 个文件齐全', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec.contains('assets/icons/payment/'), isTrue);
      expect(pubspec.contains('assets/icons/bank/'), isTrue);

      final paymentFiles = Directory('assets/icons/payment')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.png'))
          .toList();
      final bankFiles = Directory('assets/icons/bank')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.png'))
          .toList();
      expect(paymentFiles.length, 5);
      expect(bankFiles.length, 34);
      expect(paymentFiles.length + bankFiles.length, 39);

      // 渠道资产文件名与 key 一一对应（不改名）。
      for (final entry in PaymentChannelIcons.channelAssets.entries) {
        final file = File(entry.value);
        expect(file.existsSync(), isTrue, reason: entry.value);
        expect(file.uri.pathSegments.last, '${entry.key}.png');
      }
      // 关键词表引用的每个资产都真实存在，且都在 bank/payment 目录下。
      for (final (keyword, asset) in PaymentChannelIcons.accountMatchers) {
        expect(File(asset).existsSync(), isTrue, reason: '$keyword → $asset');
      }
    });
  });

  group('accountMatchers', () {
    test('按关键词长度降序排列，保证长词优先', () {
      final lengths = PaymentChannelIcons.accountMatchers
          .map((e) => e.$1.length)
          .toList();
      for (var i = 1; i < lengths.length; i++) {
        expect(lengths[i] <= lengths[i - 1], isTrue,
            reason: '第 $i 条关键词长度 ${lengths[i]} 大于前一条 ${lengths[i - 1]}');
      }
    });

    test('关键词无重复，避免映射歧义', () {
      final keys =
          PaymentChannelIcons.accountMatchers.map((e) => e.$1).toList();
      expect(keys.toSet().length, keys.length);
    });
  });

  group('accountAsset', () {
    test('长词优先：上海农商银行 → srcb，上海银行 → shbank', () {
      expect(PaymentChannelIcons.accountAsset('上海农商银行储蓄卡'),
          'assets/icons/bank/srcb.png');
      expect(PaymentChannelIcons.accountAsset('上海农商银行'),
          'assets/icons/bank/srcb.png');
      expect(PaymentChannelIcons.accountAsset('上海银行'),
          'assets/icons/bank/shbank.png');
      expect(PaymentChannelIcons.accountAsset('上海银行信用卡'),
          'assets/icons/bank/shbank.png');
      expect(PaymentChannelIcons.accountAsset('广州农商银行'),
          'assets/icons/bank/gzrcb.png');
    });

    test('银行卡名称含后缀/括号仍可命中', () {
      expect(PaymentChannelIcons.accountAsset('招商银行信用卡(1234)'),
          'assets/icons/bank/cmb.png');
      expect(PaymentChannelIcons.accountAsset('招行信用卡'),
          'assets/icons/bank/cmb.png');
      expect(PaymentChannelIcons.accountAsset('中国工商银行'),
          'assets/icons/bank/icbc.png');
      expect(PaymentChannelIcons.accountAsset('中国建设银行'),
          'assets/icons/bank/ccb.png');
      expect(PaymentChannelIcons.accountAsset('中国农业银行'),
          'assets/icons/bank/abc.png');
      expect(PaymentChannelIcons.accountAsset('中国银行'),
          'assets/icons/bank/boc.png');
      expect(PaymentChannelIcons.accountAsset('交通银行'),
          'assets/icons/bank/bocom.png');
      // v49.1：浦发全称（上海浦东发展银行 / 浦东发展银行）同样命中 spdb。
      expect(PaymentChannelIcons.accountAsset('上海浦东发展银行'),
          'assets/icons/bank/spdb.png');
      expect(PaymentChannelIcons.accountAsset('浦东发展银行信用卡'),
          'assets/icons/bank/spdb.png');
      expect(PaymentChannelIcons.accountAsset('邮政储蓄银行'),
          'assets/icons/bank/psbc.png');
    });

    test('钱包类账户直接用支付渠道图标', () {
      expect(PaymentChannelIcons.accountAsset('微信零钱'),
          'assets/icons/payment/wechat.png');
      expect(PaymentChannelIcons.accountAsset('微信'),
          'assets/icons/payment/wechat.png');
      expect(PaymentChannelIcons.accountAsset('支付宝'),
          'assets/icons/payment/alipay.png');
      expect(PaymentChannelIcons.accountAsset('余额宝'),
          'assets/icons/payment/alipay.png');
      expect(PaymentChannelIcons.accountAsset('云闪付'),
          'assets/icons/payment/unionpay.png');
      expect(PaymentChannelIcons.accountAsset('美团支付'),
          'assets/icons/payment/meituan.png');
      expect(PaymentChannelIcons.accountAsset('京东支付'),
          'assets/icons/payment/jd.png');
    });

    test('信用付 8 条关键词映射到 6 个信用付品牌图标（长词优先）', () {
      const huabei = 'assets/account_icons/huabei.png';
      const baitiao = 'assets/account_icons/baitiao.png';
      const fenfu = 'assets/account_icons/fenfu.png';
      const meituanMonthly = 'assets/account_icons/meituan_monthly.png';
      const douyinMonthly = 'assets/account_icons/douyin_monthly.png';
      const jiebei = 'assets/account_icons/jiebei.png';

      expect(PaymentChannelIcons.accountAsset('花呗'), huabei);
      expect(PaymentChannelIcons.accountAsset('支付宝花呗'), huabei);
      expect(PaymentChannelIcons.accountAsset('借呗'), jiebei);
      expect(PaymentChannelIcons.accountAsset('支付宝借呗'), jiebei);
      expect(PaymentChannelIcons.accountAsset('京东白条'), baitiao);
      expect(PaymentChannelIcons.accountAsset('白条'), baitiao);
      expect(PaymentChannelIcons.accountAsset('微信分付'), fenfu);
      expect(PaymentChannelIcons.accountAsset('分付'), fenfu);
      expect(PaymentChannelIcons.accountAsset('美团月付'), meituanMonthly);
      expect(PaymentChannelIcons.accountAsset('抖音月付'), douyinMonthly);
      expect(PaymentChannelIcons.accountAsset('抖音月付(自动扣款)'),
          douyinMonthly);
    });

    test('信用付不抢占原有 支付宝/微信/京东/美团 映射', () {
      expect(PaymentChannelIcons.accountAsset('支付宝'),
          'assets/icons/payment/alipay.png');
      expect(PaymentChannelIcons.accountAsset('微信'),
          'assets/icons/payment/wechat.png');
      expect(PaymentChannelIcons.accountAsset('微信支付'),
          'assets/icons/payment/wechat.png');
      expect(PaymentChannelIcons.accountAsset('微信零钱'),
          'assets/icons/payment/wechat.png');
      expect(PaymentChannelIcons.accountAsset('京东'),
          'assets/icons/payment/jd.png');
      expect(PaymentChannelIcons.accountAsset('京东支付'),
          'assets/icons/payment/jd.png');
      expect(PaymentChannelIcons.accountAsset('美团'),
          'assets/icons/payment/meituan.png');
      expect(PaymentChannelIcons.accountAsset('美团支付'),
          'assets/icons/payment/meituan.png');
      expect(PaymentChannelIcons.accountAsset('招商银行信用卡'),
          'assets/icons/bank/cmb.png');
    });

    test('未命中 / 空值 → null（调用方用原账户图标或首字色块兜底）', () {
      for (final name in [null, '', '   ', '外星银行', '现金']) {
        expect(PaymentChannelIcons.accountAsset(name), isNull,
            reason: '$name');
      }
    });
  });
}
