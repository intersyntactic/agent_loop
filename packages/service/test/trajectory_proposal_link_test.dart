// Proves TrajectoryProposalLink against a real LogbookService for the write
// side (the action-proposed-by-agent-loop entry it writes, named by the id the
// logbook gave it), and a fake `returned` stream for the read side, matched by
// that id, never a hash of the proposal's body alone.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show AskTheModelAction, ModelRequestEntryId;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ProposalOfAction, ProposedForTheModelCall;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_service/is_logbook_service.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show Kind;
import 'package:is_logbook_client/is_logbook_client.dart'
    show Entry, LogbookReader, ReadUnreachable;
import 'package:is_logbook_client/is_logbook_client.dart' as client;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;
import 'package:is_node_vocabulary/testing.dart' show fixtureEntryId;
import 'package:test/test.dart';

import 'loop_sender_table.dart';

final _call = AskTheModelAction(
  ModelRequestEntryId(request: EntryId.parse('ab' * 32)!),
);

/// Writes the model call at [step] through [link].
Future<EntryId> _propose(TrajectoryProposalLink link, int step) =>
    link.writeProposal(_call, at: ProposedForTheModelCall.at(step));

void main() {
  late Directory tmp;
  late LogbookService service;
  late ObjectId root;
  final proposedKind = Kind.parse('action-proposed-by-agent-loop')!;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('agent_loop_proposal_link_test_');
    final uid = Process.runSync('id', ['-u']).stdout.toString().trim();
    service = await LogbookService.start(
      LogbookService.openRecord(
        Directory('${tmp.path}/logbook')..createSync(),
      )!,
      loopSenderTable(uid, standIns: ['users-assigned-to-trajectory']),
      File('${tmp.path}/logbook.sock'),
      readSocket: File('${tmp.path}/logbook.read.sock'),
    );
    // The loop only writes on a trajectory's chain, which an assignment
    // starts; a chain no trajectory owns takes only what `extends:` allows.
    final written = await client.LogbookWriter('${tmp.path}/logbook.sock')
        .write(
          Kind.usersAssignedToTrajectory,
          utf8.encode(
            '{"trajectory":"${'a1' * 32}","mission":"${'b1' * 32}",'
            '"loopUser":"$uid","suit":"1002"}',
          ),
        );
    root = (written as client.Written).entry;
  });

  tearDown(() async {
    await service.close();
    tmp.deleteSync(recursive: true);
  });

  TrajectoryChain chainFromRoot() => TrajectoryChain(
    writer: LogbookWriter('${tmp.path}/logbook.sock'),
    tip: root,
  );

  test('writes the proposal on the chain and gives the id the logbook gave '
      'it; hands back the body of the outcome naming that id', () async {
    final returned = StreamController<ReturnedResult>();
    final link = TrajectoryProposalLink(
      chain: chainFromRoot(),
      returned: returned.stream,
    );

    final writtenEntry = LogbookReader('${tmp.path}/logbook.read.sock')
        .subscribe(kinds: {proposedKind})
        .firstWhere((item) => item is Entry);
    final id = await _propose(link, 1);
    final entry = await writtenEntry as Entry;

    expect(id, entry.entryId);
    expect(entry.previous, root);
    // The body is built from the same place the link records.
    expect(
      utf8.decode(entry.body),
      _call.proposal(at: ProposedForTheModelCall.at(1)),
    );

    final outcome = link.outcomeNaming(id);
    // A result for some other proposal is passed over.
    returned.add((
      proposed: fixtureEntryId('another proposal'),
      resultEntry: fixtureEntryId('wrong-result-entry'),
      body: 'not this one',
    ));
    final resultEntry = fixtureEntryId('the-matching-result-entry');
    returned.add((proposed: id, resultEntry: resultEntry, body: 'this one'));

    expect(await outcome, 'this one');
    // Its result entry is reachable by the proposal's place, once.
    expect(link.resultEntryAt(ProposedForTheModelCall.at(1)), resultEntry);
    expect(link.resultEntryAt(ProposedForTheModelCall.at(1)), isNull);

    await link.close();
    await returned.close();
  });

  test('an outcome that arrives before it is asked for is kept', () async {
    final returned = StreamController<ReturnedResult>.broadcast();
    final link = TrajectoryProposalLink(
      chain: chainFromRoot(),
      returned: returned.stream,
    );

    final id = await _propose(link, 2);
    returned.add((
      proposed: id,
      resultEntry: fixtureEntryId('early-result-entry'),
      body: 'early',
    ));
    await Future<void>.delayed(Duration.zero);

    expect(await link.outcomeNaming(id), 'early');
    expect(
      link.resultEntryAt(ProposedForTheModelCall.at(2)),
      fixtureEntryId('early-result-entry'),
    );

    await link.close();
    await returned.close();
  });

  test('a read failure on the results fails the outcome awaited, any asked '
      'for later, and ended', () async {
    final returned = StreamController<ReturnedResult>();
    final link = TrajectoryProposalLink(
      chain: chainFromRoot(),
      returned: returned.stream,
    );

    final first = await _propose(link, 3);
    final awaited = link.outcomeNaming(first);
    returned.addError(const ReadUnreachable('socket: gone'));

    await expectLater(awaited, throwsA(isA<ReadUnreachable>()));
    final second = await _propose(link, 4);
    await expectLater(
      link.outcomeNaming(second),
      throwsA(isA<ReadUnreachable>()),
    );
    await expectLater(link.ended, throwsA(isA<ReadUnreachable>()));
    await returned.close();
  });

  test('results that simply end fail ended with FeedEnded, and an outcome '
      'asked for after never hangs', () async {
    final returned = StreamController<ReturnedResult>();
    final link = TrajectoryProposalLink(
      chain: chainFromRoot(),
      returned: returned.stream,
    );

    await returned.close();

    await expectLater(link.ended, throwsA(isA<FeedEnded>()));
    final id = await _propose(link, 5);
    await expectLater(link.outcomeNaming(id), throwsA(isA<FeedEnded>()));
  });
}
