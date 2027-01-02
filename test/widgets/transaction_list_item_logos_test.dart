// v49：流水列表项「图标链 + 已优惠标签」。
// - 支出/收入：有渠道或账户就显示 [渠道图标] · [账户图标]，不显示渠道/账户文字；
//   语义（Tooltip）保留完整链路「支付宝 → 招商银行信用卡」；
// - 仅账户/仅渠道/两者都无（不占位）分别处理；未知渠道走通用占位不报错；
// - 转账不显示图标链和优惠；
// - 仅支出且 discountAmount > 0 时在金额左侧显示「已优惠 ¥X」小胶囊。
import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/shared/transactions/transaction_list_item.dart';
import 'package:beecount/providers.dart';
import 'package:beecount/utils/currencies.dart';
import 'package:beecount/utils/account_type_utils.dart';
import 'package:beecount/widgets/payment_route_logos.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BeeDatabase db;
  late LocalRepository repo;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
    await db.customStatement(
        "INSERT INTO ledgers(id,name,currency) VALUES(1,'生活','CNY')");
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      repositoryProvider.overrideWithValue(repo),
      currentLedgerProvider.overrideWith((ref) => repo.watchLedger(1)),
    ]);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> open(
    WidgetTester tester, {
    required bool isExpense,
    bool isTransfer = false,
    double amount = 20,
    String? currencyCode,
    String? accountName,
    String? accountType,
    String? accountIcon,
    String? paymentChannel,
    double? discountAmount,
    double width = 390,
    double textScale = 1,
  }) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: beeTheme(),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: SizedBox(
            width: width,
            child: TransactionListItem(
              icon: Icons.coffee,
              title: '拿铁',
              categoryName: '餐饮',
              amount: amount,
              currencyCode: currencyCode,
              isExpense: isExpense,
              isTransfer: isTransfer,
              accountName: accountName,
              accountType: accountType,
              accountIcon: accountIcon,
              paymentChannel: paymentChannel,
              discountAmount: discountAmount,
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  PaymentRouteLogos route(WidgetTester tester) =>
      tester.widget<PaymentRouteLogos>(find.byType(PaymentRouteLogos));

  const dotKey = ValueKey('payment-route-dot');
  const discountKey = ValueKey('transaction-discount');

  group('列表项图标链', () {
    testWidgets('渠道 + 账户：只显示图标链，不显示渠道/账户文字，语义保留完整链路', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester,
          isExpense: true,
          paymentChannel: 'alipay',
          accountName: '招商银行信用卡');

      expect(find.byType(PaymentRouteLogos), findsOneWidget);
      final r = route(tester);
      expect(r.channel, 'alipay');
      expect(r.accountName, '招商银行信用卡');
      expect(r.semanticsLabel, '支付宝 → 招商银行信用卡');
      expect(find.byKey(dotKey), findsOneWidget);
      expect(find.bySemanticsLabel('支付宝 → 招商银行信用卡'), findsOneWidget);

      // 列表项正文不再平铺渠道/账户文字。
      expect(find.text('支付宝'), findsNothing);
      expect(find.text('招商银行信用卡'), findsNothing);
      expect(find.textContaining('支付宝'), findsNothing);
      expect(find.textContaining('招商银行信用卡'), findsNothing);
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    testWidgets('无渠道仅账户：只显示账户图标，不显示分隔圆点', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester, isExpense: true, accountName: '微信零钱');

      final r = route(tester);
      expect(r.channel, isNull);
      expect(r.accountName, '微信零钱');
      expect(r.semanticsLabel, '微信零钱');
      expect(find.bySemanticsLabel('微信零钱'), findsOneWidget);
      expect(find.byKey(dotKey), findsNothing);
      // 钱包类账户直接用支付图标。
      expect(find.byKey(const ValueKey('payment-route-account-logo')),
          findsOneWidget);
      expect(find.text('微信零钱'), findsNothing);
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    testWidgets('无账户仅渠道：只显示渠道图标，语义兜底「账户未识别」', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester, isExpense: true, paymentChannel: 'wechat');

      final r = route(tester);
      expect(r.channel, 'wechat');
      expect(r.accountName, isNull);
      expect(r.semanticsLabel, '微信支付 → 账户未识别');
      expect(find.byKey(dotKey), findsNothing);
      expect(find.byKey(const ValueKey('payment-route-channel-logo')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('payment-route-account-logo')),
          findsNothing);
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    testWidgets('渠道与账户都为空：不渲染图标链、不占位', (tester) async {
      await open(tester, isExpense: true);
      expect(find.byType(PaymentRouteLogos), findsNothing);
      expect(find.byKey(dotKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未知渠道 other：通用占位图标兜底，不报错', (tester) async {
      await open(tester,
          isExpense: true, paymentChannel: 'other', accountName: '招商银行信用卡');
      final r = route(tester);
      expect(r.channel, 'other');
      expect(r.showChannelPlaceholder, isTrue);
      expect(find.byKey(const ValueKey('payment-route-channel-logo')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('payment-route-account-logo')),
          findsOneWidget);
      expect(find.byKey(dotKey), findsOneWidget);
      expect(tester.takeException(), isNull);

      // other + 无账户也不能白屏/抛错。
      await open(tester, isExpense: true, paymentChannel: 'other');
      expect(find.byType(PaymentRouteLogos), findsOneWidget);
      expect(find.byKey(const ValueKey('payment-route-channel-logo')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未识别银行账户：保留原账户兜底图标，不抛错', (tester) async {
      await open(tester,
          isExpense: true, paymentChannel: 'wechat', accountName: '外星银行储蓄卡');
      final r = route(tester);
      expect(r.channel, 'wechat');
      expect(r.accountName, '外星银行储蓄卡');
      expect(find.byKey(const ValueKey('payment-route-account-logo')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('同图标（微信支付 → 微信零钱）：只显示一个 logo、无圆点，语义保留完整链路',
        (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester,
          isExpense: true, paymentChannel: 'wechat', accountName: '微信零钱');
      final r = route(tester);
      expect(r.channel, 'wechat');
      expect(r.accountName, '微信零钱');
      expect(r.semanticsLabel, '微信支付 → 微信零钱');
      expect(find.bySemanticsLabel('微信支付 → 微信零钱'), findsOneWidget);
      expect(find.byKey(const ValueKey('payment-route-channel-logo')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('payment-route-account-logo')),
          findsNothing);
      expect(find.byKey(dotKey), findsNothing);
      expect(
          find.descendant(
              of: find.byType(PaymentRouteLogos), matching: find.byType(Image)),
          findsOneWidget);
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    testWidgets('同图标链：支付宝→余额宝、云闪付等同样只显示一个 logo',
        (tester) async {
      for (final (ch, account) in [
        ('alipay', '余额宝'),
        ('unionpay', '云闪付'),
      ]) {
        await open(tester,
            isExpense: true, paymentChannel: ch, accountName: account);
        expect(find.byKey(const ValueKey('payment-route-channel-logo')),
            findsOneWidget,
            reason: '$ch → $account');
        expect(find.byKey(const ValueKey('payment-route-account-logo')),
            findsNothing,
            reason: '$ch → $account');
        expect(find.byKey(dotKey), findsNothing, reason: '$ch → $account');
        expect(
            find.descendant(
                of: find.byType(PaymentRouteLogos),
                matching: find.byType(Image)),
            findsOneWidget,
            reason: '$ch → $account');
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('信用付不与渠道合并：支付宝/微信/京东/美团 + 信用付图标显示两个 logo',
        (tester) async {
      const accountLogoKey = ValueKey('payment-route-account-logo');
      const channelLogoKey = ValueKey('payment-route-channel-logo');
      AccountTypeIcon logoIcon(WidgetTester tester, Key key) =>
          tester.widget<AccountTypeIcon>(find.descendant(
              of: find.byKey(key), matching: find.byType(AccountTypeIcon)));

      final cases = [
        ('alipay', '花呗', 'brand:huabei', 'assets/account_icons/huabei.png'),
        ('wechat', '微信分付', 'brand:fenfu', 'assets/account_icons/fenfu.png'),
        ('jd', '京东白条', 'brand:baitiao', 'assets/account_icons/baitiao.png'),
        ('meituan', '美团月付', 'brand:meituan_monthly',
            'assets/account_icons/meituan_monthly.png'),
      ];
      for (final (ch, name, icon, asset) in cases) {
        // 显式账户图标：两个槽位 + 分隔圆点，账户槽用显式图标。
        await open(tester,
            isExpense: true,
            paymentChannel: ch,
            accountName: name,
            accountIcon: icon);
        expect(find.byKey(channelLogoKey), findsOneWidget, reason: '$ch+$icon');
        expect(find.byKey(accountLogoKey), findsOneWidget,
            reason: '$ch+$icon');
        expect(find.byKey(dotKey), findsOneWidget, reason: '$ch+$icon');
        expect(logoIcon(tester, accountLogoKey).icon, icon,
            reason: '$ch+$icon');
        expect(
            find.descendant(
                of: find.byType(PaymentRouteLogos), matching: find.byType(Image)),
            findsNWidgets(2),
            reason: '$ch+$icon');

        // 不传 accountIcon：按账户名命中信用付名称映射，同样不合并。
        await open(tester, isExpense: true, paymentChannel: ch, accountName: name);
        expect(find.byKey(channelLogoKey), findsOneWidget, reason: '$ch+$name');
        expect(find.byKey(accountLogoKey), findsOneWidget, reason: '$ch+$name');
        expect(find.byKey(dotKey), findsOneWidget, reason: '$ch+$name');
        expect(
            find.descendant(
                of: find.byType(PaymentRouteLogos), matching: find.byType(Image)),
            findsNWidgets(2),
            reason: '$ch+$name');
        final assets = tester
            .widgetList<Image>(find.descendant(
                of: find.byType(PaymentRouteLogos),
                matching: find.byType(Image)))
            .map((img) => (img.image as AssetImage).assetName)
            .toList();
        expect(assets, contains(asset), reason: '$ch+$name');
        expect(tester.takeException(), isNull, reason: '$ch+$name');
      }
    });

    testWidgets('信用付显式图标在无渠道时单独显示', (tester) async {
      for (final (name, icon, asset) in [
        ('抖音月付', 'brand:douyin_monthly',
            'assets/account_icons/douyin_monthly.png'),
        ('借呗', 'brand:jiebei', 'assets/account_icons/jiebei.png'),
      ]) {
        await open(tester,
            isExpense: true, accountName: name, accountIcon: icon);
        final r = route(tester);
        expect(r.channel, isNull, reason: name);
        expect(r.accountIcon, icon, reason: name);
        expect(find.byKey(const ValueKey('payment-route-account-logo')),
            findsOneWidget,
            reason: name);
        final image = tester.widget<Image>(find.descendant(
            of: find.byType(PaymentRouteLogos), matching: find.byType(Image)));
        expect((image.image as AssetImage).assetName, asset, reason: name);
        expect(tester.takeException(), isNull, reason: name);
      }
    });

    testWidgets('收入同样显示图标链（不带正负号污染）', (tester) async {
      await open(tester,
          isExpense: false, paymentChannel: 'wechat', accountName: '微信零钱');
      final r = route(tester);
      expect(r.channel, 'wechat');
      expect(r.accountName, '微信零钱');
      expect(find.text('微信支付'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('转账即使带渠道/账户/优惠字段：保持原账户文字，不显示图标链和优惠',
        (tester) async {
      await open(tester,
          isExpense: false,
          isTransfer: true,
          paymentChannel: 'alipay',
          accountName: '招商银行信用卡',
          discountAmount: 1);
      expect(find.byType(PaymentRouteLogos), findsNothing);
      expect(find.byKey(discountKey), findsNothing);
      expect(find.text('已优惠 ¥1'), findsNothing);
      // 转账保留原有的「钱包图标 + 账户文字」。
      expect(find.text('招商银行信用卡'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('列表项已优惠标签', () {
    testWidgets('支出有优惠：金额左侧显示小胶囊，文案整数不带 .00', (tester) async {
      await open(tester,
          isExpense: true, amount: 19, discountAmount: 1, accountName: '现金');
      expect(find.byKey(discountKey), findsOneWidget);
      expect(find.text('已优惠 ¥1'), findsOneWidget);
      final badge = tester.getRect(find.byKey(discountKey));
      final amount = tester.getRect(find.byKey(const ValueKey('transaction-amount')));
      expect(badge.right, lessThanOrEqualTo(amount.left + .01));
      expect(amount.left - badge.right, closeTo(4, .5));
      final text = tester.widget<Text>(find.descendant(
          of: find.byKey(discountKey), matching: find.byType(Text)));
      expect(text.style?.fontSize, lessThan(16));
      expect(tester.takeException(), isNull);
    });

    testWidgets('支出优惠 1.5：小数保留有效位', (tester) async {
      await open(tester, isExpense: true, amount: 8.5, discountAmount: 1.5);
      expect(find.text('已优惠 ¥1.5'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('外币支出：优惠标签跟随交易币种符号', (tester) async {
      await open(tester,
          isExpense: true,
          amount: 18,
          currencyCode: 'USD',
          discountAmount: 2);
      final symbol = getDistinctCurrencySymbol('USD');
      expect(find.text('已优惠 ${symbol}2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('无优惠 / 优惠为 0 / 收入 / 转账：不显示优惠标签也不占位', (tester) async {
      await open(tester, isExpense: true, amount: 19, discountAmount: 0);
      expect(find.byKey(discountKey), findsNothing);
      expect(find.textContaining('已优惠'), findsNothing);

      await open(tester, isExpense: true, amount: 19, discountAmount: -1);
      expect(find.byKey(discountKey), findsNothing);

      await open(tester, isExpense: false, amount: 19, discountAmount: 1);
      expect(find.byKey(discountKey), findsNothing);
      expect(find.textContaining('已优惠'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('有优惠时金额与标签同一行且金额仍完整显示', (tester) async {
      await open(tester,
          isExpense: true, amount: 1234.56, discountAmount: 12, width: 390);
      expect(find.byKey(discountKey), findsOneWidget);
      expect(find.text('已优惠 ¥12'), findsOneWidget);
      final amount = find.byKey(const ValueKey('transaction-amount'));
      expect(amount, findsOneWidget);
      final rect = tester.getRect(amount);
      expect(rect.width, greaterThan(0));
      expect(rect.bottom, lessThanOrEqualTo(844));
      expect(tester.takeException(), isNull);
    });
    testWidgets('320 宽 + 140% 字号：金额与已优惠标签优先完整保留、不溢出，图标链文案不丢',
        (tester) async {
      await open(tester,
          isExpense: true,
          amount: 1234.56,
          discountAmount: 12,
          paymentChannel: 'wechat',
          accountName: '微信零钱',
          width: 320,
          textScale: 1.4);
      expect(find.byKey(discountKey), findsOneWidget);
      expect(find.text('已优惠 ¥12'), findsOneWidget);
      final amount = find.byKey(const ValueKey('transaction-amount'));
      expect(amount, findsOneWidget);
      final a = tester.getRect(amount);
      final d = tester.getRect(find.byKey(discountKey));
      expect(d.right, lessThanOrEqualTo(a.left + .01));
      expect(d.left, greaterThanOrEqualTo(0));
      expect(a.left, greaterThanOrEqualTo(0));
      expect(a.right, lessThanOrEqualTo(320 + .01));
      expect(find.byKey(const ValueKey('transaction-title')), findsOneWidget);
      // 极窄 + 大字号下图标链若被折叠进「更多」，字段弹层仍保留完整链路文案。
      if (find.byType(PaymentRouteLogos).evaluate().isEmpty) {
        final more = find.byKey(const ValueKey('transaction-more-fields'));
        expect(more, findsOneWidget);
        await tester.tap(more);
        await tester.pumpAndSettle();
        expect(find.text('微信支付 → 微信零钱'), findsOneWidget);
        await tester.tapAt(const Offset(8, 8));
        await tester.pumpAndSettle();
      } else {
        expect(route(tester).semanticsLabel, '微信支付 → 微信零钱');
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('320 宽 + 140% 字号（无优惠）：图标链在行内显示且不溢出', (tester) async {
      await open(tester,
          isExpense: true,
          amount: 19,
          paymentChannel: 'wechat',
          accountName: '微信零钱',
          width: 320,
          textScale: 1.4);
      expect(find.byType(PaymentRouteLogos), findsOneWidget);
      expect(route(tester).semanticsLabel, '微信支付 → 微信零钱');
      // 同图标合并后只显示一个 logo。
      expect(
          find.descendant(
              of: find.byType(PaymentRouteLogos), matching: find.byType(Image)),
          findsOneWidget);
      final a = tester.getRect(find.byKey(const ValueKey('transaction-amount')));
      expect(a.right, lessThanOrEqualTo(320 + .01));
      expect(a.left, greaterThanOrEqualTo(0));
      expect(tester.takeException(), isNull);
    });
  });

  group('账户显式图标优先（问题③）', () {
    const accountLogoKey = ValueKey('payment-route-account-logo');
    const channelLogoKey = ValueKey('payment-route-channel-logo');

    AccountTypeIcon explicitIcon(WidgetTester tester, Key key) =>
        tester.widget<AccountTypeIcon>(find.descendant(
            of: find.byKey(key), matching: find.byType(AccountTypeIcon)));

    testWidgets('显式图标覆盖账户名映射：brand:alipay 不再画名称映射的招行图标',
        (tester) async {
      await open(tester,
          isExpense: true,
          accountName: '招商银行信用卡',
          accountType: 'credit_card',
          accountIcon: 'brand:alipay');
      final r = route(tester);
      expect(r.accountIcon, 'brand:alipay');
      expect(find.byKey(accountLogoKey), findsOneWidget);
      expect(explicitIcon(tester, accountLogoKey).icon, 'brand:alipay');
      expect(explicitIcon(tester, accountLogoKey).size, 16);
      // 名称映射的招行资源不应出现。
      final images = tester
          .widgetList<Image>(find.descendant(
              of: find.byType(PaymentRouteLogos),
              matching: find.byType(Image)))
          .where((img) =>
              img.image is AssetImage &&
              (img.image as AssetImage).assetName ==
                  'assets/icons/bank/cmb.png');
      expect(images, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('同品牌合并（5 个渠道 key）：只显示一个 logo、无圆点，来自账户显式图标',
        (tester) async {
      for (final ch in ['wechat', 'alipay', 'unionpay', 'meituan', 'jd']) {
        await open(tester,
            isExpense: true,
            paymentChannel: ch,
            accountName: '招商银行信用卡',
            accountType: 'credit_card',
            accountIcon: 'brand:$ch');
        expect(find.byKey(channelLogoKey), findsOneWidget, reason: ch);
        expect(find.byKey(accountLogoKey), findsNothing, reason: ch);
        expect(find.byKey(dotKey), findsNothing, reason: ch);
        final logo = explicitIcon(tester, channelLogoKey);
        expect(logo.icon, 'brand:$ch', reason: ch);
        expect(tester.takeException(), isNull, reason: ch);
      }
    });

    testWidgets('异品牌不合并：alipay + brand:cmb 显示两个 logo 和圆点',
        (tester) async {
      await open(tester,
          isExpense: true,
          paymentChannel: 'alipay',
          accountName: '招商银行信用卡',
          accountType: 'credit_card',
          accountIcon: 'brand:cmb');
      expect(find.byKey(channelLogoKey), findsOneWidget);
      expect(find.byKey(accountLogoKey), findsOneWidget);
      expect(find.byKey(dotKey), findsOneWidget);
      expect(explicitIcon(tester, accountLogoKey).icon, 'brand:cmb');
      expect(tester.takeException(), isNull);
    });

    testWidgets('显式 md/svg 图标正常显示且不与渠道合并', (tester) async {
      for (final icon in ['md:savings', 'svg:bank_card']) {
        await open(tester,
            isExpense: true,
            paymentChannel: 'alipay',
            accountName: '招商银行信用卡',
            accountType: 'credit_card',
            accountIcon: icon);
        expect(find.byKey(channelLogoKey), findsOneWidget, reason: icon);
        expect(find.byKey(accountLogoKey), findsOneWidget, reason: icon);
        expect(find.byKey(dotKey), findsOneWidget, reason: icon);
        expect(explicitIcon(tester, accountLogoKey).icon, icon);
        expect(tester.takeException(), isNull, reason: icon);
      }
    });

    testWidgets('空/未知显式图标回退名称映射与旧合并逻辑', (tester) async {
      for (final icon in [
        '',
        'brand:not_exist',
        'md:not_exist',
        'svg:not_exist',
        'weird'
      ]) {
        await open(tester,
            isExpense: true,
            paymentChannel: 'alipay',
            accountName: '余额宝',
            accountIcon: icon);
        expect(find.byKey(channelLogoKey), findsOneWidget, reason: icon);
        expect(find.byKey(accountLogoKey), findsNothing, reason: icon);
        expect(find.byKey(dotKey), findsNothing, reason: icon);
        expect(
            find.descendant(
                of: find.byType(PaymentRouteLogos), matching: find.byType(Image)),
            findsOneWidget,
            reason: icon);
        expect(tester.takeException(), isNull, reason: icon);
      }
    });

    testWidgets('空值安全：空账户名、空图标、缺失账户不崩溃', (tester) async {
      await open(tester, isExpense: true, accountName: '', accountIcon: '');
      expect(find.byType(PaymentRouteLogos), findsNothing);
      expect(tester.takeException(), isNull);

      await open(tester,
          isExpense: true, accountName: ' ', accountIcon: 'brand:alipay');
      expect(tester.takeException(), isNull);
    });

    testWidgets('列表项透传 accountType/accountIcon 给 PaymentRouteLogos',
        (tester) async {
      await open(tester,
          isExpense: true,
          paymentChannel: 'alipay',
          accountName: '招商银行信用卡',
          accountType: 'credit_card',
          accountIcon: 'brand:cmb');
      final r = route(tester);
      expect(r.accountType, 'credit_card');
      expect(r.accountIcon, 'brand:cmb');
      expect(tester.takeException(), isNull);
    });
  });
}
