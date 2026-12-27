import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../automation/auto_billing_service.dart';
import '../system/logger_service.dart';
import '../../providers/statistics_providers.dart';
import '../../providers/budget_providers.dart';
import '../../providers/database_providers.dart';

/// 图片分享处理服务（Android专用）
/// 处理从相册或其他应用分享过来的图片，并调用AutoBillingService进行OCR识别和记账
class ImageShareHandlerService {
  static const _channel = MethodChannel('com.svjiu.beecount/share');

  final ProviderContainer _container;
  late final AutoBillingService _autoBillingService;

  // 单例模式
  static ImageShareHandlerService? _instance;

  factory ImageShareHandlerService(ProviderContainer container) {
    _instance ??= ImageShareHandlerService._internal(container);
    return _instance!;
  }

  ImageShareHandlerService._internal(this._container) {
    _autoBillingService = AutoBillingService(_container);
    _setupMethodCallHandler();
  }

  /// 设置方法调用处理器
  void _setupMethodCallHandler() {
    logger.info('ImageShare', '初始化图片分享处理器');
    _channel.setMethodCallHandler((call) async {
      logger.info('ImageShare', '收到方法调用: ${call.method}');
      if (call.method == 'onImageShared') {
        // 兼容两种格式：旧版纯字符串 path；v46 起 {path, sourcePackage}。
        final args = call.arguments;
        String? path;
        String? sourcePackage;
        if (args is Map) {
          path = args['path']?.toString();
          sourcePackage = args['sourcePackage']?.toString();
        } else if (args is String) {
          path = args;
        }
        if (path == null || path.isEmpty) {
          logger.warning('ImageShare', 'onImageShared 缺少 path，忽略: $args');
          return;
        }
        logger.info('ImageShare',
            '收到分享的图片，路径: $path | sourcePackage=${sourcePackage ?? '-'}');
        await _handleSharedImage(path, sourcePackage: sourcePackage);
      } else if (call.method == 'onBackgroundDataChanged') {
        logger.info('ImageShare', '收到后台引擎写库完成通知');
        _refreshAfterBackgroundDataChanged();
      }
    });
  }

  /// 后台无头引擎与主界面使用各自独立的 Drift 连接，后台写入不会触发
  /// 主界面 Drift 流的表变更通知。这里递增全局刷新信号，让首页交易流、
  /// 预算卡片、统计/月账单等 Provider 重新查询数据库。
  void _refreshAfterBackgroundDataChanged() {
    try {
      _container.read(statsRefreshProvider.notifier).state++;
      _container.read(budgetRefreshProvider.notifier).state++;
      final ledgerId = _container.read(currentLedgerIdProvider);
      _container.invalidate(countsForLedgerProvider(ledgerId));
      logger.info('ImageShare', '后台记账数据已刷新到首页 (ledgerId=$ledgerId)');
    } catch (e, st) {
      logger.error('ImageShare', '刷新后台记账数据失败', e, st);
    }
  }

  /// 处理分享的图片
  Future<void> _handleSharedImage(String path, {String? sourcePackage}) async {
    logger.info('ImageShare',
        '开始处理分享的图片: $path | sourcePackage=${sourcePackage ?? '-'}');

    try {
      // 只在 Android 平台处理
      if (!Platform.isAndroid) {
        logger.warning('ImageShare', '图片分享仅支持 Android 平台');
        return;
      }

      // 调用AutoBillingService处理图片
      await _autoBillingService.processScreenshot(
        path,
        showNotification: true,
        sourcePackage: sourcePackage,
      );
      logger.info('ImageShare', '图片处理完成');
    } catch (e, stackTrace) {
      logger.error('ImageShare', '处理分享图片失败', e, stackTrace);
    }
  }

  /// 释放资源
  void dispose() {
    _autoBillingService.dispose();
  }
}
