// Proves followTrajectoryHistory and trajectoryInput against a
// real LogbookService: a docking-station-shaped event-admitted-to-mission
// entry (built with is_docking_station_entries' own encodeDecision, not
// hand-written JSON) interleaves correctly with the loop's own turns, in
// logbook order, and becomes one input item per event.
import 'dart:async';
import 'dart:convert' show jsonDecode, jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show
        Action,
        AskTheModelAction,
        FetchAction,
        MakeWebRequestsAction,
        ModelRequestEntryId,
        PostAction,
        PostApprovalCardAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show
        ActionProposedByAgentLoop,
        HistorySummaryAsked,
        ProposedAgainAfterVerdict,
        ProposedForAnApprovalCard,
        ProposedForTheModelCall,
        ProposedForThePost,
        RefusalNoticeAsked;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show
        Outcome,
        NothingRan,
        Ran,
        StoppedPartway,
        WhatWouldFixIt,
        outcomeOfProposedActionToJson;
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show
        ChosenInDialog,
        EventKey,
        MessageSaid,
        PersonChoseCallSettings,
        ShownMessageJudged,
        WhetherForTheAgent,
        WhetherSaidByAPerson;
import 'package:is_tool_call_handler/is_tool_call_handler.dart' show Result;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show
        BodyToKeep,
        ChangingMethod,
        ChangingRequests,
        ContentType,
        ProposedRequest,
        TextRequestBody,
        SiteReason,
        SuccessfulResponse,
        TextBody,
        UnsuccessfulResponse,
        WebFetch,
        WebResponse,
        encodeWebResponse;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show CutOffModelOutput, FinishedModelOutput, ModelOutput;
import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show Origin, WebPath;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        AddressInExternalSystem,
        ApprovalCardSecretSha256,
        CardButton,
        ConversationKind,
        PostContent,
        PostText,
        PostedMessage,
        PlatformName,
        PinName,
        PostEndpoint,
        ReceivedText,
        ServerAssignedMessageId,
        SourceMessageId,
        HeldOffVerdict,
        UserSaid,
        encodePostedMessage;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show Effort, ModelAndAccount, ModelName, ToolFailed, ToolRan, ToolRefused;
import 'package:checked_json/checked_json.dart' show JsonObject;
import 'package:is_docking_station_entries/is_docking_station_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart'
    show ProgramsNetwork, TrajectoryMakeup;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_service/is_logbook_service.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show Kind;
import 'package:is_logbook_client/is_logbook_client.dart' show LogbookReader;
import 'package:is_logbook_client/is_logbook_client.dart' as client;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show ActorId, DecidedBy, EntryId, TrajectoryId;
import 'package:test/test.dart';

import 'fake_flight_director.dart';

import 'loop_sender_table.dart';
import 'response_statuses.dart';

/// A model call, whose outcome every model call's codec writes alike.
final _aModelCall = AskTheModelAction(
  ModelRequestEntryId(request: EntryId.parse('ab' * 32)!),
);

/// A post, whose outcome every post's codec writes alike.
final _aPost = PostAction(PostContent(text: PostText.parse('hi')!));

void main() {
  late Directory tmp;
  late LogbookService service;
  late client.LogbookWriter rawWriter;
  late LogbookReader reader;
  late String uid;
  // The trajectory each test's assignment names, and its admissions are on.
  final trajectoryUnderTest = TrajectoryId.parse('a1' * 32)!;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('agent_loop_history_test_');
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
    );
    rawWriter = client.LogbookWriter('${tmp.path}/logbook.sock');
    reader = LogbookReader('${tmp.path}/logbook.read.sock');
  });

  tearDown(() async {
    await service.close();
    tmp.deleteSync(recursive: true);
  });

  test('merges an admitted message with the loop\'s own summary marker, '
      'oldest first, and renders only the message', () async {
    final rootResult = await rawWriter.write(
      Kind.usersAssignedToTrajectory,
      Uint8List.fromList(
        '{"trajectory":"${trajectoryUnderTest.hex}",'
                '"mission":"${ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex}",'
                '"loopUser":"$uid","suit":"1002"}'
            .codeUnits,
      ),
    );
    final root = (rootResult as client.Written).entry;

    // The relay's own raw event, written before the admission that names
    // it: the loop never subscribes to it, so it never shows in the feed.
    final eventKind = Kind.parse('event')!;
    final rawEventBody = utf8.encode('{"type":"message"}');
    final rawEventResult = await rawWriter.write(
      eventKind,
      Uint8List.fromList(rawEventBody),
    );
    final rawEventEntry = (rawEventResult as client.Written).entry;

    // The admission that admits the user's message, exactly as the
    // docking station would encode it.
    final admission = SaidOnTrajectory(
      rawEventEntry,
      by: DecidedBy.rules,
      translatedEvent: MessageSaid(
        addressInExternalSystem: AddressInExternalSystem.parse('teams:c1')!,
        containingAddress: null,
        postEndpoint: null,
        key: EventKey.parse('k1')!,
        addressedTo: ActorId.parse('teams:cam')!,
        node: UserSaid(
          author: ActorId.parse('teams:u1')!,
          source: SourceMessageId.parse('m1')!,
          text: ReceivedText.withBadCharactersReplaced('hey are you there'),
        ),
        conversationKind: ConversationKind.oneToOne,
        byAPerson: WhetherSaidByAPerson.saidByABot,
        forTheAgent: WhetherForTheAgent.mentionsTheAgent,
      ),
      trajectory: TrajectoryId.parse('a1' * 32)!,
      startsTurn: true,
    );
    final (admittedKind, admittedBody) = encodeDecision(admission);
    final admittedResult = await rawWriter.write(admittedKind, admittedBody);
    final admittedHash = (admittedResult as client.Written).entry;

    final chain = TrajectoryChain(
      writer: LogbookWriter('${tmp.path}/logbook.sock'),
      tip: root,
    );
    final markerHash = await chain.appendEntry(
      KindTheLoopWrites.historySummaryAsked,
      HistorySummaryAsked.at(step: 0, upTo: admittedHash)!.encode(),
    );

    final items = <TrajectoryFeedItem>[];
    final sub = followTrajectoryHistory(
      reader,
      trajectory: trajectoryUnderTest,
    ).listen(items.add);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await sub.cancel();
    final found = items.whereType<TrajectoryEvent>().toList();

    expect(items.last, isA<CaughtUpWithTrajectory>());
    expect(found, hasLength(2));
    expect(found[0], isA<SaidByUser>());
    expect((found[0] as SaidByUser).hash, admittedHash);
    expect((found[0] as SaidByUser).text, 'hey are you there');
    expect((found[0] as SaidByUser).startsTurn, isTrue);
    expect((found[0] as SaidByUser).byAPerson, WhetherSaidByAPerson.saidByABot);
    expect(
      (found[0] as SaidByUser).address,
      AddressInExternalSystem.parse('teams:c1'),
    );
    expect(
      found[1],
      isA<SummaryAsked>()
          .having((s) => s.hash, 'hash', markerHash)
          .having((s) => s.asked.upTo, 'upTo', admittedHash),
    );

    expect(_itemsOf(found), [
      {'kind': 'user', 'text': 'hey are you there'},
    ]);
  });

  test('a summary marker the loop cannot read stops the feed, rather than '
      'replaying its call as an ordinary answer', () async {
    final rootResult = await rawWriter.write(
      Kind.usersAssignedToTrajectory,
      Uint8List.fromList(
        '{"trajectory":"${trajectoryUnderTest.hex}",'
                '"mission":"${ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex}",'
                '"loopUser":"$uid","suit":"1002"}'
            .codeUnits,
      ),
    );
    final chain = TrajectoryChain(
      writer: LogbookWriter('${tmp.path}/logbook.sock'),
      tip: (rootResult as client.Written).entry,
    );
    final asked = HistorySummaryAsked.at(
      step: 0,
      upTo: ObjectId.of(Uint8List.fromList('u'.codeUnits)),
    )!;
    await chain.appendEntry(
      KindTheLoopWrites.historySummaryAsked,
      utf8.encode(jsonEncode({...asked.toJson(), 'stepp': 0})),
    );

    await expectLater(
      followTrajectoryHistory(reader, trajectory: trajectoryUnderTest),
      emitsThrough(
        emitsError(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('summary marker'),
          ),
        ),
      ),
    );
  });

  test('a refusal notice comes back as asked for, then as ended by the '
      'outcome that names it', () async {
    final root = await rawWriter.write(
      Kind.usersAssignedToTrajectory,
      utf8.encode(
        jsonEncode({
          'trajectory': trajectoryUnderTest.hex,
          'mission': ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex,
          'loopUser': uid,
          'suit': '1002',
        }),
      ),
    );
    final chain = TrajectoryChain(
      writer: LogbookWriter('${tmp.path}/logbook.sock'),
      tip: (root as client.Written).entry,
    );
    final refused = EntryId.parse('c4' * 32)!;
    final outcomes = <Outcome<List<PostedMessage>>>[
      Ran([
        PostedMessage.answering(
          PostEndpoint.of(PlatformName.parse('teams')!, {
            PinName.parse('conversation')!: 'c1',
          })!,
          ServerAssignedMessageId.parse('m-notice')!,
        ),
      ]),
      // Posted as no message, so nobody saw one.
      const Ran([]),
      const NothingRan('no rule for notices here'),
    ];
    final asked = <ObjectId>[];
    for (final outcome in outcomes) {
      final notice = await chain.appendEntry(
        KindTheLoopWrites.refusalNoticeAsked,
        RefusalNoticeAsked(refused).encode(),
      );
      asked.add(notice);
      await writeOutcomeAsTheModelDriver(
        rawWriter,
        uid,
        notice,
        utf8.encode(
          jsonEncode(
            outcomeOfProposedActionToJson(
              EntryId.parse(notice.hex)!,
              _aPost.outcomeToJson(outcome),
            ),
          ),
        ),
      );
    }

    final items = <TrajectoryFeedItem>[];
    final sub = followTrajectoryHistory(
      reader,
      trajectory: trajectoryUnderTest,
    ).listen(items.add);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await sub.cancel();

    expect(
      [
        for (final item in items)
          if (item case NoticeAsked(:final hash, :final proposed))
            (hash, proposed.hex)
          else if (item case NoticeEnded(asked: final of, :final posted))
            (of, posted)
          else
            item.runtimeType,
      ],
      [
        (asked[0], refused.hex),
        (asked[0], true),
        (asked[1], refused.hex),
        (asked[1], false),
        (asked[2], refused.hex),
        (asked[2], false),
        CaughtUpWithTrajectory,
      ],
    );
  });

  test('keeps only its own trajectory\'s admissions, though the feed carries '
      'every trajectory\'s', () async {
    await rawWriter.write(
      Kind.usersAssignedToTrajectory,
      Uint8List.fromList(
        '{"trajectory":"${trajectoryUnderTest.hex}",'
                '"mission":"${ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex}",'
                '"loopUser":"$uid","suit":"1002"}'
            .codeUnits,
      ),
    );
    var written = 0;
    Future<ObjectId> admit(String text, {TrajectoryId? on}) async {
      final n = written++;
      final raw = await rawWriter.write(
        Kind.parse('event')!,
        Uint8List.fromList(utf8.encode('{"n":$n}')),
      );
      final said = MessageSaid(
        addressInExternalSystem: AddressInExternalSystem.parse('teams:c1')!,
        containingAddress: null,
        postEndpoint: null,
        key: EventKey.parse('k$n')!,
        addressedTo: null,
        node: UserSaid(
          author: ActorId.parse('teams:u1')!,
          source: SourceMessageId.parse('m$n')!,
          text: ReceivedText.withBadCharactersReplaced(text),
        ),
        conversationKind: ConversationKind.oneToOne,
        byAPerson: WhetherSaidByAPerson.saidByAPerson,
        forTheAgent: WhetherForTheAgent.mentionsTheAgent,
      );
      final event = (raw as client.Written).entry;
      final (kind, body) = encodeDecision(switch (on) {
        null => SaidStartsTrajectory(
          event,
          by: DecidedBy.rules,
          translatedEvent: said,
          mission: const StartsMission(),
          // Unreadable: another trajectory's makeup must not stop this one.
          trajectoryMakeup: JsonObject.of({'programsNetwork': 'nowhere'}),
        ),
        final trajectory => SaidOnTrajectory(
          event,
          by: DecidedBy.rules,
          translatedEvent: said,
          trajectory: trajectory,
          startsTurn: true,
        ),
      });
      return ((await rawWriter.write(kind, body)) as client.Written).entry;
    }

    await admit('another conversation starts');
    await admit('in another conversation', on: TrajectoryId.parse('b2' * 32));
    final mine = await admit('in this one', on: trajectoryUnderTest);

    final items = <TrajectoryFeedItem>[];
    final errors = <Object>[];
    final sub = followTrajectoryHistory(
      reader,
      trajectory: trajectoryUnderTest,
    ).listen(items.add, onError: errors.add);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await sub.cancel();

    expect(errors, isEmpty);
    expect(items.last, isA<CaughtUpWithTrajectory>());
    expect(
      [for (final e in items.whereType<TrajectoryEvent>()) e.hash],
      [mine],
    );
  });

  test("keeps a verdict on a message the agent posted, only its own "
      "trajectory's, and shows the model nothing of it", () async {
    var written = 0;
    Future<ObjectId> judge(String message, {required TrajectoryId on}) async {
      final n = written++;
      final raw = await rawWriter.write(
        Kind.parse('event')!,
        Uint8List.fromList(utf8.encode('{"n":$n}')),
      );
      final (kind, body) = encodeDecision(
        ShownMessageJudgedOnTrajectory(
          (raw as client.Written).entry,
          by: DecidedBy.rules,
          translatedEvent: ShownMessageJudged(
            addressInExternalSystem: AddressInExternalSystem.parse('teams:c1')!,
            containingAddress: null,
            addressedTo: null,
            postEndpoint: null,
            from: ActorId.parse('teams:u1')!,
            key: EventKey.parse('k$n')!,
            to: ServerAssignedMessageId.parse(message)!,
            approvalCardSecretSha256: ApprovalCardSecretSha256.parse(
              'c3' * 32,
            )!,
            button: CardButton.refuse,
          ),
          trajectory: on,
        ),
      );
      return ((await rawWriter.write(kind, body)) as client.Written).entry;
    }

    await judge('card-1', on: TrajectoryId.parse('b2' * 32)!);
    final mine = await judge('card-2', on: trajectoryUnderTest);

    final items = <TrajectoryFeedItem>[];
    final sub = followTrajectoryHistory(
      reader,
      trajectory: trajectoryUnderTest,
    ).listen(items.add);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await sub.cancel();
    final found = items.whereType<TrajectoryEvent>().toList();

    expect(
      found.single,
      isA<ShownMessageJudgedByUser>()
          .having((e) => e.hash, 'hash', mine)
          .having((e) => e.from, 'from', ActorId.parse('teams:u1'))
          .having((e) => e.to, 'to', ServerAssignedMessageId.parse('card-2'))
          .having((e) => e.verdict, 'verdict', isA<HeldOffVerdict>()),
    );
    expect(_itemsOf(found), isEmpty);
    expect(unansweredTurn(found), isNull);
  });

  final cardId = ServerAssignedMessageId.parse('m-card')!;
  final postedCard = [
    PostedMessage.answering(
      PostEndpoint.of(PlatformName.parse('teams')!, {
        PinName.parse('conversation')!: 'c1',
      })!,
      cardId,
    ),
  ];
  for (final (how, cardOutcome, posted)
      in <(String, Outcome<List<PostedMessage>>, Set<ServerAssignedMessageId>)>[
        ('posted', Ran(postedCard), {cardId}),
        (
          'posted in part',
          StoppedPartway(why: 'the second message failed', done: postedCard),
          {},
        ),
      ]) {
    test('an action that needs approval, its card $how and its later proposal '
        'are read back from the logbook as the loop wrote them', () async {
      final rootResult = await rawWriter.write(
        Kind.usersAssignedToTrajectory,
        Uint8List.fromList(
          '{"trajectory":"${trajectoryUnderTest.hex}",'
                  '"mission":"${ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex}",'
                  '"loopUser":"$uid","suit":"1002"}'
              .codeUnits,
        ),
      );
      final chain = TrajectoryChain(
        writer: LogbookWriter('${tmp.path}/logbook.sock'),
        tip: (rootResult as client.Written).entry,
      );
      final returned = StreamController<ReturnedResult>();
      final link = TrajectoryProposalLink(
        chain: chain,
        returned: returned.stream,
      );

      // Proposes [action] through [proposing], and answers it with [outcome].
      Future<EntryId> run<O extends Object>(
        Action<O> action,
        ProposesAtNextPlace proposing,
        Outcome<O> outcome,
        Object? Function(O output) outputToJson,
      ) async {
        final before = chain.tip;
        final done = proposing.carryOut(action);
        while (chain.tip == before) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final proposedEntry = chain.tip!;
        final proposed = EntryId.parse(proposedEntry.hex)!;
        final body = jsonEncode(
          outcomeOfProposedActionToJson(proposed, outcome.toJson(outputToJson)),
        );
        final written = await writeOutcomeAsTheModelDriver(
          rawWriter,
          uid,
          proposedEntry,
          utf8.encode(body),
        );
        returned.add((
          proposed: proposed,
          resultEntry: EntryId.parse(written.hex)!,
          body: body,
        ));
        await done;
        return proposed;
      }

      final first = ProposedForThePost.at(0, 0);
      final denied = await run(
        _aPost,
        ProposesAtNextPlace.forThePost(link, step: 0),
        const NothingRan(
          "needs a person's approval",
          whatWouldFixIt: WhatWouldFixIt.getApproval,
        ),
        (_) => null,
      );
      await run(
        PostApprovalCardAction(deniedProposal: denied, why: noReasonGiven),
        ProposesAtNextPlace.forTheApprovalCard(link, first: first),
        cardOutcome,
        (messages) => [for (final m in messages) encodePostedMessage(m)],
      );
      await run(
        _aPost,
        ProposesAtNextPlace.afterVerdict(
          link,
          place: ProposedAgainAfterVerdict.at(first, 0),
        ),
        const NothingRan('the rules changed since the card was posted'),
        (_) => null,
      );

      final items = <TrajectoryFeedItem>[];
      final sub = followTrajectoryHistory(
        reader,
        trajectory: trajectoryUnderTest,
      ).listen(items.add);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await sub.cancel();
      final found = items.whereType<TrajectoryEvent>().toList();

      expect(
        [
          for (final e in found.whereType<ActionProposed>())
            (e.place, e.purpose),
        ],
        [
          (first, ProposalPurpose.post),
          (ProposedForAnApprovalCard.of(first), ProposalPurpose.approvalCard),
          (ProposedAgainAfterVerdict.at(first, 0), ProposalPurpose.post),
        ],
      );
      expect(
        [
          for (final e in found.whereType<PostEnded>())
            e.needsApproval?.content,
        ],
        [_aPost.content, null],
      );
      expect(found.whereType<ApprovalCardEnded>().single.posted, posted);
      expect(actionsSettled(found, latestOwn: lastPlace(found)), isTrue);
    });
  }

  group('the makeup a trajectory was admitted with', () {
    // Where every admitted message says posts go.
    final endpoint = PostEndpoint.of(PlatformName.parse('teams')!, {
      PinName.parse('conversation')!: 'c1',
    })!;

    // Writes an admission of each [text], starting a new trajectory and
    // mission under [rules] when they are given, then the loop user's
    // assignment to the trajectory they are on, and returns that
    // trajectory: [trajectoryUnderTest], unless the first starts one.
    Future<TrajectoryId> writeAdmissions(
      List<(String text, JsonObject? rules)> messages,
    ) async {
      var trajectory = trajectoryUnderTest;
      for (final (i, (text, rules)) in messages.indexed) {
        final raw = await rawWriter.write(
          Kind.parse('event')!,
          Uint8List.fromList(utf8.encode('{"n":$i}')),
        );
        final event = (raw as client.Written).entry;
        final said = MessageSaid(
          addressInExternalSystem: AddressInExternalSystem.parse('teams:c1')!,
          containingAddress: null,
          postEndpoint: endpoint,
          key: EventKey.parse('k$i')!,
          addressedTo: null,
          node: UserSaid(
            author: ActorId.parse('teams:u1')!,
            source: SourceMessageId.parse('m$i')!,
            text: ReceivedText.withBadCharactersReplaced(text),
          ),
          conversationKind: ConversationKind.oneToOne,
          byAPerson: WhetherSaidByAPerson.saidByAPerson,
          forTheAgent: WhetherForTheAgent.mentionsTheAgent,
        );
        final (kind, body) = encodeDecision(switch (rules) {
          null => SaidOnTrajectory(
            event,
            by: DecidedBy.rules,
            translatedEvent: said,
            trajectory: trajectory,
            startsTurn: true,
          ),
          final makeup => SaidStartsTrajectory(
            event,
            by: DecidedBy.rules,
            translatedEvent: said,
            mission: const StartsMission(),
            trajectoryMakeup: makeup,
          ),
        });
        final admitted =
            (await rawWriter.write(kind, body) as client.Written).entry;
        if (rules != null) {
          trajectory = TrajectoryId.parse(admitted.hex)!;
        }
      }
      await rawWriter.write(
        Kind.usersAssignedToTrajectory,
        Uint8List.fromList(
          '{"trajectory":"${trajectory.hex}",'
                  '"mission":"${ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex}",'
                  '"loopUser":"$uid","suit":"1002"}'
              .codeUnits,
        ),
      );
      return trajectory;
    }

    // Writes [messages] as [writeAdmissions] does, and returns everything
    // the feed then hands on.
    Future<List<TrajectoryEvent>> admit(
      List<(String text, JsonObject? rules)> messages,
    ) async {
      final items = <TrajectoryFeedItem>[];
      final sub = followTrajectoryHistory(
        reader,
        trajectory: await writeAdmissions(messages),
      ).listen(items.add);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await sub.cancel();
      return items.whereType<TrajectoryEvent>().toList();
    }

    test('comes from the admission that started it; a follow-up carries '
        'none', () async {
      final makeup = TrajectoryMakeup.of(
        programsNetwork: ProgramsNetwork.values.first,
        programsItMayRun: const [],
        programsItNeeds: const [],
        givenTools: const [],
      )!;
      final found = await admit([
        ('first', makeup.toJson()),
        ('follow-up', null),
      ]);

      expect(
        [for (final e in found) e.runtimeType],
        [TrajectoryStarted, SaidByUser, SaidByUser],
      );
      expect(admittedMakeup(found).makeup?.toJson(), makeup.toJson());
      // The start's own id is the trajectory's.
      final started = found.first as TrajectoryStarted;
      expect(started.trajectory.hex, started.hash.hex);
      // The makeup is not part of the conversation.
      expect(_itemsOf(found), [
        {'kind': 'user', 'text': 'first'},
        {'kind': 'user', 'text': 'follow-up'},
      ]);
    });

    test('a makeup needing a program it may not run stops the feed, as an '
        'admission that does not decode does, and says why', () async {
      final broken = JsonObject.of({
        'programsNetwork': ProgramsNetwork.values.first.name,
        'programsItMayRun': <Object?>[],
        'programsItNeeds': <Object?>['teams-reply-drawing'],
        'givenTools': <Object?>[],
      });

      await expectLater(
        followTrajectoryHistory(
          reader,
          trajectory: await writeAdmissions([('first', broken)]),
        ),
        emitsThrough(
          emitsError(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('makeup that does not read'),
                contains('programsItNeeds'),
              ),
            ),
          ),
        ),
      );
    });

    test(
      'a trajectory whose start the loop never saw gives no makeup',
      () async {
        final found = await admit([('follow-up', null)]);

        expect(admittedMakeup(found).makeup, isNull);
        expect(admittedMakeup(found).why, contains('no admission'));
      },
    );

    test('an admission the loop cannot read stops the feed, rather than '
        'answering on a history missing it', () async {
      await rawWriter.write(
        Kind.usersAssignedToTrajectory,
        Uint8List.fromList(
          '{"trajectory":"${trajectoryUnderTest.hex}",'
                  '"mission":"${ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex}",'
                  '"loopUser":"$uid","suit":"1002"}'
              .codeUnits,
        ),
      );
      final event = await rawWriter.write(
        Kind.parse('event')!,
        Uint8List.fromList(utf8.encode('{}')),
      );
      // Names its event and trajectory, all the logbook asks of one.
      final admitted = await rawWriter.write(
        DockingStationEntryKind.eventAdmittedToMission,
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'event': (event as client.Written).entry.hex,
              'trajectory': trajectoryUnderTest.hex,
            }),
          ),
        ),
      );
      expect(admitted, isA<client.Written>());

      await expectLater(
        followTrajectoryHistory(reader, trajectory: trajectoryUnderTest),
        emitsThrough(emitsError(isA<FormatException>())),
      );
    });

    test('a person choosing call settings on the trajectory stops nothing '
        'and starts no turn', () async {
      await rawWriter.write(
        Kind.usersAssignedToTrajectory,
        Uint8List.fromList(
          '{"trajectory":"${trajectoryUnderTest.hex}",'
                  '"mission":"${ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex}",'
                  '"loopUser":"$uid","suit":"1002"}'
              .codeUnits,
        ),
      );
      final trajectory = trajectoryUnderTest;
      Future<ObjectId> rawEvent(int n) async => ((await rawWriter.write(
        Kind.parse('event')!,
        Uint8List.fromList(utf8.encode('{"n":$n}')),
      )) as client.Written).entry;

      final asked = await rawEvent(0);
      final (saidKind, saidBody) = encodeDecision(
        SaidOnTrajectory(
          asked,
          by: DecidedBy.rules,
          translatedEvent: MessageSaid(
            addressInExternalSystem: AddressInExternalSystem.parse('teams:c1')!,
            containingAddress: null,
            postEndpoint: endpoint,
            key: EventKey.parse('k0')!,
            addressedTo: null,
            node: UserSaid(
              author: ActorId.parse('teams:u1')!,
              source: SourceMessageId.parse('m0')!,
              text: ReceivedText.withBadCharactersReplaced('are you there'),
            ),
            conversationKind: ConversationKind.oneToOne,
            byAPerson: WhetherSaidByAPerson.saidByAPerson,
            forTheAgent: WhetherForTheAgent.mentionsTheAgent,
          ),
          trajectory: trajectory,
          startsTurn: true,
        ),
      );
      final askedAdmission =
          (await rawWriter.write(saidKind, saidBody) as client.Written).entry;

      final chose = await rawEvent(1);
      final (choiceKind, choiceBody) = encodeDecision(
        EventAboutEarlierMessageOnTrajectory(
          chose,
          by: DecidedBy.rules,
          translatedEvent: PersonChoseCallSettings(
            addressInExternalSystem: AddressInExternalSystem.parse('teams:c1')!,
            containingAddress: null,
            addressedTo: null,
            postEndpoint: endpoint,
            from: ActorId.parse('teams:u1')!,
            key: EventKey.parse('k1')!,
            on: SourceMessageId.parse('m0')!,
            settings: ModelAndAccount(
              account: Account.parse('enspyr-test')!,
              model: ModelName.parse('claude-opus-5-5')!,
            ),
            effort: Effort.high,
            how: const ChosenInDialog(),
          ),
          trajectory: trajectory,
        ),
      );
      await rawWriter.write(choiceKind, choiceBody);

      final items = <TrajectoryFeedItem>[];
      final errors = <Object>[];
      final sub = followTrajectoryHistory(
        reader,
        trajectory: trajectoryUnderTest,
      ).listen(items.add, onError: errors.add);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await sub.cancel();
      final found = items.whereType<TrajectoryEvent>().toList();

      expect(errors, isEmpty);
      expect(items.last, isA<CaughtUpWithTrajectory>());
      expect([for (final e in found) e.runtimeType], [SaidByUser]);
      expect(unansweredTurn(found)?.hash, askedAdmission);
    });
  });

  test('a cut-off answer is shown with its note, to the person as to the '
      'model', () {
    expect(
      shownText(const CutOffModelOutput(text: 'half a')),
      allOf(startsWith('half a'), contains('cut off before it finished')),
    );
    expect(shownText(const FinishedModelOutput(text: 'whole')), 'whole');
  });

  test('a model call the flight director ran comes back as the agent\'s '
      'answer; a call that did not run ends with nothing said; each names its call', () async {
    final rootResult = await rawWriter.write(
      Kind.usersAssignedToTrajectory,
      Uint8List.fromList(
        '{"trajectory":"${trajectoryUnderTest.hex}",'
                '"mission":"${ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex}",'
                '"loopUser":"$uid","suit":"1002"}'
            .codeUnits,
      ),
    );
    final root = (rootResult as client.Written).entry;
    final chain = TrajectoryChain(
      writer: LogbookWriter('${tmp.path}/logbook.sock'),
      tip: root,
    );

    // Each call is proposed through the loop's real link; the flight director's
    // answer is written as it would write it, then handed back to the link.
    final returned = StreamController<ReturnedResult>();
    final link = TrajectoryProposalLink(
      chain: chain,
      returned: returned.stream,
    );
    Future<ObjectId> answer(int step, Outcome<ModelOutput> outcome) async {
      final before = chain.tip;
      final done = ProposesAtNextPlace.forTheModelCall(
        link,
        step: step,
      ).carryOut(_aModelCall);
      while (chain.tip == before) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final proposed = EntryId.parse(chain.tip!.hex)!;
      final body = jsonEncode(
        outcomeOfProposedActionToJson(
          proposed,
          outcome.toJson((output) => output.toJson()),
        ),
      );
      final entry = await writeOutcomeAsTheModelDriver(
        rawWriter,
        uid,
        chain.tip!,
        utf8.encode(body),
      );
      returned.add((
        proposed: proposed,
        resultEntry: EntryId.parse(entry.hex)!,
        body: body,
      ));
      await done;
      return entry;
    }

    final ranHash = await answer(
      1,
      const Ran(FinishedModelOutput(text: 'yes, here')),
    );
    await answer(2, const NothingRan('no account'));
    final cutHash = await answer(
      3,
      const Ran(CutOffModelOutput(text: 'half an')),
    );
    // A summary call: its marker on the chain first, then its own step.
    await chain.appendEntry(
      KindTheLoopWrites.historySummaryAsked,
      HistorySummaryAsked.at(step: 4, upTo: ranHash)!.encode(),
    );
    await answer(4, const Ran(FinishedModelOutput(text: 'they asked where')));

    final items = <TrajectoryFeedItem>[];
    final sub = followTrajectoryHistory(
      reader,
      trajectory: trajectoryUnderTest,
    ).listen(items.add);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await sub.cancel();
    await returned.close();
    final found = items.whereType<TrajectoryEvent>().toList();

    // Every proposal comes back with its place, then its call's end: an answer
    // for a call that ran, an unanswered end for one that didn't. A call whose
    // step a summary marker named first is a summary call, and its output a
    // summary.
    expect(
      [
        for (final e in found)
          switch (e) {
            ActionProposed(:final place, :final asksTheModel) =>
              'proposed $place model=$asksTheModel',
            SaidByAgent(:final hash) =>
              'answer ${hash == ranHash
                  ? 'ran'
                  : hash == cutHash
                  ? 'cut'
                  : '?'}',
            ModelCallEndedUnanswered() => 'unanswered',
            SummaryAsked(:final asked) =>
              'summary asked at ${asked.step} '
                  'up to ${asked.upTo == ranHash ? 'ran' : '?'}',
            SummaryByAgent(:final output, :final upTo) =>
              'summary "${output.text}" '
                  'up to ${upTo == ranHash ? 'ran' : '?'}',
            ToolActionEnded() ||
            PostEnded() ||
            SaidByUser() ||
            ShownMessageJudgedByUser() ||
            ApprovalCardEnded() ||
            NoticeAsked() ||
            NoticeEnded() ||
            TrajectoryStarted() => '${e.runtimeType}',
          },
      ],
      [
        'proposed 1.model-call model=true',
        'answer ran',
        'proposed 2.model-call model=true',
        'unanswered',
        'proposed 3.model-call model=true',
        'answer cut',
        'summary asked at 4 up to ran',
        'proposed 4.model-call model=false',
        'summary "they asked where" up to ran',
      ],
    );
    // Each end names the proposal just before it, so every call has ended.
    for (final (i, e) in found.indexed) {
      if (e
          case SaidByAgent(:final proposed) ||
              SummaryByAgent(:final proposed) ||
              ModelCallEndedUnanswered(:final proposed)) {
        expect(proposed, found[i - 1].hash);
      }
    }
    expect(
      actionsSettled(found, latestOwn: ProposedForTheModelCall.at(4)),
      isTrue,
    );
    expect(lastPlace(found), ProposedForTheModelCall.at(4));
    // A cut-off answer reaches the model marked as cut off, never as finished;
    // the summary stands in for the answer it covers.
    expect(_itemsOf(requestWindow(found)), [
      {
        'kind': 'user',
        'text':
            'Your summary of this conversation before this point:\n\n'
            'they asked where',
      },
      {
        'kind': 'agent',
        'text': 'half an\n\n(This answer was cut off before it finished.)',
      },
    ]);
  });

  test('a post\'s outcome comes back as how far it got: in full, maybe '
      'partway (stopped, or unreadable), or not sent', () async {
    final rootResult = await rawWriter.write(
      Kind.usersAssignedToTrajectory,
      Uint8List.fromList(
        '{"trajectory":"${trajectoryUnderTest.hex}",'
                '"mission":"${ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex}",'
                '"loopUser":"$uid","suit":"1002"}'
            .codeUnits,
      ),
    );
    final chain = TrajectoryChain(
      writer: LogbookWriter('${tmp.path}/logbook.sock'),
      tip: (rootResult as client.Written).entry,
    );
    final returned = StreamController<ReturnedResult>();
    final link = TrajectoryProposalLink(
      chain: chain,
      returned: returned.stream,
    );
    // Proposes a post at [step] through the loop's real link, then writes
    // [result] as the flight director's outcome for it. Returns the live loop's
    // own wait for that outcome.
    Future<Result<int>> post(int step, Object? result) async {
      final before = chain.tip;
      final done = runToEnd(
        postAction(text: 'hi', usage: null, turnAndStep: null),
        ProposesAtNextPlace.forThePost(link, step: step),
      );
      while (chain.tip == before) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final proposed = EntryId.parse(chain.tip!.hex)!;
      final body = jsonEncode(outcomeOfProposedActionToJson(proposed, result));
      final written = await writeOutcomeAsTheModelDriver(
        rawWriter,
        uid,
        chain.tip!,
        utf8.encode(body),
      );
      returned.add((
        proposed: proposed,
        resultEntry: EntryId.parse(written.hex)!,
        body: body,
      ));
      return done;
    }

    final asJson = _aPost.outcomeToJson;
    await post(0, asJson(const Ran<List<PostedMessage>>([])));
    await post(
      1,
      asJson(
        const StoppedPartway<List<PostedMessage>>(
          why: 'the second message failed',
          done: null,
        ),
      ),
    );
    await post(2, asJson(const NothingRan('no driver for the endpoint')));
    // Stopped partway with nothing known done: it may still have posted, so
    // it is never read as not sent.
    await post(
      4,
      asJson(
        const StoppedPartway<List<PostedMessage>>(
          why: 'the request may or may not have posted',
          done: [],
        ),
      ),
    );
    // The live loop's own wait can't read it either, and ends so it is
    // restarted; its replay reads it as a post that may not have arrived.
    await expectLater(
      post(3, {'unreadable': true}),
      throwsA(isA<OutcomeUnreadable>()),
    );

    final items = <TrajectoryFeedItem>[];
    final sub = followTrajectoryHistory(
      reader,
      trajectory: trajectoryUnderTest,
    ).listen(items.add);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await sub.cancel();
    await returned.close();
    final events = items.whereType<TrajectoryEvent>().toList();

    expect([
      for (final e in events.whereType<ActionProposed>()) e.purpose,
    ], List.filled(5, ProposalPurpose.post));
    expect(
      [for (final e in events.whereType<PostEnded>()) e.arrival],
      [
        PostArrival.inFull,
        PostArrival.maybePartway,
        PostArrival.notSent,
        PostArrival.maybePartway,
        PostArrival.maybePartway,
      ],
    );
    expect(
      [for (final e in events.whereType<PostEnded>()) e.proposed],
      [for (final e in events.whereType<ActionProposed>()) e.hash],
    );
    expect(noticeOfPreviousPost(events), contains('may not have arrived'));
  });

  test('a fetch proposed at the step\'s one intent has its outcome come back '
      'as what the model is shown', () async {
    final rootResult = await rawWriter.write(
      Kind.usersAssignedToTrajectory,
      Uint8List.fromList(
        '{"trajectory":"${trajectoryUnderTest.hex}",'
                '"mission":"${ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex}",'
                '"loopUser":"$uid","suit":"1002"}'
            .codeUnits,
      ),
    );
    final root = (rootResult as client.Written).entry;
    final chain = TrajectoryChain(
      writer: LogbookWriter('${tmp.path}/logbook.sock'),
      tip: root,
    );
    final returned = StreamController<ReturnedResult>();
    final link = TrajectoryProposalLink(
      chain: chain,
      returned: returned.stream,
    );
    final fetch = FetchAction(
      WebFetch(
        Origin.parse('https://graph.microsoft.com')!,
        path: WebPath.parse('/v1.0/drives/b!xyz/items/01F/children')!,
        account: Account.parse('enspyr-test')!,
        keep: BodyToKeep.text,
      ),
    );

    // Proposes the fetch at [step]'s intent, answering as the flight director
    // would.
    Future<String> run(
      int step,
      Outcome<WebResponse> outcome, {
      String Function(String body)? spoil,
    }) async {
      final before = chain.tip;
      final done = ProposesAtNextPlace.forIntent(
        link,
        step: step,
        intent: 0,
      ).carryOut(fetch);
      while (chain.tip == before) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final proposedEntry = chain.tip!;
      final proposed = EntryId.parse(proposedEntry.hex)!;
      final asWritten = jsonEncode(
        outcomeOfProposedActionToJson(
          proposed,
          outcome.toJson(encodeWebResponse),
        ),
      );
      final body = spoil == null ? asWritten : spoil(asWritten);
      final written = await writeOutcomeAsTheModelDriver(
        rawWriter,
        uid,
        proposedEntry,
        utf8.encode(body),
      );
      returned.add((
        proposed: proposed,
        resultEntry: EntryId.parse(written.hex)!,
        body: body,
      ));
      await done;
      return proposedEntry.hex;
    }

    final firstProposal = await run(
      0,
      Ran(SuccessfulResponse(successful(200), body: const TextBody('3 files'))),
    );
    await run(
      1,
      Ran(
        UnsuccessfulResponse(
          unsuccessful(403),
          refusedBecause: SiteReason.parse('accessDenied'),
        ),
      ),
    );
    await run(2, const NothingRan('no grant lets it out'));
    await run(
      3,
      const StoppedPartway<WebResponse>(why: 'the socket closed', done: null),
    );
    // A page holding U+FFFE, as a driver that let it through would write it:
    // the live call ends as unreadable, and replay ends it the same way.
    await expectLater(
      run(
        4,
        Ran(
          SuccessfulResponse(successful(200), body: const TextBody('a MARK')),
        ),
        spoil: (body) => body.replaceFirst('MARK', r'\ufffe'),
      ),
      throwsA(isA<OutcomeUnreadable>()),
    );

    final items = <TrajectoryFeedItem>[];
    final sub = followTrajectoryHistory(
      reader,
      trajectory: trajectoryUnderTest,
    ).listen(items.add);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await sub.cancel();
    await returned.close();
    final found = items.whereType<TrajectoryEvent>().toList();

    expect(
      [
        for (final e in found)
          switch (e) {
            ActionProposed(:final place, :final purpose) =>
              'proposed $place ${purpose.name}',
            ToolActionEnded(result: ToolRan(:final text)) => 'ran: $text',
            ToolActionEnded(result: ToolFailed(:final text)) => 'failed: $text',
            ToolActionEnded(result: ToolRefused(:final why)) => 'refused: $why',
            SaidByAgent() ||
            ModelCallEndedUnanswered() ||
            PostEnded() ||
            SummaryByAgent() ||
            SummaryAsked() ||
            SaidByUser() ||
            ShownMessageJudgedByUser() ||
            ApprovalCardEnded() ||
            NoticeAsked() ||
            NoticeEnded() ||
            TrajectoryStarted() => '${e.runtimeType}',
          },
      ],
      [
        'proposed 0.0.0 toolAction',
        'ran: 3 files',
        'proposed 1.0.0 toolAction',
        'failed: the site answered 403: accessDenied',
        'proposed 2.0.0 toolAction',
        'refused: no grant lets it out',
        'proposed 3.0.0 toolAction',
        "failed: it stopped partway, so it may have partly happened; don't "
            'retry it: the socket closed',
        'proposed 4.0.0 toolAction',
        "failed: its outcome couldn't be read, so it may have run; don't "
            'retry it',
      ],
    );
    // The proposal carries the tool's own address and account, and keeps
    // the body as text.
    final proposal = found.firstWhere((e) => e.hash.hex == firstProposal);
    final entry = await _entryBody(reader, proposal.hash);
    expect(jsonDecode(entry), {
      'place': [0, 0, 0],
      'action': 'fetch',
      'input': {
        'origin': 'https://graph.microsoft.com',
        'path': '/v1.0/drives/b!xyz/items/01F/children',
        'account': 'enspyr-test',
        'keep': 'text',
      },
    });
  });

  test('web requests a tool proposed have their outcome come back as a '
      'change the model is told of', () async {
    final rootResult = await rawWriter.write(
      Kind.usersAssignedToTrajectory,
      Uint8List.fromList(
        '{"trajectory":"${trajectoryUnderTest.hex}",'
                '"mission":"${ObjectId.of(Uint8List.fromList('m'.codeUnits)).hex}",'
                '"loopUser":"$uid","suit":"1002"}'
            .codeUnits,
      ),
    );
    final root = (rootResult as client.Written).entry;
    final chain = TrajectoryChain(
      writer: LogbookWriter('${tmp.path}/logbook.sock'),
      tip: root,
    );
    final returned = StreamController<ReturnedResult>();
    final link = TrajectoryProposalLink(
      chain: chain,
      returned: returned.stream,
    );
    final put = MakeWebRequestsAction(
      ChangingRequests.of([
        ProposedRequest.change(
          Origin.parse('https://graph.microsoft.com')!,
          method: ChangingMethod.put,
          path: WebPath.parse(
            '/v1.0/drives/b!xyz/items/01F:/note.txt:/content',
          )!,
          account: Account.parse('enspyr-test')!,
          body: TextRequestBody.of('{}', ContentType.json)!,
        ),
      ])!,
    );

    // Proposes the PUT at [step]'s intent, answering as the flight director
    // would.
    Future<void> run(int step, Outcome<List<WebResponse>> outcome) async {
      final before = chain.tip;
      final done = ProposesAtNextPlace.forIntent(
        link,
        step: step,
        intent: 0,
      ).carryOut(put);
      while (chain.tip == before) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final proposedEntry = chain.tip!;
      final proposed = EntryId.parse(proposedEntry.hex)!;
      final body = jsonEncode(
        outcomeOfProposedActionToJson(
          proposed,
          outcome.toJson((rs) => [for (final r in rs) encodeWebResponse(r)]),
        ),
      );
      final written = await writeOutcomeAsTheModelDriver(
        rawWriter,
        uid,
        proposedEntry,
        utf8.encode(body),
      );
      returned.add((
        proposed: proposed,
        resultEntry: EntryId.parse(written.hex)!,
        body: body,
      ));
      await done;
    }

    await run(0, Ran([SuccessfulResponse(successful(201))]));
    await run(
      1,
      Ran([
        UnsuccessfulResponse(
          unsuccessful(409),
          refusedBecause: SiteReason.parse('nameAlreadyExists'),
        ),
      ]),
    );

    final items = <TrajectoryFeedItem>[];
    final sub = followTrajectoryHistory(
      reader,
      trajectory: trajectoryUnderTest,
    ).listen(items.add);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await sub.cancel();
    await returned.close();

    expect(
      [
        for (final e in items.whereType<TrajectoryEvent>())
          switch (e) {
            ActionProposed(:final place, :final purpose) =>
              'proposed $place ${purpose.name}',
            ToolActionEnded(result: ToolRan(:final text)) => 'ran: $text',
            ToolActionEnded(result: ToolFailed(:final text)) => 'failed: $text',
            ToolActionEnded(result: ToolRefused(:final why)) => 'refused: $why',
            SaidByAgent() ||
            ModelCallEndedUnanswered() ||
            PostEnded() ||
            SummaryByAgent() ||
            SummaryAsked() ||
            SaidByUser() ||
            ShownMessageJudgedByUser() ||
            ApprovalCardEnded() ||
            NoticeAsked() ||
            NoticeEnded() ||
            TrajectoryStarted() => '${e.runtimeType}',
          },
      ],
      [
        'proposed 0.0.0 toolAction',
        'ran: done: the site answered 201',
        'proposed 1.0.0 toolAction',
        'failed: the site answered 409: nameAlreadyExists',
      ],
    );
  });
}

/// The items a model request built from [found] carries, as their JSON.
List<Map<String, Object?>> _itemsOf(List<TrajectoryEvent> found) => [
  for (final item in trajectoryInput(found, tools: const {}))
    item.toJson().asUncheckedMap(),
];

/// The body of [id]'s entry, read from [reader]'s backlog.
Future<String> _entryBody(LogbookReader reader, ObjectId id) async {
  await for (final item in reader.subscribe(
    kinds: {ActionProposedByAgentLoop.kind},
  )) {
    if (item case client.Entry(id: final entryId, :final body)
        when entryId == id) {
      return utf8.decode(body);
    }
  }
  throw StateError('no entry ${id.hex}');
}
