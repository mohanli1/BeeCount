// 问题④：首页流水 / 日历流水补传账户 type/icon（换图标后跟随），
// 以及账户图标选择器出现 6 个信用付选项。
import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/calendar/bindings/calendar_transactions.dart';
import 'package:beecount/pages/main/home/bindings/transaction_list.dart';
import 'package:beecount/pages/shared/selectors/account_icon_picker.dart';
import 'package:beecount/pages/shared/transactions/transaction_list_item.dart';
import 'package:beecount/providers.dart';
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
  late int accountId;
  final day = DateTime(2027, 1, 2, 10);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
    await db.customStatement(
        "INSERT INTO ledgers(id,name,currency) VALUES(1,'生活','CNY')");
    accountId = await repo.createAccount(
      ledgerId: 1,
      name: '花呗',
      type: 'credit_card',
      icon: 'brand:huabei',
    );
    await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 20,
      accountId: accountId,
      paymentChannel: 'alipay',
      happenedAt: day,
      note: '淘宝购物',
    );
    await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 15,
      accountId: accountId,
      happenedAt: day.subtract(const Duration(hours: 1)),
      note: '无渠道消费',
    );
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      repositoryProvider.overrideWithValue(repo),
      currentLedgerIdProvider.overrideWith((ref) => 1),
      accountFeatureEnabledProvider.overrideWith((ref) async => true),
    ]);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Widget host(Widget child, {ProviderContainer? scope}) =>
      UncontrolledProviderScope(
        container: scope ?? container,
        child: MaterialApp(
          theme: beeTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: child),
        ),
      );

  Future<void> flush(WidgetTester tester) async {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await tester.pump();
  }

  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 60 && finder.evaluate().isEmpty; i++) {
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(finder, findsWidgets);
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }

  List<AccountTypeIcon> accountTypeIcons(WidgetTester tester) => tester
      .widgetList<AccountTypeIcon>(find.descendant(
          of: find.byType(PaymentRouteLogos, skipOffstage: false),
          matching: find.byType(AccountTypeIcon, skipOffstage: false),
          skipOffstage: false))
      .where((icon) => icon.icon != null)
      .toList();

  group('首页 TransactionList 透传账户图标', () {
    testWidgets('传递 accountType/accountIcon，显式图标优先于名称/渠道',
        (tester) async {
      final rows = await repo.getRecentTransactionsWithCategory(
          ledgerId: 1, limit: 20);
      await tester.pumpWidget(host(
          TransactionList(ledgerId: 1, transactions: rows, hideAmounts: false)));
      await waitFor(tester,
          find.byType(TransactionListItem, skipOffstage: false));

      final items = tester
          .widgetList<TransactionListItem>(
              find.byType(TransactionListItem, skipOffstage: false))
          .toList();
      expect(items.length, 2);
      for (final item in items) {
        expect(item.accountType, 'credit_card');
        expect(item.accountIcon, 'brand:huabei');
      }

      final logos = tester
          .widgetList<PaymentRouteLogos>(
              find.byType(PaymentRouteLogos, skipOffstage: false))
          .toList();
      expect(logos.length, 2);
      for (final logo in logos) {
        expect(logo.accountType, 'credit_card');
        expect(logo.accountIcon, 'brand:huabei');
      }
      final withChannel =
          logos.singleWhere((logo) => logo.channel == 'alipay');
      expect(withChannel.accountName, '花呗');
      final accountIcons = accountTypeIcons(tester);
      expect(accountIcons, isNotEmpty);
      for (final icon in accountIcons) {
        expect(icon.icon, 'brand:huabei');
      }
      expect(tester.takeException(), isNull);
      await settle(tester);
    });

    testWidgets('账户图标 A→B 更新后重建，首页流水立即跟随', (tester) async {
      var rows = await repo.getRecentTransactionsWithCategory(
          ledgerId: 1, limit: 20);
      await tester.pumpWidget(host(
          TransactionList(ledgerId: 1, transactions: rows, hideAmounts: false)));
      await waitFor(tester,
          find.byType(TransactionListItem, skipOffstage: false));
      expect(
          tester
              .widgetList<TransactionListItem>(
                  find.byType(TransactionListItem, skipOffstage: false))
              .every((item) => item.accountIcon == 'brand:huabei'),
          isTrue);

      await repo.updateAccount(accountId, icon: 'brand:jiebei');
      rows = await repo.getRecentTransactionsWithCategory(
          ledgerId: 1, limit: 20);
      await tester.pumpWidget(host(
          TransactionList(ledgerId: 1, transactions: rows, hideAmounts: false)));
      await waitFor(tester,
          find.byType(TransactionListItem, skipOffstage: false));

      final items = tester
          .widgetList<TransactionListItem>(
              find.byType(TransactionListItem, skipOffstage: false))
          .toList();
      expect(items.every((item) => item.accountIcon == 'brand:jiebei'), isTrue);
      final logos = tester
          .widgetList<PaymentRouteLogos>(
              find.byType(PaymentRouteLogos, skipOffstage: false))
          .toList();
      expect(logos.every((logo) => logo.accountIcon == 'brand:jiebei'), isTrue);
      final accountIcons = accountTypeIcons(tester);
      expect(accountIcons, isNotEmpty);
      expect(accountIcons.every((icon) => icon.icon == 'brand:jiebei'), isTrue);
      expect(tester.takeException(), isNull);
      await settle(tester);
    });

    testWidgets('转账流水不传账户 type/icon；关闭账户功能时也不传', (tester) async {
      final toAccount = await repo.createAccount(
          ledgerId: 1, name: '招商银行', type: 'bank_card', icon: 'brand:cmb');
      await repo.addTransaction(
        ledgerId: 1,
        type: 'transfer',
        amount: 88,
        accountId: accountId,
        toAccountId: toAccount,
        happenedAt: day.add(const Duration(hours: 1)),
        note: '转入招行',
      );
      final rows =
          await repo.getRecentTransactionsWithCategory(ledgerId: 1, limit: 20);
      await tester.pumpWidget(host(
          TransactionList(ledgerId: 1, transactions: rows, hideAmounts: false)));
      await waitFor(tester,
          find.byType(TransactionListItem, skipOffstage: false));

      final items = tester
          .widgetList<TransactionListItem>(
              find.byType(TransactionListItem, skipOffstage: false))
          .toList();
      final transfer = items.singleWhere((item) => item.isTransfer);
      expect(transfer.accountType, isNull);
      expect(transfer.accountIcon, isNull);
      for (final item in items.where((item) => !item.isTransfer)) {
        expect(item.accountIcon, 'brand:huabei');
      }

      // 关闭账户功能：非转账行也不再传账户类型/图标。
      final disabled = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        repositoryProvider.overrideWithValue(repo),
        currentLedgerIdProvider.overrideWith((ref) => 1),
        accountFeatureEnabledProvider.overrideWith((ref) async => false),
      ]);
      addTearDown(disabled.dispose);
      await tester.pumpWidget(host(
          TransactionList(ledgerId: 1, transactions: rows, hideAmounts: false),
          scope: disabled));
      await waitFor(tester,
          find.byType(TransactionListItem, skipOffstage: false));
      final disabledItems = tester
          .widgetList<TransactionListItem>(
              find.byType(TransactionListItem, skipOffstage: false))
          .toList();
      for (final item in disabledItems) {
        expect(item.accountType, isNull);
        expect(item.accountIcon, isNull);
      }
      expect(tester.takeException(), isNull);
      await settle(tester);
    });
  });

  group('日历 CalendarTransactions 透传账户图标', () {
    testWidgets('日历流水携带账户 type/icon，转账不携带', (tester) async {
      final toAccount = await repo.createAccount(
          ledgerId: 1, name: '招商银行', type: 'bank_card', icon: 'brand:cmb');
      await repo.addTransaction(
        ledgerId: 1,
        type: 'transfer',
        amount: 66,
        accountId: accountId,
        toAccountId: toAccount,
        happenedAt: day.add(const Duration(hours: 2)),
        note: '日历转账',
      );
      await tester.pumpWidget(host(CalendarTransactions(
          ledgerId: 1, date: day, onAdd: () {})));
      await waitFor(tester,
          find.byType(TransactionListItem, skipOffstage: false));

      final items = tester
          .widgetList<TransactionListItem>(
              find.byType(TransactionListItem, skipOffstage: false))
          .toList();
      expect(items.length, 3);
      final expense = items.where((item) => !item.isTransfer).toList();
      expect(expense.length, 2);
      for (final item in expense) {
        expect(item.accountType, 'credit_card');
        expect(item.accountIcon, 'brand:huabei');
      }
      final transfer = items.singleWhere((item) => item.isTransfer);
      expect(transfer.accountType, isNull);
      expect(transfer.accountIcon, isNull);

      final logos = tester
          .widgetList<PaymentRouteLogos>(
              find.byType(PaymentRouteLogos, skipOffstage: false))
          .toList();
      expect(logos.length, 2);
      for (final logo in logos) {
        expect(logo.accountType, 'credit_card');
        expect(logo.accountIcon, 'brand:huabei');
      }
      expect(tester.takeException(), isNull);
      await settle(tester);
    });
  });

  group('账户图标选择器', () {
    testWidgets('显示信用付分组标题与 6 个新选项', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: beeTheme(),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showAccountIconPicker(context, type: 'credit_card'),
              child: const Text('打开'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('银行 / 支付 / 电商 / 信用付'), findsOneWidget);
      for (final label in ['花呗', '京东白条', '微信分付', '美团月付', '抖音月付', '借呗']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(tester.takeException(), isNull);
    });
  });
}
