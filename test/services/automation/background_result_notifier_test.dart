import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:beecount/services/automation/background_result_notifier.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.svjiu.beecount/bg_share');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('showResult 把已本地化的标题与原因传给原生并返回成功', () async {
    MethodCall? captured;
    messenger.setMockMethodCallHandler(channel, (call) async {
      captured = call;
      return true;
    });

    final ok = await BackgroundResultNotifier.show(
      title: '❌ 识别失败',
      body: '识别失败：AI 请求超时（45s）',
    );

    expect(ok, isTrue);
    expect(captured?.method, 'showResult');
    expect(captured?.arguments, {
      'title': '❌ 识别失败',
      'body': '识别失败：AI 请求超时（45s）',
    });
  });

  test('原生返回 false 或通道异常 → false，调用方回落', () async {
    messenger.setMockMethodCallHandler(channel, (call) async => false);
    expect(
      await BackgroundResultNotifier.show(title: 't', body: 'b'),
      isFalse,
    );

    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'BG_SHARE_ERROR'),
    );
    expect(
      await BackgroundResultNotifier.show(title: 't', body: 'b'),
      isFalse,
    );
  });
}
