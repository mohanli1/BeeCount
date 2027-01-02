import 'dart:async';
import 'dart:io';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../ai/core/prompt_builder.dart';
import '../../data/payment_channels.dart';
import '../../ai/providers/ai_provider_config.dart';
import '../../utils/app_localizations_resolver.dart';
import '../../utils/payment_channel_label.dart';
import '../../ai/providers/ai_provider_manager.dart';
import '../../l10n/app_localizations.dart';
import '../../providers.dart';
import '../../providers/ai_chat_providers.dart';
import '../ai/bookkeeping_result.dart';
import '../attachment_service.dart';
import '../billing/post_processor.dart';
import '../data/tag_seed_service.dart';
import '../system/logger_service.dart';
import 'auto_billing_config.dart';
import 'background_result_notifier.dart';
import 'live_update_notifier.dart';

/// 自动记账服务 - 通用核心逻辑
/// Android和iOS共用的OCR识别和自动记账逻辑
class AutoBillingService {
  static const _ledgerIdKey = 'current_ledger_id';
  static const _processedScreenshotsKey = 'processed_screenshots';

  final ProviderContainer _container;
  final FlutterLocalNotificationsPlugin _notificationsPlugin =
      FlutterLocalNotificationsPlugin();

  // 防重复处理
  final Set<String> _processedPaths = {};
  late final Future<void> _processedLoaded;
  late final Future<void> _notificationsReady;
  String? _lastProcessedPath;
  int _lastProcessedTime = 0;

  /// 可选诊断回调（v0.9.2 后台分享用；把 AI 开始/结束、落库结果等写进
  /// bg_share.log）。默认 null，不影响任何原有调用方。
  final void Function(String stage, String message)? trace;

  /// v0.9.46：后台无头引擎传 true —— 失败类结果通知改由原生侧直接发，
  /// 把本地化后的标题/原因经 bg_share 通道交给 ShareProcessService。
  /// 主引擎（前台/快捷指令）保持 false，沿用插件通知。
  final bool useNativeResultNotifications;

  /// v0.9.3：最近一次结果通知（result=true）是否真正展示成功。
  /// 后台入口据此决定是否让原生兜底失败通知，避免 Dart 通知插件不可用时静默。
  bool _lastResultNotificationShown = false;
  bool get lastResultNotificationShown => _lastResultNotificationShown;

  /// v0.9.46：本次 `_showNotification` 是否已由原生 showResult 发出，
  /// `_showFinalNotification` 据此跳过插件侧的进度清理（原生已清理）。
  bool _lastResultHandledByNative = false;

  AutoBillingService(
    this._container, {
    this.trace,
    this.useNativeResultNotifications = false,
  }) {
    _processedLoaded = _loadProcessedScreenshots();
    _notificationsReady = _initNotifications();
  }

  void _trace(String stage, String message) {
    try {
      trace?.call(stage, message);
    } catch (_) {}
  }

  /// 解析当前账本 ID(Provider → SharedPreferences → 数据库默认)。
  Future<int?> _resolveLedgerId() async {
    try {
      final id = _container.read(currentLedgerIdProvider);
      return id;
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    final fromPrefs = prefs.getInt(_ledgerIdKey);
    if (fromPrefs != null) return fromPrefs;
    final repo = _container.read(repositoryProvider);
    final ledgers = await repo.getAllLedgers();
    if (ledgers.isEmpty) return null;
    final fallback = ledgers.first.id;
    await prefs.setInt(_ledgerIdKey, fallback);
    return fallback;
  }

  /// 初始化通知
  Future<void> _initNotifications() async {
    const androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosSettings = DarwinInitializationSettings();

    const initSettings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    // 同 _showNotification:通知子系统任何异常都不允许影响记账主流程
    try {
      await _notificationsPlugin.initialize(initSettings);
    } catch (e) {
      logger.warning('AutoBilling', '通知初始化失败(仅影响进度通知,不影响记账): $e');
    }
  }

  /// 加载已处理的截图列表
  Future<void> _loadProcessedScreenshots() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_processedScreenshotsKey) ?? [];
    _processedPaths.addAll(list);

    // 只保留最近N个，避免内存占用过大
    if (_processedPaths.length > AutoBillingConfig.maxProcessedCache) {
      final toRemove =
          _processedPaths.length - AutoBillingConfig.maxProcessedCache;
      _processedPaths.removeAll(_processedPaths.take(toRemove));
      await _saveProcessedScreenshots();
      logger.debug('AutoBilling', '清理已处理缓存',
          '移除=$toRemove, 保留=${AutoBillingConfig.maxProcessedCache}');
    }
  }

  /// 保存已处理的截图列表
  Future<void> _saveProcessedScreenshots() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        _processedScreenshotsKey, _processedPaths.toList());
  }

  /// 标记截图已处理
  Future<void> _markAsProcessed(String path) async {
    _processedPaths.add(path);
    await _saveProcessedScreenshots();
  }

  /// 检查截图是否已处理
  bool _isProcessed(String path) {
    return _processedPaths.contains(path);
  }

  /// 核心：处理截图并自动记账
  /// [imagePath] 截图文件路径
  /// [recognitionImagePath] 可选的识别副本路径，附件仍保存 [imagePath]。
  /// [showNotification] 是否显示通知（默认true）
  /// 返回：交易记录ID，失败返回null
  Future<int?> processScreenshot(
    String imagePath, {
    String? recognitionImagePath,
    bool showNotification = true,
    int? maxImageBytes,
    String? sourcePackage,
  }) async {
    final totalStartTime = DateTime.now().millisecondsSinceEpoch;
    _lastResultNotificationShown = false;
    final sourceChannel = PaymentChannels.channelFromSourcePackage(sourcePackage);
    print('📸 [AutoBilling] 开始处理截图: $imagePath '
        '(sourcePackage=${sourcePackage ?? '-'} → channel=${sourceChannel ?? '-'})');
    logger.info('AutoBilling', '开始处理截图',
        '$imagePath | sourcePackage=${sourcePackage ?? '-'} | channel=${sourceChannel ?? '-'}');
    _trace('screenshot.start',
        'path=$imagePath sourcePackage=${sourcePackage ?? '-'} channel=${sourceChannel ?? '-'}');

    // 确保已处理缓存已从 SharedPreferences 载入（后台每次新建实例时尤其重要），
    // 再检查防重；加载失败不阻断记账。
    try {
      await _processedLoaded;
    } catch (_) {}

    // 防重复处理: 已处理过的跳过
    if (_isProcessed(imagePath)) {
      print('⚠️ [AutoBilling] 截图已处理过，跳过');
      logger.warning('AutoBilling', '截图已处理过，跳过', imagePath);
      return null;
    }

    // 防重复处理: 配置时间窗口内相同路径只处理一次
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_lastProcessedPath == imagePath &&
        (now - _lastProcessedTime) < AutoBillingConfig.duplicateCheckWindow) {
      final timeDiff = now - _lastProcessedTime;
      print('⚠️ [AutoBilling] 重复截图，跳过处理 (${timeDiff}ms前已处理)');
      logger.warning('AutoBilling', '重复截图，跳过处理', '${timeDiff}ms前已处理');
      return null;
    }

    _lastProcessedPath = imagePath;
    _lastProcessedTime = now;

    const notificationId = 1001;
    // 最终结果(成功/失败)用独立 ID,避免 iOS 把它当成对 1001 的静默更新
    const resultNotificationId = 1101;

    try {
      // 检查文件是否存在
      final file = File(imagePath);

      // 如果文件不存在,可能需要短暂等待
      // (无障碍服务直接截图时文件已就绪,ContentObserver 可能需要等待)
      if (!await file.exists()) {
        logger.info('AutoBilling', '文件尚未就绪，开始等待',
            '路径=$imagePath, 超时=${AutoBillingConfig.fileWaitTimeout}ms');

        if (showNotification) {
          final l10n =
              resolveAppLocalizations(null);
          await _showNotification(
            id: notificationId,
            title: l10n.autoBillingNotifyDetectedTitle,
            body: l10n.autoBillingNotifyWaitingFileBody,
          );
        }

        final waitStartTime = DateTime.now().millisecondsSinceEpoch;
        var waitTime = 0;
        final maxWait = AutoBillingConfig.fileWaitTimeout;

        while (waitTime < maxWait) {
          if (await file.exists() && await file.length() > 0) {
            print('✅ 文件已就绪，等待时间=${waitTime}ms');
            logger.info('AutoBilling', '文件就绪', '等待时间=${waitTime}ms');
            break;
          }
          await Future.delayed(Duration(milliseconds: AutoBillingConfig.fileCheckInterval));
          waitTime = DateTime.now().millisecondsSinceEpoch - waitStartTime;
        }

        if (!await file.exists() || await file.length() == 0) {
          logger.error('AutoBilling', '截图文件等待超时',
              '路径=$imagePath, 等待时间=${waitTime}ms, 文件存在=${await file.exists()}');
          if (showNotification) {
            final l10n =
                resolveAppLocalizations(null);
            await _showFinalNotification(
              progressId: notificationId,
              finalId: resultNotificationId,
              title: l10n.autoBillingNotifyFileUnavailableTitle,
              body: l10n.autoBillingNotifyFileUnavailableBody,
            );
          }
          return null;
        }
      } else {
        print('✅ 文件已就绪,无需等待');
        logger.debug('AutoBilling', '文件已就绪，无需等待');
      }

      // v0.9.3：后台路径的图片大小硬校验（Dart 侧二次防线；原生已压缩到
      // 长边 ≤1600/JPEG80，通常远小于 2MB）。超过上限时明确失败并写清原因。
      if (maxImageBytes != null) {
        final imageBytes = await file.length();
        _trace('image.size',
            'image.bytes=$imageBytes maxBytes=$maxImageBytes path=$imagePath');
        if (imageBytes > maxImageBytes) {
          final mb = (imageBytes / 1024 / 1024).toStringAsFixed(2);
          final limitMb = (maxImageBytes / 1024 / 1024).toStringAsFixed(0);
          throw Exception('上传图片过大（$mb MB，超过 ${limitMb}MB 限制）');
        }
      }

      // 兜底:AI vision 未配置 → 系统通知告警,引导用户去设置(后台路径无 UI
      // context,只能 push 系统通知。点击跳转由 deep link 处理,这里先不带
      // payload)
      if (!await AIProviderManager.isCapabilityConfigured(
          AICapabilityType.vision)) {
        logger.warning('AutoBilling', 'AI vision 未配置,跳过自动记账');
        if (showNotification) {
          final l10n = resolveAppLocalizations(null);
          await _showFinalNotification(
            progressId: notificationId,
            finalId: resultNotificationId,
            title: l10n.aiNotConfiguredNotificationTitle,
            body: l10n.aiNotConfiguredNotificationBody,
          );
        }
        return null;
      }

      // 更新通知：开始识别
      if (showNotification) {
        final l10n =
            resolveAppLocalizations(null);
        await _showNotification(
          id: notificationId,
          title: l10n.autoBillingNotifyRecognizingScreenshotTitle,
          body: l10n.autoBillingNotifyVisionAnalyzingBody,
        );
      }

      // AI 视觉识别 + 多笔保存(全部委托 AiBookkeeper)
      final ledgerId = await _resolveLedgerId();
      if (ledgerId == null) {
        logger.error('AutoBilling', '无可用账本');
        if (showNotification) {
          final l10n =
              resolveAppLocalizations(null);
          await _showFinalNotification(
            progressId: notificationId,
            finalId: resultNotificationId,
            title: l10n.autoBillingNotifyNoLedgerTitle,
            body: l10n.autoBillingNotifyNoLedgerBody,
          );
        }
        await _markAsProcessed(imagePath);
        return null;
      }

      final aiStartTime = DateTime.now().millisecondsSinceEpoch;
      logger.info('AutoBilling', '开始 AI 视觉识别 + 落库');
      _trace('ai.start', 'ledgerId=$ledgerId image=${file.path}');

      final autoAddAttachment =
          _container.read(smartBillingAutoAttachmentProvider);
      final result = await _container.read(aiBookkeeperProvider).fromImage(
        image: recognitionImagePath == null ? file : File(recognitionImagePath),
        ledgerId: ledgerId,
        billGuard: PromptBuilder.billGuardForImage,
        sourcePackage: sourcePackage,
        billingTypes: const [
          TagSeedService.billingTypeImage,
          TagSeedService.billingTypeAi,
        ],
        l10n: resolveAppLocalizations(null),
        // 多笔截图(罕见,但 AI 可能识别出一张账单页里的多笔)时,每笔都挂
        // 同一张原图,与相册路径行为对齐。
        //
        // 走 urgent 模式:跳过 FlutterImageCompress(platform channel,后台冻
        // 结时会卡)和 _getImageInfo,用 sync File.copy 几十 ms 内完成。
        // 这样 attachment 在 perform() return 前就写完,不依赖用户开 app。
        onSaved: autoAddAttachment
            ? (txId, _) async {
                try {
                  final attachmentService =
                      _container.read(attachmentServiceProvider);
                  await attachmentService.saveAttachment(
                    transactionId: txId,
                    sourceFile: file,
                    index: 0,
                    urgent: true,
                  );
                  _container
                      .read(attachmentListRefreshProvider.notifier)
                      .state++;
                } catch (e, st) {
                  logger.error('AutoBilling', '保存截图附件失败', e, st);
                }
              }
            : null,
      );

      final aiElapsed = DateTime.now().millisecondsSinceEpoch - aiStartTime;
      logger.info('AutoBilling', 'AI 识别 + 落库完成',
          '耗时=${aiElapsed}ms, 成功=${result.savedCount} 笔, 失败=${result.failedCount}');
      _trace('ai.done',
          'elapsed=${aiElapsed}ms success=${result.success} saved=${result.savedCount} failed=${result.failedCount}');

      // 不管成败,这张截图都不再处理
      await _markAsProcessed(imagePath);

      if (!result.success) {
        if (showNotification) {
          final l10n =
              resolveAppLocalizations(null);
          // failedCount>0:提取到账单但入库失败(真·错误);否则=AI 判定不是账单
          final isNoBill = result.failedCount == 0;
          await _showFinalNotification(
            progressId: notificationId,
            finalId: resultNotificationId,
            title: isNoBill
                ? l10n.autoBillingNotifyNoBillTitle
                : l10n.autoBillingNotifyRecognizeFailedTitle,
            body: isNoBill
                ? l10n.autoBillingNotifyNoBillBody
                : l10n.autoBillingNotifyRecognizeFailedBody,
          );
        }
        return null;
      }

      _container.read(statsRefreshProvider.notifier).state++;
      await PostProcessor.runC(_container, ledgerId: ledgerId, tags: true);

      if (showNotification) {
        final l10n =
            resolveAppLocalizations(null);
        await _showFinalNotification(
          progressId: notificationId,
          finalId: resultNotificationId,
          title: _successTitle(result, l10n),
          body: _successBody(result, l10n),
          liveSuccess: true,
        );
      }
      logger.info('AutoBilling', '自动记账成功',
          'ids=${result.transactionIds}, 总金额=${result.totalAbsAmount}');
      _trace('bookkeeping.result',
          'ids=${result.transactionIds} total=${result.totalAbsAmount} first=${result.firstTransactionId}');
      return result.firstTransactionId;
    } catch (e, stackTrace) {
      print('❌ 处理截图失败: $e');
      logger.error('AutoBilling', '处理截图失败', {
        'path': imagePath,
        'error': e.toString(),
        'stage': '未知阶段',
      }, stackTrace);
      _trace('error.processScreenshot', '${e.runtimeType}: $e');
      if (showNotification) {
        try {
          final l10n =
              resolveAppLocalizations(null);
          // v0.9.3：失败通知写明具体原因（如 AI 请求超时（45s）、上传图片
          // 过大、网络不可用等），不再只给通用“识别失败”。
          final reason = _friendlyError(e);
          await _showFinalNotification(
            progressId: notificationId,
            finalId: resultNotificationId,
            title: l10n.autoBillingNotifyRecognizeFailedTitle,
            body: l10n.autoBillingNotifyProcessFailedBody(reason),
          );
        } catch (_) {}
      }
      return null;
    } finally {
      final totalElapsed =
          DateTime.now().millisecondsSinceEpoch - totalStartTime;
      print('⏱️ [性能] 整个流程完成, 总耗时=${totalElapsed}ms');
    }
  }

  /// 核心：直接处理文本并自动记账(快捷指令推荐方式)
  /// [text] 快捷指令传递的识别文本
  /// [showNotification] 是否显示通知（默认true）
  /// 返回：交易记录ID，失败返回null
  Future<int?> processText(
    String text, {
    bool showNotification = true,
  }) async {
    final totalStartTime = DateTime.now().millisecondsSinceEpoch;
    print('📝 [AutoBilling] 开始处理文本: $text');

    try {
      const notificationId = 1002;
      const resultNotificationId = 1102;
      final l10n = resolveAppLocalizations(null);

      // 兜底:AI text 未配置 → 系统通知,引导用户去配置
      if (!await AIProviderManager.isCapabilityConfigured(
          AICapabilityType.text)) {
        logger.warning('AutoBilling', 'AI text 未配置,跳过文本记账');
        if (showNotification) {
          await _showFinalNotification(
            progressId: notificationId,
            finalId: resultNotificationId,
            title: l10n.aiNotConfiguredNotificationTitle,
            body: l10n.aiNotConfiguredNotificationBody,
          );
        }
        return null;
      }

      // 显示"正在识别"通知（低优先级进度渠道，安静不弹横幅）
      if (showNotification) {
        await _showNotification(
          id: notificationId,
          title: l10n.autoBillingNotifyRecognizingTextTitle,
          body: l10n.autoBillingNotifyTextAnalyzingBody,
        );
      }

      // AI 文本提取 + 多笔保存(全部委托 AiBookkeeper)
      final ledgerId = await _resolveLedgerId();
      if (ledgerId == null) {
        if (showNotification) {
          await _showFinalNotification(
            progressId: notificationId,
            finalId: resultNotificationId,
            title: l10n.autoBillingNotifyNoLedgerTitle,
            body: l10n.autoBillingNotifyNoLedgerBody,
          );
        }
        return null;
      }

      final result = await _container.read(aiBookkeeperProvider).fromText(
        text: text,
        ledgerId: ledgerId,
        billingTypes: const [
          TagSeedService.billingTypeImage, // 通知文本场景沿用 image 标签习惯
          TagSeedService.billingTypeAi,
        ],
        l10n: l10n,
      );

      if (!result.success) {
        if (showNotification) {
          await _showFinalNotification(
            progressId: notificationId,
            finalId: resultNotificationId,
            title: l10n.autoBillingNotifyRecognizeFailedTitle,
            body: l10n.autoBillingNotifyNoAmountBody,
          );
        }
        return null;
      }

      _container.read(statsRefreshProvider.notifier).state++;
      await PostProcessor.runC(_container, ledgerId: ledgerId, tags: true);

      if (showNotification) {
        await _showFinalNotification(
          progressId: notificationId,
          finalId: resultNotificationId,
          title: _successTitle(result, l10n),
          body: _successBody(result, l10n),
          liveSuccess: true,
        );
      }
      return result.firstTransactionId;
    } catch (e) {
      logger.error('AutoBilling', '文本处理失败', e);
      if (showNotification) {
        final l10n =
            resolveAppLocalizations(null);
        await _showFinalNotification(
          progressId: 1002,
          finalId: 1102,
          title: l10n.autoBillingNotifyProcessFailedTitle,
          body: l10n.autoBillingNotifyProcessFailedBody(e.toString()),
        );
      }
      return null;
    } finally {
      final totalElapsed =
          DateTime.now().millisecondsSinceEpoch - totalStartTime;
      logger.debug('AutoBilling', '文本处理完成', '总耗时=${totalElapsed}ms');
    }
  }

  /// 通知标题统一格式
  String _successTitle(BookkeepingResult result, AppLocalizations l10n) {
    if (result.isMulti) {
      return l10n.autoBillingNotifySuccessMultiTitle(result.savedCount);
    }
    return l10n.autoBillingNotifySuccessSingleTitle(
        result.totalAbsAmount.toStringAsFixed(2));
  }

  /// 通知正文统一格式（v0.9.3：成功结果包含分类与备注，满足“金额+分类”）
  String _successBody(BookkeepingResult result, AppLocalizations l10n) {
    if (result.isMulti) {
      return l10n.autoBillingNotifySuccessMultiBody(
          result.totalAbsAmount.toStringAsFixed(2));
    }
    final category = result.firstBill?.category;
    final note = result.firstBill?.note;
    final String base;
    if (category != null && category.isNotEmpty) {
      base = (note != null && note.isNotEmpty)
          ? l10n.autoBillingNotifySuccessSingleBodyCategoryNote(category, note)
          : l10n.autoBillingNotifySuccessSingleBodyCategory(category);
    } else {
      base = (note != null && note.isNotEmpty)
          ? l10n.autoBillingNotifySuccessSingleBodyNote(note)
          : l10n.autoBillingNotifySuccessSingleBodyDefault;
    }
    // v46 支付链路：成功通知带上链路文案（如 微信支付 → 招商银行信用卡(1234)）；
    // v46.1 账户未落库时显示 微信支付 → 账户未识别。
    final route = paymentChannelRouteText(l10n,
        channel: result.firstBill?.paymentChannel,
        accountName: result.firstBill?.account,
        accountFallback: l10n.paymentChannelAccountUnrecognized);
    return route.isEmpty ? base : '$base · $route';
  }

  /// 把异常转成适合通知展示的简短原因。
  String _friendlyError(Object e) {
    var text = e.toString();
    if (text.startsWith('Exception: ')) {
      text = text.substring('Exception: '.length);
    }
    if (text.length > 160) {
      text = '${text.substring(0, 160)}…';
    }
    return text;
  }

  /// 显示通知。
  ///
  /// [result] = false（默认）：进度类（“正在识别截图…/正在调用 AI 视觉分析…”等），
  /// 使用**全新的低优先级渠道** `screenshot_ocr_progress`（Importance.low /
  /// Priority.low、无声音无震动），只安静更新通知栏、不弹横幅。
  /// [result] = true：结果类（成功/未识别/失败/AI 未配置/无账本），沿用
  /// 高优先级渠道 `screenshot_ocr`（Importance.high / Priority.high），弹横幅。
  ///
  /// 注意 Android 通知渠道 importance 创建后不可变：进度必须使用新 channel id，
  /// 不能复用旧 `screenshot_ocr`。
  /// 通知失败**绝不向外抛**:通知只是进度提示,记账主流程不能因它中断。
  Future<bool> _showNotification({
    required int id,
    required String title,
    required String body,
    bool result = false,
    bool liveSuccess = false,
  }) async {
    _lastResultHandledByNative = false;

    // v0.9.6：Android 16 Live Updates（标准实时通知）。
    // 识别中与成功走原生 promoted ongoing 通知；失败仍走原有高优先级通知，
    // 这样不会把一次性失败也硬塞进“实时任务”里。原生不可用时自动回落。
    if (Platform.isAndroid && (!result || liveSuccess)) {
      final stage = result ? 'success' : 'recognizing';
      final liveBody = result ? _liveSuccessBody(title, body) : body;
      final shown = await LiveUpdateNotifier.show(stage: stage, body: liveBody);
      if (shown) {
        _trace('liveUpdate.shown', 'stage=$stage body=$liveBody');
        if (result) {
          _lastResultNotificationShown = true;
        }
        return true;
      }
      _trace('liveUpdate.fallback', 'stage=$stage');
    }

    // v0.9.46：后台无头引擎的失败/结果通知交给原生直接发。进程被系统冻结
    // 解冻时 45s 超时与 90s 看门狗几乎同时触发；原生通知不依赖通知插件与
    // 引擎存活，看门狗随后清理引擎也不会吞掉带具体原因的失败通知。
    if (Platform.isAndroid &&
        result &&
        !liveSuccess &&
        useNativeResultNotifications) {
      _trace('nativeResult.attempt', 'id=$id title=$title');
      final shown = await BackgroundResultNotifier.show(title: title, body: body);
      if (shown) {
        _trace('nativeResult.shown', 'id=$id title=$title');
        _lastResultNotificationShown = true;
        _lastResultHandledByNative = true;
        return true;
      }
      _trace('nativeResult.fallback', 'id=$id title=$title');
    }

    // 后台无头引擎冷启动时，构造后可能很快就要发“AI 未配置/无账本”等结果；
    // 先等通知插件初始化完成（初始化失败不抛，后续 show 的异常仍会被捕获）。
    try {
      await _notificationsReady;
    } catch (_) {}
    final l10n = resolveAppLocalizations(null);
    final channelId = result ? 'screenshot_ocr' : 'screenshot_ocr_progress';
    final channelName = result
        ? l10n.autoBillingChannelName
        : l10n.autoBillingProgressChannelName;
    final channelDescription = result
        ? l10n.autoBillingChannelDescription
        : l10n.autoBillingProgressChannelDescription;
    final importance = result ? Importance.high : Importance.low;
    final priority = result ? Priority.high : Priority.low;

    // 显式确保渠道存在并刷新本地化名字/描述(缺失时创建,已存在时刷新,
    // 见 notification_android._ensureChannel 注释);不能用
    // channelAction: update——渠道不存在时插件会跳过创建,通知被系统
    // 静默丢弃(全新安装首条通知丢失,QA 实测 numPostedByApp=0)。
    final androidPlugin = _notificationsPlugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    try {
      await androidPlugin?.createNotificationChannel(AndroidNotificationChannel(
        channelId,
        channelName,
        description: channelDescription,
        importance: importance,
        playSound: result,
        enableVibration: result,
      ));
    } catch (e) {
      logger.warning('AutoBilling', '通知渠道创建失败(不影响记账): $e');
    }
    final androidDetails = AndroidNotificationDetails(
      channelId,
      channelName,
      channelDescription: channelDescription,
      importance: importance,
      priority: priority,
      // 进度：无声音/无震动；结果：保持系统高优先级横幅（声音/震动跟随用户渠道设置）。
      playSound: result,
      enableVibration: result,
    );

    const iosDetails = DarwinNotificationDetails();

    final details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    var shown = false;
    try {
      _trace('notify.show', 'result=$result id=$id title=$title');
      await _notificationsPlugin.show(id, title, body, details);
      shown = true;
      _trace('notify.shown', 'result=$result id=$id');
    } catch (e) {
      _trace('error.notify', 'result=$result id=$id ${e.runtimeType}: $e');
      logger.warning('AutoBilling',
          '通知发送失败(未授权通知时属预期,不中断记账流程): $e');
    }
    if (result) {
      _lastResultNotificationShown = shown;
    }
    return shown;
  }

  /// 把“识别中”通知的标题/正文压成 Live Update 的正文一行。
  /// 例如：`✅ 自动记账成功 ¥28.00` + `分类：餐饮 · 备注：星巴克`
  /// → `自动记账成功 ¥28.00 · 分类：餐饮 · 备注：星巴克`
  String _liveSuccessBody(String title, String body) {
    final cleanTitle = title.replaceAll('✅', '').trim();
    final cleanBody = body.trim();
    if (cleanTitle.isEmpty) return cleanBody;
    if (cleanBody.isEmpty) return cleanTitle;
    return '$cleanTitle · $cleanBody';
  }

  /// 显示「最终结果」通知。
  ///
  /// iOS 上,**用同一 ID 重复 `show()` 只会静默更新通知中心条目,不会重新弹
  /// banner**。所以「正在识别 → 成功/失败」如果共用 ID,用户只能看到第一条
  /// banner,直到进通知中心才看到结果。
  ///
  /// 这个方法用**新 ID** 发结果通知,iOS 把它当作新通知重新弹 banner。
  /// 不 cancel 旧的「正在识别」—— 实测在 AppIntent background-launch 状态下
  /// cancel + show 紧挨着的组合 iOS 会把它当成一次「替换」处理,banner 不弹;
  /// 留着旧的反而能保证新的作为独立通知正常弹出(旧的在结果通知出现后用户可自
  /// 行清理或自然过期)。
  Future<void> _showFinalNotification({
    required int progressId,
    required int finalId,
    required String title,
    required String body,
    bool liveSuccess = false,
  }) async {
    _trace('notify.final', 'id=$finalId liveSuccess=$liveSuccess title=$title');
    // 结果类：高优先级渠道，弹横幅（Android heads-up）。
    // liveSuccess=true 时优先尝试 Android 16 Live Updates 的“识别成功”状态。
    await _showNotification(
      id: finalId,
      title: title,
      body: body,
      result: true,
      liveSuccess: liveSuccess,
    );
    // v0.9.46：后台失败通知已由原生 showResult 直接发出，进度通知（1902/
    // 1001/1002）也已由原生清理；不再调用插件，避免引擎销毁时卡在清理上。
    if (_lastResultHandledByNative) return;
    // Android：结果已发出后移除安静进度通知，避免处理结束后还残留
    // “正在识别截图…”；iOS 保持原逻辑（不能 cancel+show，否则可能不弹 banner）。
    if (Platform.isAndroid) {
      if (!liveSuccess) {
        // 失败通知走普通通知，清掉主引擎可能残留的“正在识别”Live Update；
        // 后台链路原生侧是 no-op，由服务停止时统一清理 FGS 通知。
        await LiveUpdateNotifier.cancel();
      }
      try {
        await _notificationsPlugin.cancel(progressId);
      } catch (_) {}
    }
  }

  /// 释放资源(AI 服务无 native handle,不需要 dispose,保留方法以备后续添加)
  void dispose() {}
}
