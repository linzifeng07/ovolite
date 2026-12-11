import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/clipboard/gif_clipboard.dart';
import '../../core/gif/gif_validator.dart';

class _BundledFixture {
  const _BundledFixture({
    required this.assetPath,
    required this.fileName,
    required this.label,
    required this.description,
  });

  final String assetPath;
  final String fileName;
  final String label;
  final String description;
}

const List<_BundledFixture> _kStage0Fixtures = [
  _BundledFixture(
    assetPath: 'assets/test_fixtures/sample_multiframe.gif',
    fileName: 'sample_multiframe.gif',
    label: '多帧样本',
    description: '160×160，8 帧，不透明动图',
  ),
  _BundledFixture(
    assetPath: 'assets/test_fixtures/sample_transparent.gif',
    fileName: 'sample_transparent.gif',
    label: '透明样本',
    description: '160×160，8 帧，透明通道 + disposal=2',
  ),
  _BundledFixture(
    assetPath: 'assets/test_fixtures/sample_large.gif',
    fileName: 'sample_large.gif',
    label: '大体积样本',
    description: '400×400，30 帧，~5.92 MiB 动图',
  ),
  _BundledFixture(
    assetPath: 'assets/test_fixtures/sample_corrupted.gif',
    fileName: 'sample_corrupted.gif',
    label: '损坏伪造样本',
    description: 'PNG 文件头伪装 .gif（验证错误提示）',
  ),
];

class ClipboardPocPage extends StatefulWidget {
  const ClipboardPocPage({super.key});

  @override
  State<ClipboardPocPage> createState() => _ClipboardPocPageState();
}

class _ClipboardPocPageState extends State<ClipboardPocPage> {
  final GifClipboard _clipboard = GifClipboard();

  String? _selectedFileName;
  String? _selectedFilePath;
  Uint8List? _selectedBytes;
  GifInspectionResult? _inspection;
  ClipboardReadResult? _lastReadResult;
  bool _busy = false;
  final List<String> _logs = [];

  @override
  void initState() {
    super.initState();
    _appendLog(
      '已就绪｜平台=${Platform.operatingSystem}｜系统=${Platform.operatingSystemVersion}',
    );
  }

  void _appendLog(String message) {
    final now = DateTime.now().toIso8601String().substring(11, 19);
    setState(() {
      _logs.insert(0, '[$now] $message');
    });
  }

  Future<void> _pickLocalGif() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      const gifGroup = XTypeGroup(
        label: 'GIF Images',
        extensions: ['gif'],
        mimeTypes: ['image/gif'],
        uniformTypeIdentifiers: ['com.compuserve.gif'],
      );
      final picked = await openFile(acceptedTypeGroups: const [gifGroup]);
      if (picked == null) {
        _appendLog('用户取消了文件选择。');
        return;
      }

      final bytes = await picked.readAsBytes();
      final inspection = GifValidator.inspect(bytes);

      // Materialize a readable private copy if file_selector only gives a temporary path.
      String effectivePath = picked.path;
      if (effectivePath.isEmpty || !await File(effectivePath).exists()) {
        effectivePath = await _writeWorkingCopy(
          fileName: picked.name.isEmpty ? 'selected.gif' : picked.name,
          bytes: bytes,
        );
      }

      setState(() {
        _selectedFileName = picked.name;
        _selectedFilePath = effectivePath;
        _selectedBytes = bytes;
        _inspection = inspection;
        _lastReadResult = null;
      });

      if (inspection.isValid) {
        _appendLog(
          '已载入本地文件 ${picked.name}：${inspection.byteSize} 字节，'
          '${inspection.width}×${inspection.height}，${inspection.frameCount} 帧，'
          '透明=${inspection.hasTransparency}，SHA-256=${inspection.sha256Hex}',
        );
      } else {
        _appendLog(
          '文件校验未通过（${picked.name}）：[${inspection.error?.name}] ${inspection.errorMessage}',
        );
      }
    } catch (e) {
      _appendLog('选择文件发生异常：$e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _loadFixture(_BundledFixture fixture) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final data = await rootBundle.load(fixture.assetPath);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final inspection = GifValidator.inspect(bytes);
      final localPath = await _writeWorkingCopy(
        fileName: fixture.fileName,
        bytes: bytes,
      );

      setState(() {
        _selectedFileName = fixture.fileName;
        _selectedFilePath = localPath;
        _selectedBytes = bytes;
        _inspection = inspection;
        _lastReadResult = null;
      });

      if (inspection.isValid) {
        _appendLog(
          '已载入样本 ${fixture.fileName}（落盘路径：$localPath）：${inspection.byteSize} 字节，'
          '${inspection.width}×${inspection.height}，${inspection.frameCount} 帧，'
          'SHA-256=${inspection.sha256Hex}',
        );
      } else {
        _appendLog(
          '已载入负向样本 ${fixture.fileName}：校验按预期拒绝 → [${inspection.error?.name}] ${inspection.errorMessage}',
        );
      }
    } catch (e) {
      _appendLog('载入样本 ${fixture.fileName} 失败：$e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<String> _writeWorkingCopy({
    required String fileName,
    required Uint8List bytes,
  }) async {
    final supportDir = await getApplicationSupportDirectory();
    final fixturesDir = Directory('${supportDir.path}${Platform.pathSeparator}stage0_fixtures');
    if (!await fixturesDir.exists()) {
      await fixturesDir.create(recursive: true);
    }
    final sanitized = fileName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final target = File('${fixturesDir.path}${Platform.pathSeparator}$sanitized');
    await target.writeAsBytes(bytes, flush: true);
    return target.path;
  }

  Future<void> _runCopyRawGifBytes() async {
    final bytes = _selectedBytes;
    final inspection = _inspection;
    if (bytes == null || inspection == null) {
      _appendLog('请先选择一个 GIF 文件或测试样本。');
      return;
    }

    setState(() => _busy = true);
    try {
      final result = await _clipboard.copyGifBytes(
        bytes: bytes,
        expectedSha256: inspection.sha256Hex,
      );
      if (result.ok) {
        _appendLog(
          '【写入成功 · 原始 GIF 字节】格式=${result.formatUsed}｜字节=${result.bytesProcessed}｜'
          'SHA-256=${result.sha256Hex}｜说明=${result.notice}',
        );
        _showSnack('已写入原始 GIF 字节（${result.formatUsed}），请在目标软件粘贴实测。');
      } else {
        _appendLog(
          '【写入拒绝/失败 · 原始 GIF 字节】错误码=${result.errorCode}｜原因=${result.errorMessage}',
        );
        _showSnack('写入失败：${result.errorMessage}', isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runReadAndVerifyClipboard() async {
    setState(() => _busy = true);
    try {
      final result = await _clipboard.readAndVerifyGifBytes(
        expectedSha256: _inspection?.sha256Hex,
        expectedBytes: _selectedBytes,
      );
      setState(() => _lastReadResult = result);
      if (result.ok) {
        final hashStatus = result.matchesExpectedHash == null
            ? '未选定比对源'
            : (result.matchesExpectedHash! ? '完全一致' : '不一致！');
        final byteStatus = result.matchesExpectedBytes == null
            ? '未选定比对源'
            : (result.matchesExpectedBytes! ? '逐字节完全一致' : '字节有差异！');
        _appendLog(
          '【读取验证 · 成功】格式=${result.formatFound}｜字节=${result.byteSize}｜'
          '读回 SHA-256=${result.sha256Hex}｜哈希比对=$hashStatus｜字节比对=$byteStatus',
        );
        _showSnack(
          '读取剪贴板成功：哈希$hashStatus（${result.byteSize} 字节）',
          isError: result.matchesExpectedHash == false,
        );
      } else {
        _appendLog(
          '【读取验证 · 失败】错误码=${result.errorCode}｜原因=${result.errorMessage}｜'
          '当前剪贴板格式=${result.availableFormats.join(", ")}',
        );
        _showSnack('读取失败：${result.errorMessage}', isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runCopyGifFile() async {
    final path = _selectedFilePath;
    final inspection = _inspection;
    if (path == null || inspection == null) {
      _appendLog('请先选择一个 GIF 文件或测试样本。');
      return;
    }

    setState(() => _busy = true);
    try {
      final result = await _clipboard.copyGifFile(
        filePath: path,
        expectedSha256: inspection.sha256Hex,
      );
      if (result.ok) {
        _appendLog(
          '【写入成功 · 文件引用（非原始字节）】格式=${result.formatUsed}｜路径=$path｜说明=${result.notice}',
        );
        _showSnack('已复制文件引用（${result.formatUsed}），非原始 GIF 字节。');
      } else {
        _appendLog(
          '【写入失败 · 文件引用】错误码=${result.errorCode}｜原因=${result.errorMessage}',
        );
        _showSnack('复制文件失败：${result.errorMessage}', isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runMacExperimentalBoth() async {
    final path = _selectedFilePath;
    final inspection = _inspection;
    if (path == null || inspection == null) {
      _appendLog('请先选择一个 GIF 文件或测试样本。');
      return;
    }

    setState(() => _busy = true);
    try {
      final result = await _clipboard.copyGifMacExperimentalBoth(
        filePath: path,
        expectedSha256: inspection.sha256Hex,
      );
      if (result.ok) {
        _appendLog(
          '【macOS 实验写入成功】格式=${result.formatUsed}｜字节=${result.bytesProcessed}｜路径=$path',
        );
        _showSnack('已执行 macOS 组合实验写入，请粘贴到微信/QQ/iMessage/X 对比。');
      } else {
        _appendLog(
          '【macOS 实验写入失败】错误码=${result.errorCode}｜原因=${result.errorMessage}',
        );
        _showSnack('实验写入失败：${result.errorMessage}', isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runIosShareFile() async {
    final path = _selectedFilePath;
    final inspection = _inspection;
    if (path == null || inspection == null) {
      _appendLog('请先选择一个 GIF 文件或测试样本。');
      return;
    }

    setState(() => _busy = true);
    try {
      final result = await _clipboard.shareGifFile(
        filePath: path,
        expectedSha256: inspection.sha256Hex,
      );
      if (result.ok) {
        _appendLog('【iOS 系统分享】${result.notice}');
        _showSnack(result.notice ?? '已调用系统分享。');
      } else {
        _appendLog('【iOS 系统分享失败】错误码=${result.errorCode}｜原因=${result.errorMessage}');
        _showSnack('系统分享失败：${result.errorMessage}', isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runInspectFormats() async {
    final formats = await _clipboard.listClipboardFormats();
    _appendLog(
      '【当前剪贴板格式列表】${formats.isEmpty ? "(空或无法读取)" : formats.join(" | ")}',
    );
  }

  Future<void> _runCopyKaomoji(String text) async {
    final res = await _clipboard.copyPlainTextKaomoji(text);
    _appendLog(res.ok ? '【颜文字纯文本】${res.notice}' : '【颜文字失败】${res.errorMessage}');
    if (res.ok) {
      _showSnack(res.notice!);
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red.shade700 : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isWindows = Platform.isWindows;
    final isMacOS = Platform.isMacOS;
    final isIOS = Platform.isIOS;
    final isAndroid = Platform.isAndroid;

    return Scaffold(
      appBar: AppBar(
        title: const Text('ovolite · 剪贴板自检与诊断台'),
        backgroundColor: cs.surfaceContainerHighest,
        actions: [
          TextButton.icon(
            onPressed: _logs.isEmpty
                ? null
                : () async {
                    await Clipboard.setData(
                      ClipboardData(text: _logs.reversed.join('\n')),
                    );
                    _showSnack('已复制验证日志到剪贴板（纯文本）。');
                  },
            icon: const Icon(Icons.copy_all, size: 18),
            label: const Text('复制日志'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _buildInfoBanner(cs),
          const SizedBox(height: 16),
          _buildPickerSection(cs),
          const SizedBox(height: 16),
          if (_inspection != null) ...[
            _buildInspectionCard(cs),
            const SizedBox(height: 16),
          ],
          _buildActionsCard(
            cs,
            isWindows: isWindows,
            isMacOS: isMacOS,
            isIOS: isIOS,
            isAndroid: isAndroid,
          ),
          const SizedBox(height: 16),
          if (_lastReadResult != null) ...[
            _buildReadVerificationCard(cs, _lastReadResult!),
            const SizedBox(height: 16),
          ],
          _buildKaomojiSanityCard(cs),
          const SizedBox(height: 16),
          _buildLogConsole(cs),
        ],
      ),
    );
  }

  Widget _buildInfoBanner(ColorScheme cs) {
    return Card(
      color: cs.secondaryContainer.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '当前运行平台：${Platform.operatingSystem}（${Platform.operatingSystemVersion}）',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            const Text(
              '两层验收原则：① 本程序向系统剪贴板写入完整原始 GIF 字节，并可通过下方“读取比对 SHA-256”自检一致；'
              '② 目标聊天软件（微信 / QQ / iMessage / X）是否将其作为动图发送，需人工粘贴实测并记录到 docs/compatibility.md。'
              '严禁将静态首帧或文件路径冒充为原始 GIF 数据。',
              style: TextStyle(fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPickerSection(ColorScheme cs) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '步骤 1：选择用户主动指定的 GIF（或载入固定阶段 0 样本）',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _busy ? null : _pickLocalGif,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('从本地文件选择 GIF'),
                ),
                for (final fixture in _kStage0Fixtures)
                  OutlinedButton(
                    onPressed: _busy ? null : () => _loadFixture(fixture),
                    child: Text(fixture.label),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '样本说明：${_kStage0Fixtures.map((f) => "${f.label}(${f.description})").join("；")}',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInspectionCard(ColorScheme cs) {
    final ins = _inspection!;
    final isValid = ins.isValid;
    return Card(
      color: isValid ? null : cs.errorContainer.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isValid ? Icons.verified : Icons.error_outline,
                  color: isValid ? Colors.green.shade700 : cs.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isValid
                        ? 'GIF 校验通过：$_selectedFileName'
                        : 'GIF 校验失败：$_selectedFileName',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (!isValid) ...[
              Text(
                '错误码：${ins.error?.name}\n原因：${ins.errorMessage}',
                style: TextStyle(
                  color: cs.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
            ],
            Wrap(
              spacing: 16,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (isValid && _selectedBytes != null)
                  Container(
                    width: 112,
                    height: 112,
                    decoration: BoxDecoration(
                      border: Border.all(color: cs.outlineVariant),
                      borderRadius: BorderRadius.circular(8),
                      color: const Color(0xFFE5E7EB),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Image.memory(
                      _selectedBytes!,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    ),
                  ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: SelectableText(
                    '字节大小：${ins.byteSize} bytes (${(ins.byteSize / (1024 * 1024)).toStringAsFixed(3)} MiB)\n'
                    '${isValid ? "版本：${ins.gifVersion}｜尺寸：${ins.width}×${ins.height}｜帧数：${ins.frameCount}｜总像素：${ins.totalDecodedPixels}｜透明通道：${ins.hasTransparency ? "是" : "否"}\n" : ""}'
                    '源文件 SHA-256：${ins.sha256Hex}\n'
                    '工作文件路径：${_selectedFilePath ?? "(无)"}',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActionsCard(
    ColorScheme cs, {
    required bool isWindows,
    required bool isMacOS,
    required bool isIOS,
    required bool isAndroid,
  }) {
    final rawLabel = isWindows
        ? '实验：复制注册格式 "GIF" 原始字节'
        : isAndroid
            ? '复制 GIF 原始字节 (ClipData image/gif)'
            : '复制 GIF 原始字节 (com.compuserve.gif)';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '步骤 2：剪贴板写入 / 读回比对 / 平台备用路径（语义严格分离）',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                FilledButton.icon(
                  onPressed: _busy ? null : _runCopyRawGifBytes,
                  icon: const Icon(Icons.gif_box),
                  label: Text(rawLabel),
                ),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _runReadAndVerifyClipboard,
                  icon: const Icon(Icons.fact_check),
                  label: const Text('读取剪贴板并比对 SHA-256'),
                ),
                if (isWindows)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _runCopyGifFile,
                    icon: const Icon(Icons.insert_drive_file_outlined),
                    label: const Text('备用：复制文件引用 (CF_HDROP)'),
                  ),
                if (isMacOS) ...[
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _runCopyGifFile,
                    icon: const Icon(Icons.insert_drive_file_outlined),
                    label: const Text('备用：复制文件引用 (public.file-url)'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _runMacExperimentalBoth,
                    icon: const Icon(Icons.science_outlined),
                    label: const Text('实验：fileURL + com.compuserve.gif'),
                  ),
                ],
                if (isIOS || isAndroid)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _runIosShareFile,
                    icon: Icon(isIOS ? Icons.ios_share : Icons.share),
                    label: const Text('备用：系统分享原始 GIF 文件'),
                  ),
                TextButton.icon(
                  onPressed: _busy ? null : _runInspectFormats,
                  icon: const Icon(Icons.list_alt),
                  label: const Text('查看当前剪贴板格式'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReadVerificationCard(ColorScheme cs, ClipboardReadResult res) {
    final passed =
        res.ok && (res.matchesExpectedHash ?? true) && (res.matchesExpectedBytes ?? true);
    return Card(
      color: passed
          ? Colors.green.withValues(alpha: 0.12)
          : cs.errorContainer.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: SelectableText(
          res.ok
              ? 'Layer 1 剪贴板自检结果：${passed ? "通过 (PASS)" : "失败 (MISMATCH)"}\n'
                  '读取格式：${res.formatFound}\n'
                  '读回长度：${res.byteSize} bytes\n'
                  '读回 SHA-256：${res.sha256Hex}\n'
                  '哈希一致：${res.matchesExpectedHash}｜逐字节一致：${res.matchesExpectedBytes}\n'
                  '当前剪贴板全部类型：${res.availableFormats.join(", ")}'
              : 'Layer 1 剪贴板自检失败：${res.errorCode}\n'
                  '原因：${res.errorMessage}\n'
                  '当前剪贴板全部类型：${res.availableFormats.join(", ")}',
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.45),
        ),
      ),
    );
  }

  Widget _buildKaomojiSanityCard(ColorScheme cs) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text(
              '颜文字纯文本通道（独立于 GIF）：',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            OutlinedButton(
              onPressed: () => _runCopyKaomoji('(╯°□°）╯︵ ┻━┻'),
              child: const Text('(╯°□°）╯︵ ┻━┻'),
            ),
            OutlinedButton(
              onPressed: () => _runCopyKaomoji('(｡•̀ᴗ-)✧'),
              child: const Text('(｡•̀ᴗ-)✧'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLogConsole(ColorScheme cs) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '验证日志（按时间倒序）',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(minHeight: 120, maxHeight: 260),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLowest,
                border: Border.all(color: cs.outlineVariant),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  _logs.join('\n'),
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                    height: 1.45,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
