import 'dart:typed_data';

import '../../analysis/domain/productive_analysis.dart';

import 'dart:convert';

import '../../../core/sync/universal_sync.dart';
import '../../../core/sync/manual_resolution.dart';

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../core/database/offline_store.dart';
import '../../../core/sync/event_outbox.dart';
import '../../../core/sync/event_protocol.dart';

import 'dart:math' as math;

import '../domain/animal_photos.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/inventory.dart';
import '../../journeys/domain/journey.dart';
import '../domain/event_draft.dart';
import '../domain/animal_registration.dart';
import '../domain/animal_form_config.dart';

import 'package:uuid/uuid.dart';

import '../domain/local_changes.dart';
import '../../settings/domain/animal_configuration.dart';

import '../../settings/domain/ranch_backup.dart';
part 'inventory_operations.dart';
part 'backup_operations.dart';

class SupabaseInventoryRepository
    implements
        InventoryRepository,
        AnimalRegistration,
        GalleryCapture,
        OfflineInventory,
        AnimalWriter,
        AnimalLifecycleWriter,
        AnimalPhotos,
        AnimalPhotoRemoval,
        AnimalPhotoFraming,
        OfflineAnimalPhotos,
        AnimalEventWriter,
        HistoricalEventWriter,
        RanchConfigurationWriter,
        JourneyRepository,
        ExtendedJourneyRepository,
        JourneyQueue,
        OutboxAccess,
        ConflictAccess,
        AnalysisPreferences,
        ForecastWriter {
  SupabaseInventoryRepository(
    this.client, {
    this.store,
    this.onSynced,
    this.eventRpcEnabled = false,
    this.journeyRpcEnabled = false,
    this.universalEnabled = false,
    this.incrementalEnabled = false,
    this.project = '',
  });
  final bool universalEnabled, incrementalEnabled;
  final String project;
  String? _activePhotoOwner;
  String? _activePhotoRole;
  UniversalSync get _universal => UniversalSync(
    client,
    store ?? (throw StateError('Almacenamiento no disponible')),
    project,
  );
  Future<void> queueOperation(
    InventorySnapshot s,
    String action,
    String id,
    Map<String, dynamic> changes, {
    int? revision,
    String? attachment,
    List<String> dependencies = const [],
    String? revisionFrom,
    String? operationId,
  }) async {
    if (!universalEnabled ||
        s.status != 'active' ||
        s.userId != client.auth.currentUser?.id) {
      throw StateError('Operación no disponible');
    }
    await _universal.enqueue(
      s.userId,
      s.ownerId,
      action,
      id,
      changes,
      revision: revision,
      attachment: attachment,
      dependencies: dependencies,
      revisionFrom: revisionFrom,
      operationId: operationId,
    );
    if (!s.offline) unawaited(syncEvents().catchError((Object _) {}));
  }

  Future<int> _revision(
    InventorySnapshot s,
    String kind,
    String id,
    Object? expected,
  ) async {
    final row = await _universal.entity(s.userId, s.ownerId, kind, id);
    if (!_sameJson(row['data'], expected)) {
      throw StateError('La entidad cambió. Actualiza antes de editar.');
    }
    if (store != null &&
        ['animal', 'event', 'journey', 'config'].contains(kind)) {
      await store!.saveEntityRevision(
        s.userId,
        s.ownerId,
        project,
        kind,
        id,
        row,
        verify: () => _universal.verify(s.userId),
      );
    }
    return row['revision'] as int;
  }

  bool _sameJson(Object? a, Object? b) {
    if (a is Map && b is Map) {
      return a.length == b.length &&
          a.keys.every((k) => b.containsKey(k) && _sameJson(a[k], b[k]));
    }
    if (a is List && b is List) {
      return a.length == b.length &&
          List.generate(a.length, (i) => _sameJson(a[i], b[i])).every((v) => v);
    }
    return a == b;
  }

  Future<(String, String)> _reviewScope() async {
    final user = client.auth.currentUser?.id;
    if (user == null || client.auth.currentSession == null || store == null) {
      throw StateError('Sesión no disponible');
    }
    final cached = await store!.read(user, project: project);
    if (cached != null) {
      _photoScope(cached, write: false);
      return (user, cached.ownerId);
    }
    final raw = await client.rpc('get_my_ranch_context');
    if (client.auth.currentUser?.id != user ||
        raw is! Map ||
        raw['status'] != 'active' ||
        raw['owner_id'] is! String) {
      throw StateError('Membresía no disponible');
    }
    return (user, raw['owner_id'] as String);
  }

  @override
  Future<List<Map<String, dynamic>>> reviewOperations() async {
    if (!universalEnabled) return [];
    final (user, owner) = await _reviewScope();
    final rows = await store!.reviewUniversal(user, owner);
    final local = await store!.localUniversalChanges(
      user,
      owner,
      project,
      includeArchived: true,
    );
    final combined = <String, Map<String, dynamic>>{
      for (final row in rows) row['id'] as String: row,
    };
    for (final row in local) {
      if (row['state'] != 'confirmed' || combined.containsKey(row['id'])) {
        combined[row['id'] as String] = {...?combined[row['id']], ...row};
      }
    }
    _universal.verify(user);
    final scoped = <Map<String, dynamic>>[];
    for (final row in combined.values) {
      final draftProject = await store!.draftOperationProject(
        user,
        owner,
        row['id'] as String,
      );
      if (draftProject != null && draftProject != project) continue;
      if (((row['operation'] as Map)['action'] as String).startsWith(
        'photo.',
      )) {
        final origin = await store!.photoOperationProject(
          user,
          owner,
          row['id'] as String,
        );
        if (origin != null && origin != project) continue;
      }
      scoped.add({
        ...row,
        'reviewUser': user,
        'reviewOwner': owner,
        'reviewProject': project,
      });
    }
    _universal.verify(user);
    return scoped;
  }

  Future<void> _verifyEntry(
    Map<String, dynamic> entry,
    String user,
    String owner,
  ) async {
    if (entry['reviewUser'] != user ||
        entry['reviewOwner'] != owner ||
        (entry['operation'] as Map)['ownerId'] != owner) {
      throw StateError('Ámbito modificado');
    }
    final draftProject = await store!.draftOperationProject(
      user,
      owner,
      entry['id'] as String,
    );
    if (draftProject != null &&
        (draftProject != project || entry['reviewProject'] != project)) {
      throw StateError('Proyecto modificado');
    }
    if (((entry['operation'] as Map)['action'] as String).startsWith(
      'photo.',
    )) {
      final origin = await store!.photoOperationProject(
        user,
        owner,
        entry['id'] as String,
      );
      if (entry['reviewProject'] != project ||
          (origin != null && origin != project)) {
        throw StateError('Proyecto modificado');
      }
    }
    _universal.verify(user);
  }

  @override
  Future<Map<String, dynamic>> currentConflictEntity(
    Map<String, dynamic> entry,
  ) async {
    final (user, owner) = await _reviewScope();
    await _verifyEntry(entry, user, owner);
    final op = Map<String, dynamic>.from(entry['operation'] as Map);
    return _universal.entity(
      user,
      owner,
      (op['action'] as String).split('.').first,
      op['entityId'] as String,
    );
  }

  @override
  Future<void> archiveOperation(
    Map<String, dynamic> entry,
    bool archive,
  ) async {
    final (user, owner) = await _reviewScope();
    await _verifyEntry(entry, user, owner);
    if (entry['draft'] == true) {
      if (!archive) {
        throw StateError('Revisa los datos y realiza una nueva captura');
      }
      await store!.archiveUnsealedDraft(
        user,
        owner,
        project,
        entry['id'] as String,
      );
      return;
    }
    await store!.archiveUniversal(user, owner, entry['id'] as String, archive);
    await store!.sealReadyDrafts(
      user,
      owner,
      project,
      verify: () => _universal.verify(user),
    );
  }

  @override
  Future<void> resolveOperation(
    Map<String, dynamic> entry,
    Map<String, dynamic> reviewed,
    List<String> selected,
  ) async {
    if (!universalEnabled) throw StateError('Motor universal desactivado');
    if (entry['draft'] == true) {
      throw StateError(
        'Resuelve primero la operación de la que depende este borrador',
      );
    }
    final (user, owner) = await _reviewScope();
    await _verifyEntry(entry, user, owner);
    final op = Map<String, dynamic>.from(entry['operation'] as Map);
    final current = await _universal.entity(
      user,
      owner,
      (op['action'] as String).split('.').first,
      op['entityId'] as String,
    );
    final replacement = replacementOperation(
      op,
      reviewed,
      current,
      selected,
      const Uuid().v4(),
      DateTime.now().toUtc().toIso8601String(),
    );
    _universal.verify(user);
    await store!.replaceConflict(
      user,
      owner,
      entry['id'] as String,
      op,
      replacement,
      project: project,
    );
    await store!.sealReadyDrafts(
      user,
      owner,
      project,
      verify: () => _universal.verify(user),
    );
    unawaited(syncEvents().catchError((Object _) {}));
  }

  void _quoteScope(InventorySnapshot s) {
    if (s.status != 'active' ||
        s.userId.isEmpty ||
        s.ownerId.isEmpty ||
        s.userId != client.auth.currentUser?.id ||
        client.auth.currentSession == null ||
        store == null) {
      throw StateError('Sesión inválida');
    }
  }

  @override
  Future<List<PriceQuote>> quotes(InventorySnapshot s) async {
    _quoteScope(s);
    final rows = await store!.readQuotes(s.userId, s.ownerId, project);
    _quoteScope(s);
    return rows.map(PriceQuote.fromJson).where((q) => q.valid).toList();
  }

  @override
  Future<void> saveQuote(InventorySnapshot s, PriceQuote quote) async {
    _quoteScope(s);
    if (!quote.valid) throw ArgumentError('Cotización inválida');
    await store!.changeQuote(
      s.userId,
      s.ownerId,
      project,
      quote.toJson(),
      quote.id,
    );
  }

  @override
  Future<void> deleteQuote(InventorySnapshot s, String id) async {
    _quoteScope(s);
    await store!.changeQuote(s.userId, s.ownerId, project, null, id);
  }

  @override
  bool get forecastWritesEnabled => universalEnabled;
  Map<String, dynamic> _forecastPayload(InventorySnapshot s, String animalId) {
    if (!s.canCaptureAnimals ||
        !supportsOfflineInventory ||
        s.userId != client.auth.currentUser?.id) {
      throw StateError('Operación no autorizada');
    }
    final row = s.records
        .where((r) => r['animal_id'] == animalId && r['deleted_at'] == null)
        .firstOrNull;
    if (row == null) throw StateError('Animal no disponible');
    return Map<String, dynamic>.from(row['payload'] as Map);
  }

  @override
  Future<void> createForecast(
    InventorySnapshot s,
    String animalId,
    String id,
    ForecastDraft draft,
  ) async {
    _forecastPayload(s, animalId);
    if (!draft.valid) throw ArgumentError('Pronóstico inválido');
    if (!s.animals.any((a) => a.id == animalId && a.active)) {
      throw StateError('Selecciona un animal activo.');
    }
    await captureChange(
      s,
      'forecast.create',
      id,
      draft.changes(animalId),
      dependencies: await animalDependencies(s, [animalId]),
      managerOnly: true,
    );
  }

  @override
  Future<void> deleteForecast(
    InventorySnapshot s,
    String animalId,
    String id,
  ) async {
    final payload = _forecastPayload(s, animalId);
    final raw = (payload['forecasts'] as List? ?? const [])
        .whereType<Map>()
        .where((f) => f['id'] == id && f['animalId'] == animalId)
        .firstOrNull;
    if (raw == null) throw StateError('Pronóstico no disponible');
    await captureChange(
      s,
      'forecast.delete',
      id,
      {'animalId': animalId},
      expected: raw,
      parentId: animalId,
      managerOnly: true,
    );
  }

  @override
  Future<void> setWeightTarget(
    InventorySnapshot s,
    String animalId,
    double? minimum,
    double? maximum,
  ) async {
    final payload = _forecastPayload(s, animalId);
    if ((minimum == null) != (maximum == null) ||
        (minimum != null &&
            (!minimum.isFinite ||
                !maximum!.isFinite ||
                minimum < 0 ||
                maximum > 100000 ||
                minimum > maximum))) {
      throw ArgumentError('Rango inválido');
    }
    await captureChange(s, 'animal.target.update', animalId, {
      'minimum': minimum,
      'maximum': maximum,
    }, expected: payload['animal']);
  }

  final bool journeyRpcEnabled;
  @override
  bool get supportsJourneyResume => journeyRpcEnabled || universalEnabled;
  final bool eventRpcEnabled;
  final void Function()? onSynced;
  bool _syncing = false;
  int _loadGeneration = 0;
  @override
  Future<List<PendingEvent>> pendingEvents() async {
    final id = client.auth.currentUser?.id;
    if (id == null || client.auth.currentSession == null) return [];
    final result = await store?.pending(id) ?? [];
    return client.auth.currentUser?.id == id ? result : [];
  }

  @override
  Future<void> discardPending(PendingEvent event) async {
    final id = client.auth.currentUser?.id;
    if (id == null ||
        id != event.userId ||
        client.auth.currentSession == null ||
        _syncing) {
      throw StateError('Espera a que termine la sincronización.');
    }
    _syncing = true;
    try {
      if (event.operation != null) {
        if (!['conflict', 'rejected'].contains(event.state)) {
          throw StateError(
            'Una operación RPC sin confirmación no se puede descartar.',
          );
        }
        await store?.archiveConflict(event);
      } else {
        await store?.acknowledge(event);
      }
    } finally {
      _syncing = false;
    }
  }

  Future<void>? _delivery;
  bool _followUp = false, _manualRequested = false;
  Map<String, dynamic>? _lastContext;
  @override
  Future<void> syncEvents({bool manual = false}) {
    _manualRequested |= manual;
    final running = _delivery;
    if (running != null) {
      _followUp = true;
      return running;
    }
    return _delivery = _drain().whenComplete(() {
      _delivery = null;
    });
  }

  Future<void> _drain() async {
    do {
      _followUp = false;
      final manual = _manualRequested;
      _manualRequested = false;
      await _syncOnce(manual: manual);
    } while (_followUp);
  }

  Future<void> _syncOnce({required bool manual}) async {
    final db = store, id = client.auth.currentUser?.id;
    if (db == null ||
        id == null ||
        client.auth.currentSession == null ||
        _syncing) {
      return;
    }
    _syncing = true;
    var changed = false;
    final holder = const Uuid().v4();
    try {
      if (!await db.acquireDeliveryLease(
        holder,
        DateTime.now().millisecondsSinceEpoch,
      )) {
        return;
      }
      if (universalEnabled) {
        final c = await client
            .rpc('get_my_ranch_context')
            .timeout(const Duration(seconds: 20));
        if (client.auth.currentUser?.id != id || c is! Map) return;
        final context = Map<String, dynamic>.from(c);
        changed = manual || !sameConflictValue(_lastContext, context);
        _lastContext = context;
        if (c['status'] == 'active' && c['owner_id'] is String) {
          final owner = c['owner_id'] as String;
          final pending = await db.universalPending(id, owner);
          await _universal.flush(id, owner, holder, manual: manual);
          changed = changed || pending.isNotEmpty || !incrementalEnabled;
          if (!changed) {
            // Check the head, leaving cursor advancement to the atomic inventory load.
            final mirror = await db.readMirror(id, owner, project);
            if (mirror == null) {
              changed = true;
            } else {
              final head = await client
                  .rpc(
                    'sync_pull_changes',
                    params: {
                      'p_owner': owner,
                      'p_after': mirror['cursor'],
                      'p_epoch': mirror['epoch'],
                      'p_limit': 1,
                    },
                  )
                  .timeout(const Duration(seconds: 20));
              changed =
                  head is! Map ||
                  head['status'] != 'ok' ||
                  head['epoch'] != mirror['epoch'] ||
                  head['head'] != mirror['cursor'];
            }
          }
        } else {
          _activePhotoOwner = '';
          _activePhotoRole = '';
          await db.purge(id);
        }
      }
      for (final p in await db.pending(id)) {
        if (client.auth.currentUser?.id != id ||
            client.auth.currentSession == null) {
          break;
        }
        if (p.state != 'pending') continue;
        if (p.operation != null && !eventRpcEnabled) continue;
        if (!manual && p.nextAt > DateTime.now().millisecondsSinceEpoch) {
          continue;
        }
        try {
          if (!await db.acquireDeliveryLease(
            holder,
            DateTime.now().millisecondsSinceEpoch,
          )) {
            break;
          }
          if (p.operation != null) {
            final operation = p.operation!;
            final operationId = operation['operationId'];
            if (operationId is! String ||
                operation['ownerId'] != p.ownerId ||
                operation['entityId'] != p.draft.id) {
              throw StateError('Operación local inválida.');
            }
            final raw = await client
                .rpc('sync_apply_operation', params: {'p_operation': operation})
                .timeout(const Duration(seconds: 20));
            if (client.auth.currentUser?.id != id ||
                client.auth.currentSession == null) {
              break;
            }
            final receipt = parseEventReceipt(raw, operationId);
            final status = receipt['status'] as String;
            if (status == 'applied' || status == 'duplicate') {
              await db.confirmRpc(p, receipt);
              changed = true;
            } else if (status == 'conflict' || status == 'rejected') {
              await db.stopRpc(p, status, receipt['code'] as String);
            } else {
              throw StateError('El servidor solicita reintentar.');
            }
          } else {
            // Never convert an already attempted legacy event to RPC:
            // a previous response could have been lost after server commit.
            await _sendEvent(outboxScope(p), p.animalId, p.draft);
            await db.acknowledge(p);
            changed = true;
          }
        } catch (e) {
          final seconds = math.min(900, 30 * (1 << math.min(p.attempts, 5)));
          final message = e is StateError
              ? e.message.toString()
              : e is PostgrestException && e.code == '42501'
              ? 'Permiso denegado. Revisa tu membresía.'
              : 'No se confirmó el envío. Se reintentará.';
          await db.retry(
            p,
            message,
            DateTime.now()
                .add(Duration(seconds: seconds))
                .millisecondsSinceEpoch,
          );
        }
      }
    } finally {
      try {
        await db.releaseDeliveryLease(holder);
      } finally {
        _syncing = false;
        if (changed && client.auth.currentUser?.id == id) {
          // An in-flight snapshot may predate the receipt. Refresh after it settles.
          final running = _pendingLoad;
          if (running != null) {
            try {
              await running;
            } catch (_) {}
          }
          if (client.auth.currentUser?.id == id) onSynced?.call();
        }
      }
    }
  }

  final OfflineStore? store;
  final SupabaseClient client;

  @override
  bool get supportsOfflineInventory => universalEnabled && store != null;
  @override
  bool get supportsHistoricalEvents => supportsOfflineInventory;
  @override
  bool get supportsConfiguration => supportsOfflineInventory;
  @override
  Future<InventorySnapshot> prepareOfflineInventory(
    InventorySnapshot snapshot,
  ) async {
    captureScope(snapshot);
    if (snapshot.offline) {
      throw StateError('Se necesita conexión para preparar el rancho.');
    }
    // A visible inventory may be several hours old or include pending changes.
    // Refresh the confirmed snapshot first. Never mark a cached fallback as fresh.
    while (_pendingLoad != null && _pendingUser == snapshot.userId) {
      await _pendingLoad;
      captureScope(snapshot);
    }
    final fresh = await _startLoad(preparing: snapshot);
    await journeys(fresh, requireRevisions: true);
    captureScope(fresh);
    return fresh;
  }

  @override
  Future<InventorySnapshot> refreshLocalInventory(InventorySnapshot snapshot) =>
      localInventory(snapshot);
  @override
  Future<void> updateHistoricalEvent(
    InventorySnapshot snapshot,
    String animalId,
    AnimalEvent event,
    Map<String, dynamic> changes,
    String reason, {
    String? operationId,
  }) => captureEventCorrection(
    snapshot,
    animalId,
    event,
    changes,
    reason,
    operationId: operationId,
  );
  @override
  Future<void> deleteHistoricalEvent(
    InventorySnapshot snapshot,
    String animalId,
    AnimalEvent event,
    String reason, {
    String? operationId,
  }) => captureEventCorrection(
    snapshot,
    animalId,
    event,
    {},
    reason,
    remove: true,
    operationId: operationId,
  );
  @override
  Future<void> saveConfiguration(
    InventorySnapshot snapshot,
    Map<String, dynamic> config, {
    String? operationId,
  }) => captureConfiguration(snapshot, config, operationId: operationId);

  @override
  Future<InventorySnapshot> load() {
    final user = client.auth.currentUser?.id;
    final running = _pendingLoad;
    if (running != null &&
        user != null &&
        user == _pendingUser &&
        client.auth.currentSession != null) {
      return running;
    }
    return _startLoad();
  }

  Future<InventorySnapshot> _startLoad({InventorySnapshot? preparing}) {
    _pendingUser = client.auth.currentUser?.id;
    late final Future<InventorySnapshot> request;
    request = _loadOnce(preparing: preparing).whenComplete(() {
      if (identical(request, _pendingLoad)) _pendingLoad = null;
    });
    return _pendingLoad = request;
  }

  Future<InventorySnapshot>? _pendingLoad;
  String? _pendingUser;

  // Only skip background prefetch when the same account, ranch, epoch and
  // cursor have been fully checked. Explicit offline preparation always fetches.
  (String, String, String, int)? _preparedMirror;
  DateTime? _preparedAt;

  Future<InventorySnapshot> _loadOnce({InventorySnapshot? preparing}) async {
    final id = client.auth.currentUser?.id;
    if (id == null || client.auth.currentSession == null) {
      throw StateError('Sesión no disponible');
    }
    final generation = ++_loadGeneration;
    final photoAcknowledgements = supportsOfflinePhotoChanges
        ? await store!.confirmedPhotoOperations(id, project)
        : <String>[];
    final draftAcknowledgements = supportsOfflineInventory
        ? await store!.confirmedDraftOperations(
            id,
            project,
            kinds: {'animal', 'event', 'config', 'forecast', 'photo'},
          )
        : <String>[];
    bool valid() =>
        generation == _loadGeneration &&
        client.auth.currentUser?.id == id &&
        client.auth.currentSession != null;
    InventorySnapshot result;
    (String, String, String, int)? token;
    try {
      result = await _loadRemote(
        onMirror: (owner, epoch, cursor) => token = (id, owner, epoch, cursor),
        verifyScope: () {
          if (!valid()) {
            throw StateError('Consulta reemplazada o sesión modificada.');
          }
        },
        onMembership: (ownerId) async {
          if (!valid()) {
            throw StateError('Consulta reemplazada o sesión modificada.');
          }
          if (ownerId == null) {
            await store?.purge(id);
          } else {
            await store?.invalidateOtherRanch(id, ownerId);
          }
        },
      ).timeout(const Duration(seconds: 25));
    } catch (e) {
      if (!valid()) rethrow;
      final network =
          e is SocketException ||
          e is TimeoutException ||
          e is AuthRetryableFetchException ||
          e is http.ClientException;
      if (!network) {
        _preparedMirror = null;
        await store?.purge(id);
        rethrow;
      }
      if (preparing != null) rethrow;
      final cached = await store?.read(id, project: project);
      if (cached == null || !valid()) rethrow;
      return _projectPhotoSnapshot(cached);
    }
    if (!valid()) throw StateError('La consulta o sesión cambió');
    if (preparing != null &&
        (result.status != 'active' ||
            result.ownerId != preparing.ownerId ||
            result.userId != preparing.userId ||
            result.role != preparing.role)) {
      throw StateError('La cuenta, el rancho o los permisos cambiaron.');
    }
    try {
      if (result.status == 'active') {
        final age = _preparedAt == null
            ? null
            : DateTime.now().difference(_preparedAt!);
        final cached =
            token != null &&
            _preparedMirror == token &&
            age != null &&
            !age.isNegative &&
            age < const Duration(minutes: 10);
        if (supportsOfflineInventory && (preparing != null || !cached)) {
          try {
            await cacheInventoryRevisions(
              result,
              verify: () {
                if (!valid()) throw StateError('Consulta reemplazada');
              },
            );
            _preparedMirror = token;
            _preparedAt = DateTime.now();
          } catch (_) {
            _preparedMirror = null;
            if (preparing != null || !valid()) rethrow;
          }
        }
        await store?.transaction(() async {
          if (!valid()) {
            throw StateError('Consulta reemplazada o sesión modificada.');
          }
          await store!.save(result, project: project);
          if (universalEnabled) {
            await store!.acknowledgePhotoSnapshot(
              id,
              result.ownerId,
              project,
              photoAcknowledgements,
            );
          }
          if (universalEnabled) {
            await store!.acknowledgeDraftSnapshot(
              id,
              result.ownerId,
              project,
              draftAcknowledgements,
            );
          }
          if (!valid()) {
            throw StateError('Consulta reemplazada o sesión modificada.');
          }
        });
      } else {
        _preparedMirror = null;
        await store?.purge(id);
      }
    } catch (_) {
      _preparedMirror = null;
      if (preparing != null) rethrow;
    }
    if (!valid()) {
      if (client.auth.currentUser?.id != id ||
          client.auth.currentSession == null) {
        await store?.purge(id);
      }
      throw StateError('La consulta o sesión cambió');
    }
    return _projectPhotoSnapshot(result);
  }

  Future<InventorySnapshot> _loadRemote({
    Future<void> Function(String?)? onMembership,
    void Function(String, String, int)? onMirror,
    void Function()? verifyScope,
  }) async {
    final userId = client.auth.currentUser?.id;
    if (userId == null) throw StateError('Sesión no disponible');
    void verifySession() {
      verifyScope?.call();
      if (client.auth.currentUser?.id != userId) {
        throw StateError('La sesión cambió');
      }
    }

    final raw = await client.rpc('get_my_ranch_context');
    verifySession();
    if (raw is! Map) throw const FormatException('Contexto de rancho inválido');
    final status = raw['status'];
    if (status == 'pending' || status == 'unassigned') {
      _activePhotoOwner = '';
      _activePhotoRole = '';
      await onMembership?.call(null);
      verifySession();
      return InventorySnapshot(status: status as String);
    }
    final ownerId = raw['owner_id'];
    if (status != 'active' || ownerId is! String || ownerId.isEmpty) {
      _activePhotoOwner = '';
      _activePhotoRole = '';
      throw StateError('No se pudo verificar la membresía');
    }
    _activePhotoOwner = ownerId;
    _activePhotoRole = raw['role']?.toString();
    await onMembership?.call(ownerId);
    verifySession();
    final mirror = incrementalEnabled
        ? await _universal.pull(userId, ownerId)
        : null;
    if (mirror != null) {
      onMirror?.call(
        ownerId,
        mirror['epoch'] as String,
        mirror['cursor'] as int,
      );
    }
    final remoteRows = mirror == null
        ? null
        : (mirror['records'] as List).cast<Map>();
    final config = remoteRows == null
        ? await client
              .from('ranch_animal_configs')
              .select('config,revision')
              .eq('owner_id', ownerId)
              .maybeSingle()
        : remoteRows
              .where((r) => r['kind'] == 'config')
              .map((r) => Map<String, dynamic>.from(r['record'] as Map))
              .firstOrNull;
    verifySession();
    final options = <String, bool>{};
    final labels = <String, String>{};
    final settings = config?['config'];
    if (settings is Map && settings['lists'] is Map) {
      final statuses = (settings['lists'] as Map)['status'];
      if (statuses is List) {
        for (final item in statuses.whereType<Map>()) {
          final value = item['value'];
          if (value is String) {
            options.putIfAbsent(value, () => item['active'] != false);
            if (item['label'] is String) {
              labels.putIfAbsent(value, () => item['label'] as String);
            }
          }
        }
      }
    }
    const pageSize = 200;
    final records = <Map<String, dynamic>>[];
    // Stable keyset pagination avoids the default PostgREST row limit.
    String? lastId;
    if (remoteRows != null) {
      records.addAll(
        remoteRows
            .where(
              (r) =>
                  r['kind'] == 'animal' &&
                  (r['record'] as Map)['deleted_at'] == null,
            )
            .map((r) => Map<String, dynamic>.from(r['record'] as Map)),
      );
    }
    while (remoteRows == null) {
      verifySession();
      var query = client
          .from('animal_sync_records')
          .select('animal_id,deleted_at,modified_at,payload')
          .eq('owner_id', ownerId)
          .isFilter('deleted_at', null);
      if (lastId != null) query = query.gt('animal_id', lastId);
      final page = await query
          .order('animal_id', ascending: true)
          .limit(pageSize);
      verifySession();
      if (page.isEmpty) break;
      records.addAll(page);
      final next = page.last['animal_id'];
      if (next is! String || next == lastId) {
        throw const FormatException('Paginación inválida');
      }
      lastId = next;
    }
    // Recheck membership before exposing results, including revocation mid-load.
    final current = await client.rpc('get_my_ranch_context');
    verifySession();
    if (current is! Map ||
        current['status'] != 'active' ||
        current['owner_id'] != ownerId) {
      _activePhotoOwner = '';
      _activePhotoRole = '';
      throw StateError('La membresía cambió');
    }
    _activePhotoRole = current['role']?.toString();
    return InventorySnapshot(
      status: 'active',
      ranchName: current['ranch_name']?.toString() ?? 'Mi rancho',
      role: current['role']?.toString() ?? '',
      records: records,
      statusOptions: options,
      statusLabels: labels,
      ownerId: ownerId,
      userId: userId,
      config: settings is Map ? Map<String, dynamic>.from(settings) : {},
      configRevision: config?['revision'] as int? ?? 0,
      cachedAt: DateTime.now(),
    );
  }

  @override
  Future<void> registerAnimal(
    InventorySnapshot snapshot,
    String id,
    String operationId,
    Map<String, dynamic> fields,
    List<EventDraft> events,
    List<InitialPhoto> photos,
  ) async {
    void verify() => captureScope(snapshot, manager: true);
    verify();
    final db = store!;
    if (!AnimalFormConfig(snapshot.config)
            .active(fields['status']?.toString() ?? 'Activo') &&
        (events.isNotEmpty || photos.isNotEmpty)) {
      throw StateError(
        'Elige un estado activo para incluir registros iniciales.',
      );
    }
    for (final e in events) {
      e.validate();
    }
    if (photos.any(
      (p) =>
          p.bytes.length > 10 * 1024 * 1024 ||
          imageMime(p.bytes) == null ||
          p.name.isEmpty ||
          p.name.length > 120,
    )) {
      throw StateError('Usa imágenes JPEG, PNG o WebP de hasta 10 MB.');
    }
    await db.transaction(() async {
      verify();
      final local = await localInventory(snapshot);
      if (local.animals.any((a) => a.id == id)) {
        throw StateError('Esta alta ya se guardó. Actualiza el inventario.');
      }
      await captureAnimal(
        local,
        null,
        fields,
        createId: id,
        operationId: operationId,
        deliver: false,
      );
      for (final event in events) {
        await captureChange(
          local,
          'event.create',
          event.id,
          {
            'animalId': id,
            'type': event.type,
            'date': event.date,
            if (event.type == 'weight') 'weight': event.weight,
            if (event.product.isNotEmpty) 'product': event.product,
            if (event.notes.isNotEmpty) 'notes': event.notes,
          },
          dependencies: [operationId],
          deliver: false,
        );
      }
      var previous = operationId;
      for (final photo in photos) {
        await db.savePhotoOriginal(
          snapshot.userId,
          snapshot.ownerId,
          project,
          '${snapshot.ownerId}/$id/${photo.id}',
          photo.bytes,
          verify: verify,
        );
        previous = await _universal.enqueue(
          snapshot.userId,
          snapshot.ownerId,
          'photo.create',
          photo.id,
          {
            'animalId': id,
            'mime': imageMime(photo.bytes),
            'name': photo.name,
            'primary': photo.id == photos.first.id,
          },
          attachment: base64Encode(photo.bytes),
          dependencies: [previous],
          verifyCapture: verify,
        );
      }
      verify();
    });
    if (!snapshot.offline) unawaited(syncEvents().catchError((Object _) {}));
  }

  @override
  Future<void> saveAnimal(
    InventorySnapshot original,
    String? id,
    Map<String, dynamic> changes, {
    String? operationId,
    String? createId,
  }) async {
    if (supportsOfflineInventory) {
      await captureAnimal(
        original,
        id,
        changes,
        operationId: operationId,
        createId: createId,
      );
      return;
    }
    final current = await _loadRemote();
    if (!original.canManage ||
        !current.canManage ||
        current.ownerId != original.ownerId ||
        current.userId != original.userId ||
        current.configRevision != original.configRevision) {
      throw StateError(
        'La sesión, permisos o configuración cambiaron. Actualiza el inventario.',
      );
    }
    final config = AnimalFormConfig(current.config);
    final existing = id == null
        ? null
        : current.records.where((r) => r['animal_id'] == id).firstOrNull;
    final prior = id == null
        ? null
        : original.records.where((r) => r['animal_id'] == id).firstOrNull;
    if (id != null &&
        (existing == null ||
            prior == null ||
            existing['modified_at'] == null ||
            existing['modified_at'] != prior['modified_at'])) {
      throw StateError(
        'La ficha cambió en otro dispositivo. Actualiza antes de editar.',
      );
    }
    final payload = existing == null
        ? <String, dynamic>{'events': [], 'photos': [], 'forecasts': []}
        : Map<String, dynamic>.from(existing['payload'] as Map);
    final animal = existing == null
        ? <String, dynamic>{'status': 'Activo'}
        : Map<String, dynamic>.from(payload['animal'] as Map);
    final animalId = id ?? const Uuid().v4();
    final status = (changes['status'] ?? animal['status'] ?? 'Activo')
        .toString();
    final origin = (changes['originType'] ?? animal['originType'] ?? '')
        .toString();
    for (final entry in changes.entries) {
      final field = animalFields.where((f) => f.id == entry.key).firstOrNull;
      if (field == null ||
          !config.visible(field) ||
          !config.applies(field, status, origin)) {
        throw StateError('Campo no editable: ${entry.key}');
      }
      final value = entry.value;
      if (value is String && value.length > 4000) {
        throw StateError('Texto demasiado largo.');
      }
      final options = config.choices(field.id);
      if (options.isNotEmpty &&
          value is String &&
          value.isNotEmpty &&
          !options.containsKey(value) &&
          value != animal[field.id]) {
        throw StateError('Opción no autorizada.');
      }
      animal[entry.key] = value;
    }
    for (final field in animalFields.where(
      (f) =>
          config.visible(f) &&
          config.applies(f, status, origin) &&
          config.requiredField(f),
    )) {
      final value = animal[field.id];
      if (field.id == 'estimatedAge' &&
          (animal['birthDate']?.toString() ?? '').isNotEmpty) {
        continue;
      }
      if (value == null || value == '') {
        throw StateError('Completa ${config.label(field)}.');
      }
    }
    final birth = animal['birthDate']?.toString() ?? '';
    if (birth.isNotEmpty &&
        (DateTime.tryParse(birth) == null ||
            DateTime.parse(birth).isAfter(DateTime.now()))) {
      throw StateError('Fecha de nacimiento inválida.');
    }
    if (birth.isNotEmpty && animal['estimatedAge'] is Map) {
      throw StateError('Indica fecha de nacimiento o edad estimada, no ambas.');
    }
    final tag = (animal['tag'] ?? '').toString().trim().toLowerCase();
    if (tag.isNotEmpty &&
        current.animals.any(
          (a) => a.id != animalId && a.value('tag').toLowerCase() == tag,
        )) {
      throw StateError('Ya existe ese número de arete.');
    }
    for (final key in ['motherId', 'fatherId']) {
      final parent = animal[key]?.toString() ?? '';
      if (parent.isNotEmpty &&
          (parent == animalId || !current.animals.any((a) => a.id == parent))) {
        throw StateError('Referencia de progenitor inválida.');
      }
    }
    final actor = await client.rpc('get_my_ranch_context');
    if (client.auth.currentUser?.id != current.userId ||
        actor is! Map ||
        actor['owner_id'] != current.ownerId ||
        actor['status'] != 'active' ||
        !['owner', 'admin'].contains(actor['role'])) {
      throw StateError('Permisos cambiaron.');
    }
    final label =
        actor['display_name']?.toString() ??
        client.auth.currentUser?.email ??
        'Usuario autenticado';
    final now = DateTime.now().toUtc();
    final previous = DateTime.tryParse(animal['updatedAt']?.toString() ?? '');
    final stamp =
        (previous != null && !now.isAfter(previous)
                ? previous.add(const Duration(milliseconds: 1))
                : now)
            .toIso8601String();
    animal['id'] = animalId;
    animal['updatedAt'] = stamp;
    animal['updatedBy'] = label;
    if (existing == null) {
      var maximum = 0;
      for (final a in current.animals) {
        final m = RegExp(r'^ANM-(\d{5,})$').firstMatch(a.value('internalId'));
        final n = int.tryParse(m?.group(1) ?? '') ?? 0;
        if (n > maximum) maximum = n;
      }
      animal['internalId'] = 'ANM-${(maximum + 1).toString().padLeft(5, '0')}';
      animal['createdAt'] = stamp;
      animal['createdBy'] = label;
    }
    payload['animal'] = animal;
    if (universalEnabled) {
      final old = existing == null
          ? null
          : (existing['payload'] as Map)['animal'];
      final revision = existing == null
          ? null
          : await _revision(current, 'animal', animalId, old);
      final oldStatus = old is Map ? old['status']?.toString() : null;
      if (oldStatus != null &&
          config.active(oldStatus) != config.active(status)) {
        final active = config.active(status);
        await queueOperation(
          current,
          active ? 'animal.restore' : 'animal.archive',
          animalId,
          {
            'status': status,
            if (!active && changes.containsKey('exitReason'))
              'exitReason': changes['exitReason'],
            if (!active && changes.containsKey('exitNotes'))
              'exitNotes': changes['exitNotes'],
          },
          revision: revision,
        );
      } else {
        await queueOperation(
          current,
          existing == null ? 'animal.create' : 'animal.update',
          animalId,
          {'fields': changes},
          revision: revision,
        );
      }
      return;
    }
    if (existing == null) {
      await client
          .from('animal_sync_records')
          .insert({
            'owner_id': current.ownerId,
            'animal_id': animalId,
            'payload': payload,
          })
          .select('animal_id')
          .single();
    } else {
      final result = await client
          .from('animal_sync_records')
          .update({'payload': payload})
          .eq('owner_id', current.ownerId)
          .eq('animal_id', animalId)
          .eq('modified_at', existing['modified_at'] as String)
          .isFilter('deleted_at', null)
          .select('animal_id')
          .maybeSingle();
      if (result == null) {
        throw StateError(
          'La ficha cambió durante el guardado. Actualiza e inténtalo otra vez.',
        );
      }
    }
  }

  @override
  Future<void> setAnimalStatus(
    InventorySnapshot snapshot,
    String animalId,
    String status,
  ) async {
    if (!snapshot.canCaptureAnimals) {
      throw StateError('Solo administradores pueden modificar el estado.');
    }
    final before = snapshot.animals.where((a) => a.id == animalId).firstOrNull;
    if (before == null) throw StateError('Animal no encontrado.');
    final config = AnimalFormConfig(snapshot.config);
    if (!config.choices('status').containsKey(status) ||
        before.active == config.active(status)) {
      throw StateError('Selecciona un estado válido para esta transición.');
    }
    // Reuse configured required fields, version and membership checks. Do not
    // bypass the form if a reason for archiving is required.
    await saveAnimal(snapshot, animalId, {'status': status});
    onSynced?.call();
  }

  @override
  bool get supportsOfflinePhotoChanges => universalEnabled && store != null;

  void _photoScope(InventorySnapshot snapshot, {required bool write}) {
    if (snapshot.status != 'active' ||
        snapshot.ownerId.isEmpty ||
        snapshot.userId.isEmpty ||
        client.auth.currentUser?.id != snapshot.userId ||
        client.auth.currentSession == null ||
        !['owner', 'admin', 'worker'].contains(snapshot.role) ||
        (write && !['owner', 'admin'].contains(snapshot.role))) {
      throw StateError('La sesión o los permisos cambiaron.');
    }
    if ((_activePhotoOwner != null && _activePhotoOwner != snapshot.ownerId) ||
        (_activePhotoRole != null &&
            !['owner', 'admin', 'worker'].contains(_activePhotoRole)) ||
        (write &&
            _activePhotoRole != null &&
            !['owner', 'admin'].contains(_activePhotoRole))) {
      throw StateError('La membresía cambió. Actualiza el inventario.');
    }
    final age = snapshot.cachedAt == null
        ? null
        : DateTime.now().difference(snapshot.cachedAt!);
    if ((snapshot.offline && age == null) ||
        (age != null && (age.isNegative || age > const Duration(hours: 24)))) {
      throw StateError(
        'Actualiza el inventario antes de usar las fotografías.',
      );
    }
  }

  Future<InventorySnapshot> _projectPhotoSnapshot(
    InventorySnapshot snapshot,
  ) async {
    if (!supportsOfflinePhotoChanges || snapshot.status != 'active') {
      return snapshot;
    }
    _photoScope(snapshot, write: false);
    final changes = await store!.photoChanges(
      snapshot.userId,
      snapshot.ownerId,
      project,
    );
    _photoScope(snapshot, write: false);
    final drafts = await store!.localUniversalChanges(
      snapshot.userId,
      snapshot.ownerId,
      project,
    );
    _photoScope(snapshot, write: false);
    return projectPhotoChanges(
      projectInventoryChanges(snapshot, drafts, offlineWritesEnabled: true),
      [
        for (final d in drafts)
          if (d['draft'] == true &&
              (d['operation'] as Map)['action'] == 'photo.create')
            {...d, 'state': d['state'] == 'waiting' ? 'pending' : 'rejected'},
        ...changes,
      ],
    );
  }

  @override
  Future<InventorySnapshot> refreshPhotoChanges(
    InventorySnapshot snapshot,
  ) async {
    _photoScope(snapshot, write: false);
    final cached = await store?.read(snapshot.userId, project: project);
    _photoScope(snapshot, write: false);
    if (cached == null || cached.ownerId != snapshot.ownerId) {
      throw StateError('Actualiza el inventario.');
    }
    return _projectPhotoSnapshot(
      InventorySnapshot(
        status: cached.status,
        ranchName: cached.ranchName,
        role: cached.role,
        records: cached.records,
        statusOptions: cached.statusOptions,
        statusLabels: cached.statusLabels,
        config: cached.config,
        ownerId: cached.ownerId,
        userId: cached.userId,
        configRevision: cached.configRevision,
        offline: snapshot.offline,
        cachedAt: cached.cachedAt,
      ),
    );
  }

  List<Map<String, dynamic>> _localPhotos(
    InventorySnapshot snapshot,
    String animalId,
  ) {
    final row = snapshot.records
        .where((r) => r['animal_id'] == animalId && r['deleted_at'] == null)
        .firstOrNull;
    if (row == null) throw StateError('Animal no disponible.');
    return _photoList(row);
  }

  Future<int> _photoRevision(
    InventorySnapshot snapshot,
    String animalId,
    String photoId,
    Map<String, dynamic> selected,
  ) async {
    final db = store ?? (throw StateError('Almacenamiento no disponible.'));
    final local = await db.readPhotoMetadata(
      snapshot.userId,
      snapshot.ownerId,
      project,
      photoId,
    );
    _photoScope(snapshot, write: false);
    if (local != null &&
        local['parentId'] == animalId &&
        _sameJson(local['data'], selected)) {
      return local['revision'] as int;
    }
    if (snapshot.offline) {
      throw StateError(
        'Abre esta fotografía con conexión para disponer de su revisión antes de editarla sin conexión.',
      );
    }
    await _photoContext(snapshot, write: false);
    final entity = await _universal.entity(
      snapshot.userId,
      snapshot.ownerId,
      'photo',
      photoId,
    );
    _photoScope(snapshot, write: false);
    if (entity['parentId'] != animalId ||
        !_sameJson(entity['data'], selected)) {
      throw StateError('La fotografía cambió. Actualiza la galería.');
    }
    await db.savePhotoMetadata(
      snapshot.userId,
      snapshot.ownerId,
      project,
      photoId,
      entity,
      verify: () => _photoScope(snapshot, write: false),
    );
    _photoScope(snapshot, write: false);
    return entity['revision'] as int;
  }

  Future<void> _queuePhotoMetadata(
    InventorySnapshot snapshot,
    String animalId,
    String photoId,
    String action,
    Map<String, dynamic> changes,
  ) async {
    _photoScope(snapshot, write: true);
    final photos = _localPhotos(snapshot, animalId);
    final selected = photos
        .where(
          (p) =>
              p['id'] == photoId &&
              (p['animalId'] == null || p['animalId'] == animalId) &&
              p['storagePath'] == '${snapshot.ownerId}/$animalId/$photoId',
        )
        .singleOrNull;
    if (selected == null) throw StateError('Fotografía no disponible.');
    final revision = await _photoRevision(
      snapshot,
      animalId,
      photoId,
      selected,
    );
    _photoScope(snapshot, write: true);
    await _universal.enqueue(
      snapshot.userId,
      snapshot.ownerId,
      action,
      photoId,
      changes,
      revision: revision,
      expectedPhoto: selected,
      verifyPhoto: () => _photoScope(snapshot, write: true),
    );
    if (!snapshot.offline) unawaited(syncEvents().catchError((Object _) {}));
  }

  Future<Map<dynamic, dynamic>> _photoContext(
    InventorySnapshot snapshot, {
    required bool write,
  }) async {
    _photoScope(snapshot, write: write);
    final context = await client.rpc('get_my_ranch_context');
    _photoScope(snapshot, write: write);
    _activePhotoOwner = context is Map && context['status'] == 'active'
        ? context['owner_id']?.toString() ?? ''
        : '';
    _activePhotoRole = context is Map ? context['role']?.toString() ?? '' : '';
    _photoScope(snapshot, write: write);
    if (context is! Map ||
        context['status'] != 'active' ||
        context['owner_id'] != snapshot.ownerId ||
        (write && !['owner', 'admin'].contains(context['role']))) {
      throw StateError('No tienes permiso para esta operación.');
    }
    return context;
  }

  final _photoRequests = <String, Future<Uint8List>>{};
  @override
  Future<Uint8List> readPhoto(
    InventorySnapshot snapshot,
    String animalId,
    AnimalPhoto photo,
  ) async {
    _photoScope(snapshot, write: false);
    if (!AnimalPhoto.fromSnapshot(
      snapshot,
      animalId,
    ).any((p) => p.id == photo.id && p.path == photo.path)) {
      throw StateError('Fotografía inválida.');
    }
    final key = jsonEncode([
      snapshot.userId,
      snapshot.ownerId,
      project,
      photo.path,
    ]);
    final request = _photoRequests.putIfAbsent(
      key,
      () => _readPhotoBytes(snapshot, animalId, photo),
    );
    try {
      final bytes = await request;
      _photoScope(snapshot, write: false);
      return bytes;
    } finally {
      if (identical(_photoRequests[key], request)) _photoRequests.remove(key);
    }
  }

  Future<Uint8List> _readPhotoBytes(
    InventorySnapshot snapshot,
    String animalId,
    AnimalPhoto photo,
  ) async {
    final cached = await store?.readPhotoOriginal(
      snapshot.userId,
      snapshot.ownerId,
      project,
      photo.path,
    );
    _photoScope(snapshot, write: false);
    if (cached != null) {
      // Refresh revision metadata online even when the immutable file is cached.
      if (supportsOfflinePhotoChanges &&
          !snapshot.offline &&
          !snapshot.photoSyncStates.containsKey(animalId)) {
        try {
          await _photoRevision(
            snapshot,
            animalId,
            photo.id,
            _localPhotos(
              snapshot,
              animalId,
            ).singleWhere((p) => p['id'] == photo.id),
          );
        } catch (_) {
          _photoScope(snapshot, write: false);
        }
      }
      return cached;
    }
    final pending = await store?.pendingPhotoOriginal(
      snapshot.userId,
      snapshot.ownerId,
      project,
      photo.id,
    );
    _photoScope(snapshot, write: false);
    if (pending != null) return pending;
    if (snapshot.offline) {
      throw StateError(
        'Esta fotografía no está guardada en el dispositivo. Ábrela con conexión para usarla sin conexión.',
      );
    }
    await _photoContext(snapshot, write: false);
    final bytes = await client.storage
        .from('animal-photos')
        .download(photo.path)
        .timeout(const Duration(seconds: 20));
    _photoScope(snapshot, write: false);
    if (bytes.length > PhotoStore.maxOriginalBytes ||
        imageMime(bytes) == null) {
      throw StateError('Selecciona JPEG, PNG o WebP de hasta 10 MB.');
    }
    await store?.savePhotoOriginal(
      snapshot.userId,
      snapshot.ownerId,
      project,
      photo.path,
      bytes,
      verify: () => _photoScope(snapshot, write: false),
    );
    if (supportsOfflinePhotoChanges &&
        !snapshot.photoSyncStates.containsKey(animalId)) {
      try {
        await _photoRevision(
          snapshot,
          animalId,
          photo.id,
          _localPhotos(
            snapshot,
            animalId,
          ).singleWhere((p) => p['id'] == photo.id),
        );
      } catch (_) {
        _photoScope(snapshot, write: false);
      }
    }
    _photoScope(snapshot, write: false);
    return bytes;
  }

  Future<Map<String, dynamic>> _photoRow(
    InventorySnapshot snapshot,
    String animalId,
  ) async {
    if (!snapshot.canManage) throw StateError('No tienes permiso.');
    await _photoContext(snapshot, write: true);
    final prior = snapshot.records
        .where((r) => r['animal_id'] == animalId)
        .firstOrNull;
    final row = await client
        .from('animal_sync_records')
        .select('modified_at,payload')
        .eq('owner_id', snapshot.ownerId)
        .eq('animal_id', animalId)
        .isFilter('deleted_at', null)
        .maybeSingle();
    if (row == null ||
        prior == null ||
        row['modified_at'] != prior['modified_at'] ||
        row['modified_at'] is! String) {
      throw StateError('La ficha cambió. Actualiza el inventario.');
    }
    return row;
  }

  Future<void> _writePhotos(
    InventorySnapshot snapshot,
    String animalId,
    Map<String, dynamic> row,
    List<Map<String, dynamic>> photos,
  ) async {
    final actor = await _photoContext(snapshot, write: true);
    final payload = Map<String, dynamic>.from(row['payload'] as Map);
    final animal = Map<String, dynamic>.from(payload['animal'] as Map);
    final now = DateTime.now().toUtc();
    final previous = DateTime.tryParse(animal['updatedAt']?.toString() ?? '');
    animal['updatedAt'] =
        (previous != null && !now.isAfter(previous)
                ? previous.add(const Duration(milliseconds: 1))
                : now)
            .toIso8601String();
    animal['updatedBy'] =
        actor['display_name']?.toString() ?? 'Usuario autenticado';
    payload['animal'] = animal;
    payload['photos'] = photos;
    final result = await client
        .from('animal_sync_records')
        .update({'payload': payload})
        .eq('owner_id', snapshot.ownerId)
        .eq('animal_id', animalId)
        .eq('modified_at', row['modified_at'] as String)
        .isFilter('deleted_at', null)
        .select('animal_id')
        .maybeSingle();
    if (result == null) {
      throw StateError(
        'La ficha cambió durante el guardado. Actualiza el inventario.',
      );
    }
  }

  List<Map<String, dynamic>> _photoList(Map<String, dynamic> row) {
    final raw = (row['payload'] as Map)['photos'];
    if (raw is! List || raw.any((p) => p is! Map)) {
      throw StateError('Galería inválida.');
    }
    return raw.map((p) => Map<String, dynamic>.from(p as Map)).toList();
  }

  @override
  Future<void> addPhotos(
    InventorySnapshot snapshot,
    String animalId,
    List<InitialPhoto> photos,
  ) async {
    void verify() => captureScope(snapshot, manager: true);
    verify();
    if (photos.isEmpty ||
        photos.map((p) => p.id).toSet().length != photos.length) {
      throw StateError('Revisa la selección de imágenes.');
    }
    await store!.transaction(() async {
      final current = await localInventory(snapshot);
      if (current.photoSyncStates.containsKey(animalId)) {
        throw StateError('Sincroniza la galería antes de volver a editarla.');
      }
      final existing = _localPhotos(current, animalId);
      if (!_sameJson(existing, _localPhotos(snapshot, animalId))) {
        throw StateError('Cambió la galería. Actualiza la ficha.');
      }
      if (!current.animals.any((a) => a.id == animalId && a.active)) {
        throw StateError('Selecciona una ficha activa.');
      }
      var dependencies = await animalDependencies(current, [animalId]);
      for (final photo in photos) {
        final mime = imageMime(photo.bytes);
        if (mime == null ||
            photo.bytes.length > 10 * 1024 * 1024 ||
            photo.name.isEmpty ||
            photo.name.length > 120) {
          throw StateError(
            'Usa JPEG, PNG o WebP de hasta 10 MB con un nombre de hasta 120 caracteres.',
          );
        }
        await store!.savePhotoOriginal(
          snapshot.userId,
          snapshot.ownerId,
          project,
          '${snapshot.ownerId}/$animalId/${photo.id}',
          photo.bytes,
          verify: verify,
        );
        final operation = await _universal.enqueue(
          snapshot.userId,
          snapshot.ownerId,
          'photo.create',
          photo.id,
          {
            'animalId': animalId,
            'mime': mime,
            'name': photo.name,
            'primary': existing.isEmpty && photo.id == photos.first.id,
          },
          attachment: base64Encode(photo.bytes),
          dependencies: dependencies,
          verifyCapture: verify,
          reviewedPhoto: true,
        );
        dependencies = [operation];
      }
      verify();
    });
    if (!snapshot.offline) unawaited(syncEvents().catchError((Object _) {}));
  }

  @override
  Future<void> addPhoto(
    InventorySnapshot snapshot,
    String animalId,
    Uint8List bytes,
    String name,
  ) async {
    if (supportsOfflineInventory) {
      return addPhotos(snapshot, animalId, [
        (id: const Uuid().v4(), name: name, bytes: bytes),
      ]);
    }
    final mime = imageMime(bytes);
    if (mime == null || bytes.length > 10 * 1024 * 1024) {
      throw StateError('Selecciona JPEG, PNG o WebP de hasta 10 MB.');
    }
    final row = await _photoRow(snapshot, animalId);
    final photos = _photoList(row);
    final id = const Uuid().v4();
    final path = '${snapshot.ownerId}/$animalId/$id';
    await _photoContext(snapshot, write: true);
    if (universalEnabled) {
      await store?.savePhotoOriginal(
        snapshot.userId,
        snapshot.ownerId,
        project,
        path,
        bytes,
        verify: () => _photoScope(snapshot, write: true),
      );
      await queueOperation(snapshot, 'photo.create', id, {
        'animalId': animalId,
        'mime': mime,
        'name': name,
        'primary': photos.isEmpty,
      }, attachment: base64Encode(bytes));
      return;
    }
    await client.storage
        .from('animal-photos')
        .uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(contentType: mime, upsert: false),
        );
    photos.add({
      'id': id,
      'animalId': animalId,
      'name': name,
      'mime': mime,
      'primary': photos.isEmpty,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'cropX': 50,
      'cropY': 50,
      'storagePath': path,
    });
    // Never delete after an ambiguous network failure: the row may have committed.
    await _writePhotos(snapshot, animalId, row, photos);
  }

  @override
  Future<void> primaryPhoto(
    InventorySnapshot snapshot,
    String animalId,
    String photoId,
  ) async {
    if (universalEnabled) {
      _photoScope(snapshot, write: true);
      final prior = _localPhotos(
        snapshot,
        animalId,
      ).where((p) => p['primary'] == true).firstOrNull;
      await _queuePhotoMetadata(snapshot, animalId, photoId, 'photo.primary', {
        'animalId': animalId,
        'previousPrimaryId': prior?['id'],
      });
      return;
    }
    final row = await _photoRow(snapshot, animalId);
    final photos = _photoList(row);
    if (!photos.any((p) => p['id'] == photoId && p['animalId'] == animalId)) {
      throw StateError('Fotografía no encontrada.');
    }
    for (final p in photos) {
      p['primary'] = p['id'] == photoId;
    }
    await _writePhotos(snapshot, animalId, row, photos);
  }

  @override
  Future<void> savePhotoCrop(
    InventorySnapshot snapshot,
    String animalId,
    String photoId,
    PhotoCrop crop,
  ) async {
    if (!crop.valid) throw ArgumentError('Encuadre inválido');
    if (universalEnabled) {
      await _queuePhotoMetadata(
        snapshot,
        animalId,
        photoId,
        'photo.crop',
        crop.changes(animalId),
      );
      return;
    }
    final row = await _photoRow(snapshot, animalId), photos = _photoList(row);
    final selected = photos
        .where((p) => p['id'] == photoId && p['animalId'] == animalId)
        .firstOrNull;
    if (selected == null) throw StateError('Fotografía no disponible');
    selected.addAll(crop.changes(animalId));
    await _writePhotos(snapshot, animalId, row, photos);
  }

  @override
  Future<void> removePhoto(
    InventorySnapshot snapshot,
    String animalId,
    String photoId,
  ) async {
    if (universalEnabled) {
      await _queuePhotoMetadata(snapshot, animalId, photoId, 'photo.delete', {
        'animalId': animalId,
      });
      return;
    }
    final row = await _photoRow(snapshot, animalId);
    final photos = _photoList(row);
    final matches = photos
        .where(
          (p) =>
              p['id'] == photoId &&
              p['animalId'] == animalId &&
              p['storagePath'] == '${snapshot.ownerId}/$animalId/$photoId',
        )
        .toList();
    if (matches.length != 1) {
      throw StateError('Fotografía no encontrada o inválida.');
    }
    final wasPrimary = matches.single['primary'] == true;
    photos.remove(matches.single);
    if (wasPrimary && photos.isNotEmpty) {
      for (var i = 0; i < photos.length; i++) {
        photos[i]['primary'] = i == 0;
      }
    }
    // Only unlink metadata with CAS. Do not delete bytes: a stale client may
    // still refer to them, and a separate GC policy is required.
    await _writePhotos(snapshot, animalId, row, photos);
  }

  @override
  Future<void> addEvent(
    InventorySnapshot snapshot,
    String animalId,
    EventDraft draft,
  ) async {
    draft.validate();
    final db = store;
    if (db == null) {
      if (eventRpcEnabled) {
        throw StateError('Almacenamiento local no disponible.');
      }
      await _sendEvent(snapshot, animalId, draft);
      return;
    }
    if (snapshot.status != 'active' ||
        !['owner', 'admin', 'worker'].contains(snapshot.role) ||
        snapshot.userId.isEmpty ||
        snapshot.ownerId.isEmpty ||
        client.auth.currentSession == null ||
        client.auth.currentUser?.id != snapshot.userId ||
        !snapshot.animals.any((a) => a.id == animalId && a.active)) {
      throw StateError('Sesión o animal inválido.');
    }
    if (snapshot.offline &&
        (snapshot.cachedAt == null ||
            DateTime.now().difference(snapshot.cachedAt!).isNegative ||
            DateTime.now().difference(snapshot.cachedAt!) >
                const Duration(hours: 24))) {
      throw StateError('Actualiza el inventario antes de registrar.');
    }
    if (universalEnabled) {
      captureScope(snapshot, manager: ['note', 'other'].contains(draft.type));
      final dependencies = await animalDependencies(snapshot, [animalId]);
      await captureChange(snapshot, 'event.create', draft.id, {
        'animalId': animalId,
        'type': draft.type,
        'date': draft.date,
        if (draft.type == 'weight') 'weight': draft.weight,
        if (draft.product.trim().isNotEmpty) 'product': draft.product.trim(),
        if (draft.notes.trim().isNotEmpty) 'notes': draft.notes.trim(),
      }, dependencies: dependencies);
      return;
    }
    await db.enqueue(
      PendingEvent(
        userId: snapshot.userId,
        ownerId: snapshot.ownerId,
        animalId: animalId,
        draft: draft,
      ),
      rpc: eventRpcEnabled,
    );
    unawaited(syncEvents().catchError((Object _) {}));
  }

  Future<void> _sendEvent(
    InventorySnapshot snapshot,
    String animalId,
    EventDraft draft,
  ) async {
    draft.validate();
    if (snapshot.status != 'active' ||
        !['owner', 'admin', 'worker'].contains(snapshot.role) ||
        snapshot.userId.isEmpty ||
        client.auth.currentUser?.id != snapshot.userId) {
      throw StateError('Sesión o permisos inválidos.');
    }
    final fresh = await _loadRemote();
    if (fresh.status != 'active' ||
        fresh.ownerId != snapshot.ownerId ||
        fresh.userId != snapshot.userId ||
        !['owner', 'admin', 'worker'].contains(fresh.role)) {
      throw StateError('La membresía cambió.');
    }
    final animal = fresh.animals.where((a) => a.id == animalId).firstOrNull;
    final row = fresh.records
        .where((r) => r['animal_id'] == animalId)
        .firstOrNull;
    if (animal == null ||
        !animal.active ||
        row == null ||
        row['modified_at'] is! String) {
      throw StateError('El animal ya no está activo.');
    }
    final payload = Map<String, dynamic>.from(row['payload'] as Map);
    final raw = payload['events'];
    if (raw is! List || raw.any((e) => e is! Map)) {
      throw StateError('Historial inválido.');
    }
    final events = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final actorContext = await client.rpc('get_my_ranch_context');
    final user = client.auth.currentUser;
    if (user == null ||
        user.id != snapshot.userId ||
        actorContext is! Map ||
        actorContext['owner_id'] != snapshot.ownerId ||
        actorContext['status'] != 'active' ||
        !['owner', 'admin', 'worker'].contains(actorContext['role']) ||
        actorContext['display_name'] is! String) {
      throw StateError('Permisos cambiaron.');
    }
    final actor = <String, dynamic>{
      'authUserId': user.id,
      'email': user.email ?? '',
      'label': actorContext['display_name'],
    };
    final prior = events.where((e) => e['id'] == draft.id).firstOrNull;
    if (prior != null) {
      if (prior['animalId'] == animalId &&
          prior['type'] == draft.type &&
          prior['date'] == draft.date &&
          (draft.type != 'weight' || prior['weight'] == draft.weight) &&
          (prior['label'] ?? '') == draft.product.trim() &&
          (prior['notes'] ?? '') == draft.notes.trim() &&
          prior['performedBy'] is Map &&
          (prior['performedBy'] as Map)['authUserId'] == user.id) {
        return;
      }
      throw StateError('El identificador ya existe con otros datos.');
    }
    final now = DateTime.now().toUtc();
    events.add(draft.toEvent(animalId, actor, now));
    payload['events'] = events;
    // Worker trigger requires the animal and all other payload fields unchanged.
    if (actorContext['role'] != 'worker') {
      final fields = Map<String, dynamic>.from(payload['animal'] as Map);
      final previous = DateTime.tryParse(fields['updatedAt']?.toString() ?? '');
      fields['updatedAt'] =
          (previous != null && !now.isAfter(previous)
                  ? previous.add(const Duration(milliseconds: 1))
                  : now)
              .toIso8601String();
      fields['updatedBy'] = actor['label'];
      payload['animal'] = fields;
    }
    final result = await client
        .from('animal_sync_records')
        .update({'payload': payload})
        .eq('owner_id', snapshot.ownerId)
        .eq('animal_id', animalId)
        .eq('modified_at', row['modified_at'] as String)
        .isFilter('deleted_at', null)
        .select('animal_id')
        .maybeSingle();
    if (result == null) {
      throw StateError(
        'El historial cambió durante el guardado. Reintenta sin cerrar el formulario.',
      );
    }
  }

  Future<Map<dynamic, dynamic>> _journeyContext(InventorySnapshot s) async {
    if (s.status != 'active' ||
        s.userId.isEmpty ||
        client.auth.currentUser?.id != s.userId) {
      throw StateError('Sesión inválida.');
    }
    final c = await client.rpc('get_my_ranch_context');
    if (client.auth.currentUser?.id != s.userId ||
        c is! Map ||
        c['status'] != 'active' ||
        c['owner_id'] != s.ownerId ||
        !['owner', 'admin', 'worker'].contains(c['role'])) {
      throw StateError('La membresía cambió.');
    }
    return c;
  }

  @override
  bool get supportsOfflineJourneys => universalEnabled && store != null;
  @override
  Future<List<Journey>> refreshLocalJourneys(InventorySnapshot s) async {
    _journeyCaptureScope(s);
    final cached = await store!.readJourneyCache(s.userId, s.ownerId, project);
    return projectedJourneys(
      s,
      cached
          .map(
            (r) => Journey(
              r['id'] as String,
              r['version'] as String,
              Map<String, dynamic>.from(r['payload'] as Map),
              revision: r['revision'] as int?,
            ),
          )
          .toList(),
    );
  }

  void _journeyCaptureScope(InventorySnapshot s) {
    if (!supportsOfflineJourneys ||
        s.status != 'active' ||
        s.userId != client.auth.currentUser?.id ||
        client.auth.currentSession == null ||
        !['owner', 'admin', 'worker'].contains(s.role)) {
      throw StateError('Sesión o membresía no disponible');
    }
    if (s.offline &&
        (s.cachedAt == null ||
            DateTime.now().difference(s.cachedAt!).isNegative ||
            DateTime.now().difference(s.cachedAt!) >
                const Duration(hours: 24))) {
      throw StateError('Actualiza la membresía con conexión');
    }
  }

  Future<void> _queueJourneyChange(
    InventorySnapshot s,
    Journey j,
    String action,
    Map<String, dynamic> changes,
  ) async {
    _journeyCaptureScope(s);
    final ids = [
      if (changes['animalId'] is String) changes['animalId'] as String,
      if (changes['animalIds'] is List)
        ...(changes['animalIds'] as List).cast<String>(),
    ];
    await captureChange(
      s,
      action,
      j.id,
      changes,
      expected: j.payload,
      dependencies: await animalDependencies(s, ids),
      managerOnly: j.type == 'other',
    );
  }

  @override
  Future<Set<String>> pendingJourneyAnimals(
    InventorySnapshot s,
    String journeyId,
  ) async {
    return (await pendingAttendance(s))[journeyId] ?? <String>{};
  }

  @override
  Future<Map<String, Set<String>>> pendingAttendance(
    InventorySnapshot s,
  ) async {
    if (!supportsOfflineJourneys) return {};
    _journeyCaptureScope(s);
    final changes = await store!.localUniversalChanges(
      s.userId,
      s.ownerId,
      project,
    );
    _journeyCaptureScope(s);
    final pending = <String, Set<String>>{};
    for (final entry in changes) {
      final op = entry['operation'] as Map;
      if (entry['state'] == 'confirmed' || op['action'] != 'journey.attend') {
        continue;
      }
      (pending[op['entityId'] as String] ??= <String>{}).add(
        (op['changes'] as Map)['animalId'] as String,
      );
    }
    return pending;
  }

  bool _activeIds(InventorySnapshot s, Set<String> ids) {
    final active = {
      for (final a in s.animals)
        if (a.active) a.id,
    };
    return ids.isNotEmpty && active.containsAll(ids);
  }

  Future<void> _cacheJourneys(
    InventorySnapshot s,
    List<Journey> result, {
    required bool requireRevisions,
  }) async {
    if (!supportsOfflineJourneys) return;
    final revisions = <String, int>{};
    // Use the same 100-entity RPC limit as inventory preparation. A missed
    // revision is rechecked at capture time, never inferred from updated_at.
    for (var start = 0; start < result.length; start += 100) {
      final batch = {for (final j in result.skip(start).take(100)) j.id: j};
      try {
        final data = await client
            .rpc(
              'sync_read_entities',
              params: {
                'p_owner': s.ownerId,
                'p_entities': [
                  for (final id in batch.keys) {'kind': 'journey', 'id': id},
                ],
              },
            )
            .timeout(const Duration(seconds: 20));
        if (data is! List) break;
        final verified = <(String, String, Map<String, dynamic>)>[];
        for (final row in data.whereType<Map>()) {
          final j = batch[row['id']];
          if (j == null ||
              row['kind'] != 'journey' ||
              row['revision'] is! int ||
              !_sameJson(row['data'], j.payload)) {
            continue;
          }
          verified.add(('journey', j.id, Map<String, dynamic>.from(row)));
        }
        await store!.saveEntityRevisions(
          s.userId,
          s.ownerId,
          project,
          verified,
          verify: () => _journeyCaptureScope(s),
        );
        for (final (_, id, row) in verified) {
          revisions[id] = row['revision'] as int;
        }
      } catch (_) {
        _journeyCaptureScope(s);
        break;
      }
    }
    if (requireRevisions && revisions.length != result.length) {
      throw StateError(
        'Faltan revisiones de jornadas. Repite la descarga con conexión.',
      );
    }
    final rows = [
      for (final j in result)
        {
          'id': j.id,
          'version': j.version,
          'payload': j.payload,
          'revision': revisions[j.id],
        },
    ];
    final context = await _journeyContext(s);
    if (requireRevisions && context['role'] != s.role) {
      throw StateError('Los permisos del rancho cambiaron.');
    }
    await store!.saveJourneyCache(s.userId, s.ownerId, project, rows);
  }

  @override
  Future<void> createCustomJourney(
    InventorySnapshot s,
    String id,
    String name,
    String date,
    String product,
    String dose,
    String notes,
    Set<String> animalIds,
  ) async {
    _journeyCaptureScope(s);
    if (!['owner', 'admin'].contains(s.role) ||
        name.trim().isEmpty ||
        name.length > 120) {
      throw StateError('Actividad personalizada no autorizada');
    }
    EventDraft(
      id: id,
      type: 'other',
      date: date,
      product: product,
      notes: notes,
    ).validate();
    if (dose.length > 120) throw StateError('Dosis demasiado larga');
    if (!_activeIds(s, animalIds)) {
      throw StateError('Selección inválida');
    }
    await captureChange(s, 'journey.create', id, {
      'type': 'other',
      'name': name.trim(),
      'date': date,
      'product': product,
      'dose': dose,
      'notes': notes,
      'animalIds': animalIds.toList(),
    }, dependencies: await animalDependencies(s, animalIds));
  }

  @override
  Future<void> addJourneyAnimals(
    InventorySnapshot s,
    Journey j,
    Set<String> animalIds,
  ) async {
    _journeyCaptureScope(s);
    if (!j.open ||
        (j.type == 'other' && s.role == 'worker') ||
        animalIds.length > 1000 ||
        !_activeIds(s, animalIds) ||
        j.roster.any((a) => animalIds.contains(a['id']))) {
      throw StateError('Selección no disponible');
    }
    await _queueJourneyChange(s, j, 'journey.add_animals', {
      'animalIds': animalIds.toList(),
    });
  }

  @override
  Future<List<Journey>> journeys(
    InventorySnapshot s, {
    bool requireRevisions = false,
  }) async {
    final acknowledgements = supportsOfflineJourneys
        ? await store!.confirmedDraftOperations(
            s.userId,
            project,
            kinds: {'journey'},
          )
        : <String>[];
    if (s.offline) {
      _journeyCaptureScope(s);
      final cached = await store!.readJourneyCache(
        s.userId,
        s.ownerId,
        project,
      );
      _universal.verify(s.userId);
      return projectedJourneys(
        s,
        cached
            .map(
              (r) => Journey(
                r['id'] as String,
                r['version'] as String,
                Map<String, dynamic>.from(r['payload'] as Map),
                revision: r['revision'] as int?,
              ),
            )
            .toList(),
      );
    }
    await _journeyContext(s);
    final result = <Journey>[];
    if (incrementalEnabled) {
      final mirror = await _universal.pull(s.userId, s.ownerId);
      for (final raw in (mirror['records'] as List).where(
        (r) => r['kind'] == 'journey',
      )) {
        final row = raw['record'] as Map;
        result.add(
          Journey(
            row['journey_id'] as String,
            row['updated_at'] as String,
            Map<String, dynamic>.from(row['payload'] as Map),
          ),
        );
      }
      await _journeyContext(s);
      result.sort((a, b) => b.date.compareTo(a.date));
      await _cacheJourneys(s, result, requireRevisions: requireRevisions);
      if (supportsOfflineJourneys) {
        await store!.acknowledgeDraftSnapshot(
          s.userId,
          s.ownerId,
          project,
          acknowledgements,
        );
      }
      return projectedJourneys(s, result);
    }
    String? last;
    while (true) {
      var q = client
          .from('journey_sync_records')
          .select('journey_id,updated_at,payload')
          .eq('owner_id', s.ownerId);
      if (last != null) q = q.gt('journey_id', last);
      final rows = await q.order('journey_id').limit(200);
      if (rows.isEmpty) break;
      for (final row in rows) {
        result.add(
          Journey(
            row['journey_id'] as String,
            row['updated_at'] as String,
            Map<String, dynamic>.from(row['payload'] as Map),
          ),
        );
      }
      last = rows.last['journey_id'] as String;
    }
    await _journeyContext(s);
    result.sort((a, b) => b.date.compareTo(a.date));
    await _cacheJourneys(s, result, requireRevisions: requireRevisions);
    if (supportsOfflineJourneys) {
      await store!.acknowledgeDraftSnapshot(
        s.userId,
        s.ownerId,
        project,
        acknowledgements,
      );
    }
    return projectedJourneys(s, result);
  }

  @override
  Future<void> createJourney(
    InventorySnapshot s,
    String id,
    String type,
    String date,
    String product,
    String dose,
    String notes,
    Set<String> animalIds,
  ) async {
    EventDraft(
      id: id,
      type: type,
      date: date,
      weight: type == 'weight' ? 0 : null,
    ).validate();
    if (['note', 'other'].contains(type)) {
      throw StateError('Selecciona un tipo válido de jornada');
    }
    if (universalEnabled) {
      _journeyCaptureScope(s);
      if (!_activeIds(s, animalIds)) {
        throw StateError('Selección inválida');
      }
      await captureChange(s, 'journey.create', id, {
        'type': type,
        'date': date,
        'animalIds': animalIds.toList(),
        'product': product,
        'dose': dose,
        'notes': notes,
      }, dependencies: await animalDependencies(s, animalIds));
      return;
    }
    if (s.offline) {
      _journeyCaptureScope(s);
      if (!_activeIds(s, animalIds)) {
        throw StateError('Selección inválida');
      }
      await queueOperation(s, 'journey.create', id, {
        'type': type,
        'date': date,
        'animalIds': animalIds.toList(),
        'product': product,
        'dose': dose,
        'notes': notes,
      });
      return;
    }
    await _journeyContext(s);
    final fresh = await _loadRemote();
    if (fresh.ownerId != s.ownerId ||
        fresh.userId != s.userId ||
        fresh.status != 'active') {
      throw StateError('La membresía cambió.');
    }
    final roster = fresh.animals
        .where((a) => a.active && animalIds.contains(a.id))
        .map(Journey.rosterEntry)
        .toList();
    if (roster.isEmpty || roster.length != animalIds.length) {
      throw StateError('Actualiza la selección de animales.');
    }
    if (universalEnabled) {
      await queueOperation(s, 'journey.create', id, {
        'type': type,
        'date': date,
        'animalIds': animalIds.toList(),
        'product': product,
        'dose': dose,
        'notes': notes,
      });
      return;
    }
    final prior = await client
        .from('journey_sync_records')
        .select('journey_id')
        .eq('owner_id', s.ownerId)
        .eq('journey_id', id)
        .maybeSingle();
    if (prior != null) return;
    final now = DateTime.now().toUtc().toIso8601String();
    await _journeyContext(s);
    await client
        .from('journey_sync_records')
        .insert({
          'owner_id': s.ownerId,
          'journey_id': id,
          'payload': {
            'id': id,
            'type': type,
            'name': '',
            'date': date,
            'product': product,
            'dose': dose,
            'notes': notes,
            'roster': roster,
            'status': 'in_progress',
            'createdAt': now,
            'updatedAt': now,
            'completedAt': null,
          },
        })
        .select('journey_id')
        .single();
  }

  @override
  Future<void> attendJourney(
    InventorySnapshot s,
    Journey j,
    String animalId,
    double? weight,
  ) async {
    if (universalEnabled) {
      _journeyCaptureScope(s);
      if (!j.open ||
          (j.type == 'other' && s.role == 'worker') ||
          !j.roster.any((a) => a['id'] == animalId) ||
          !s.animals.any((a) => a.id == animalId && a.active)) {
        throw StateError('Animal o jornada no disponible');
      }
      if (j.type == 'weight'
          ? (weight == null ||
                !weight.isFinite ||
                weight < 0 ||
                weight > 100000)
          : weight != null) {
        throw StateError('Peso inválido');
      }
      await _queueJourneyChange(s, j, 'journey.attend', {
        'animalId': animalId,
        'weight': ?weight,
      });
      return;
    }
    final fresh = await _loadRemote();
    if (fresh.ownerId != s.ownerId ||
        fresh.userId != s.userId ||
        !fresh.animals.any((a) => a.id == animalId && a.active)) {
      throw StateError('El animal ya no está activo.');
    }
    final c = await _journeyContext(s);
    final row = await client
        .from('journey_sync_records')
        .select('updated_at,payload')
        .eq('owner_id', s.ownerId)
        .eq('journey_id', j.id)
        .maybeSingle();
    if (row == null || row['updated_at'] != j.version) {
      throw StateError('La jornada cambió. Actualiza antes de continuar.');
    }
    final current = Journey(
      j.id,
      j.version,
      Map<String, dynamic>.from(row['payload'] as Map),
    );
    if (!current.open || !eventTypes.containsKey(current.type)) {
      throw StateError('Jornada no editable.');
    }
    final roster = current.roster;
    final a = roster.where((a) => a['id'] == animalId).firstOrNull;
    if (a == null) throw StateError('Animal no incluido.');
    if (current.type == 'weight' &&
        (weight == null || !weight.isFinite || weight < 0 || weight > 100000)) {
      throw StateError('Peso inválido.');
    }
    final user = client.auth.currentUser;
    if (user == null || user.id != s.userId || c['display_name'] is! String) {
      throw StateError('Sesión inválida.');
    }
    final actor = {
      'authUserId': user.id,
      'email': user.email ?? '',
      'label': c['display_name'],
    };
    final now = DateTime.now().toUtc().toIso8601String();
    if (a['attended'] != true) {
      a['attended'] = true;
      a['attendedAt'] = now;
      a['attendedBy'] = actor;
    }
    if (current.type == 'weight') {
      a['weight'] = weight;
      a['weightUpdatedAt'] = now;
      a['weightUpdatedBy'] = actor;
    }
    final payload = {...current.payload, 'roster': roster, 'updatedAt': now};
    final saved = await client
        .from('journey_sync_records')
        .update({'payload': payload})
        .eq('owner_id', s.ownerId)
        .eq('journey_id', j.id)
        .eq('updated_at', j.version)
        .select('journey_id')
        .maybeSingle();
    if (saved == null) {
      throw StateError('La jornada cambió durante el guardado.');
    }
  }

  @override
  Future<void> resumeJourney(InventorySnapshot s, Journey j) async {
    if (!supportsJourneyResume || j.status != 'incomplete' || j.pending == 0) {
      throw StateError('La jornada no se puede reanudar.');
    }
    if (universalEnabled) {
      captureScope(s, manager: true);
      await _queueJourneyChange(s, j, 'journey.resume', {});
      return;
    }
    if (s.offline) throw StateError('Conéctate para reanudar la jornada');
    final c = await _journeyContext(s);
    if (!['owner', 'admin'].contains(c['role'])) {
      throw StateError('Solo administradores pueden reanudar jornadas.');
    }
    await client.rpc(
      'resume_ranch_journey_v1',
      params: {
        'p_owner_id': s.ownerId,
        'p_journey_id': j.id,
        'p_expected_version': j.version,
      },
    );
    if (client.auth.currentUser?.id == s.userId) onSynced?.call();
  }

  @override
  Future<void> finishJourney(InventorySnapshot s, Journey j) async {
    if (!j.open) throw StateError('La jornada no está en curso');
    if (universalEnabled) {
      captureScope(s, manager: true);
      await _queueJourneyChange(s, j, 'journey.finish', {
        'allowIncomplete': j.pending > 0,
      });
      return;
    }
    final c = await _journeyContext(s);
    if (!['owner', 'admin'].contains(c['role']) || s.offline) {
      throw StateError('Solo administradores pueden finalizar jornadas.');
    }
    if (journeyRpcEnabled) {
      await client.rpc(
        'finish_ranch_journey_v1',
        params: {
          'p_owner_id': s.ownerId,
          'p_journey_id': j.id,
          'p_expected_version': j.version,
          'p_allow_incomplete': j.pending > 0,
        },
      );
    } else {
      await client.rpc(
        'finish_mobile_journey',
        params: {
          'p_owner_id': s.ownerId,
          'p_journey_id': j.id,
          'p_expected_version': j.version,
        },
      );
    }
    if (client.auth.currentUser?.id == s.userId) onSynced?.call();
  }
}
