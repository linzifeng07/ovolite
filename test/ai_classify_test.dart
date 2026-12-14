import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memesync/app/theme.dart';
import 'package:memesync/core/models/meme_item.dart';
import 'package:memesync/features/ai_classify/ai_classify_config.dart';
import 'package:memesync/features/ai_classify/vision_classifier_client.dart';

MemeRecord _sampleGif({
  String title = 'IMG_4821',
  String category = '',
  List<String> tags = const [],
}) {
  final now = DateTime.now().toUtc();
  return MemeRecord(
    id: 'test-gif-1',
    itemType: MemeItemType.gif,
    sha256: 'a' * 64,
    byteSize: 4096,
    width: 240,
    height: 240,
    frameCount: 12,
    hasTransparency: false,
    title: title,
    category: category,
    tags: tags,
    isFavorite: false,
    revision: 1,
    createdAt: now,
    updatedAt: now,
    localModifiedAt: now,
    syncState: MemeSyncState.synced,
    downloadState: MemeDownloadState.cached,
  );
}

void main() {
  group('AiClassifySettings priority & switches (Scheme B + Scheme A)', () {
    test('defaults to Scheme B > Scheme A with both enabled', () {
      const settings = AiClassifySettings(apiKey: 'sk-test');
      expect(settings.primaryProvider, AiClassifyProviderKind.appVisionApi);
      expect(settings.secondaryProvider, AiClassifyProviderKind.museBridge);
      expect(settings.appApiEnabled, isTrue);
      expect(settings.museBridgeEnabled, isTrue);
      expect(
        settings.resolveActiveProvider(cloudSignedIn: true),
        AiClassifyProviderKind.appVisionApi,
      );
    });

    test('falls back cleanly to Scheme A when Scheme B switch is OFF', () {
      const settings = AiClassifySettings(
        appApiEnabled: false,
        museBridgeEnabled: true,
        primaryProvider: AiClassifyProviderKind.appVisionApi,
        apiKey: 'sk-test',
      );
      expect(
        settings.resolveActiveProvider(cloudSignedIn: true),
        AiClassifyProviderKind.museBridge,
      );
      expect(
        settings.resolveActiveProvider(cloudSignedIn: false),
        isNull,
      );
    });

    test('respects swapped priority (A > B) and independent toggles', () {
      const settings = AiClassifySettings(
        appApiEnabled: true,
        museBridgeEnabled: true,
        primaryProvider: AiClassifyProviderKind.museBridge,
        apiKey: 'sk-test',
      );
      expect(
        settings.resolveActiveProvider(cloudSignedIn: true),
        AiClassifyProviderKind.museBridge,
      );
      // When offline / not signed in, falls back automatically to enabled Scheme B.
      expect(
        settings.resolveActiveProvider(cloudSignedIn: false),
        AiClassifyProviderKind.appVisionApi,
      );
      // Both switched OFF -> returns null.
      final bothOff = settings.copyWith(
        appApiEnabled: false,
        museBridgeEnabled: false,
      );
      expect(bothOff.resolveActiveProvider(cloudSignedIn: true), isNull);
    });
  });

  group('VisionClassifierClient OpenAI-compatible parsing & guardrails', () {
    test('parses fenced JSON, enforces existing categories, and refreshes messy filenames', () async {
      final mockHttp = MockClient((req) async {
        expect(req.url.toString(), 'https://api.example.com/v1/chat/completions');
        expect(req.headers['Authorization'], 'Bearer sk-mock');
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content':
                        '```json\n{"title":"委屈小猫点头","category":"小猫猫","tags":["猫猫","委屈","点头"]}\n```',
                  },
                },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final client = VisionClassifierClient(httpClient: mockHttp);
      const settings = AiClassifySettings(
        baseUrl: 'https://api.example.com/v1',
        model: 'gpt-4o-mini',
        apiKey: 'sk-mock',
        allowNewCategories: false,
        onlyUnclassified: true,
      );

      final res = await client.classifyMeme(
        meme: _sampleGif(title: 'IMG_4821', category: '', tags: const []),
        existingCategories: const ['猫猫', '动漫', '搞笑', '日常'],
        settings: settings,
        imagePngBytes: Uint8List.fromList([1, 2, 3, 4]),
      );

      expect(res.hasError, isFalse);
      expect(res.suggestedTitle, '委屈小猫点头');
      // Snapped "小猫猫" -> existing "猫猫" because allowNewCategories == false
      expect(res.suggestedCategory, '猫猫');
      expect(res.suggestedTags, ['猫猫', '委屈', '点头']);
      expect(res.selected, isTrue);
    });

    test('preserves manual title & category when onlyUnclassified is true', () async {
      final mockHttp = MockClient((req) async {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content':
                        '{"title":"AI乱改名","category":"搞笑","tags":["新标签"]}',
                  },
                },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final client = VisionClassifierClient(httpClient: mockHttp);
      const settings = AiClassifySettings(
        baseUrl: 'https://api.example.com/v1',
        model: 'gpt-4o-mini',
        apiKey: 'sk-mock',
        onlyUnclassified: true,
      );

      final res = await client.classifyMeme(
        meme: _sampleGif(
          title: '我最爱的猫',
          category: '猫猫',
          tags: const ['可爱'],
        ),
        existingCategories: const ['猫猫', '搞笑'],
        settings: settings,
        imagePngBytes: Uint8List.fromList([1, 2, 3, 4]),
      );

      expect(res.suggestedTitle, '我最爱的猫');
      expect(res.suggestedCategory, '猫猫');
      expect(res.suggestedTags, ['可爱', '新标签']);
    });

    test('normalizes complex Kaomoji ₌᳐⦁֊⦁₌᳐ without dropping Vedic combining marks', () {
      const catKaomoji = '₌᳐⦁֊⦁₌᳐';
      final normalized = normalizeKaomoji(catKaomoji);
      expect(normalized, catKaomoji);
      expect(normalized.runes.toList(), [0x208C, 0x1CD0, 0x2981, 0x058A, 0x2981, 0x208C, 0x1CD0]);
    });

    test('extracts readable error message from Gemini array-wrapped HTTP 404 payload', () async {
      final mockHttp = MockClient((req) async {
        return http.Response(
          '[{"error":{"code":404,"message":"This model models/gemini-2.5-flash-lite is no longer available. Use gemini-3.5-flash-lite."}}]',
          404,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final client = VisionClassifierClient(httpClient: mockHttp);
      final res = await client.testConnection(
        const AiClassifySettings(
          baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
          model: 'gemini-2.5-flash-lite',
          apiKey: 'AQ.mock-key',
        ),
      );
      expect(res.ok, isFalse);
      expect(res.message, contains('HTTP 404'));
      expect(res.message, contains('gemini-3.5-flash-lite'));
    });

    test('uses json_object + reasoning_effort=low + 2048 max_tokens for Gemini and falls back on HTTP 400', () async {
      final seenPayloads = <Map<String, dynamic>>[];
      final mockHttp = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        seenPayloads.add(body);
        if (seenPayloads.length == 1) {
          // Simulate a strict relay rejecting response_format / reasoning_effort
          return http.Response('{"error":{"message":"unknown param"}}', 400);
        }
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'finish_reason': 'stop',
                  'message': {
                    'content': '{"title":"委屈小猫","category":"猫猫","tags":["猫猫","委屈"]}',
                  },
                },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final client = VisionClassifierClient(httpClient: mockHttp);
      final res = await client.classifyMeme(
        meme: _sampleGif(title: 'IMG_1001', category: '', tags: const []),
        existingCategories: const ['猫猫', '日常'],
        settings: const AiClassifySettings(
          baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
          model: 'gemini-3.5-flash',
          apiKey: 'AQ.mock-key',
        ),
        imagePngBytes: Uint8List.fromList([1, 2, 3]),
      );

      expect(res.hasError, isFalse);
      expect(res.suggestedCategory, '猫猫');
      expect(seenPayloads.length, 2);
      expect(seenPayloads.first['max_tokens'], 2048);
      expect(seenPayloads.first['reasoning_effort'], 'low');
      expect((seenPayloads.first['response_format'] as Map)['type'], 'json_object');
      // Fallback retry stripped extra params while keeping generous max_tokens
      expect(seenPayloads.last.containsKey('response_format'), isFalse);
      expect(seenPayloads.last.containsKey('reasoning_effort'), isFalse);
      expect(seenPayloads.last['max_tokens'], 2048);
    });
  });

  group('MemeSyncTheme Chip contrast in Light and Dark modes', () {
    for (final entry in <String, (ThemeData, MemeSyncPalette)>{
      'light': (MemeSyncTheme.light(), MemeSyncPalette.light),
      'dark': (MemeSyncTheme.dark(), MemeSyncPalette.dark),
    }.entries) {
      testWidgets(
        'selected FilterChip & ChoiceChip render readable onAccent label in ${entry.key} mode',
        (tester) async {
          final (theme, palette) = entry.value;
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: Wrap(
                  children: [
                    FilterChip(
                      label: const Text('已选中筛选'),
                      selected: true,
                      onSelected: (_) {},
                    ),
                    FilterChip(
                      label: const Text('未选中筛选'),
                      selected: false,
                      onSelected: (_) {},
                    ),
                    ChoiceChip(
                      label: const Text('已选中标签'),
                      selected: true,
                      onSelected: (_) {},
                    ),
                  ],
                ),
              ),
            ),
          );

          Color resolvedLabelColor(String text) {
            final textElement = tester.element(find.text(text));
            return DefaultTextStyle.of(textElement).style.color!;
          }

          expect(resolvedLabelColor('已选中筛选'), palette.onAccent);
          expect(resolvedLabelColor('未选中筛选'), palette.textPrimary);
          expect(resolvedLabelColor('已选中标签'), palette.onAccent);
          expect(theme.chipTheme.checkmarkColor, palette.onAccent);
        },
      );
    }
  });
}
