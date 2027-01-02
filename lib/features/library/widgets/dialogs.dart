import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/models/meme_item.dart';
import '../library_service.dart';

/// Shows details, live animated GIF preview, editable metadata (title, category,
/// tags, favorite), SHA-256 verification info, and explicit copy/export/delete actions.
Future<void> showMemeDetailModal({
  required BuildContext context,
  required MemeRecord meme,
  required File? originalFile,
  required List<String> availableCategories,
  required Future<void> Function({
    required String title,
    required String category,
    required List<String> tags,
    required bool isFavorite,
  }) onSaveMetadata,
  required VoidCallback onCopyRaw,
  required VoidCallback? onCopyFile,
  required VoidCallback? onIosShare,
  VoidCallback? onSaveToPhotos,
  required VoidCallback? onExportOriginal,
  required VoidCallback onDeleteOrRestore,
}) {
  final isWide = MediaQuery.sizeOf(context).width >= 680;
  final body = _MemeDetailContent(
    meme: meme,
    originalFile: originalFile,
    availableCategories: availableCategories,
    onSaveMetadata: onSaveMetadata,
    onCopyRaw: onCopyRaw,
    onCopyFile: onCopyFile,
    onIosShare: onIosShare,
    onSaveToPhotos: onSaveToPhotos,
    onExportOriginal: onExportOriginal,
    onDeleteOrRestore: onDeleteOrRestore,
  );

  if (isWide) {
    return showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640, maxHeight: 740),
          child: body,
        ),
      ),
    );
  }

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.86,
      maxChildSize: 0.95,
      minChildSize: 0.5,
      builder: (_, scrollController) => SingleChildScrollView(
        controller: scrollController,
        child: body,
      ),
    ),
  );
}

class _MemeDetailContent extends StatefulWidget {
  const _MemeDetailContent({
    required this.meme,
    required this.originalFile,
    required this.availableCategories,
    required this.onSaveMetadata,
    required this.onCopyRaw,
    required this.onCopyFile,
    required this.onIosShare,
    this.onSaveToPhotos,
    required this.onExportOriginal,
    required this.onDeleteOrRestore,
  });

  final MemeRecord meme;
  final File? originalFile;
  final List<String> availableCategories;
  final Future<void> Function({
    required String title,
    required String category,
    required List<String> tags,
    required bool isFavorite,
  }) onSaveMetadata;
  final VoidCallback onCopyRaw;
  final VoidCallback? onCopyFile;
  final VoidCallback? onIosShare;
  final VoidCallback? onSaveToPhotos;
  final VoidCallback? onExportOriginal;
  final VoidCallback onDeleteOrRestore;

  @override
  State<_MemeDetailContent> createState() => _MemeDetailContentState();
}

class _MemeDetailContentState extends State<_MemeDetailContent> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _categoryCtrl;
  late final TextEditingController _tagsCtrl;
  late bool _isFavorite;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.meme.title);
    _categoryCtrl = TextEditingController(text: widget.meme.category);
    _tagsCtrl = TextEditingController(text: widget.meme.tags.join(', '));
    _isFavorite = widget.meme.isFavorite;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _categoryCtrl.dispose();
    _tagsCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await widget.onSaveMetadata(
        title: _titleCtrl.text,
        category: _categoryCtrl.text,
        tags: parseTagInput(_tagsCtrl.text),
        isFavorite: _isFavorite,
      );
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final m = widget.meme;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        18,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  m.isGif ? 'GIF 详情与编辑' : '颜文字详情与编辑',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: _isFavorite ? '取消收藏' : '收藏',
                  onPressed: () => setState(() => _isFavorite = !_isFavorite),
                  icon: Icon(
                    _isFavorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    color: _isFavorite ? const Color(0xFFFF5E8A) : p.textSecondary,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, color: p.textSecondary),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Live animated preview / Kaomoji preview
            Center(
              child: Container(
                constraints: const BoxConstraints(maxHeight: 220, maxWidth: 320),
                decoration: BoxDecoration(
                  color: p.cardSurface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: p.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: m.isGif
                    ? (widget.originalFile != null &&
                            widget.originalFile!.existsSync()
                        ? Image.file(
                            widget.originalFile!,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                          )
                        : const Padding(
                            padding: EdgeInsets.all(32),
                            child: Text('本地缓存原文件缺失'),
                          ))
                    : Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 28,
                        ),
                        child: SelectableText(
                          m.textContent ?? '',
                          textAlign: TextAlign.center,
                          style: KaomojiTypography.style(
                            fontSize: 26,
                            fontWeight: FontWeight.w600,
                            color: p.textPrimary,
                          ),
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 16),

            // Explicit copy & share action row
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: widget.onCopyRaw,
                  icon: Icon(
                    m.isGif ? Icons.gif_box_outlined : Icons.content_copy_rounded,
                    size: 18,
                  ),
                  label: Text(m.isGif ? '复制原始 GIF 字节' : '复制颜文字'),
                ),
                if (widget.onCopyFile != null)
                  OutlinedButton.icon(
                    onPressed: widget.onCopyFile,
                    icon: const Icon(Icons.insert_drive_file_outlined, size: 18),
                    label: const Text('复制文件引用'),
                  ),
                if (widget.onIosShare != null)
                  OutlinedButton.icon(
                    onPressed: widget.onIosShare,
                    icon: Icon(
                      Platform.isIOS
                          ? Icons.ios_share_rounded
                          : Icons.share_rounded,
                      size: 18,
                    ),
                    label: const Text('系统分享'),
                  ),
                if (widget.onSaveToPhotos != null)
                  OutlinedButton.icon(
                    onPressed: widget.onSaveToPhotos,
                    icon: const Icon(Icons.photo_library_outlined, size: 18),
                    label: const Text('保存到相册'),
                  ),
                if (widget.onExportOriginal != null)
                  OutlinedButton.icon(
                    onPressed: widget.onExportOriginal,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: const Text('导出原图'),
                  ),
              ],
            ),
            const SizedBox(height: 16),

            TextField(
              controller: _titleCtrl,
              maxLength: MemeConstraints.maxTitleLength,
              decoration: const InputDecoration(
                labelText: '名称',
                counterText: '',
              ),
            ),
            const SizedBox(height: 12),

            TextField(
              controller: _categoryCtrl,
              maxLength: MemeConstraints.maxTagLength,
              decoration: const InputDecoration(
                labelText: '分类（留空为未分类）',
                counterText: '',
              ),
            ),
            if (widget.availableCategories.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final cat in widget.availableCategories)
                    ChoiceChip(
                      label: Text(cat),
                      selected: _categoryCtrl.text.trim() == cat,
                      onSelected: (selected) {
                        setState(() {
                          _categoryCtrl.text = selected ? cat : '';
                        });
                      },
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),

            TextField(
              controller: _tagsCtrl,
              decoration: const InputDecoration(
                labelText: '标签（用逗号分隔，最多 20 个）',
                hintText: '例如：猫猫, 搞笑, 常用',
              ),
            ),
            const SizedBox(height: 14),

            // Technical metadata card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: p.cardSurface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.border),
              ),
              child: SelectableText(
                m.isGif
                    ? '类型：GIF 原始文件｜同步状态：${m.syncState.displayLabel}\n'
                        '尺寸：${m.width ?? "?"}×${m.height ?? "?"}｜帧数：${m.frameCount ?? "?"}｜'
                        '透明：${m.hasTransparency ? "是" : "否"}｜体积：${_formatBytes(m.byteSize ?? 0)}\n'
                        'SHA-256：${m.sha256}'
                    : '类型：颜文字纯文本｜同步状态：${m.syncState.displayLabel}\n'
                        '字符数：${m.textContent?.length ?? 0}\n'
                        'SHA-256：${m.sha256}',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11.5,
                  height: 1.45,
                  color: p.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: 18),

            Row(
              children: [
                TextButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    widget.onDeleteOrRestore();
                  },
                  icon: Icon(
                    m.isDeleted
                        ? Icons.restore_from_trash_rounded
                        : Icons.delete_outline_rounded,
                    color: m.isDeleted ? p.syncGreen : Colors.red.shade400,
                  ),
                  label: Text(
                    m.isDeleted ? '恢复到表情库' : '移入回收站',
                    style: TextStyle(
                      color: m.isDeleted ? p.syncGreen : Colors.red.shade400,
                    ),
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(_saving ? '保存中...' : '保存修改'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MiB';
  }
}

Future<({String text, String title, String category, List<String> tags})?>
    showAddKaomojiDialog({
  required BuildContext context,
  required List<String> availableCategories,
  String initialCategory = '',
}) {
  return showDialog<
      ({String text, String title, String category, List<String> tags})>(
    context: context,
    builder: (ctx) => _AddKaomojiDialog(
      availableCategories: availableCategories,
      initialCategory: initialCategory,
    ),
  );
}

class _AddKaomojiDialog extends StatefulWidget {
  const _AddKaomojiDialog({
    required this.availableCategories,
    required this.initialCategory,
  });

  final List<String> availableCategories;
  final String initialCategory;

  @override
  State<_AddKaomojiDialog> createState() => _AddKaomojiDialogState();
}

class _AddKaomojiDialogState extends State<_AddKaomojiDialog> {
  final _textCtrl = TextEditingController();
  final _titleCtrl = TextEditingController();
  late final TextEditingController _catCtrl;
  final _tagsCtrl = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    _catCtrl = TextEditingController(text: widget.initialCategory);
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    _titleCtrl.dispose();
    _catCtrl.dispose();
    _tagsCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final normalized = normalizeKaomoji(_textCtrl.text);
      Navigator.of(context).pop((
        text: normalized,
        title: _titleCtrl.text,
        category: _catCtrl.text,
        tags: parseTagInput(_tagsCtrl.text),
      ));
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建颜文字'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _textCtrl,
                autofocus: true,
                style: KaomojiTypography.style(
                  color: MemeSyncPalette.of(context).textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w500,
                ),
                maxLength: MemeConstraints.maxKaomojiLength,
                maxLines: 3,
                minLines: 1,
                decoration: InputDecoration(
                  labelText: '颜文字内容 *',
                  hintText: '例如：(╯°□°）╯︵ ┻━┻',
                  errorText: _error,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _titleCtrl,
                maxLength: MemeConstraints.maxTitleLength,
                decoration: const InputDecoration(
                  labelText: '名称（可选，默认使用颜文字本身）',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _catCtrl,
                maxLength: MemeConstraints.maxTagLength,
                decoration: const InputDecoration(
                  labelText: '分类（可选）',
                  counterText: '',
                ),
              ),
              if (widget.availableCategories.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final cat in widget.availableCategories)
                      ChoiceChip(
                        label: Text(cat),
                        selected: _catCtrl.text.trim() == cat,
                        onSelected: (selected) {
                          setState(() => _catCtrl.text = selected ? cat : '');
                        },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 10),
              TextField(
                controller: _tagsCtrl,
                decoration: const InputDecoration(
                  labelText: '标签（逗号分隔，可选）',
                  hintText: '例如：开心, 颜文字',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('添加'),
        ),
      ],
    );
  }
}

Future<String?> showAddCategoryDialog(BuildContext context) {
  final ctrl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('新建分类'),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        maxLength: MemeConstraints.maxTagLength,
        decoration: const InputDecoration(
          labelText: '分类名称',
          hintText: '例如：猫猫、动漫、工作',
        ),
        onSubmitted: (_) => Navigator.of(ctx).pop(ctrl.text),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(ctrl.text),
          child: const Text('创建'),
        ),
      ],
    ),
  );
}

Future<void> showBatchImportReportDialog({
  required BuildContext context,
  required BatchImportReport report,
  required Future<void> Function(List<MemeRecord> trashed) onRestoreTrashed,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('导入结果汇总'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                report.toSummaryString(),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (report.duplicateActive.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text(
                  '已复用库内重复项（SHA-256 相同）：',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                for (final dup in report.duplicateActive)
                  Text('• ${dup.title}', style: const TextStyle(fontSize: 12.5)),
              ],
              if (report.duplicateInTrash.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text(
                  '回收站中已有相同文件：',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                for (final dup in report.duplicateInTrash)
                  Text('• ${dup.title}', style: const TextStyle(fontSize: 12.5)),
              ],
              if (report.failures.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  '校验/导入失败项：',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: Colors.red.shade400,
                  ),
                ),
                for (final f in report.failures)
                  Text(
                    '• ${f.name}：${f.reason}',
                    style: const TextStyle(fontSize: 12.5),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (report.duplicateInTrash.isNotEmpty)
          TextButton(
            onPressed: () async {
              Navigator.of(ctx).pop();
              await onRestoreTrashed(report.duplicateInTrash);
            },
            child: const Text('恢复回收站重复项'),
          ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}
