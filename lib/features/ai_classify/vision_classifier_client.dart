import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../core/models/meme_item.dart';
import 'ai_classify_config.dart';

/// Heuristic detector for uninformative auto-generated filenames (e.g. `IMG_4821`,
/// `dropped_173000`, `a9f3e1...`) so AI knows when a title should be refreshed.
bool looksLikeMessyAutoTitle(String title) {
  final t = title.trim();
  if (t.isEmpty) return true;
  return RegExp(
    r'^(img[_-]?\d+|image|gif|dropped[_-]?\d+|photo[_-]?\d+|mmexport\d+|wx_camera_\d+|[0-9a-f]{12,}|\d{6,})$',
    caseSensitive: false,
  ).hasMatch(t);
}

/// One proposed classification update returned by Scheme B (App Vision API).
class AiClassifySuggestion {
  const AiClassifySuggestion({
    required this.meme,
    required this.suggestedTitle,
    required this.suggestedCategory,
    required this.suggestedTags,
    this.note,
    this.errorMessage,
    this.selected = true,
  });

  final MemeRecord meme;
  final String suggestedTitle;
  final String suggestedCategory;
  final List<String> suggestedTags;
  final String? note;
  final String? errorMessage;
  final bool selected;

  bool get hasError => errorMessage != null && errorMessage!.isNotEmpty;

  bool get hasMeaningfulChange {
    if (hasError) return false;
    final titleChanged = suggestedTitle != meme.title;
    final catChanged = suggestedCategory != meme.category;
    final tagsChanged = suggestedTags.join(',') != meme.tags.join(',');
    return titleChanged || catChanged || tagsChanged;
  }

  AiClassifySuggestion copyWith({
    String? suggestedTitle,
    String? suggestedCategory,
    List<String>? suggestedTags,
    bool? selected,
  }) {
    return AiClassifySuggestion(
      meme: meme,
      suggestedTitle: suggestedTitle ?? this.suggestedTitle,
      suggestedCategory: suggestedCategory ?? this.suggestedCategory,
      suggestedTags: suggestedTags ?? this.suggestedTags,
      note: note,
      errorMessage: errorMessage,
      selected: selected ?? this.selected,
    );
  }
}

/// OpenAI-compatible Vision API client (Scheme B).
///
/// Works with Gemini OpenAI-compat, OpenAI GPT-4o-mini, SiliconFlow / DashScope
/// Qwen-VL, DeepSeek/Doubao vision gateways, and local Ollama.
class VisionClassifierClient {
  VisionClassifierClient({http.Client? httpClient})
      : _http = httpClient ?? http.Client();

  final http.Client _http;

  Uri _chatCompletionsUri(String baseUrl) {
    final trimmed = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.endsWith('/chat/completions')) {
      return Uri.parse(trimmed);
    }
    return Uri.parse('$trimmed/chat/completions');
  }

  Map<String, String> _headers(AiClassifySettings settings) {
    final headers = <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
    };
    if (settings.apiKey.trim().isNotEmpty) {
      headers['Authorization'] = 'Bearer ${settings.apiKey.trim()}';
    }
    return headers;
  }

  bool _isGoogleGeminiEndpoint(String baseUrl) {
    final host = Uri.tryParse(baseUrl.trim())?.host.toLowerCase() ?? '';
    return host.contains('generativelanguage.googleapis.com') ||
        host.contains('aiplatform.googleapis.com');
  }

  Future<http.Response> _postChatWithCompatFallback({
    required AiClassifySettings settings,
    required Map<String, dynamic> baseBody,
    required bool preferJsonObject,
    required Duration timeout,
  }) async {
    final uri = _chatCompletionsUri(settings.baseUrl);
    final headers = _headers(settings);
    final enhanced = Map<String, dynamic>.from(baseBody);
    var hasExtras = false;

    if (preferJsonObject) {
      enhanced['response_format'] = const <String, dynamic>{'type': 'json_object'};
      hasExtras = true;
    }
    if (_isGoogleGeminiEndpoint(settings.baseUrl)) {
      enhanced['reasoning_effort'] = 'low';
      hasExtras = true;
    }

    final resp = await _http
        .post(uri, headers: headers, body: jsonEncode(enhanced))
        .timeout(timeout);

    // Some third-party relays or local models reject `response_format` or
    // `reasoning_effort` with HTTP 400. Automatically retry with the clean
    // baseline OpenAI payload so compatibility is never broken.
    if (resp.statusCode == 400 && hasExtras) {
      return _http
          .post(uri, headers: headers, body: jsonEncode(baseBody))
          .timeout(timeout);
    }
    return resp;
  }

  Future<({bool ok, String message})> testConnection(
    AiClassifySettings settings,
  ) async {
    if (!settings.isAppApiConfigured) {
      return (ok: false, message: '请先填写完整的 Base URL、模型名与 API Key。');
    }

    try {
      final resp = await _postChatWithCompatFallback(
        settings: settings,
        preferJsonObject: false,
        timeout: const Duration(seconds: 25),
        baseBody: {
          'model': settings.model.trim(),
          'max_tokens': 512,
          'temperature': 0,
          'messages': [
            {
              'role': 'user',
              'content': '请只回复 JSON：{"ok":true}',
            },
          ],
        },
      );

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return (ok: true, message: '连接成功（HTTP ${resp.statusCode}），模型 ${settings.model.trim()} 可用。');
      }
      return (
        ok: false,
        message: '连接失败（HTTP ${resp.statusCode}）：${_shortErrorBody(resp.body)}',
      );
    } catch (e) {
      return (ok: false, message: '网络请求失败：$e');
    }
  }

  Future<AiClassifySuggestion> classifyMeme({
    required MemeRecord meme,
    required List<String> existingCategories,
    required AiClassifySettings settings,
    Uint8List? imagePngBytes,
  }) async {
    final categories = existingCategories.where((c) => c.trim().isNotEmpty).toList();
    final categoryInstruction = settings.allowNewCategories
        ? '优先从现有分类中选择：${categories.join("、")}；若都不贴切，可新建一个 2~6 字简短中文分类。'
        : '必须严格从以下现有分类中选一个最贴切的：${categories.join("、")}（禁止自造新分类名）。';

    final systemPrompt = '''
你是私人表情包库 ovolite 的智能分类助手。请根据图片（或颜文字）的主体、情绪、动作和文字梗，返回严格 JSON（不要输出 Markdown 代码块或多余解释）：
{
  "title": "2~12字生动好搜的中文名称",
  "category": "分类名",
  "tags": ["标签1", "标签2", "标签3", "标签4"]
}
规则：
1. $categoryInstruction
2. tags 给 3~6 个简短中文搜索关键词（包含角色/动物、情绪/动作、适用场景，每个 1~6 字，去重）。
3. 严禁胡编不存在的文字；只输出合法 JSON 对象。
''';

    final List<Map<String, dynamic>> messages;
    if (meme.isKaomoji) {
      messages = [
        {'role': 'system', 'content': systemPrompt},
        {
          'role': 'user',
          'content':
              '请为这条颜文字分类并起名：\n颜文字：${meme.textContent ?? ""}\n原名称：${meme.title}\n当前分类：${meme.category.isEmpty ? "未分类" : meme.category}',
        },
      ];
    } else {
      if (imagePngBytes == null || imagePngBytes.isEmpty) {
        return AiClassifySuggestion(
          meme: meme,
          suggestedTitle: meme.title,
          suggestedCategory: meme.category,
          suggestedTags: meme.tags,
          errorMessage: '无法提取该 GIF 的视觉预览帧（可能本地原图尚未缓存）。',
          selected: false,
        );
      }

      final b64 = base64Encode(imagePngBytes);
      final frameDesc = settings.use4FrameCollage && (meme.frameCount ?? 1) > 1
          ? '这张图是将动态 GIF 按时间顺序（左上→右上→左下→右下）抽取的 4 帧关键帧拼图，请综合动作变化与字幕理解含义。'
          : '这是该 GIF 表情包的预览画面。';

      messages = [
        {'role': 'system', 'content': systemPrompt},
        {
          'role': 'user',
          'content': [
            {
              'type': 'text',
              'text':
                  '$frameDesc\n原文件名/标题：${meme.title}\n当前分类：${meme.category.isEmpty ? "未分类" : meme.category}\n请输出严格 JSON。',
            },
            {
              'type': 'image_url',
              'image_url': {
                'url': 'data:image/png;base64,$b64',
              },
            },
          ],
        },
      ];
    }

    try {
      final resp = await _postChatWithCompatFallback(
        settings: settings,
        preferJsonObject: true,
        timeout: const Duration(seconds: 60),
        baseBody: {
          'model': settings.model.trim(),
          'temperature': 0.2,
          // Keep generous budget so thinking/reasoning models (e.g. Gemini 3.5 Flash)
          // never exhaust max_tokens during internal reasoning and truncate JSON.
          'max_tokens': 2048,
          'messages': messages,
        },
      );

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return AiClassifySuggestion(
          meme: meme,
          suggestedTitle: meme.title,
          suggestedCategory: meme.category,
          suggestedTags: meme.tags,
          errorMessage: 'API 错误（HTTP ${resp.statusCode}）：${_shortErrorBody(resp.body)}',
          selected: false,
        );
      }

      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      final content = _extractAssistantText(decoded);
      final finishReason = _extractFinishReason(decoded);
      final parsed = parseModelJsonPayload(content);
      if (parsed == null) {
        final reasonNote = finishReason == 'length' ? '（输出被长度上限截断）' : '';
        return AiClassifySuggestion(
          meme: meme,
          suggestedTitle: meme.title,
          suggestedCategory: meme.category,
          suggestedTags: meme.tags,
          errorMessage: '模型返回无法解析为 JSON$reasonNote：$content',
          selected: false,
        );
      }

      final rawTitle = normalizeTitle(parsed['title']?.toString() ?? '');
      var rawCat = normalizeCategory(parsed['category']?.toString() ?? '');
      final rawTags = _parseTagsField(parsed['tags']);

      if (!settings.allowNewCategories &&
          rawCat.isNotEmpty &&
          !categories.contains(rawCat)) {
        // Snap unknown category back to closest matching existing category or keep existing.
        final fuzzy = categories.firstWhere(
          (c) => c.contains(rawCat) || rawCat.contains(c),
          orElse: () => meme.category.isNotEmpty
              ? meme.category
              : (categories.isNotEmpty ? categories.last : ''),
        );
        rawCat = fuzzy;
      }

      // Respect "only fill empty / messy fields" when onlyUnclassified is enabled.
      final nextTitle = rawTitle.isNotEmpty &&
              (!settings.onlyUnclassified || looksLikeMessyAutoTitle(meme.title))
          ? rawTitle
          : meme.title;
      final nextCat = rawCat.isNotEmpty &&
              (!settings.onlyUnclassified || meme.category.trim().isEmpty)
          ? rawCat
          : meme.category;
      final nextTags = rawTags.isNotEmpty
          ? (settings.onlyUnclassified && meme.tags.isNotEmpty
              ? normalizeTags([...meme.tags, ...rawTags])
              : rawTags)
          : meme.tags;

      final suggestion = AiClassifySuggestion(
        meme: meme,
        suggestedTitle: nextTitle,
        suggestedCategory: nextCat,
        suggestedTags: nextTags,
      );
      return suggestion.copyWith(selected: suggestion.hasMeaningfulChange);
    } catch (e) {
      return AiClassifySuggestion(
        meme: meme,
        suggestedTitle: meme.title,
        suggestedCategory: meme.category,
        suggestedTags: meme.tags,
        errorMessage: '调用异常：$e',
        selected: false,
      );
    }
  }

  static String _extractFinishReason(dynamic decoded) {
    if (decoded is Map<String, dynamic>) {
      final choices = decoded['choices'];
      if (choices is List && choices.isNotEmpty && choices.first is Map) {
        return (choices.first as Map)['finish_reason']?.toString() ?? '';
      }
    }
    return '';
  }

  static String _extractAssistantText(dynamic decoded) {
    if (decoded is Map<String, dynamic>) {
      final choices = decoded['choices'];
      if (choices is List && choices.isNotEmpty) {
        final first = choices.first;
        if (first is Map && first['message'] is Map) {
          final content = (first['message'] as Map)['content'];
          if (content is String) return content;
          if (content is List) {
            return content
                .whereType<Map>()
                .map((p) => p['text']?.toString() ?? '')
                .join('\n');
          }
        }
      }
    }
    return '';
  }

  static Map<String, dynamic>? parseModelJsonPayload(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // 1. Direct JSON object
    try {
      final direct = jsonDecode(trimmed);
      if (direct is Map<String, dynamic>) return direct;
    } catch (_) {}

    // 2. Strip ```json ... ``` markdown fences or surrounding prose
    final start = trimmed.indexOf('{');
    final end = trimmed.lastIndexOf('}');
    if (start >= 0 && end > start) {
      try {
        final slice = jsonDecode(trimmed.substring(start, end + 1));
        if (slice is Map<String, dynamic>) return slice;
      } catch (_) {}
    }
    return null;
  }

  static List<String> _parseTagsField(dynamic raw) {
    if (raw is List) {
      return normalizeTags(raw.map((e) => e.toString()));
    }
    if (raw is String) {
      return parseTagInput(raw);
    }
    return const <String>[];
  }

  static String _shortErrorBody(String body) {
    try {
      final decoded = jsonDecode(body);
      final target = decoded is List && decoded.isNotEmpty ? decoded.first : decoded;
      if (target is Map) {
        final err = target['error'];
        if (err is Map && err['message'] != null) {
          final msg = err['message'].toString().trim().replaceAll(RegExp(r'\s+'), ' ');
          if (msg.isNotEmpty) {
            return msg.length <= 260 ? msg : '${msg.substring(0, 260)}...';
          }
        }
        if (target['message'] != null) {
          final msg = target['message'].toString().trim().replaceAll(RegExp(r'\s+'), ' ');
          if (msg.isNotEmpty) {
            return msg.length <= 260 ? msg : '${msg.substring(0, 260)}...';
          }
        }
      }
    } catch (_) {}
    final clean = body.trim().replaceAll(RegExp(r'\s+'), ' ');
    return clean.length <= 220 ? clean : '${clean.substring(0, 220)}...';
  }
}
