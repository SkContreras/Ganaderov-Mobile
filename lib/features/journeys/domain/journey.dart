import '../../livestock/domain/inventory.dart';
import '../../livestock/domain/event_draft.dart';

const standardJourneyTypes = {
  'weight',
  'bath',
  'vaccine',
  'deworm',
  'injection',
  'medication',
  'review',
};

class Journey {
  const Journey(
    this.id,
    this.version,
    this.payload, {
    this.revision,
    this.syncState,
  });
  final String? syncState;
  final int? revision;
  final String id, version;
  final Map<String, dynamic> payload;
  String get type => payload['type']?.toString() ?? '';
  String get title => type == 'other'
      ? (payload['name']?.toString() ?? 'Actividad personalizada')
      : eventTypes[type] ?? type;
  String get status => payload['status']?.toString() ?? '';
  String get date => payload['date']?.toString() ?? '';
  bool get open => status == 'in_progress';
  List<Map<String, dynamic>> get roster => (payload['roster'] as List)
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();
  int get size => (payload['roster'] as List).length;
  int get attended => (payload['roster'] as List)
      .whereType<Map>()
      .where((a) => a['attended'] == true)
      .length;
  int get pending => size - attended;
  static Map<String, dynamic> rosterEntry(InventoryAnimal a) => {
    'id': a.id,
    for (final k in ['tag', 'name', 'sex', 'color', 'status']) k: a.value(k),
    'attended': false,
  };
}

abstract interface class JourneyRepository {
  Future<List<Journey>> journeys(InventorySnapshot snapshot);
  Future<void> createJourney(
    InventorySnapshot snapshot,
    String id,
    String type,
    String date,
    String product,
    String dose,
    String notes,
    Set<String> animalIds,
  );
  Future<void> finishJourney(InventorySnapshot snapshot, Journey journey);
  Future<void> resumeJourney(InventorySnapshot snapshot, Journey journey);
  bool get supportsJourneyResume;
  Future<void> attendJourney(
    InventorySnapshot snapshot,
    Journey journey,
    String animalId,
    double? weight,
  );
}

abstract interface class ExtendedJourneyRepository {
  bool get supportsOfflineJourneys;
  Future<void> createCustomJourney(
    InventorySnapshot snapshot,
    String id,
    String name,
    String date,
    String product,
    String dose,
    String notes,
    Set<String> animalIds,
  );
  Future<void> addJourneyAnimals(
    InventorySnapshot snapshot,
    Journey journey,
    Set<String> animalIds,
  );
  Future<Set<String>> pendingJourneyAnimals(
    InventorySnapshot snapshot,
    String journeyId,
  );
  Future<List<Journey>> refreshLocalJourneys(InventorySnapshot snapshot);
}

/// Read the pending attendance for every roster in one query.
abstract interface class JourneyQueue {
  Future<Map<String, Set<String>>> pendingAttendance(
    InventorySnapshot snapshot,
  );
}
