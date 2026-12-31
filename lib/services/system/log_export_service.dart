import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'logger_service.dart';

/// 日志导出模式：精简诊断保留最近 3 次识别的关键步骤；完整日志保留全部。
enum LogExportMode { compact, full }

/// Capture the text of live exceptions and stacks once for preview and export.
class LogExportSnapshot {
  LogExportSnapshot._(this.count, this.file, this.mode);

  final int count;
  final LogExportFile file;
  final LogExportMode mode;

  static Future<LogExportSnapshot> capture(
    LoggerService logger, {
    LogExportMode mode = LogExportMode.full,
  }) async {
    final entries = await logger.snapshotForExport();
    final capturedAt = DateTime.now();
    final stamp = capturedAt.toUtc().toIso8601String().replaceAll(':', '-');
    if (mode == LogExportMode.compact) {
      final bgLines = await _readBgShareLogLines();
      final compact = _buildCompactDiagnostics(entries, bgLines, capturedAt);
      return LogExportSnapshot._(
        compact.entryCount,
        LogExportFile._('BeeCount-diag-$stamp.txt', compact.text),
        mode,
      );
    }
    final baseText =
        LoggerService.formatExport(entries, capturedAt, includeDates: true);
    // v0.9.3：把后台原生+Dart 的 bg_share.log 尾部（最近 200 行）一起带进
    // 应用内导出日志，避免只能靠 adb / 文件管理器取日志。
    final bgTail = await _readBgShareLogTail();
    final text = bgTail == null
        ? baseText
        : '$baseText\n\n=== bg_share.log（最近 200 行）===\n$bgTail\n';
    return LogExportSnapshot._(
      entries.length,
      LogExportFile._('BeeCount-logs-$stamp.txt', text),
      mode,
    );
  }

  /// 仅导出最近一次后台识别（含来源、提示词长度、模型返回、解析与落库），
  /// 给用户直接复制粘贴反馈用：单次约 10KB，避免三次合在一起过长被截断。
  static Future<LogExportFile> captureLatestBookkeeping(
    LoggerService logger, {
    @visibleForTesting Future<List<String>> Function()? readBgLog,
  }) async {
    final entries = await logger.snapshotForExport();
    final capturedAt = DateTime.now();
    final stamp = capturedAt.toUtc().toIso8601String().replaceAll(':', '-');
    final bgLines = await (readBgLog ?? _readBgShareLogLines)();
    final latest = _buildCompactDiagnostics(
      entries,
      bgLines,
      capturedAt,
      maxTasks: 1,
      latestOnly: true,
    );
    return LogExportFile._('BeeCount-last-$stamp.txt', latest.text);
  }
}

class _CompactDiagnostics {
  const _CompactDiagnostics(this.text, this.entryCount);
  final String text;
  final int entryCount;
}

const int _compactMaxTasks = 3;
const int _compactMaxLinesPerTask = 120;

DateTime? _bgLineTime(String line) {
  final m = RegExp(r'^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})').firstMatch(line);
  if (m == null) return null;
  try {
    return DateTime.parse(m.group(1)!.replaceFirst(' ', 'T'));
  } catch (_) {
    return null;
  }
}

/// 把 bg_share.log 切成一次次的识别任务：优先用 `[SilentShare.received]`
/// 作为入口标记，旧日志没有该标记时退回 `[process.received]`。
List<List<int>> _findBgTaskRanges(List<String> lines, String marker) {
  final starts = <int>[];
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].contains(marker)) starts.add(i);
  }
  if (starts.isEmpty) return const [];
  return [
    for (var i = 0; i < starts.length; i++)
      [starts[i], i + 1 < starts.length ? starts[i + 1] : lines.length],
  ];
}

_CompactDiagnostics _buildCompactDiagnostics(
  List<LogEntry> entries,
  List<String> bgLines,
  DateTime exportedAt, {
  int maxTasks = _compactMaxTasks,
  bool latestOnly = false,
}) {
  // 1. 在 bg_share.log 里定位最近 3 次后台识别，每次单独截取、各自限长。
  var ranges = _findBgTaskRanges(bgLines, '[SilentShare.received]');
  if (ranges.isEmpty) {
    ranges = _findBgTaskRanges(bgLines, '[process.received]');
  }
  if (ranges.isEmpty) {
    // 极老日志只有一个标记，退回整段尾部。
    var start = -1;
    for (var i = bgLines.length - 1; i >= 0; i--) {
      final line = bgLines[i];
      if (line.contains('[process.start]') ||
          line.contains('[process.received]') ||
          line.contains('[SilentShare')) {
        start = i;
        break;
      }
    }
    if (start >= 0) {
      ranges = [
        [start, bgLines.length],
      ];
    }
  }
  if (ranges.length > maxTasks) {
    ranges = ranges.sublist(ranges.length - maxTasks);
  }

  final tasks = <_BgTask>[];
  for (final range in ranges) {
    var segment = bgLines.sublist(range[0], range[1]);
    if (segment.length > _compactMaxLinesPerTask) {
      segment = segment.sublist(segment.length - _compactMaxLinesPerTask);
    }
    if (segment.isEmpty) continue;
    tasks.add(_BgTask(
      lines: segment,
      startTime: _bgLineTime(bgLines[range[0]]),
    ));
  }
  final taskLines = [for (final t in tasks) ...t.lines];
  final taskStart = tasks.isNotEmpty ? tasks.first.startTime : null;

  // 2. 从 Flutter 日志里补通知 / 错误 / 首页刷新等关键行，跳过已镜像到
  //    bg_share.log 的 BgShare 重复行。时间下界取最早一次被收录的后台任务。
  final keyPattern = RegExp(
    r'liveUpdate|LiveUpdate|notify\.|service\.|SilentShare|process\.|resultHandled|'
    r'bookkeeping|share\.|home|statsRefresh|刷新|失败|error|timeout|fallback|'
    r'BillCreation|分类匹配|分类兜底|JsonResponseParser',
    caseSensitive: false,
  );
  final seen = <String>{};
  var extra = <String>[];
  for (final e in entries) {
    if (e.tag == 'BgShare') continue;
    if (taskStart != null &&
        e.timestamp.isBefore(taskStart.subtract(const Duration(seconds: 3)))) {
      continue;
    }
    if (e.level == LogLevel.debug && !keyPattern.hasMatch(e.message)) continue;
    final important = e.level == LogLevel.warning ||
        e.level == LogLevel.error ||
        keyPattern.hasMatch('${e.tag} ${e.message}');
    if (!important) continue;
    final line = _condenseCompactLine(e.toFormattedString().trimRight());
    if (line != null && seen.add(line)) extra.add(line);
  }
  if (taskStart == null && extra.isEmpty) {
    // 没有后台任务记录时，退回最近 60 条非 debug 应用日志。
    for (final e in entries.reversed) {
      if (e.level == LogLevel.debug) continue;
      final line = _condenseCompactLine(e.toFormattedString().trimRight());
      if (line != null && seen.add(line)) extra.add(line);
      if (extra.length >= 60) break;
    }
    extra = extra.reversed.toList();
  }
  final extraLimit = latestOnly ? 40 : 80;
  if (extra.length > extraLimit) {
    extra = extra.sublist(extra.length - extraLimit);
  }

  final title = latestOnly ? '最近一次记账' : '精简诊断';
  final buffer = StringBuffer()
    ..writeln('=== BeeCount $title ===')
    ..writeln('导出时间: ${exportedAt.toString().split('.').first}')
    ..writeln(latestOnly
        ? '说明: 仅保留最近 1 次识别的关键步骤、通知与错误，可直接复制粘贴反馈。'
        : '说明: 仅保留最近 $_compactMaxTasks 次识别的关键步骤、通知与错误，'
            '完整日志请切换「完整日志」。')
    ..writeln('=' * 50)
    ..writeln();
  if (tasks.isNotEmpty) {
    final times = tasks
        .map((t) => t.startTime?.toString().split('.').first ?? '未知时间')
        .join(' / ');
    buffer.writeln('后台识别次数: ${tasks.length} 次（开始时间: $times）');
    buffer.writeln();
    for (var i = 0; i < tasks.length; i++) {
      final task = tasks[i];
      final timeLabel = task.startTime == null
          ? '未知时间'
          : task.startTime!.toString().split('.').first;
      buffer.writeln(
        '--- 识别 ${i + 1}/${tasks.length}（开始 $timeLabel，${task.lines.length} 行）---',
      );
      buffer.writeln(task.lines.join('\n'));
      buffer.writeln();
    }
  } else {
    buffer.writeln('--- 后台识别：无 bg_share.log 记录 ---');
    buffer.writeln();
  }
  if (extra.isNotEmpty) {
    buffer.writeln('--- 应用关键日志（通知/错误/刷新，${extra.length} 条）---');
    buffer.writeln(extra.join('\n'));
    buffer.writeln();
  }
  return _CompactDiagnostics(
    buffer.toString(),
    taskLines.length + extra.length,
  );
}

class _BgTask {
  const _BgTask({required this.lines, required this.startTime});
  final List<String> lines;
  final DateTime? startTime;
}

/// 精简模式里超长错误（堆栈）保留头尾，避免整条被丢掉；普通短行原样返回。
String? _condenseCompactLine(String line, {int max = 1200}) {
  if (line.length <= max) return line;
  const head = 500;
  const tail = 500;
  final omitted = line.length - head - tail;
  if (omitted <= 0) return line;
  return '${line.substring(0, head)}\n'
      '…（精简诊断省略 $omitted 字符）…\n'
      '${line.substring(line.length - tail)}';
}

/// 读取 `filesDir/bg_share.log` 的全部行（最多 4000 行），供精简诊断定位最近任务。
Future<List<String>> _readBgShareLogLines({int maxLines = 4000}) async {
  if (!Platform.isAndroid) return const [];
  try {
    final candidates = <File>[];
    try {
      final support = await getApplicationSupportDirectory();
      candidates.add(File(p.join(support.path, 'bg_share.log')));
    } catch (_) {}
    try {
      final external = await getExternalStorageDirectory();
      if (external != null) {
        candidates.add(File(p.join(external.path, 'bg_share.log')));
      }
    } catch (_) {}
    for (final file in candidates) {
      try {
        if (!await file.exists() || await file.length() == 0) continue;
        final lines = await file.readAsLines();
        if (lines.isEmpty) continue;
        return lines.length > maxLines
            ? lines.sublist(lines.length - maxLines)
            : lines;
      } catch (_) {
        continue;
      }
    }
  } catch (_) {}
  return const [];
}

/// 读取 `filesDir/bg_share.log`（Android 的 getApplicationSupportDirectory
/// 映射到 Context.getFilesDir()）尾部最近 200 行；读不到/失败返回 null，
/// 绝不影响原有日志导出。
Future<String?> _readBgShareLogTail() async {
  if (!Platform.isAndroid) return null;
  try {
    final candidates = <File>[];
    try {
      final support = await getApplicationSupportDirectory();
      candidates.add(File(p.join(support.path, 'bg_share.log')));
    } catch (_) {}
    try {
      final external = await getExternalStorageDirectory();
      if (external != null) {
        candidates.add(File(p.join(external.path, 'bg_share.log')));
      }
    } catch (_) {}
    for (final file in candidates) {
      try {
        if (!await file.exists() || await file.length() == 0) continue;
        final lines = await file.readAsLines();
        if (lines.isEmpty) continue;
        final tail =
            lines.length > 200 ? lines.sublist(lines.length - 200) : lines;
        return tail.join('\n');
      } catch (_) {
        continue;
      }
    }
  } catch (_) {}
  return null;
}

class LogExportFile {
  LogExportFile._(this.fileName, this.text);

  final String fileName;
  final String text;
  late final Uint8List bytes = utf8.encode(text).asUnmodifiableView();
}

class LogExportPlatform {
  const LogExportPlatform({
    Future<Directory> Function() temporaryDirectory = getTemporaryDirectory,
  }) : _temporaryDirectory = temporaryDirectory;

  final Future<Directory> Function() _temporaryDirectory;

  Future<ShareResultStatus> share(
    LogExportFile file, {
    required Rect origin,
    required String subject,
  }) async {
    if (!origin.isFinite ||
        origin.isEmpty ||
        origin.left < 0 ||
        origin.top < 0) {
      throw ArgumentError.value(origin, 'origin', 'Invalid share anchor');
    }
    final directory =
        await (await _temporaryDirectory()).createTemp('beecount-logs-');
    try {
      final attachment = File(p.join(directory.path, file.fileName));
      await attachment.writeAsBytes(file.bytes, flush: true);
      final result = await SharePlus.instance.share(ShareParams(
        files: [XFile(attachment.path, mimeType: 'text/plain')],
        subject: subject,
        sharePositionOrigin: origin,
      ));
      return result.status;
    } finally {
      // Android makes its own share-provider copy. iOS reads this file until
      // the activity completes. Keep the source available throughout that call.
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        // Cache eviction may already have removed it. Preserve the share result.
      }
    }
  }

  Future<bool> save(LogExportFile file, {String? dialogTitle}) async {
    final path = await FilePicker.platform.saveFile(
      dialogTitle: dialogTitle,
      fileName: file.fileName,
      type: FileType.custom,
      allowedExtensions: const ['txt'],
      bytes: file.bytes,
    );
    return path != null && path.isNotEmpty;
  }
}
