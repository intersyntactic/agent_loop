// Writes an outcome the way it arrives live: the flight director's decision on
// the proposal, then the model driver's take of that decision, then the
// driver's outcome after its take, the only place the logbook takes one before
// the decision expires.
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_driver_version_check/is_driver_version_check.dart'
    show DriverVersion, DriverVersionExpectedBody;
import 'package:is_logbook_service/is_logbook_service.dart'
    show
        Alive,
        DriverProcess,
        DriverProcessRead,
        DriverProcessReading,
        ProcessLife;
import 'package:is_logbook_client/is_logbook_client.dart' as client;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';

/// The kinds a test writes in place of the flight director and the model
/// driver, for `standIns`.
const flightDirectorAndDriverStandIns = [
  'flight-director-decision-on-action',
  'driver-version-expected',
  'take',
  'outcome-of-proposed-action',
];

final _model = DriverName.parse('model')!;
const _modelUnit = 'model-driver.service';

/// The version the model driver runs, read from the slice infra starts it in.
final _modelVersion = DriverVersion.parse(
  '0::/system.slice/system-version_${'a' * 40}_${'c' * 12}.slice/$_modelUnit',
)!;

/// The sender table's line naming [uid] the model driver's user, in its unit.
String modelDriverLine(String uid) => 'driver: model $uid=$_modelUnit';

/// Reads every socket's process as the model driver's, running and at the
/// expected version: the test's one user is the loop, the flight director and
/// the driver at once.
DriverProcessReading readModelDriverProcess(Socket _) =>
    DriverProcessRead.of(const _RunningProcess(), _modelVersion)!;

final class _RunningProcess implements DriverProcess {
  const _RunningProcess();

  @override
  ProcessLife life() => const Alive(1);

  @override
  void close() {}
}

/// Allows [proposal] as the flight director, takes the decision as the model
/// driver's user [uid], and writes [body] after the take: the outcome's id.
Future<ObjectId> writeOutcomeAsTheModelDriver(
  client.LogbookWriter writer,
  String uid,
  ObjectId proposal,
  List<int> body,
) async {
  // The same bytes each time, so every call after the first finds it.
  final expected = await writer.write(
    Kind.driverVersionExpected,
    DriverVersionExpectedBody(_model, _modelVersion).encode(),
  );
  _entryOf(expected, 'expected version');
  final decided = await writer.write(
    Kind.flightDirectorDecisionOnAction,
    DecisionBody(
      proposal,
      AllowHead(_model, DateTime.utc(2100), reads: const {}),
      Uint8List(0),
    ).encode(),
  );
  final decision = _entryOf(decided, 'decision');
  final taken = await writer.write(
    Kind.take,
    Uint8List.fromList(
      'user $uid\nnonce ${decision.hex.substring(0, 32)}\n'.codeUnits,
    ),
    previous: decision,
  );
  final outcome = await writer.write(
    Kind.outcomeOfProposedAction,
    body,
    previous: _entryOf(taken, 'take'),
  );
  return _entryOf(outcome, 'outcome');
}

ObjectId _entryOf(client.WriteResult result, String what) => switch (result) {
  client.Written(:final entry) || client.AlreadyRecorded(:final entry) => entry,
  client.WriteRefused(:final why) => throw StateError(
    'the logbook refused the $what: $why',
  ),
  _ => throw StateError('the logbook did not take the $what: $result'),
};
