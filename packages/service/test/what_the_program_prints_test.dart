// Proves the program prints only what the logbook can't show, and never quotes
// what an entry holds: runs bin/agent_loop.dart against a real LogbookService,
// with text from a person, the model, a tool and the chat platform in every
// entry, and compares every line it printed until it exited.
import 'dart:async';
import 'dart:convert' show LineSplitter, jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show AskTheModelAction, FetchAction, PostAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ActionProposedByAgentLoop, RefusalNoticeAsked;
import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        AddressInExternalSystem,
        ConversationKind,
        PostedMessage,
        PostEndpoint,
        PlatformName,
        PinName,
        ReceivedText,
        SourceMessageId,
        UserSaid;
import 'package:is_docking_station_entries/is_docking_station_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart'
    show ProgramsNetwork, TrajectoryMakeup;
import 'package:is_logbook_client/is_logbook_client.dart'
    show Entry, LogbookReader;
import 'package:is_logbook_client/is_logbook_client.dart' as client;
import 'package:is_logbook_service/is_logbook_service.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show Kind, SenderWritableKind, UserId;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show
        CalledToolName,
        FinishedModelOutput,
        ModelOutput,
        ModelUsage,
        ProposedToolCalls,
        ToolCall,
        ToolCallId,
        ToolInput;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show ActorId, DecidedBy, EntryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show
        NothingRan,
        Outcome,
        Ran,
        StoppedPartway,
        outcomeOfProposedActionToJson;
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show EventKey, MessageSaid, WhetherForTheAgent, WhetherSaidByAPerson;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show WebResponse, encodeWebResponse;
import 'package:test/test.dart';

import 'fake_flight_director.dart';
import 'given_tool.dart';
import 'loop_sender_table.dart';

/// In every text an entry holds here, and so in nothing the program prints.
const _marker = 'MARKERTEXT';

/// The users the trajectory is assigned.
const _loopUser = 'acme-loop-1';
const _suit = 'acme-suit-1';

void main() {
  late Directory tmp;
  late LogbookService service;
  late client.LogbookWriter writer;
  late LogbookReader reader;
  late String uid;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('agent_loop_log_test_');
    uid = Process.runSync('id', ['-u']).stdout.toString().trim();
    service = await LogbookService.start(
      Directory('${tmp.path}/logbook')..createSync(),
      loopSenderTable(
        uid,
        standIns: [
          'users-assigned-to-trajectory',
          'event-admitted-to-mission',
          'event',
          ...flightDirectorAndDriverStandIns,
        ],
        lines: [modelDriverLine(uid)],
      ),
      File('${tmp.path}/logbook.sock'),
      readSocket: File('${tmp.path}/logbook.read.sock'),
      readDriverProcess: readModelDriverProcess,
      // The loop and suit users stand for no user on this machine: the loop
      // is whoever runs the test.
      uidOf: (user) => UserId.parse(user == _suit ? 4242 : int.parse(uid)),
    );
    writer = client.LogbookWriter('${tmp.path}/logbook.sock');
    reader = LogbookReader('${tmp.path}/logbook.read.sock');
  });

  tearDown(() async {
    await service.close();
    tmp.deleteSync(recursive: true);
  });

  Future<ObjectId> write(SenderWritableKind kind, List<int> body) async =>
      switch (await writer.write(kind, Uint8List.fromList(body))) {
        client.Written(:final entry) => entry,
        client.WriteRefused(:final why) => throw StateError('refused: $why'),
        final other => throw StateError('the logbook did not write: $other'),
      };

  // Admits a person's message that starts a trajectory given a fetching
  // tool, and assigns the trajectory to [_loopUser].
  Future<void> startTrajectory() async {
    final event = await write(Kind.parse('event')!, utf8.encode('{}'));
    final makeup = TrajectoryMakeup.of(
      programsNetwork: ProgramsNetwork.values.first,
      programsItMayRun: const [],
      programsItNeeds: const [],
      givenTools: [givenTool('list_documents')],
    )!;
    final (kind, body) = encodeDecision(
      SaidStartsTrajectory(
        event,
        by: DecidedBy.rules,
        translatedEvent: MessageSaid(
          addressInExternalSystem: AddressInExternalSystem.parse('teams:c1')!,
          containingAddress: null,
          postEndpoint: PostEndpoint.of(PlatformName.parse('teams')!, {
            PinName.parse('conversation')!: 'c1',
          })!,
          key: EventKey.parse('k1')!,
          addressedTo: null,
          node: UserSaid(
            author: ActorId.parse('teams:u1')!,
            source: SourceMessageId.parse('m1')!,
            text: ReceivedText.withBadCharactersReplaced('$_marker person'),
          ),
          conversationKind: ConversationKind.oneToOne,
          byAPerson: WhetherSaidByAPerson.saidByAPerson,
          forTheAgent: WhetherForTheAgent.mentionsTheAgent,
        ),
        mission: const StartsMission(),
        trajectoryMakeup: makeup.toJson(),
      ),
    );
    final trajectory = await write(kind, body);
    await write(
      Kind.usersAssignedToTrajectory,
      utf8.encode(
        jsonEncode({
          'trajectory': trajectory.hex,
          'mission': ObjectId.of(Uint8List.fromList([1])).hex,
          'loopUser': _loopUser,
          'suit': _suit,
        }),
      ),
    );
  }

  // Runs the program as [_loopUser], as far as it can tell, and answers each
  // model call, fetch and post it proposes with the next of [models], [fetches]
  // and [posts], then with an outcome that doesn't read, which ends it: the
  // lines it printed, how it exited, the proposals it made,
  // and those of them it asked a refusal notice for.
  Future<
    ({
      List<String> printed,
      int exitCode,
      List<ObjectId> proposals,
      List<ObjectId> notices,
    })
  >
  run({
    required List<Outcome<ModelOutput>> models,
    List<Outcome<WebResponse>> fetches = const [],
    List<Outcome<List<PostedMessage>>> posts = const [],
  }) async {
    await startTrajectory();
    final id = File('${tmp.path}/bin/id')
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\necho $_loopUser\n');
    Process.runSync('chmod', ['+x', id.path]);
    final loop = await Process.start(
      Platform.resolvedExecutable,
      [
        'run',
        'bin/agent_loop.dart',
        '--logbook-read',
        '${tmp.path}/logbook.read.sock',
        '--logbook-write',
        '${tmp.path}/logbook.sock',
      ],
      environment: {
        'PATH': '${id.parent.path}:${Platform.environment['PATH']}',
      },
    );
    final printed = <String>[];
    final read = [
      for (final out in [loop.stdout, loop.stderr])
        out
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .forEach(printed.add),
    ];

    final proposals = <ObjectId>[];
    final nextModel = models.iterator;
    final nextFetch = fetches.iterator;
    final nextPost = posts.iterator;
    // The next of [answers], or an outcome that doesn't read once they run
    // out, which ends the program.
    Object next<T extends Object>(
      Iterator<T> answers,
      Object Function(T) toJson,
    ) => answers.moveNext()
        ? toJson(answers.current)
        : {'$_marker key': '$_marker value'};
    final answering = reader
        .subscribe(
          kinds: {Kind.parse(KindTheLoopWrites.actionProposed.wireName)!},
        )
        .where((item) => item is Entry)
        .cast<Entry>()
        .asyncMap((entry) async {
          final proposal = ActionProposedByAgentLoop.read(
            utf8.decode(entry.body),
          );
          final result = switch (proposal) {
            ActionProposedByAgentLoop(action: AskTheModelAction()) => next(
              nextModel,
              (outcome) => outcome.toJson((output) => output.toJson()),
            ),
            ActionProposedByAgentLoop(action: FetchAction()) => next(
              nextFetch,
              (outcome) => outcome.toJson(encodeWebResponse),
            ),
            ActionProposedByAgentLoop(action: final PostAction post) => next(
              nextPost,
              post.outcomeToJson,
            ),
            _ => throw StateError(
              'the loop proposed an action this test gives no answer for',
            ),
          };
          proposals.add(entry.id);
          await writeOutcomeAsTheModelDriver(
            writer,
            uid,
            entry.id,
            utf8.encode(
              jsonEncode(
                outcomeOfProposedActionToJson(
                  EntryId.parse(entry.id.hex)!,
                  result,
                ),
              ),
            ),
          );
        })
        .listen(null);
    final exitCode = await loop.exitCode.timeout(
      const Duration(seconds: 60),
      onTimeout: () {
        loop.kill(ProcessSignal.sigkill);
        return fail(
          'the loop did not exit; it printed:\n${printed.join('\n')}',
        );
      },
    );
    await Future.wait(read);
    await answering.cancel();
    final notices = <ObjectId>[];
    await for (final item in reader.subscribe(
      kinds: {Kind.parse(KindTheLoopWrites.refusalNoticeAsked.wireName)!},
    )) {
      if (item is! Entry) break;
      final asked = RefusalNoticeAsked.decode(item.body)!;
      notices.add(ObjectId.parse(asked.proposed.hex)!);
    }
    return (
      printed: printed,
      exitCode: exitCode,
      proposals: proposals,
      notices: notices,
    );
  }

  // Every line of a run ended by an outcome of [last] that doesn't read. A
  // line added to the program fails here, so adding one is a decision.
  Matcher onlyStartAndEnd(ObjectId last) => unorderedEquals([
    startsWith('agent_loop: ready loopUser=$_loopUser read='),
    startsWith('agent_loop: assigned trajectory='),
    'agent_loop: caught up at place none',
    'agent_loop: exiting tempFail (75): OutcomeUnreadable: '
        'the outcome for ${last.hex} does not read',
  ]);

  final callsTheTool = Ran<ModelOutput>(
    ProposedToolCalls(
      text: '$_marker beside a call',
      calls: [
        ToolCall(
          id: ToolCallId.parse('c1')!,
          name: CalledToolName.fromSent('list_documents'),
          input: ToolInput.parse('{}')!,
        ),
      ],
    ),
  );

  test('answers, tool calls, refusals and failures print nothing', () async {
    final ran = await run(
      models: [
        callsTheTool,
        callsTheTool,
        // Leaves so little context that the loop asks for a summary.
        const Ran<ModelOutput>(
          FinishedModelOutput(
            text: '$_marker answer',
            usage: ModelUsage(
              input: 99000,
              cacheRead: 0,
              output: 10,
              contextWindow: 100000,
            ),
          ),
        ),
      ],
      fetches: const [
        NothingRan('$_marker site refusal'),
        StoppedPartway(why: '$_marker site failure', done: null),
      ],
      posts: const [NothingRan('$_marker platform refusal')],
    ).timeout(const Duration(seconds: 80));

    // Three model calls, two fetches, a post, and the summary call whose
    // outcome doesn't read.
    expect(ran.proposals, hasLength(7));
    // The refused post, and neither refused fetch.
    expect(ran.notices, [ran.proposals[5]]);
    expect(ran.printed, onlyStartAndEnd(ran.proposals.last));
    expect(ran.printed.join(), isNot(contains(_marker)));
    expect(ran.exitCode, LoopExit.tempFail.code);
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('a write answered with something else is not quoted', () async {
    final socket = '${tmp.path}/other.sock';
    final other = await ServerSocket.bind(
      InternetAddress(socket, type: InternetAddressType.unix),
      0,
    );
    addTearDown(other.close);
    other.listen((connection) async {
      connection.write('$_marker\n');
      await connection.close();
    });

    await expectLater(
      LogbookWriter(socket).append(
        KindTheLoopWrites.modelRequestPiece.kind,
        ObjectId.of(Uint8List.fromList([1])),
        utf8.encode('x'),
      ),
      throwsA(
        isA<LogbookWriteUncertain>().having(
          withoutQuotedText,
          'logged',
          allOf(contains("doesn't read"), isNot(contains(_marker))),
        ),
      ),
    );
  });

  test('a failed model call prints nothing', () async {
    final ran = await run(models: const [NothingRan('$_marker model failure')])
        .timeout(const Duration(seconds: 80));

    // The model call, and the failure notice whose outcome doesn't read.
    expect(ran.proposals, hasLength(2));
    expect(ran.notices, [ran.proposals.first]);
    expect(ran.printed, onlyStartAndEnd(ran.proposals.last));
    expect(ran.printed.join(), isNot(contains(_marker)));
    expect(ran.exitCode, LoopExit.tempFail.code);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
