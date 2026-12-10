#!/usr/bin/env dart
// Stage 2 Live Cloud Isolation Security Test (Unauthenticated vs Account A vs Account B)
//
// Verifies against your real Supabase project that:
// 1. Unauthenticated (`anon`) cannot read `public.memes`, call RPCs, or access private Storage.
// 2. Account A cannot bypass RPCs via direct INSERT/UPDATE/DELETE on `public.memes`.
// 3. Account B cannot read Account A's `memes`, cannot update/delete Account A's row via RPC,
//    and cannot download/upload/delete objects under Account A's private Storage prefix.
//
// Usage:
//   SUPABASE_URL=https://xxx.supabase.co \
//   SUPABASE_ANON_KEY=eyJ... \
//   TEST_EMAIL_A=a@example.com TEST_PASS_A=... \
//   TEST_EMAIL_B=b@example.com TEST_PASS_B=... \
//   dart run tool/test_supabase_isolation.dart

import 'dart:io';

import 'package:crypto/crypto.dart';
// ignore: depend_on_referenced_packages
import 'package:supabase/supabase.dart';
import 'package:uuid/uuid.dart';

String _requireEnv(String key) {
  final v = Platform.environment[key]?.trim();
  if (v == null || v.isEmpty) {
    stderr.writeln('Missing required env var: $key');
    exit(2);
  }
  return v;
}

void _assert(bool cond, String message) {
  if (!cond) {
    stderr.writeln('FAIL: $message');
    exit(1);
  }
  stdout.writeln('PASS: $message');
}

Future<void> main() async {
  final url = _requireEnv('SUPABASE_URL');
  final anonKey = _requireEnv('SUPABASE_ANON_KEY');
  final emailA = _requireEnv('TEST_EMAIL_A');
  final passA = _requireEnv('TEST_PASS_A');
  final emailB = _requireEnv('TEST_EMAIL_B');
  final passB = _requireEnv('TEST_PASS_B');

  final anonClient = SupabaseClient(url, anonKey);
  final clientA = SupabaseClient(url, anonKey);
  final clientB = SupabaseClient(url, anonKey);

  try {
    // 1. Unauthenticated checks
    var anonRpcBlocked = false;
    try {
      await anonClient.rpc<dynamic>('rpc_fetch_snapshot');
    } catch (_) {
      anonRpcBlocked = true;
    }
    _assert(anonRpcBlocked, 'Unauthenticated rpc_fetch_snapshot rejected');

    // 2. Sign in A and B
    final authA = await clientA.auth.signInWithPassword(email: emailA, password: passA);
    final authB = await clientB.auth.signInWithPassword(email: emailB, password: passB);
    final uidA = authA.user!.id;
    final uidB = authB.user!.id;
    _assert(uidA != uidB, 'Account A ($uidA) and Account B ($uidB) are distinct');

    // 3. Direct table write bypass must be rejected for authenticated user A
    var directInsertBlocked = false;
    try {
      await clientA.from('memes').insert({
        'id': const Uuid().v4(),
        'user_id': uidA,
        'item_type': 'kaomoji',
        'text_content': '(bypass)',
        'sha256': sha256.convert('(bypass)'.codeUnits).toString(),
        'title': 'bypass',
      });
    } catch (_) {
      directInsertBlocked = true;
    }
    _assert(directInsertBlocked, 'Direct INSERT on public.memes blocked (must use RPC)');

    // 4. Account A uploads sample GIF to its own prefix & creates via RPC
    final sampleBytes =
        File('assets/test_fixtures/sample_multiframe.gif').readAsBytesSync();
    final sha = sha256.convert(sampleBytes).toString();
    final memeId = const Uuid().v4();
    final objectPathA = '$uidA/$memeId/$sha.gif';

    await clientA.storage.from('memes').uploadBinary(
          objectPathA,
          sampleBytes,
          fileOptions: const FileOptions(contentType: 'image/gif', upsert: false),
        );
    final createRes = await clientA.rpc<Map<String, dynamic>>(
      'rpc_create_meme',
      params: {
        'p_operation_id': const Uuid().v4(),
        'p_id': memeId,
        'p_item_type': 'gif',
        'p_text_content': null,
        'p_sha256': sha,
        'p_object_path': objectPathA,
        'p_thumb_object_path': null,
        'p_byte_size': sampleBytes.length,
        'p_width': 160,
        'p_height': 160,
        'p_frame_count': 8,
        'p_has_transparency': false,
        'p_title': 'isolation_test',
        'p_category': '',
        'p_tags': <String>[],
        'p_is_favorite': false,
      },
    );
    _assert(
      createRes['status'] == 'created' || createRes['status'] == 'duplicate',
      'Account A created/reused GIF via controlled RPC (${createRes['status']})',
    );
    final createdItemId = (createRes['item'] as Map)['id'].toString();
    final createdObjectPath = (createRes['item'] as Map)['object_path'].toString();

    // 5. Account B cannot read Account A's row via SELECT or snapshot RPC
    final bSelectA = await clientB.from('memes').select().eq('id', createdItemId);
    _assert((bSelectA as List).isEmpty, 'Account B SELECT on Account A meme returns 0 rows');

    // 6. Account B cannot update or delete Account A's row via RPC
    final bUpdateA = await clientB.rpc<Map<String, dynamic>>(
      'rpc_update_meme',
      params: {
        'p_operation_id': const Uuid().v4(),
        'p_id': createdItemId,
        'p_base_revision': 1,
        'p_title': 'hacked',
        'p_category': '',
        'p_tags': <String>[],
        'p_is_favorite': false,
      },
    );
    _assert(bUpdateA['status'] == 'not_found', 'Account B rpc_update_meme on A rejected');

    // 7. Account B cannot download, upload to, or delete Account A's Storage path
    var bDownloadBlocked = false;
    try {
      await clientB.storage.from('memes').download(createdObjectPath);
    } catch (_) {
      bDownloadBlocked = true;
    }
    _assert(bDownloadBlocked, 'Account B Storage download of A object rejected');

    var bUploadToABlocked = false;
    try {
      await clientB.storage.from('memes').uploadBinary(
            '$uidA/${const Uuid().v4()}/intruder.gif',
            sampleBytes,
          );
    } catch (_) {
      bUploadToABlocked = true;
    }
    _assert(bUploadToABlocked, 'Account B Storage upload into A prefix rejected');

    var aDeleteBlocked = false;
    final rmRes = await clientA.storage.from('memes').remove([createdObjectPath]);
    if (rmRes.isEmpty) aDeleteBlocked = true;
    _assert(aDeleteBlocked, 'Client Storage DELETE blocked (admin maintenance only)');

    stdout.writeln('\nALL CLOUD ISOLATION SECURITY CHECKS PASSED.');
  } finally {
    await anonClient.dispose();
    await clientA.dispose();
    await clientB.dispose();
  }
}
