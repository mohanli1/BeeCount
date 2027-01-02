import 'package:beecount/utils/account_type_utils.dart';
import 'package:beecount/utils/payment_channel_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('resolveAccountIcon', () {
    test('有效 brand / md / svg 识别为显式图标', () {
      final brand = resolveAccountIcon('brand:cmb');
      expect(brand.kind, AccountIconKind.brand);
      expect(brand.isExplicit, isTrue);
      expect(brand.ownsBackground, isTrue);
      expect(brand.brandKey, 'cmb');
      expect(brand.canonicalIcon, 'brand:cmb');

      final md = resolveAccountIcon(' md:savings ');
      expect(md.kind, AccountIconKind.material);
      expect(md.isExplicit, isTrue);
      expect(md.ownsBackground, isTrue);
      expect(md.brandKey, isNull);
      expect(md.canonicalIcon, 'md:savings');

      final svg = resolveAccountIcon('svg:bank_card');
      expect(svg.kind, AccountIconKind.svg);
      expect(svg.isExplicit, isTrue);
      expect(svg.ownsBackground, isFalse);
      expect(svg.canonicalIcon, 'svg:bank_card');
    });

    test('空值、未知前缀、未知 key 归一为 builtin', () {
      for (final raw in [
        null,
        '',
        '  ',
        'brand:not_exist',
        'md:not_exist',
        'svg:not_exist',
        'cmb',
        'brand:',
      ]) {
        final spec = resolveAccountIcon(raw);
        expect(spec.kind, AccountIconKind.builtin, reason: '$raw');
        expect(spec.isExplicit, isFalse, reason: '$raw');
        expect(spec.ownsBackground, isFalse, reason: '$raw');
        expect(spec.canonicalIcon, isNull, reason: '$raw');
      }
    });
  });

  group('AccountTypeIcon', () {
    testWidgets('AccountTypeIcon 与 resolveAccountIcon 一致忽略首尾空白', (tester) async {
      const raw = ' md:savings ';
      expect(resolveAccountIcon(raw).kind, AccountIconKind.material);
      await tester.pumpWidget(const MaterialApp(
          home: Scaffold(
              body: AccountTypeIcon(type: 'cash', icon: raw, size: 24))));
      expect(find.byIcon(Icons.savings_outlined), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('PaymentChannelIcons.isSameChannelBrand', () {
    test('5 个渠道 key 与同名 brand key 等价', () {
      for (final key in ['wechat', 'alipay', 'unionpay', 'meituan', 'jd']) {
        expect(PaymentChannelIcons.channelAssets.containsKey(key), isTrue);
        expect(PaymentChannelIcons.isSameChannelBrand(key, key), isTrue,
            reason: key);
      }
    });

    test('异品牌、空值、未知渠道不合并', () {
      expect(PaymentChannelIcons.isSameChannelBrand('alipay', 'cmb'), isFalse);
      expect(PaymentChannelIcons.isSameChannelBrand('wechat', 'alipay'),
          isFalse);
      expect(PaymentChannelIcons.isSameChannelBrand(null, 'alipay'), isFalse);
      expect(PaymentChannelIcons.isSameChannelBrand('alipay', null), isFalse);
      expect(PaymentChannelIcons.isSameChannelBrand('other', 'other'), isFalse);
    });
  });
}
