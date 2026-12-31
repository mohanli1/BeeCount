/// v0.9.3：后台分享链路专用的同步可见 trace 钩子。
///
/// 为什么需要它：
/// - 无头后台引擎卡在 AI 请求时，`logger` 的 2 秒节流/内存日志可能来不及落盘，
///   而 `bg_share.log` 需要立刻看到每个阶段；
/// - Provider（`flutter_ai_kit_zhipu`）是独立 package，不应直接依赖 App 的
///   `background_main.dart`；在 App 层（`AIProviderFactory`）注入回调，把
///   `BgShareTrace.trace` 同时写到 App logger 与 `bg_share.log`。
///
/// 主 App 前台路径没有绑定 sink，`trace()` 是空操作，不产生任何日志/开销。
class BgShareTrace {
  BgShareTrace._();

  static void Function(String stage, String message)? _sink;

  static bool get isActive => _sink != null;

  /// 由 `background_main.dart` 绑定到原生 `bg_share.log` 写入器。
  static void bind(void Function(String stage, String message) sink) {
    _sink = sink;
  }

  static void unbind() {
    _sink = null;
  }

  static void trace(String stage, String message) {
    try {
      _sink?.call(stage, message);
    } catch (_) {}
  }
}
