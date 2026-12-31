import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter_ai_kit/flutter_ai_kit.dart';

/// 智谱GLM Provider
///
/// 支持智谱AI的GLM系列模型
///
/// v0.9.3：新增可选 [trace] 回调（App 层注入，同时写 App logger 与
/// bg_share.log）与完整 HTTP/解析阶段日志；默认超时缩短为
/// connect 15s / send 30s / receive 45s（小于后台服务 90s 总超时）。
class ZhipuGLMProvider implements AIProvider<String, String> {
  @override
  String get id => 'zhipu_glm_$model';

  @override
  String get name => '智谱GLM-${model.toUpperCase()}';

  @override
  AIProviderType get type => AIProviderType.cloud;

  @override
  bool get requiresNetwork => true;

  /// API密钥
  final String apiKey;

  /// 模型名称（默认: glm-4.6v-flash）
  final String model;

  /// 温度参数（0.0 - 1.0，越低越确定性）
  final double temperature;

  /// 图片文件（可选，用于GLM-4V视觉模型）
  final File? imageFile;

  /// 音频文件（可选，用于GLM-4语音识别）
  final File? audioFile;

  late final Dio _dio;

  /// 连接超时（默认 15s）
  final Duration connectTimeout;

  /// 接收超时（默认 45s，必须小于后台服务 90s 总超时）
  final Duration receiveTimeout;

  /// 发送超时（默认 30s，上传 base64 大图时使用）
  final Duration sendTimeout;

  /// v0.9.3 诊断 trace（stage, message）；默认 null，不影响原有调用方。
  final void Function(String stage, String message)? trace;

  ZhipuGLMProvider({
    required this.apiKey,
    this.model = 'glm-4.6v-flash',
    this.temperature = 0.1,
    this.imageFile,
    this.audioFile,
    this.connectTimeout = const Duration(seconds: 15),
    this.receiveTimeout = const Duration(seconds: 45),
    this.sendTimeout = const Duration(seconds: 30),
    this.trace,
  }) {
    _dio = Dio(BaseOptions(
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      sendTimeout: sendTimeout,
    ));
  }

  void _trace(String stage, String message) {
    try {
      trace?.call(stage, message);
    } catch (_) {}
  }

  @override
  bool supportsTask(String taskType) {
    // 支持通用文本处理任务
    return [
      'text_extraction',
      'chat',
      'summarization',
      'translation',
    ].contains(taskType);
  }

  @override
  Future<bool> isReady() async => apiKey.isNotEmpty;

  @override
  Future<AIResult<String>> execute(AITask<String, String> task) async {
    final startTime = DateTime.now();
    final sw = Stopwatch()..start();

    try {
      _trace(
        'glm.execute.start',
        'model=$model hasImage=${imageFile != null} hasAudio=${audioFile != null}',
      );
      _trace('glm.prepare.start', 'model=$model textChars=${task.input.length}');

      // 准备消息内容
      final messageContent = await _prepareMessageContent(task.input);
      _trace('glm.prepare.done', 'elapsed=${sw.elapsedMilliseconds}ms');

      // 构建消息列表
      final messages = <Map<String, dynamic>>[];

      // 对于音频模型，添加system消息强制JSON输出
      if (audioFile != null) {
        messages.add({
          'role': 'system',
          'content':
              '你是一个专业的账单信息提取助手。用户会提供语音输入和提取要求，你必须严格按照要求返回JSON格式的结果，不要返回其他任何文字或解释。'
        });
      }

      messages.add({'role': 'user', 'content': messageContent});

      // 简化日志输出
      final simplifiedMessages = messages.map((m) {
        final content = m['content'];
        String contentPreview;
        if (content is String) {
          contentPreview = content.length > 200
              ? '${content.substring(0, 200)}...(${content.length} chars)'
              : content;
        } else {
          contentPreview = '[multimodal content]';
        }
        return {'role': m['role'], 'content': contentPreview};
      }).toList();

      print('🔍 [GLM] 请求: model=$model, messages=${simplifiedMessages.length}条, temperature=$temperature');
      _trace(
        'glm.http.start',
        'model=$model url=https://open.bigmodel.cn/api/paas/v4/chat/completions '
            'connectTimeout=${connectTimeout.inSeconds}s '
            'sendTimeout=${sendTimeout.inSeconds}s '
            'receiveTimeout=${receiveTimeout.inSeconds}s '
            'messages=${messages.length}',
      );

      final response = await _dio.post(
        'https://open.bigmodel.cn/api/paas/v4/chat/completions',
        options: Options(headers: {
          'Authorization': 'Bearer $apiKey',
          'Content-Type': 'application/json',
        }),
        data: {
          'model': model,
          'messages': messages,
          'temperature': temperature,
        },
      );

      final status = response.statusCode;
      _trace(
        'glm.http.status',
        'glm.http.status=${status ?? 0} elapsed=${sw.elapsedMilliseconds}ms',
      );

      final rawData = response.data;
      print('📦 [GLM] 响应数据: ${jsonEncode(rawData)}');
      _trace(
        'glm.parse.start',
        'responseType=${rawData.runtimeType} elapsed=${sw.elapsedMilliseconds}ms',
      );
      final dynamic data = rawData is String ? jsonDecode(rawData) : rawData;
      final content = data['choices'][0]['message']['content'];
      final tokens = data['usage']?['total_tokens'];
      final finishReason = data['choices'][0]['finish_reason'];
      if (content is! String) {
        throw FormatException('GLM response missing choices[0].message.content');
      }
      // V0.9.10：空/短响应时没有原文就无法判断是模型返回空数组、被截断还是拒识，
      // 这里保留前 240 字符到后台日志（转义换行）。
      final contentPreview = content.length > 240
          ? '${content.substring(0, 240)}…'
          : content;
      _trace(
        'glm.parse.done',
        'contentChars=${content.length} tokens=$tokens '
            'finishReason=$finishReason elapsed=${sw.elapsedMilliseconds}ms '
            'content=${jsonEncode(contentPreview)}',
      );

      return AIResult.success(
        content,
        DateTime.now().difference(startTime),
        metadata: AIResultMetadata(
          providerName: name,
          modelName: model,
          tokensUsed: tokens,
        ),
      );
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      final body = e.response?.data?.toString() ?? '';
      final preview = body.length > 300 ? '${body.substring(0, 300)}...' : body;
      _trace(
        'glm.http.error',
        'glm.http.error=${e.type}: ${e.message} status=$status '
            'elapsed=${sw.elapsedMilliseconds}ms body=$preview',
      );
      print('❌ [GLM] DioException: ${e.type} - ${e.message}');
      if (e.response != null) {
        print('❌ [GLM] 响应状态码: ${e.response?.statusCode}');
        print('❌ [GLM] 响应数据: ${e.response?.data}');
      }
      return AIResult.failure(
        _parseDioError(e),
        DateTime.now().difference(startTime),
        metadata: AIResultMetadata(providerName: name),
      );
    } catch (e, stackTrace) {
      _trace(
        'glm.error',
        'glm.error=${e.runtimeType}: $e elapsed=${sw.elapsedMilliseconds}ms',
      );
      print('❌ [GLM] Exception: $e');
      print('❌ [GLM] Stack trace: $stackTrace');
      return AIResult.failure(
        e.toString(),
        DateTime.now().difference(startTime),
        metadata: AIResultMetadata(providerName: name),
      );
    }
  }

  @override
  Future<double> estimateCost(AITask<String, String> task) async {
    // GLM-4-Flash 完全免费
    if (model == 'glm-4-flash') return 0.0;

    // 其他模型按字符数粗略估算
    final charCount = task.input.length;
    final estimatedTokens = charCount ~/ 2; // 粗略估算

    // 价格（示例，实际需查看官方文档）
    switch (model) {
      case 'glm-4':
        return estimatedTokens * 0.00001; // $0.01/1k tokens
      case 'glm-3-turbo':
        return estimatedTokens * 0.000005; // $0.005/1k tokens
      default:
        return 0.0;
    }
  }

  /// 准备消息内容（支持图片和音频上传）
  Future<dynamic> _prepareMessageContent(String text) async {
    print('📝 [GLM] 准备消息内容，文本长度: ${text.length}');
    print('📝 [GLM] 音频文件: ${audioFile?.path ?? "无"}');
    print('📝 [GLM] 图片文件: ${imageFile?.path ?? "无"}');
    _trace(
      'glm.prepare.content',
      'textChars=${text.length} image=${imageFile?.path ?? "none"} audio=${audioFile?.path ?? "none"}',
    );

    final List<Map<String, dynamic>> content = [];

    // 添加音频（如果有）
    if (audioFile != null) {
      try {
        final audioBytes = await audioFile!.readAsBytes();
        _trace('audio.bytes', 'audio.bytes=${audioBytes.length}');
        final base64Audio = base64Encode(audioBytes);

        // 检测音频格式（GLM API 支持 wav 和 mp3）
        final extension = audioFile!.path.split('.').last.toLowerCase();
        String format = 'mp3'; // 默认
        if (extension == 'wav') {
          format = 'wav';
        } else if (extension == 'm4a' || extension == 'aac') {
          // m4a/aac 录音格式，GLM可能识别为 mp3
          format = 'mp3';
        }

        content.add({
          'type': 'input_audio',
          'input_audio': {
            'data': base64Audio, // 纯 base64，不需要 data URI 前缀
            'format': format,
          }
        });
      } catch (e) {
        _trace('audio.error', '${e.runtimeType}: $e');
        print('⚠️ [GLM] 音频编码失败: $e');
      }
    }

    // 添加图片（如果有）
    if (imageFile != null) {
      try {
        final imageBytes = await imageFile!.readAsBytes();
        _trace(
          'image.bytes',
          'image.bytes=${imageBytes.length} path=${imageFile!.path}',
        );
        final base64Image = base64Encode(imageBytes);
        _trace('glm.image.base64', 'base64Chars=${base64Image.length}');

        // 检测图片格式
        final extension = imageFile!.path.split('.').last.toLowerCase();
        String mimeType = 'image/jpeg'; // 默认
        if (extension == 'png') {
          mimeType = 'image/png';
        } else if (extension == 'jpg' || extension == 'jpeg') {
          mimeType = 'image/jpeg';
        } else if (extension == 'webp') {
          mimeType = 'image/webp';
        }

        content.add({
          'type': 'image_url',
          'image_url': {
            'url': 'data:$mimeType;base64,$base64Image',
          }
        });
      } catch (e) {
        // v0.9.3：图片读/编码失败必须显式失败，不能静默变成纯文本请求。
        _trace('glm.image.error', '${e.runtimeType}: $e');
        print('⚠️ [GLM] 图片编码失败: $e');
        rethrow;
      }
    }

    // 添加文本
    if (text.isNotEmpty) {
      content.add({
        'type': 'text',
        'text': text,
      });
    }

    // 如果只有文本，直接返回字符串
    if (content.length == 1 && content[0]['type'] == 'text') {
      return text;
    }

    // 如果有多模态内容，返回数组
    if (content.isNotEmpty) {
      print('📝 [GLM] 返回多模态内容数组（${content.length}个块）');
      _trace('glm.prepare.content', 'contentBlocks=${content.length}');
      return content;
    }

    // 默认返回文本
    print('📝 [GLM] 默认返回文本');
    return text;
  }

  String _parseDioError(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
        return '网络连接超时（15s）';
      case DioExceptionType.sendTimeout:
        return '上传图片超时（30s）';
      case DioExceptionType.receiveTimeout:
        return 'AI 响应超时（45s）';
      case DioExceptionType.badResponse:
        final statusCode = e.response?.statusCode;
        final rawData = e.response?.data;
        String? message;
        if (rawData is Map) {
          final err = rawData['error'];
          if (err is Map && err['message'] != null) {
            message = err['message'].toString();
          }
        }
        return 'AI 服务错误（$statusCode）：${message ?? "Unknown error"}';
      case DioExceptionType.cancel:
        return '请求已取消';
      case DioExceptionType.connectionError:
        return '网络不可用：${e.message ?? "连接失败"}';
      default:
        return '网络错误：${e.message ?? e.type.name}';
    }
  }
}
