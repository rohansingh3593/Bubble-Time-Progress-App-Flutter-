import 'dart:io';

import 'support/journey_persistence_scenario.dart';

void main() {
  registerJourneyPersistenceScenario(() async => Directory.systemTemp);
}
