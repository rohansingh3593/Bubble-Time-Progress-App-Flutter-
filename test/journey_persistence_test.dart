import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';

import 'support/journey_persistence_scenario.dart';

void main() {
  registerJourneyPersistenceScenario(
    () async => Directory.systemTemp,
    viewportSize: const Size(320, 640),
  );
  group('desktop navigation', () {
    registerJourneyPersistenceScenario(
      () async => Directory.systemTemp,
      viewportSize: const Size(1280, 720),
    );
  });
}
