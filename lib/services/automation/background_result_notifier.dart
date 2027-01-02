import 'package:flutter/services.dart';

/// v0.9.46：后台无头引擎的结果/失败通知桥接。
///
/// 后台识别失败时，Dart 侧把已本地化的标题与具体原因（body）交给
/// `ShareProcessService`，由原生 NotificationManager 直接 post 高优先级结果
/// 通知。这样失败通知不再依赖 flutter_local_notifications 插件与 Flutter
/// 引擎的存活时间：进程被系统冻结解冻后，即使看门狗随后清理引擎，结果通知
/// 也已经由原生发出。
class BackgroundResultNotifier {
  BackgroundResultNotifier._();

  static const MethodChannel _channel =
      MethodChannel('com.svjiu.beecount/bg_share');

  /// 返回原生是否已成功发出通知。通道不可用时返回 false，调用方回落到
  /// 原有通知路径。仅由后台无头引擎调用（Android）。
  static Future<bool> show({
    required String title,
    required String body,
  }) async {
    try {
      final shown = await _channel.invokeMethod<bool>('showResult', {
        'title': title,
        'body': body,
      });
      return shown == true;
    } catch (_) {
      return false;
    }
  }
}
