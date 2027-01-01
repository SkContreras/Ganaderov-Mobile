import 'dart:typed_data';

import 'inventory.dart';
import 'event_draft.dart';

typedef InitialPhoto = ({String id, String name, Uint8List bytes});

abstract interface class AnimalRegistration {
  Future<void> registerAnimal(
    InventorySnapshot snapshot,
    String id,
    String operationId,
    Map<String, dynamic> fields,
    List<EventDraft> events,
    List<InitialPhoto> photos,
  );
}

abstract interface class GalleryCapture {
  Future<void> addPhotos(
    InventorySnapshot snapshot,
    String animalId,
    List<InitialPhoto> photos,
  );
}
