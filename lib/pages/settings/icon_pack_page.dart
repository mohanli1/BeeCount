import 'dart:io';

import 'package:beecount_ui/beecount_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../l10n/app_localizations.dart';
import '../../providers.dart';
import '../../services/custom_icon_service.dart';
import '../../services/icon_pack_service.dart';
import '../../services/system/logger_service.dart';
import '../shared/scaffold/widgets/page_scaffold.dart';

/// 图标包：批量导入 / 导出分类图标，入口在外观设置。
class IconPackPage extends ConsumerStatefulWidget {
  const IconPackPage({super.key});

  @override
  ConsumerState<IconPackPage> createState() => _IconPackPageState();
}

class _IconPackPageState extends ConsumerState<IconPackPage> {
  bool _busy = false;
  bool _undoAvailable = false;
  int _undoCount = 0;

  @override
  void initState() {
    super.initState();
    _loadUndo();
  }

  Future<void> _loadUndo() async {
    final info = await IconPackService.lastImport();
    if (!mounted) return;
    setState(() {
      _undoAvailable = info != null;
      _undoCount = info?.count ?? 0;
    });
  }

  void _refreshCategories() {
    ref.read(categoryListRefreshProvider.notifier).state++;
    ref.invalidate(categoriesProvider);
    ref.invalidate(categoriesWithCountProvider);
  }

  Future<void> _import() async {
    if (_busy) return;
    final l = AppLocalizations.of(context);
    setState(() => _busy = true);
    Directory? tempDir;
    try {
      FilePickerResult? result;
      try {
        result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['zip'],
        );
      } catch (_) {
        result = await FilePicker.platform.pickFiles(type: FileType.any);
      }
      final filePath = result?.files.isNotEmpty == true
          ? result!.files.first.path
          : null;
      if (filePath == null || !mounted) return;
      if (!filePath.toLowerCase().endsWith('.zip')) {
        showBeeToast(context, l.iconPackInvalidFile, tone: BeeTone.error);
        return;
      }

      final repo = ref.read(repositoryProvider);
      final categories = await repo.getAllCategories();
      final tmp = await getTemporaryDirectory();
      tempDir = Directory(p.join(
          tmp.path, 'icon_pack_${DateTime.now().millisecondsSinceEpoch}'));
      final preview = await IconPackService.parsePackage(
        zipPath: filePath,
        categories: categories,
        tempDir: tempDir,
      );
      if (!mounted) return;
      if (preview.items.isEmpty) {
        showBeeToast(context, l.iconPackNoMatch, tone: BeeTone.warning);
        return;
      }

      final confirmed = await _showPreview(preview);
      if (confirmed != true || !mounted) return;

      final saver = CustomIconService();
      final applyResult = await IconPackService.applyPackage(
        preview: preview,
        repository: repo,
        saveIcon: (file, categoryId) => saver.saveCustomIcon(file, categoryId),
      );
      if (!mounted) return;
      _refreshCategories();
      await _loadUndo();
      if (!mounted) return;
      if (applyResult.failed.isEmpty) {
        showBeeToast(
          context,
          l.iconPackImportSuccess(applyResult.applied),
          tone: BeeTone.success,
        );
      } else {
        showBeeToast(
          context,
          l.iconPackImportPartial(
              applyResult.applied, applyResult.failed.length),
          tone: BeeTone.warning,
        );
      }
    } catch (e, st) {
      logger.error('IconPackPage', 'import failed', e, st);
      if (mounted) {
        showBeeToast(
          context,
          e is IconPackException ? e.message : l.iconPackImportFailed,
          tone: BeeTone.error,
        );
      }
    } finally {
      if (tempDir != null) {
        try {
          if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        } catch (_) {}
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export() async {
    if (_busy) return;
    final l = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final repo = ref.read(repositoryProvider);
      final categories = await repo.getAllCategories();
      final appDir = await getApplicationDocumentsDirectory();
      final iconDirPath = p.join(appDir.path, 'custom_icons');
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')
          .first;
      final fileName = 'beecount_icons_$stamp.zip';

      String outputPath;
      if (Platform.isAndroid) {
        final downloadPath = '/storage/emulated/0/Download/BeeCount';
        final dir = Directory(downloadPath);
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        outputPath = '$downloadPath/$fileName';
      } else {
        final tempDir = await getTemporaryDirectory();
        outputPath = '${tempDir.path}/$fileName';
      }

      final result = await IconPackService.exportPackage(
        categories: categories,
        iconDirPath: iconDirPath,
        outputPath: outputPath,
      );
      if (!mounted) return;
      if (result.count == 0) {
        showBeeToast(context, l.iconPackExportEmpty, tone: BeeTone.warning);
        return;
      }
      if (Platform.isAndroid) {
        showBeeToast(
          context,
          l.iconPackExportSuccess(result.count,
              result.outputPath.replaceAll('/storage/emulated/0/', '')),
          tone: BeeTone.success,
        );
      } else {
        await SharePlus.instance.share(ShareParams(
          files: [XFile(result.outputPath)],
          subject: l.iconPackTitle,
        ));
      }
    } catch (e, st) {
      logger.error('IconPackPage', 'export failed', e, st);
      if (mounted) {
        showBeeToast(
          context,
          e is IconPackException ? e.message : l.iconPackExportFailed,
          tone: BeeTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undo() async {
    if (_busy || !_undoAvailable) return;
    final l = AppLocalizations.of(context);
    final confirmed = await showBeeConfirm(
      context,
      title: l.iconPackUndoConfirmTitle,
      message: l.iconPackUndoConfirmMessage(_undoCount),
      confirmLabel: l.iconPackUndo,
      cancelLabel: l.commonCancel,
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      final repo = ref.read(repositoryProvider);
      final restored = await IconPackService.undoLastImport(
        repository: repo,
        deleteIcon: (relativePath) async {
          final svc = CustomIconService();
          final absolutePath = await svc.resolveIconPath(relativePath);
          await svc.deleteCustomIcon(absolutePath);
        },
      );
      if (!mounted) return;
      _refreshCategories();
      await _loadUndo();
      if (!mounted) return;
      if (restored == 0) {
        showBeeToast(context, l.iconPackUndoEmpty, tone: BeeTone.warning);
      } else {
        showBeeToast(context, l.iconPackUndoSuccess(restored),
            tone: BeeTone.success);
      }
    } catch (e, st) {
      logger.error('IconPackPage', 'undo failed', e, st);
      if (mounted) {
        showBeeToast(context, l.iconPackImportFailed, tone: BeeTone.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool?> _showPreview(IconPackPreview preview) {
    final l = AppLocalizations.of(context);
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        final hint = Theme.of(ctx).hintColor;
        final maxHeight = MediaQuery.sizeOf(ctx).height * .8;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(17, 0, 17, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(l.iconPackPreviewTitle,
                            style: Theme.of(ctx).textTheme.titleMedium),
                      ),
                      if (preview.packName.isNotEmpty)
                        Flexible(
                          child: Text(
                            preview.packName,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: hint),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(17, 0, 17, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      l.iconPackPreviewSummary(
                          preview.items.length, preview.skipped.length),
                      style: TextStyle(fontSize: 12, color: hint),
                    ),
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(17, 0, 17, 8),
                    children: [
                      for (final item in preview.items)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: Image.file(
                                  File(item.tempFilePath),
                                  width: 36,
                                  height: 36,
                                  fit: BoxFit.contain,
                                  errorBuilder: (_, __, ___) => const SizedBox(
                                    width: 36,
                                    height: 36,
                                    child: Icon(Icons.broken_image_outlined),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  item.parent == null
                                      ? item.name
                                      : '${item.parent} / ${item.name}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (preview.skipped.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                          l.iconPackSkippedTitle,
                          style: TextStyle(fontSize: 12, color: hint),
                        ),
                        const SizedBox(height: 4),
                        for (final skip in preview.skipped)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text(
                              '${skip.parent == null ? skip.name : '${skip.parent} / ${skip.name}'} · ${_skipReasonLabel(l, skip.reason)}',
                              style: TextStyle(fontSize: 12, color: hint),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(17, 4, 17, 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: Text(l.commonCancel),
                      ),
                      const SizedBox(width: 8),
                      BeeButton(
                        label: l.iconPackApply,
                        onPressed: () => Navigator.pop(ctx, true),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _skipReasonLabel(AppLocalizations l, IconPackSkipReason reason) {
    switch (reason) {
      case IconPackSkipReason.categoryNotFound:
        return l.iconPackSkipCategoryNotFound;
      case IconPackSkipReason.fileMissing:
        return l.iconPackSkipFileMissing;
      case IconPackSkipReason.fileTooLarge:
        return l.iconPackSkipFileTooLarge;
      case IconPackSkipReason.unsupportedFormat:
        return l.iconPackSkipUnsupportedFormat;
      case IconPackSkipReason.unsafePath:
        return l.iconPackSkipUnsafePath;
      case IconPackSkipReason.duplicateCategory:
        return l.iconPackSkipDuplicate;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final hint = Theme.of(context).hintColor;
    return V4PageScaffold(
      body: Column(children: [
        BeePageHeader(title: l.iconPackTitle, leading: const BackButton()),
        if (_busy) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(17),
            children: [
              Text(l.iconPackIntro,
                  style: TextStyle(fontSize: 12, color: hint)),
              const SizedBox(height: 12),
              BeeSurface(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(children: [
                  BeeMenuRow(
                    title: l.iconPackImport,
                    subtitle: l.iconPackImportDesc,
                    leading: const BeeLineIcon('Upload'),
                    onTap: _busy ? null : _import,
                  ),
                  const BeeDivider(inset: 12, height: .6),
                  BeeMenuRow(
                    title: l.iconPackExport,
                    subtitle: l.iconPackExportDesc,
                    leading: const BeeLineIcon('Download'),
                    onTap: _busy ? null : _export,
                  ),
                  const BeeDivider(inset: 12, height: .6),
                  BeeMenuRow(
                    title: l.iconPackUndo,
                    subtitle: _undoAvailable
                        ? l.iconPackUndoDescCount(_undoCount)
                        : l.iconPackUndoEmpty,
                    leading: const BeeLineIcon('History'),
                    onTap: (_busy || !_undoAvailable) ? null : _undo,
                  ),
                ]),
              ),
              const SizedBox(height: 16),
              BeeSurface(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    l.iconPackFormatHint,
                    style: TextStyle(fontSize: 12, height: 1.5, color: hint),
                  ),
                ),
              ),
            ],
          ),
        ),
      ]),
    );
  }
}
