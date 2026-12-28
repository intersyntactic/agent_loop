// Proves followResults against a real LogbookService: an
// outcome-of-proposed-action entry decodes into its ReturnedResult, and a
// body of some other shape under the same kind is skipped rather than
// thrown.
import 'dart:convert';
import 'dart:io';

import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ActionProposedByAgentLoop;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_service/is_logbook_service.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show Kind;
import 'package:is_logbook_client/is_logbook_client.dart' as client;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;
import 'package:test/test.dart';

import 'fake_flight_director.dart';
import 'loop_sender_table.dart';

void main() {
  late Directory tmp;
  late LogbookService service;
  late client.LogbookWriter writer;
  late client.LogbookReader reader;
  final uid = Process.runSync('id', ['-u']).stdout.toString().trim();

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('agent_loop_results_test_');
    service = await LogbookService.start(
      LogbookService.openRecord(
        Directory('${tmp.path}/logbook')..createSync(),
      )!,
      loopSenderTable(
        uid,
        standIns: [
          'users-assigned-to-trajectory',
          ...flightDirectorAndDriverStandIns,
        ],
        readsAlso: ['outcome-of-proposed-action'],
        lines: [modelDriverLine(uid)],
      ),
      File('${tmp.path}/logbook.sock'),
      readSocket: File('${tmp.path}/logbook.read.sock'),
      readDriverProcess: readModelDriverProcess,
    );
    writer = client.LogbookWriter('${tmp.path}/logbook.sock');
    reader = client.LogbookReader('${tmp.path}/logbook.read.sock');
  });

  tearDown(() async {
    await service.close();
    tmp.deleteSync(recursive: true);
  });

  test('decodes a result entry, and skips one of another shape', () async {
    // The logbook takes an outcome only after a decision on a proposal on
    // a trajectory's chain, so each outcome gets a proposal of its own.
    var tip = await _written(
      writer.write(
        Kind.usersAssignedToTrajectory,
        utf8.encode(
          '{"trajectory":"${'a1' * 32}","mission":"${'b1' * 32}",'
          '"loopUser":"$uid","suit":"1002"}',
        ),
      ),
    );
    Future<ObjectId> propose(String body) async => tip = await _written(
      writer.write(
        ActionProposedByAgentLoop.kind,
        utf8.encode(body),
        previous: tip,
      ),
    );

    await writeOutcomeAsTheModelDriver(
      writer,
      uid,
      await propose('first'),
      utf8.encode(jsonEncode({'not': 'a result'})),
    );
    final proposal = await propose('second');
    final proposed = EntryId.parse(proposal.hex)!;
    await writeOutcomeAsTheModelDriver(
      writer,
      uid,
      proposal,
      utf8.encode(
        jsonEncode({
          'proposed': proposed.hex,
          'result': {'kind': 'ran', 'output': 'ok'},
        }),
      ),
    );

    final found = <ReturnedResult>[];
    final sub = followResults(reader).listen(found.add);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await sub.cancel();

    expect(found, hasLength(1));
    expect(found.single.proposed, proposed);
    expect(jsonDecode(found.single.body), {
      'proposed': proposed.hex,
      'result': {'kind': 'ran', 'output': 'ok'},
    });
  });

  test('hands on an outcome whose result holds U+FFFE, so the call it names '
      'ends rather than waiting for ever', () async {
    final tip = await _written(
      writer.write(
        Kind.usersAssignedToTrajectory,
        utf8.encode(
          '{"trajectory":"${'a1' * 32}","mission":"${'b1' * 32}",'
          '"loopUser":"$uid","suit":"1002"}',
        ),
      ),
    );
    final proposal = await _written(
      writer.write(
        ActionProposedByAgentLoop.kind,
        utf8.encode('a fetch'),
        previous: tip,
      ),
    );
    final proposed = EntryId.parse(proposal.hex)!;
    // As a driver that let a fetched page's U+FFFE through would write it.
    await writeOutcomeAsTheModelDriver(
      writer,
      uid,
      proposal,
      utf8.encode(
        '{"proposed":"${proposed.hex}","result":{"kind":"ran",'
        '"output":"a \\ufffe b"}}',
      ),
    );

    final found = <ReturnedResult>[];
    final sub = followResults(reader).listen(found.add);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await sub.cancel();

    expect([for (final r in found) r.proposed], [proposed]);
    expect(readOutcomeBody(found.single.body), isA<UnreadableOutcome>());
  });
}

Future<ObjectId> _written(Future<client.WriteResult> write) async =>
    switch (await write) {
      client.Written(:final entry) => entry,
      final other => throw StateError('the logbook did not take it: $other'),
    };
