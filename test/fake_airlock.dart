// Writes an outcome the way the airlock writes one: a decision on the
// proposal, then the outcome on that decision's chain, which is the only
// place the logbook takes one.
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_client/is_logbook_client.dart' as client;
import 'package:is_logbook_format/is_logbook_format.dart';

/// The kinds a test writes in place of the airlock, for `standIns`.
const airlockStandIns = [
  'airlock-decision-on-action',
  'outcome-of-proposed-action',
];

/// Allows [proposal] and writes [body] as its outcome through [writer]:
/// the outcome's id.
Future<ObjectId> writeOutcomeAsTheAirlock(
  client.LogbookWriter writer,
  ObjectId proposal,
  List<int> body,
) async {
  final decision = DecisionBody(
    proposal,
    AllowHead(DriverName.parse('model')!, DateTime.utc(2100)),
    Uint8List(0),
  );
  final decided = await writer.write(
    Kind.airlockDecisionOnAction,
    decision.encode(),
  );
  final outcome = await writer.write(
    Kind.outcomeOfProposedAction,
    body,
    previous: _entryOf(decided, 'decision'),
  );
  return _entryOf(outcome, 'outcome');
}

ObjectId _entryOf(client.WriteResult result, String what) => switch (result) {
  client.Written(:final entry) => entry,
  _ => throw StateError('the logbook did not take the $what: $result'),
};
