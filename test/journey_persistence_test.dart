import 'dart:io';
import 'dart:ui' show Size;

import 'support/journey_persistence_scenario.dart';

void main() {
  registerJourneyPersistenceScenario(
    () async => Directory.systemTemp,
    viewportSize: const Size(320, 640),
  );
}
