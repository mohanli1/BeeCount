import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'providers.dart';
import 'providers/cloud_mode_providers.dart';
import 'services/automation/auto_billing_service.dart';
import 'services/automation/live_update_notifier.dart';
import 'services/system/bg_share_trace.dart';
import 'services/system/logger_service.dart';

/// v0.9.1/v0.9.2 图片后台识别无头入口。
///
/// v0.9.2：由 `ShareProcessService` 用**默认入口 main + 参数
/// `--background-share`** 启动（见 lib/main.dart），不再依赖自定义
/// DartEntrypoint。V0.9.1 的根因：误用 `DartEntrypoint(libraryUri, functionName)`
/// 2 参构造——它实际是 `(pathToBundle, functionName)`，library 为 null，
/// 引擎在默认 main 库中找不到 backgroundMain，导致入口完全没执行、原生只停在
/// “正在识别截图…”。默认 main 入口始终存在，且用通道标志兜底。
///
/// 初始化只做后台记账必需的最小集；每一步通过 bg_share 通道写原生
/// `filesDir/bg_share.log`（同步落盘 + Logcat BgShare），同时尽量写
/// LoggerService（应用内导出日志）。
const MethodChannel _bgShareChannel =
    MethodChannel('com.svjiu.beecount/bg_share');

/// 同步写原生日志文件（filesDir/bg_share.log + Logcat），并镜像到应用日志。
Future<void> _bgLog(String stage, String message) async {
  try {
    await _bgShareChannel.invokeMethod('log', {
      'stage': stage,
      'message': message,
    });
  } catch (_) {}
  try {
    logger.info('BgShare', '$stage: $message');
  } catch (_) {}
}

@pragma('vm:entry-point')
Future<void> backgroundMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  // v0.9.6：后台无头引擎走 ShareProcessService 的 bg_share 通道发 Live Update
  LiveUpdateNotifier.useBackgroundChannel();
  // v0.9.3：Provider / AiBookkeeper / AIProviderFactory 的 trace 统一汇入
  // 原生 bg_share.log（_bgLog 同时写 App logger）。
  BgShareTrace.bind((stage, message) {
    unawaited(_bgLog(stage, message));
  });
  await _bgLog('dart.entry', 'backgroundMain entered; binding initialized');
  final container = ProviderContainer();

  // 先注册 process handler：原生收到 ready 后才会派发，不会提前调用。
  _bgShareChannel.setMethodCallHandler((call) async {
    if (call.method != 'process') return null;
    final args = call.arguments;
    final path = args is Map ? args['path']?.toString() : null;
    final sourcePackage =
        args is Map ? args['sourcePackage']?.toString() : null;
    await _bgLog('process.received',
        'path=$path sourcePackage=${sourcePackage ?? '-'}');
    if (path == null || path.isEmpty) {
      await _markResultHandled();
      return false;
    }
    if (await _isDuplicateBackgroundShare(path)) {
      await _bgLog('process.deduped', 'same screenshot within 15s; skip path=$path');
      // 重复投递不弹失败横幅；告知原生本次已“处理”。
      await _markResultHandled();
      return false;
    }
    AutoBillingService? service;
    final pendingLogs = <Future<void>>[];
    try {
      service = AutoBillingService(container, trace: (stage, message) {
        // trace 是同步回调；异步写日志，不阻塞 AutoBilling 主流程。
        // 返回前会等待这些日志写完，避免引擎销毁时丢掉 ai.start/ai.done 等。
        pendingLogs.add(_bgLog(stage, message));
      }, useNativeResultNotifications: true);
      await _bgLog('process.start', 'AutoBillingService created; calling processScreenshot');
      final id = await service.processScreenshot(
        path,
        showNotification: true,
        maxImageBytes: 2 * 1024 * 1024,
        sourcePackage: sourcePackage,
      );
      try {
        await Future.wait(pendingLogs).timeout(const Duration(seconds: 2));
      } catch (_) {}
      // v0.9.4：后台无头引擎与主界面各有独立 Drift 连接，写库不会触发主界面
      // 的 Drift 流。成功入库后立刻通知原生总线，让主引擎刷新首页数据。
      if (id != null) {
        try {
          await _bgShareChannel.invokeMethod('dataChanged');
        } catch (_) {}
      }
      final resultNotified = service.lastResultNotificationShown;
      await _bgLog(
        'process.done',
        'txId=$id resultNotificationShown=$resultNotified',
      );
      if (resultNotified) {
        // Dart 结果通知已成功发出；告知原生不要再发兜底失败横幅。
        await _markResultHandled();
        return id != null;
      }
      // v0.9.3：Dart 结果通知插件不可用/发送失败时，不调用 resultHandled，
      // 由原生服务发可见的兜底失败通知（并取消所有“正在识别”进度）。
      await _bgLog(
        'error.resultNotification',
        'Dart result notification not shown; leaving fallback to native service',
      );
      return false;
    } catch (e, st) {
      await _bgLog('error.process', '${e.runtimeType}: $e\n$st');
      return false;
    } finally {
      try {
        service?.dispose();
      } catch (_) {}
    }
  });

  await _initializeBackgroundContainer(container);
  await _probeNetwork();
  await _bgLog('ready.invoke', 'initialization done; invoking native ready');
  try {
    await _bgShareChannel
        .invokeMethod('ready')
        .timeout(const Duration(seconds: 5));
    await _bgLog('ready.sent', 'ready returned');
  } catch (e) {
    await _bgLog('error.ready', 'invoke ready failed: $e');
  }
}

/// v0.9.3：后台入口的轻量 HTTPS 探针（10s 超时）。
///
/// 仅用于区分「后台进程没网/DNS 挂起」与「上传/模型响应慢」；探测失败不阻断
/// 后续 AI 尝试（AI 自己会给出明确错误），结果写 bg_share.log。
Future<void> _probeNetwork() async {
  final sw = Stopwatch()..start();
  await _bgLog('net.probe.start', 'url=https://open.bigmodel.cn timeout=10s');
  HttpClient? client;
  try {
    client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..idleTimeout = const Duration(seconds: 5);
    // 整个探针（DNS+连接+TLS+响应头+读完）总计最多 10s。
    final status = await _probeOnce(client).timeout(const Duration(seconds: 10));
    await _bgLog('net.probe.done',
        'status=$status elapsed=${sw.elapsedMilliseconds}ms');
  } catch (e) {
    await _bgLog('net.probe.error',
        '${e.runtimeType}: $e elapsed=${sw.elapsedMilliseconds}ms');
  } finally {
    try {
      client?.close(force: true);
    } catch (_) {}
  }
}

Future<int> _probeOnce(HttpClient client) async {
  final request = await client.getUrl(Uri.parse('https://open.bigmodel.cn'));
  final response = await request.close();
  await response.drain<void>();
  return response.statusCode;
}

Future<void> _markResultHandled() async {
  try {
    await _bgShareChannel.invokeMethod('resultHandled');
  } catch (_) {}
}

/// 只做后台记账必需的最小初始化；任何一步失败都不抛出，带超时避免永久卡住。
Future<void> _initializeBackgroundContainer(ProviderContainer container) async {
  await _bgLog('init.start', 'begin background container init');
  SharedPreferences? prefs;
  try {
    prefs = await SharedPreferences.getInstance()
        .timeout(const Duration(seconds: 5));
    await _bgLog('init.prefs', 'SharedPreferences ready');
  } catch (e) {
    await _bgLog('error.prefs', 'SharedPreferences failed: $e');
  }

  // 1) 应用模式：与 main.dart 的 _initializeAppMode 一致。
  try {
    final modeStr = prefs?.getString('app_mode');
    final mode =
        modeStr != null ? AppMode.fromString(modeStr) : AppMode.local;
    await container
        .read(appModeProvider.notifier)
        .switchMode(mode)
        .timeout(const Duration(seconds: 5));
    await _bgLog('init.appMode', 'mode=${mode.name}');
  } catch (e) {
    await _bgLog('error.appMode', 'appMode init failed: $e');
  }

  // 2) 当前账本 + 打开/迁移 Drift 数据库。
  int? ledgerId = prefs?.getInt('current_ledger_id');
  try {
    await _bgLog('init.repo', 'opening repository/DB');
    final repo = container.read(repositoryProvider);
    final ledgers =
        await repo.getAllLedgers().timeout(const Duration(seconds: 15));
    await _bgLog(
        'init.ledgers', 'count=${ledgers.length} savedLedgerId=$ledgerId');
    if (ledgerId == null ||
        ledgerId <= 0 ||
        ledgers.every((ledger) => ledger.id != ledgerId)) {
      if (ledgers.isNotEmpty) ledgerId = ledgers.first.id;
    }
  } catch (e) {
    await _bgLog('error.repo', 'open DB/get ledgers failed: $e');
  }
  if (ledgerId != null && ledgerId > 0) {
    container.read(currentLedgerIdProvider.notifier).state = ledgerId;
    await _bgLog('init.ledgerSet', 'currentLedgerId=$ledgerId');
  } else {
    await _bgLog('error.ledger', 'no usable ledger id');
  }

  // 3) 智能记账开关（自动附件 / 自动标签）从 SharedPreferences 载入。
  try {
    await _bgLog('init.smartBilling', 'loading attachment/tag switches');
    await container
        .read(smartBillingAutoAttachmentInitProvider.future)
        .timeout(const Duration(seconds: 5));
    await container
        .read(smartBillingAutoTagsInitProvider.future)
        .timeout(const Duration(seconds: 5));
    await _bgLog('init.smartBillingDone', 'switches loaded');
  } catch (e) {
    await _bgLog('error.smartBilling', 'load switches failed: $e');
  }
  await _bgLog('init.done', 'background container init finished');
}

/// 仅针对后台分享链路的内容级防重：内容完全相同且距上次处理 < 15 秒则跳过。
///
/// SilentShareActivity 每次都会生成新的 `shot_<ts>.jpg` 文件名，原有
/// AutoBillingService 按路径防重无法拦截“同一张截图、不同临时文件”的连续投递。
/// 不同截图（即使金额相同）内容 hash 不同，不会被误伤；窗口过后同一张图仍可再处理。
const _bgShareDedupeWindowMs = 15000;
const _bgShareLastHashKey = 'bg_share_last_image_hash';
const _bgShareLastHashAtKey = 'bg_share_last_image_hash_at';

Future<bool> _isDuplicateBackgroundShare(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return false;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) return false;
    final hash = sha256.convert(bytes).toString();
    final prefs = await SharedPreferences.getInstance()
        .timeout(const Duration(seconds: 3));
    final lastHash = prefs.getString(_bgShareLastHashKey);
    final lastAt = prefs.getInt(_bgShareLastHashAtKey) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final duplicate = lastHash == hash && now - lastAt < _bgShareDedupeWindowMs;
    await prefs.setString(_bgShareLastHashKey, hash);
    await prefs.setInt(_bgShareLastHashAtKey, now);
    return duplicate;
  } catch (_) {
    return false;
  }
}
