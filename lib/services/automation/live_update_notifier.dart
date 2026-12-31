import 'dart:io';

import 'package:flutter/services.dart';

/// v0.9.6：Android 16 Live Updates（标准实时通知）桥接。
///
/// 主引擎使用 `com.svjiu.beecount/live_update`，后台无头引擎在
/// `backgroundMain()` 里切到 `com.svjiu.beecount/bg_share`。
/// 原生返回 false（API < 36、用户关掉实时更新、结构不满足等）时，
/// 调用方回落到原有 flutter_local_notifications 通知，不影响记账。
class LiveUpdateNotifier {
  static const MethodChannel _mainChannel =
      MethodChannel('com.svjiu.beecount/live_update');
  static const MethodChannel _bgChannel =
      MethodChannel('com.svjiu.beecount/bg_share');

  static MethodChannel _channel = _mainChannel;

  static void useBackgroundChannel() {
    _channel = _bgChannel;
  }

  /// [stage]：`recognizing`（正在识别）或 `success`（识别成功）。
  /// 原生侧根据 stage 选择标题和状态条短文本，body 由 Dart 传入。
  static Future<bool> show({
    required String stage,
    required String body,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      final shown = await _channel.invokeMethod<bool>('liveUpdate', {
        'stage': stage,
        'body': body,
      });
      return shown == true;
    } catch (_) {
      return false;
    }
  }

  /// 结果失败或不需要继续显示时清理主引擎的 Live Update 通知。
  /// 后台链路由 ShareProcessService 自己管理 FGS 通知生命周期，原生侧是 no-op。
  static Future<void> cancel() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('cancelLiveUpdate');
    } catch (_) {}
  }
}