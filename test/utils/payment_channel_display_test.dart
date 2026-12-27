/// v46.1 展示辅助：泛渠道名分类 + 链路文案（含「账户未识别」兜底）。
import 'package:beecount/data/payment_channels.dart';
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/utils/payment_channel_label.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PaymentChannels.isGenericChannelAccountName', () {
    test('泛渠道名 → true（匹配不到钱包时可继续兜底）', () {
      for (final name in [
        '微信',
        '微信支付',
        '微信钱包',
        'WeChat Pay',
        '支付宝',
        '支付宝钱包',
        '云闪付',
        '银联',
        '美团支付',
        '京东支付',
        '其他',
      ]) {
        expect(PaymentChannels.isGenericChannelAccountName(name), isTrue,
            reason: name);
      }
    });

    test('具体付款方式 / 空值 → false（匹配不到必须留空）', () {
      for (final name in [
        '招商银行信用卡(1234)',
        '招行信用卡',
        '花呗',
        '余额宝',
        '零钱',
        '零钱通',
        '微信零钱',
        '白条',
        '现金',
        '不存在银行卡',
        '',
        '   ',
        null,
      ]) {
        expect(PaymentChannels.isGenericChannelAccountName(name), isFalse,
            reason: '$name');
      }
    });
  });

  group('paymentChannelRouteText', () {
    final zh = lookupAppLocalizations(const Locale('zh'));
    final en = lookupAppLocalizations(const Locale('en'));

    test('渠道 + 账户 → 链路文案；账户等于渠道全名不重复', () {
      expect(
          paymentChannelRouteText(zh,
              channel: 'wechat', accountName: '招行信用卡'),
          '微信支付 → 招行信用卡');
      expect(paymentChannelRouteText(zh, channel: 'wechat', accountName: '微信支付'),
          '微信支付');
      expect(paymentChannelRouteText(en, channel: 'wechat', accountName: null),
          'WeChat Pay');
    });

    test('有渠道无账户：传 accountFallback → 显示「微信支付 → 账户未识别」', () {
      expect(
          paymentChannelRouteText(zh,
              channel: 'wechat',
              accountName: null,
              accountFallback: zh.paymentChannelAccountUnrecognized),
          '微信支付 → 账户未识别');
      expect(
          paymentChannelRouteText(en,
              channel: 'alipay',
              accountName: '',
              accountFallback: en.paymentChannelAccountUnrecognized),
          'Alipay → Account unrecognized');
    });

    test('无渠道 → 返回账户名或空串', () {
      expect(paymentChannelRouteText(zh, channel: null, accountName: '招行信用卡'),
          '招行信用卡');
      expect(paymentChannelRouteText(zh, channel: null, accountName: null), '');
    });
  });
}
