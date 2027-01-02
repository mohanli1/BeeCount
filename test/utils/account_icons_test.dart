// 账户图标统一（assets/account_icons，51 个主题图标：45 既有 + 6 互联网信用付）。
// 守住：
// - accountBrandIcons 与目录文件一一对应（key == 文件名）；
// - 保留旧 key pab/bosc，不出现重复的 pingan/shbank；
// - 江苏银行 / 掌上生活 / 6 个信用付已入表。
import 'dart:io';

import 'package:beecount/utils/account_type_utils.dart';
import 'package:beecount/utils/payment_channel_icons.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('accountBrandIcons（51 个统一账户图标）', () {
    test('共 51 项（45 既有 + 6 信用付）', () {
      expect(accountBrandIcons.length, 51);
      const newBankKeys = [
        'czbank',
        'cbhb',
        'hfbank',
        'nbbank',
        'hzbank',
        'njcb',
        'hsbank',
        'qdccb',
        'zzbank',
        'shengjing',
        'srcb',
        'gzrcb',
        'dongguan',
        'wzbank',
        'hebbank',
        'csbank',
      ];
      for (final k in newBankKeys) {
        expect(accountBrandIcons.containsKey(k), isTrue, reason: k);
      }
    });

    test('每个 key 对应 assets/account_icons/<key>.png 且文件名 == key', () {
      for (final entry in accountBrandIcons.entries) {
        final path = 'assets/account_icons/${entry.key}.png';
        final file = File(path);
        expect(file.existsSync(), isTrue, reason: '$path 不存在（${entry.value}）');
        expect(file.uri.pathSegments.last, '${entry.key}.png');
      }
    });

    test('目录 PNG 数量恰好 51', () {
      final files = Directory('assets/account_icons')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.png'))
          .toList();
      expect(files.length, 51);
    });

    test('6 个互联网信用付品牌图标：key / 显示名', () {
      expect(accountBrandIcons['huabei'], '花呗');
      expect(accountBrandIcons['baitiao'], '京东白条');
      expect(accountBrandIcons['fenfu'], '微信分付');
      expect(accountBrandIcons['meituan_monthly'], '美团月付');
      expect(accountBrandIcons['douyin_monthly'], '抖音月付');
      expect(accountBrandIcons['jiebei'], '借呗');
    });

    test('关键映射：江苏银行 / 掌上生活 / 旧 key 保留 / 无重复选项', () {
      expect(accountBrandIcons['jsbank'], '江苏银行');
      expect(accountBrandIcons['palm_life'], '掌上生活');
      expect(accountBrandIcons['pab'], '平安银行');
      expect(accountBrandIcons['bosc'], '上海银行');
      expect(accountBrandIcons.containsKey('pingan'), isFalse);
      expect(accountBrandIcons.containsKey('shbank'), isFalse);
    });
  });

  group('账户 logo 链补两条匹配', () {
    test('江苏银行 / 掌上生活 → assets/account_icons 主题图标', () {
      expect(PaymentChannelIcons.accountAsset('江苏银行储蓄卡'),
          'assets/account_icons/jsbank.png');
      expect(PaymentChannelIcons.accountAsset('江苏银行'),
          'assets/account_icons/jsbank.png');
      expect(PaymentChannelIcons.accountAsset('掌上生活'),
          'assets/account_icons/palm_life.png');
    });

    test('既有长词优先用例不回归', () {
      expect(PaymentChannelIcons.accountAsset('上海农商银行'),
          'assets/icons/bank/srcb.png');
      expect(PaymentChannelIcons.accountAsset('上海银行'),
          'assets/icons/bank/shbank.png');
    });
  });
}
