part of 'supabase_inventory_repository.dart';

extension BackupOperations on SupabaseInventoryRepository {
  Future<void> _checkBackupScope(
    InventorySnapshot s, {
    required bool importing,
  }) async {
    if (importing) checkBackupOwner(s);
    if (!s.canManage) {
      throw StateError('Conéctate con una cuenta administradora.');
    }
    final context = await _photoContext(s, write: true);
    if (importing && context['role'] != 'owner') {
      throw StateError('Se requiere al propietario.');
    }
  }

  Future<Uint8List> exportBackup(InventorySnapshot s) async {
    await _checkBackupScope(s, importing: false);
    final history = await journeys(s);
    if (s.operationStates.isNotEmpty ||
        s.photoSyncStates.isNotEmpty ||
        history.any((j) => j.syncState != null)) {
      throw StateError(
        'Sincroniza y revisa los cambios pendientes antes de exportar.',
      );
    }
    final photos = <Json>[],
        animals = <Json>[],
        events = <Json>[],
        forecasts = <Json>[],
        deleted = <Json>[];
    final payload = <String, dynamic>{
      'format': 'ganadero-backup',
      'version': 1,
      'ownerId': s.ownerId,
      'projectUrl': project,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'animals': animals,
      'events': events,
      'forecasts': forecasts,
      'photos': photos,
      'deletedAnimals': deleted,
      'journeys': [for (final j in history) j.payload],
      if (s.config.isNotEmpty) 'animalSettings': s.config,
    };
    var size = 0;
    for (final row in s.records) {
      if (row['deleted_at'] != null) continue;
      final data = row['payload'] as Json;
      animals.add(data['animal'] as Json);
      events.addAll((data['events'] as List? ?? []).cast<Json>());
      forecasts.addAll((data['forecasts'] as List? ?? []).cast<Json>());
      final id = row['animal_id'] as String;
      final stored = (data['photos'] as List? ?? []).cast<Json>();
      final originals = AnimalPhoto.fromSnapshot(s, id);
      if (originals.length != stored.length) {
        throw StateError(
          'Hay fotos sin una ruta válida. No se creó una copia parcial.',
        );
      }
      for (final photo in originals) {
        final meta = stored.singleWhere((p) => p['id'] == photo.id);
        final bytes = await readPhoto(s, id, photo);
        final mime = imageMime(bytes);
        if (mime == null) throw StateError('Fotografía inválida.');
        size += ((bytes.length + 2) ~/ 3) * 4;
        if (size > backupLimit) {
          throw StateError(
            'Las imágenes superan los 64 MB permitidos por la web.',
          );
        }
        photos.add({
          'id': photo.id,
          'animalId': id,
          'mime': mime,
          'name': photo.name,
          'primary': photo.primary,
          ...photo.crop.changes(id),
          'createdAt': meta['createdAt'],
          'data': 'data:$mime;base64,${base64Encode(bytes)}',
        });
      }
    }
    String? last;
    while (true) {
      var query = client
          .from('animal_sync_records')
          .select('animal_id,deleted_at')
          .eq('owner_id', s.ownerId)
          .not('deleted_at', 'is', null);
      if (last != null) query = query.gt('animal_id', last);
      final page = await query.order('animal_id').limit(200);
      if (page.isEmpty) break;
      for (final row in page) {
        deleted.add({'id': row['animal_id'], 'deletedAt': row['deleted_at']});
      }
      last = page.last['animal_id'] as String;
    }
    await _checkBackupScope(s, importing: false);
    validateBackupCollections(payload);
    final bytes = utf8.encode(jsonEncode(payload));
    if (bytes.length > backupLimit) {
      throw StateError('La copia supera los 64 MB admitidos al importar.');
    }
    return bytes;
  }

  Future<BackupReview> inspectBackup(
    InventorySnapshot s,
    BackupItem item,
  ) async {
    await _checkBackupScope(s, importing: true);
    final remote = await _universal.entity(
      s.userId,
      s.ownerId,
      item.kind,
      item.id,
    );
    return reviewBackup(s, item, remote);
  }

  Future<void> restoreItem(
    InventorySnapshot s,
    BackupReview review,
    String reason, {
    Set<String>? fields,
  }) async {
    final item = review.item;
    final current = await inspectBackup(s, item);
    if (!sameConflictValue(current.remote, review.remote) ||
        current.steps.isEmpty) {
      throw StateError('Los datos cambiaron. Vuelve a revisar la copia.');
    }
    final plan = current.selectedSteps(fields);
    void verify() => captureScope(s, manager: true);
    await store!.transaction(() async {
      verify();
      if (await localPredecessor(s, item.kind, item.id) != null) {
        throw StateError(
          'Actualiza y sincroniza antes de recuperar este registro.',
        );
      }
      final parent = item.data['animalId'];
      if (parent is String &&
          await localPredecessor(s, 'animal', parent) != null) {
        throw StateError('Sincroniza primero la ficha del animal.');
      }
      if (item.kind == 'photo') {
        final changes = await store!.photoChanges(s.userId, s.ownerId, project);
        if (changes.any(
          (c) =>
              ((c['operation'] as Map)['changes'] as Map)['animalId'] ==
                  parent &&
              c['state'] != 'archived',
        )) {
          throw StateError(
            'Sincroniza la galería antes de importar otra foto.',
          );
        }
      }
      String? previous;
      for (final step in plan) {
        final changes = {...step.changes};
        if (step.action == 'event.update') {
          if (reason.trim().isEmpty || reason.length > 500) {
            throw StateError('Indica un motivo para la corrección.');
          }
          changes['reason'] = reason.trim();
        }
        final original = step.action == 'photo.create'
            ? originalBytes(item.data)
            : null;
        if (original != null) {
          await store!.savePhotoOriginal(
            s.userId,
            s.ownerId,
            project,
            '${s.ownerId}/$parent/${item.id}',
            original,
            verify: verify,
          );
        }
        previous = await _universal.enqueue(
          s.userId,
          s.ownerId,
          step.action,
          item.id,
          changes,
          revision: previous == null && !step.action.endsWith('.create')
              ? current.remote['revision'] as int
              : null,
          dependencies: [?previous],
          revisionFrom: previous,
          attachment: original == null ? null : base64Encode(original),
          reviewedPhoto: item.kind == 'photo',
          verifyCapture: verify,
        );
      }
      verify();
    });
    await syncEvents(manual: true);
  }
}
