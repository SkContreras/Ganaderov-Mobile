import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ganaderov/core/database/local_cipher.dart';
import 'package:ganaderov/core/database/offline_store.dart';
import 'package:ganaderov/core/sync/universal_sync.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'completion_test_fixtures.dart';

void main() {
  const user = completionUser,
      owner = completionOwner,
      project = completionProject;
  test('a large photo survives reopening SQLite and stays scoped to its account, project and ranch', () async {
    final directory = await Directory.systemTemp.createTemp('ganado-offline-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/ganaderov.sqlite');
    final key = LocalCipher.randomBytes(32);
    OfflineStore open() => OfflineStore(NativeDatabase(file), LocalCipher(key));
    final original = Uint8List(512 * 1024);
    for (var i = 0; i < original.length; i++) {
      original[i] = i % 251;
    }
    const path = '$owner/ternera/imagen';
    final writer = open();
    try {
      await writer.savePhotoOriginal(user, owner, project, path, original);
      final row = await writer
          .customSelect('SELECT payload FROM photo_originals')
          .getSingle();
      final payload = row.read<String>('payload');
      expect(payload, startsWith(LocalCipher.accountPrefix));
      expect(payload, isNot(contains(base64Encode(original.sublist(0, 120)))));
    } finally {
      await writer.close();
    }
    final reader = open();
    addTearDown(reader.close);
    expect(
      await reader.readPhotoOriginal('otro', owner, project, path),
      isNull,
    );
    expect(await reader.readPhotoOriginal(user, 'otro', project, path), isNull);
    expect(await reader.readPhotoOriginal(user, owner, 'otro', path), isNull);
    expect(
      await reader.readPhotoOriginal(user, owner, project, path),
      orderedEquals(original),
    );
  });

  test('a lost page only replays uncommitted changes, then reset fully replaces the prior ranch epoch', () async {
    final db = OfflineStore(
      NativeDatabase.memory(),
      LocalCipher(Uint8List(32)),
    );
    addTearDown(db.close);
    var epoch = 'one', head = 9;
    var failAfter = 7;
    final cursors = <int>[];
    final client = SupabaseClient(
      project,
      'sb_publishable_fixture',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        expect(request.url.path, endsWith('/rpc/sync_pull_changes'));
        final body = jsonDecode(request.body) as Map;
        expect(body['p_owner'], owner);
        final cursor = body['p_after'] as int;
        cursors.add(cursor);
        if (cursor == failAfter) throw http.ClientException('interrupted');
        final reset = body['p_epoch'] != null && body['p_epoch'] != epoch;
        final next = cursor < head ? cursor + 1 : cursor;
        final id = '$epoch-$next';
        return http.Response(
          jsonEncode(
            reset
                ? {'status': 'reset_required'}
                : {
                    'status': 'ok',
                    'protocolVersion': 1,
                    'epoch': epoch,
                    'head': head,
                    'nextCursor': next,
                    'hasMore': next < head,
                    'changes': [
                      if (cursor < head)
                        {
                          'revision': next,
                          'kind': 'animal',
                          'entity_id': id,
                          'deleted': false,
                          'record': {'animal_id': id, 'owner_id': owner},
                        },
                    ],
                  },
          ),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
    addTearDown(client.dispose);
    await completionSession(client);
    final sync = UniversalSync(client, db, project);
    await expectLater(
      sync.pull(user, owner),
      throwsA(isA<http.ClientException>()),
    );
    final checkpoint = await db.readMirror(user, owner, project);
    expect(checkpoint?['cursor'], 5);
    expect(checkpoint?['records'], hasLength(5));
    failAfter = -1;
    cursors.clear();
    final resumed = await sync.pull(user, owner);
    expect(cursors, [5, 6, 7, 8]);
    expect(resumed['records'], hasLength(9));
    expect(resumed['cursor'], 9);
    final stable = await sync.pull(user, owner);
    expect(stable, equals(resumed));
    epoch = 'two';
    head = 2;
    cursors.clear();
    final reset = await sync.pull(user, owner);
    expect(cursors, [9, 0, 1]);
    expect(reset['epoch'], 'two');
    expect((reset['records'] as List).map((r) => r['entity_id']), [
      'two-1',
      'two-2',
    ]);
    expect(await db.readMirror(user, owner, project), reset);
    expect(
      await db.commitMirror(user, owner, project, checkpoint, resumed),
      isFalse,
    );
    expect(await db.readMirror(user, owner, project), reset);
  });
}
