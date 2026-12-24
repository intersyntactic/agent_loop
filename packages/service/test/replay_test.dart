// Proves a restarted loop answers only the message it still owes, and
// resumes its places after the last one it used, so replaying a history
// never asks the model, or posts, twice for the same message.
import 'dart:typed_data';

import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ProposedForAnIntent, ProposedForTheModelCall, ProposedForThePost;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show AddressInExternalSystem;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show
        CalledToolName,
        FinishedModelOutput,
        ProposedToolCalls,
        ToolCall,
        ToolCallId,
        ToolInput;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show
        AgentCalledTools,
        NamedToolsDefined,
        AgentSaid,
        ModelInputItem,
        ToolAnswered,
        ToolFailed,
        ToolRan,
        ToolRefused,
        ToolResult,
        UserSaid;
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show WhetherSaidByAPerson;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show ActorId;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show Origin, WebPath;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show
        BodyToKeep,
        ChangingMethod,
        ChangingRequests,
        ProposedRequest,
        WebFetch;
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart'
    show Args, ProgramName;
import 'package:test/test.dart';

import 'given_tool.dart';

/// [item] as one line, so a request's items read as a list.
String _show(ModelInputItem item) => switch (item) {
  UserSaid(:final text) => 'user:$text',
  AgentSaid(:final text) => 'agent:$text',
  AgentCalledTools(:final calls) =>
    'calls:${[for (final c in calls) '${c.id} ${c.name.asSent}'].join(',')}',
  ToolAnswered(:final callId, result: ToolRan(:final text)) =>
    'answer:$callId ran $text',
  ToolAnswered(:final callId, result: ToolFailed(:final text)) =>
    'answer:$callId failed $text',
  ToolAnswered(:final callId, result: ToolRefused(:final why)) =>
    'answer:$callId refused $why',
  NamedToolsDefined() => 'named tools',
};

ObjectId _id(String seed) => ObjectId.of(Uint8List.fromList(seed.codeUnits));

SaidByUser _user(
  String seed, {
  bool startsTurn = true,
  WhetherSaidByAPerson byAPerson = WhetherSaidByAPerson.saidByAPerson,
}) => SaidByUser(
  hash: _id(seed),
  author: ActorId.parse('teams:u1')!,
  text: seed,
  startsTurn: startsTurn,
  address: AddressInExternalSystem.parse('teams:c1')!,
  byAPerson: byAPerson,
);

/// [seed] said by a bot.
SaidByUser _bot(String seed, {bool startsTurn = true}) => _user(
  seed,
  startsTurn: startsTurn,
  byAPerson: WhetherSaidByAPerson.saidByABot,
);

/// A model call at [step], or with [model] false, [action] of its post.
ActionProposed _proposed(
  String seed,
  int step, {
  int action = 0,
  bool model = true,
}) => ActionProposed(
  hash: _id(seed),
  place: model
      ? ProposedForTheModelCall.at(step)
      : ProposedForThePost.at(step, action),
  purpose: model ? ProposalPurpose.askTheModel : ProposalPurpose.post,
);

/// The post proposed as [post] ended, getting as far as [arrival].
PostEnded _posted(String post, [PostArrival arrival = PostArrival.inFull]) =>
    PostEnded(hash: _id('end of $post'), proposed: _id(post), arrival: arrival);

/// A tool's fetch for the [call]th call of [step]'s answer.
ActionProposed _fetch(String seed, int step, {int call = 0}) => ActionProposed(
  hash: _id(seed),
  place: ProposedForAnIntent.at(step, call, 0),
  purpose: ProposalPurpose.toolAction,
);

final _graph = Origin.parse('https://graph.microsoft.com')!;

/// A fetch a tool proposes.
final _aFetch = FetchOfToolCall(WebFetch(_graph, keep: BodyToKeep.text));

/// Web requests a tool proposes that change something.
final _aChange = WebRequestsOfToolCall(
  ChangingRequests.of([
    ProposedRequest.changeWithNoBody(_graph, method: ChangingMethod.put),
  ])!,
);

/// A program run a tool proposes.
final _aRun = RunOfToolCall(
  ProgramName.parse('docx_to_text')!,
  Args.parse([])!,
);

/// The tool action proposed as [fetch] ended, and the model hears [result].
/// It is [_aFetch] unless [action] says otherwise.
ToolActionEnded _fetched(
  ToolResult result,
  String fetch, {
  ActionOfToolCall? action,
}) => ToolActionEnded(
  hash: _id('end of $fetch'),
  proposed: _id(fetch),
  action: action ?? _aFetch,
  result: result,
);

/// The model's output [seed] to the call proposed as [call]: a finished
/// answer, or with [calls], a proposal of them.
SaidByAgent _agent(String seed, String call, {List<ToolCall>? calls}) =>
    SaidByAgent(
      hash: _id(seed),
      proposed: _id(call),
      output: calls == null
          ? FinishedModelOutput(text: seed)
          : ProposedToolCalls(text: 'Let me look.', calls: calls),
    );

/// A call the model made, as [id], to the tool it named [name].
ToolCall _call(String id, String name) => ToolCall(
  id: ToolCallId.parse(id)!,
  name: CalledToolName.fromSent(name),
  input: ToolInput.parse('{}')!,
);

final _listDocuments = givenTool(
  'list_documents',
  description: 'Lists the channel folder. Returns the first page only.',
);

final _tools = {_listDocuments.name: _listDocuments};

final _callsListDocuments = [_call('toolu_1', 'list_documents')];

const _threeFiles = ToolRan('3 files');

ModelCallEndedUnanswered _unanswered(String seed, String call) =>
    ModelCallEndedUnanswered(
      hash: _id(seed),
      proposed: _id(call),
      why: 'rate limited',
    );

/// [step]'s model call, its answer calling list_documents, and the fetch
/// that ran for it.
List<TrajectoryEvent> _fetchedOnce(int step) => [
  _proposed('p$step', step),
  _agent('a$step', 'p$step', calls: _callsListDocuments),
  _fetch('f$step', step),
  _fetched(_threeFiles, 'f$step'),
];

void main() {
  test('a message already answered by a model call is not owed', () {
    final history = [
      _user('u1'),
      _proposed('p1', 1),
      _agent('a1', 'p1'),
      _proposed('p2', 1, action: 1, model: false), // the answer
    ];

    expect(unansweredTurn(history), isNull);
  });

  test('the latest message with no model call after it is owed', () {
    final history = [
      _user('u1'),
      _proposed('p1', 1),
      _agent('a1', 'p1'),
      _user('u2'),
    ];

    expect(unansweredTurn(history)?.hash, _id('u2'));
  });

  test('only the latest of several unanswered messages is owed', () {
    final history = [_user('u1'), _user('u2'), _user('u3')];

    expect(unansweredTurn(history)?.hash, _id('u3'));
  });

  test('a message that starts no turn is never owed, and does not hide an '
      'earlier one that does', () {
    expect(unansweredTurn([_user('ctx', startsTurn: false)]), isNull);
    expect(
      unansweredTurn([_user('u1'), _user('ctx', startsTurn: false)])?.hash,
      _id('u1'),
    );
  });

  test('a model call proposed but not yet answered still counts: the loop '
      'never proposes twice for one message', () {
    expect(unansweredTurn([_user('u1'), _proposed('p1', 1)]), isNull);
  });

  test('a web post after the message is not an answer to it', () {
    expect(
      unansweredTurn([_user('u1'), _proposed('p1', 1, model: false)])?.hash,
      _id('u1'),
    );
  });

  test('an answer goes where the call it answers was proposed, even when a '
      'message arrived before the answer did', () {
    final input = trajectoryInput([
      _user('u1'),
      _proposed('p1', 0),
      _user('u2'),
      _agent('a1', 'p1'),
    ], tools: const {});

    expect(
      [for (final t in input) _show(t)],
      ['user:u1', 'agent:a1', 'user:u2'],
    );
  });

  group('actionsSettled', () {
    test('a call with no end in history is not settled, so a message that '
        'arrived during it waits for its answer', () {
      final history = [_user('u1'), _proposed('p1', 0), _user('u2')];
      final latest = ProposedForTheModelCall.at(0);

      expect(actionsSettled(history, latestOwn: latest), isFalse);
      expect(
        actionsSettled([...history, _agent('a1', 'p1')], latestOwn: latest),
        isTrue,
      );
    });

    test('a call that ended unanswered has ended too', () {
      expect(
        actionsSettled([
          _user('u1'),
          _proposed('p1', 0),
          _unanswered('r1', 'p1'),
        ], latestOwn: ProposedForTheModelCall.at(0)),
        isTrue,
      );
    });

    test('the loop\'s latest call counts before its proposal arrives', () {
      final history = [
        _user('u1'),
        _proposed('p1', 0),
        _agent('a1', 'p1'),
        _user('u2'),
      ];

      // Turn 1 has been asked, but its proposal is not in history yet.
      expect(
        actionsSettled(history, latestOwn: ProposedForTheModelCall.at(1)),
        isFalse,
      );
      expect(
        actionsSettled(history, latestOwn: ProposedForTheModelCall.at(0)),
        isTrue,
      );
    });

    test('a fetch with no end is not settled; one that ended is', () {
      final history = [
        _user('u1'),
        _proposed('p1', 0),
        _agent('a1', 'p1', calls: _callsListDocuments),
        _fetch('f1', 0),
      ];
      final latest = ProposedForAnIntent.at(0, 0, 0);

      expect(actionsSettled(history, latestOwn: latest), isFalse);
      expect(
        actionsSettled([
          ...history,
          _fetched(_threeFiles, 'f1'),
        ], latestOwn: latest),
        isTrue,
      );
    });

    test('a post with no end is not settled, so the next answer waits to '
        'learn how it got on', () {
      final history = [
        _user('u1'),
        _proposed('p1', 0),
        _agent('a1', 'p1'),
        _proposed('r1', 0, model: false),
        _user('u2'),
      ];
      final latest = ProposedForThePost.at(0, 0);

      expect(actionsSettled(history, latestOwn: latest), isFalse);
      expect(
        actionsSettled([...history, _posted('r1')], latestOwn: latest),
        isTrue,
      );
    });

    test('a loop that has asked nothing is settled', () {
      expect(actionsSettled([_user('u1')], latestOwn: null), isTrue);
    });
  });

  group('stepOwed', () {
    final asked = [
      _user('u1'),
      _proposed('p1', 0),
      _agent('a1', 'p1', calls: _callsListDocuments),
    ];

    test('an answer that calls a given tool owes its action at the call\'s '
        'own intent', () {
      final step = stepOwed(
        asked,
        tools: _tools,
        latestOwn: ProposedForTheModelCall.at(0),
      );

      expect(
        step,
        isA<ToolActionOwed>()
            .having((s) => s.place, 'place', ProposedForAnIntent.at(0, 0, 0))
            .having((s) => s.tool, 'tool', same(_listDocuments))
            .having(
              (s) => switch (s.action) {
                FetchOfToolCall(:final fetch) => fetch.path,
                WebRequestsOfToolCall() || RunOfToolCall() => null,
              },
              'fetch path',
              WebPath.parse(listChannelFolder['path']!),
            ),
      );
    });

    test('the tool runs first even when a message arrived meanwhile, so '
        'its result is in the next request', () {
      expect(
        stepOwed(
          [...asked, _user('u2')],
          tools: _tools,
          latestOwn: ProposedForTheModelCall.at(0),
        ),
        isA<ToolActionOwed>(),
      );
    });

    test('nothing is owed while the fetch is under way, and a model call '
        'once it has ended', () {
      final fetching = [...asked, _fetch('f1', 0)];
      final latest = ProposedForAnIntent.at(0, 0, 0);

      expect(stepOwed(fetching, tools: _tools, latestOwn: latest), isNull);
      expect(
        stepOwed(
          [...fetching, _fetched(_threeFiles, 'f1')],
          tools: _tools,
          latestOwn: latest,
        ),
        isA<ModelCallOwed>().having((s) => s.after, 'after', _id('a1')),
      );
    });

    test('a call to a tool the trajectory was not given runs nothing: the '
        'model is asked again, told why', () {
      expect(
        stepOwed(
          asked,
          tools: const {},
          latestOwn: ProposedForTheModelCall.at(0),
        ),
        isA<ModelCallOwed>(),
      );
    });

    test('a post of an answer is owed until it is proposed, so a loop '
        'that restarted in between still says it', () {
      final answered = [_user('u1'), _proposed('p1', 0), _agent('a1', 'p1')];

      expect(
        stepOwed(
          answered,
          tools: _tools,
          latestOwn: ProposedForTheModelCall.at(0),
        ),
        isA<PostOwed>()
            .having((s) => s.step, 'step', 0)
            .having((s) => s.said.hash, 'said', _id('a1'))
            .having((s) => s.turnAndStep, 'turnAndStep', (turn: 0, step: 0)),
      );
      final said = [...answered, _proposed('r1', 0, model: false)];
      expect(
        stepOwed(said, tools: _tools, latestOwn: ProposedForThePost.at(0, 0)),
        isNull,
      );
    });

    test('a post that stopped partway, even with nothing known done, is '
        'never proposed again', () {
      final history = [
        _user('u1'),
        _proposed('p1', 0),
        _agent('a1', 'p1'),
        _proposed('r1', 0, model: false),
        _posted('r1', PostArrival.maybePartway),
      ];
      expect(
        stepOwed(
          history,
          tools: _tools,
          latestOwn: ProposedForThePost.at(0, 0),
        ),
        isNull,
      );
    });

    test('the answer is said before a message that arrived meanwhile is '
        'asked about', () {
      expect(
        stepOwed(
          [_user('u1'), _proposed('p1', 0), _agent('a1', 'p1'), _user('u2')],
          tools: _tools,
          latestOwn: ProposedForTheModelCall.at(0),
        ),
        isA<PostOwed>(),
      );
    });

    test('a call that ended unanswered owes a notice saying why, once', () {
      final ended = [_user('u1'), _proposed('p1', 0), _unanswered('x1', 'p1')];

      expect(
        stepOwed(
          ended,
          tools: _tools,
          latestOwn: ProposedForTheModelCall.at(0),
        ),
        isA<FailureNoticeOwed>()
            .having((s) => s.step, 'step', 0)
            .having((s) => s.why, 'why', 'rate limited'),
      );
      expect(
        stepOwed(
          [...ended, _proposed('r1', 0, model: false)],
          tools: _tools,
          latestOwn: ProposedForThePost.at(0, 0),
        ),
        isNull,
      );
    });

    test('a restarted loop resumes a tool call where it left off', () {
      // Caught up with the fetch's end in history: latestOwn is lastPlace.
      final history = [..._fetchedOnce(0)];

      expect(
        stepOwed(history, tools: _tools, latestOwn: lastPlace(history)),
        isA<ModelCallOwed>(),
      );
    });

    test('a message that keeps calling tools is stopped after '
        '$maxModelCallsPerMessage model calls, and told once', () {
      final history = [
        _user('u1'),
        for (var step = 0; step < maxModelCallsPerMessage; step++)
          ..._fetchedOnce(step),
      ];
      final latest = lastPlace(history);

      expect(
        stepOwed(history, tools: _tools, latestOwn: latest),
        isA<ModelCallsSpent>().having(
          (s) => s.step,
          'step',
          maxModelCallsPerMessage - 1,
        ),
      );
      final told = [
        ...history,
        _proposed('notice', maxModelCallsPerMessage - 1, model: false),
        _posted('notice'),
      ];
      expect(stepOwed(told, tools: _tools, latestOwn: lastPlace(told)), isNull);
      // A new message starts a fresh count.
      expect(
        stepOwed(
          [...told, _user('u2')],
          tools: _tools,
          latestOwn: lastPlace(told),
        ),
        isA<ModelCallOwed>(),
      );
    });

    test('the calls of a step stopped for its spent model calls never run, '
        'even after a new message starts a fresh count', () {
      const last = maxModelCallsPerMessage - 1;
      final told = [
        _user('u1'),
        for (var step = 0; step < last; step++) ..._fetchedOnce(step),
        _proposed('p$last', last),
        _agent('a$last', 'p$last', calls: _callsListDocuments),
        _proposed('notice', last, model: false),
        _posted('notice'),
        _user('u2'),
      ];

      expect(
        stepOwed(
          told,
          tools: _tools,
          latestOwn: ProposedForThePost.at(last, 0),
        ),
        isA<ModelCallOwed>(),
      );
    });
  });

  group('noticeOfPreviousPost', () {
    List<TrajectoryEvent> after(List<PostArrival> arrivals) => [
      _user('u1'),
      for (final (i, arrival) in arrivals.indexed) ...[
        _proposed('r$i', i, model: false),
        _posted('r$i', arrival),
      ],
    ];

    test('none before any post, or after one that arrived in full', () {
      expect(noticeOfPreviousPost([_user('u1')]), isNull);
      expect(noticeOfPreviousPost(after([PostArrival.inFull])), isNull);
    });

    test('a post that stopped partway, or whose outcome did not read, may '
        'not have arrived in full', () {
      expect(
        noticeOfPreviousPost(after([PostArrival.maybePartway])),
        '⚠️ My previous message may not have arrived in full.',
      );
    });

    test('a post where nothing ran was not sent', () {
      expect(
        noticeOfPreviousPost(after([PostArrival.notSent])),
        "⚠️ My previous message wasn't sent.",
      );
    });

    test('only the latest answer counts: one that arrived after a failed one '
        'clears the notice', () {
      expect(
        noticeOfPreviousPost(after([PostArrival.notSent, PostArrival.inFull])),
        isNull,
      );
      expect(
        noticeOfPreviousPost(
          after([PostArrival.inFull, PostArrival.maybePartway]),
        ),
        isNotNull,
      );
    });
  });

  group('turnAndStepOfNextCall', () {
    // The history as each model call was about to be proposed: its own
    // proposal not yet in it.
    final beforeEachCall = <List<TrajectoryEvent>>[
      [_user('u1')],
      [
        _user('u1'),
        _proposed('p0', 0),
        _agent('a0', 'p0', calls: _callsListDocuments),
        _user('aside', startsTurn: false),
      ],
      [
        _user('u1'),
        _proposed('p0', 0),
        _agent('a0', 'p0', calls: _callsListDocuments),
        _user('aside', startsTurn: false),
        _proposed('p1', 1),
        _agent('a1', 'p1', calls: _callsListDocuments),
      ],
      [
        _user('u1'),
        _proposed('p0', 0),
        _agent('a0', 'p0', calls: _callsListDocuments),
        _user('aside', startsTurn: false),
        _proposed('p1', 1),
        _agent('a1', 'p1', calls: _callsListDocuments),
        _proposed('p2', 2),
        _agent('a2', 'p2'),
        _user('u2'),
      ],
    ];

    test('counts turns by the messages that start one, and steps by the '
        'model calls since the latest, both from 0', () {
      expect(
        [for (final h in beforeEachCall) turnAndStepOfNextCall(h)],
        [
          (turn: 0, step: 0),
          (turn: 0, step: 1),
          (turn: 0, step: 2),
          (turn: 1, step: 0),
        ],
      );
    });

    test('is null with no message that starts a turn', () {
      expect(turnAndStepOfNextCall([]), isNull);
      expect(
        turnAndStepOfNextCall([_user('aside', startsTurn: false)]),
        isNull,
      );
    });
  });

  group('trajectoryInput shortens earlier turns\' tool results', () {
    // About 300 tokens, over the floor.
    final longText = 'x' * 1200;
    const stub =
        '[Not repeated: in an earlier turn, list_documents at step 0 '
        'returned about 300 tokens. Call list_documents again if you need '
        'it.]';

    List<TrajectoryEvent> earlierTurn(
      ToolResult result, {
      ActionOfToolCall? action,
    }) => [
      _user('u1'),
      _proposed('p0', 0),
      _agent('a0', 'p0', calls: _callsListDocuments),
      _fetch('f0', 0),
      _fetched(result, 'f0', action: action),
      _proposed('p1', 1),
      _agent('a1', 'p1'),
    ];

    test('a long result the model was sent in an earlier turn goes as a '
        'stub; the current turn\'s goes whole', () {
      final input = trajectoryInput([
        ...earlierTurn(ToolRan(longText)),
        _user('u2'),
        _proposed('p2', 2),
        _agent('a2', 'p2', calls: _callsListDocuments),
        _fetch('f2', 2),
        _fetched(ToolRan(longText), 'f2'),
      ], tools: _tools);

      expect(
        [for (final t in input) _show(t)],
        [
          'user:u1',
          'calls:toolu_1 list_documents',
          'answer:toolu_1 ran $stub',
          'agent:a1',
          'user:u2',
          'calls:toolu_1 list_documents',
          'answer:toolu_1 ran $longText',
        ],
      );
    });

    test('a long failure goes as a stub that still says it failed', () {
      final input = trajectoryInput([
        ...earlierTurn(ToolFailed(longText)),
        _user('u2'),
      ], tools: _tools);

      expect(_show(input[2]), 'answer:toolu_1 failed $stub');
    });

    test('a long result of a change goes as a stub that says calling again '
        'makes the change again', () {
      final input = trajectoryInput([
        ...earlierTurn(ToolRan(longText), action: _aChange),
        _user('u2'),
      ], tools: _tools);

      expect(
        _show(input[2]),
        'answer:toolu_1 ran [Not repeated: in an earlier turn, list_documents '
        'at step 0 answered with about 300 tokens. It changes something, so '
        'calling list_documents again would make the change again.]',
      );
    });

    test('a long result of a program run goes as a stub that says calling '
        'again runs it again', () {
      final input = trajectoryInput([
        ...earlierTurn(ToolRan(longText), action: _aRun),
        _user('u2'),
      ], tools: _tools);

      expect(
        _show(input[2]),
        'answer:toolu_1 ran [Not repeated: in an earlier turn, list_documents '
        'at step 0 returned about 300 tokens. Calling list_documents again '
        'runs its program again.]',
      );
    });

    test('a result under the floor goes whole', () {
      final input = trajectoryInput([
        ...earlierTurn(_threeFiles),
        _user('u2'),
      ], tools: _tools);

      expect(_show(input[2]), 'answer:toolu_1 ran 3 files');
    });

    test('a result that ended after a new message, before any model call '
        'saw it, goes whole', () {
      final input = trajectoryInput([
        _user('u1'),
        _proposed('p0', 0),
        _agent('a0', 'p0', calls: _callsListDocuments),
        _fetch('f0', 0),
        _user('u2'),
        _fetched(ToolRan(longText), 'f0'),
      ], tools: _tools);

      expect(_show(input[2]), 'answer:toolu_1 ran $longText');
    });
  });

  group('trajectoryInput with tools', () {
    test('a tool call\'s answer follows the call, even when a message '
        'arrived before it ended', () {
      final input = trajectoryInput([
        _user('u1'),
        _proposed('p1', 0),
        _agent('a1', 'p1', calls: _callsListDocuments),
        _fetch('f1', 0),
        _user('u2'),
        _fetched(_threeFiles, 'f1'),
      ], tools: _tools);

      expect(
        [for (final t in input) _show(t)],
        [
          'user:u1',
          'calls:toolu_1 list_documents',
          'answer:toolu_1 ran 3 files',
          'user:u2',
        ],
      );
    });

    test('a call to a tool never offered is answered that it failed, with '
        'no fetch, never that it was refused', () {
      final input = trajectoryInput([
        _user('u1'),
        _proposed('p1', 0),
        _agent('a1', 'p1', calls: _callsListDocuments),
      ], tools: const {});

      expect(
        _show(input.last),
        'answer:toolu_1 failed no tool named "list_documents"',
      );
    });

    test('a call that ran keeps its result after its tool leaves the kit, '
        'so the model is never told a fetch it made did not happen', () {
      final input = trajectoryInput([
        _user('u1'),
        ..._fetchedOnce(0),
      ], tools: const {});

      expect(_show(input.last), 'answer:toolu_1 ran 3 files');
    });

    test('a proposed call whose tool left the kit before it ended is '
        'answered as not run, never as no such tool', () {
      final input = trajectoryInput([
        _user('u1'),
        _proposed('p1', 0),
        _agent('a1', 'p1', calls: _callsListDocuments),
        _fetch('f1', 0),
      ], tools: const {});

      expect(_show(input.last), 'answer:toolu_1 failed ${notRun.text}');
    });

    test('a call whose fetch has not ended is still answered, so no call '
        'is ever left without one', () {
      final input = trajectoryInput([
        _user('u1'),
        _proposed('p1', 0),
        _agent('a1', 'p1', calls: _callsListDocuments),
        _fetch('f1', 0),
      ], tools: _tools);

      expect(_show(input.last), 'answer:toolu_1 failed ${notRun.text}');
    });

    test('several calls in one answer are answered in the order made, each '
        'under its own id', () {
      final input = trajectoryInput([
        _user('u1'),
        _proposed('p1', 0),
        _agent(
          'a1',
          'p1',
          calls: [
            _call('toolu_1', 'list_documents'),
            _call('toolu_2', 'web.fetch'),
            _call('toolu_3', 'list_documents'),
          ],
        ),
        _fetch('f1', 0),
        _fetched(_threeFiles, 'f1'),
        _fetch('f3', 0, call: 2),
        _fetched(const ToolRefused('the flight director denied it'), 'f3'),
      ], tools: _tools);

      expect(
        [for (final t in input.skip(1)) _show(t)],
        [
          'calls:toolu_1 list_documents,toolu_2 web.fetch,toolu_3 list_documents',
          'answer:toolu_1 ran 3 files',
          'answer:toolu_2 failed no tool named "web.fetch"',
          'answer:toolu_3 refused the flight director denied it',
        ],
      );
    });
  });

  group('stepOwed with several calls', () {
    final asked = [
      _user('u1'),
      _proposed('p1', 0),
      _agent(
        'a1',
        'p1',
        calls: [
          _call('toolu_1', 'list_documents'),
          _call('toolu_2', 'web.fetch'),
          _call('toolu_3', 'list_documents'),
        ],
      ),
    ];

    test('runs the calls one at a time, each at its own intent, skipping '
        "one that can't run, then asks the model", () {
      expect(
        stepOwed(
          asked,
          tools: _tools,
          latestOwn: ProposedForTheModelCall.at(0),
        ),
        isA<ToolActionOwed>().having(
          (s) => s.place,
          'place',
          ProposedForAnIntent.at(0, 0, 0),
        ),
      );
      final first = [...asked, _fetch('f1', 0), _fetched(_threeFiles, 'f1')];
      expect(
        stepOwed(first, tools: _tools, latestOwn: lastPlace(first)),
        isA<ToolActionOwed>().having(
          (s) => s.place,
          'place',
          ProposedForAnIntent.at(0, 2, 0),
        ),
      );
      final both = [
        ...first,
        _fetch('f3', 0, call: 2),
        _fetched(_threeFiles, 'f3'),
      ];
      expect(
        stepOwed(both, tools: _tools, latestOwn: lastPlace(both)),
        isA<ModelCallOwed>().having((s) => s.after, 'after', _id('a1')),
      );
    });
  });

  group('ending a turn without posting', () {
    final endsTurn = _call('toolu_9', 'end_turn_without_posting');

    test('is offered only when every message since the latest turn began '
        'was said by a bot', () {
      expect(mayEndTurnWithoutPosting([]), isFalse);
      expect(mayEndTurnWithoutPosting([_bot('b1')]), isTrue);
      expect(mayEndTurnWithoutPosting([_user('u1')]), isFalse);
      expect(
        mayEndTurnWithoutPosting([
          _user('u1', byAPerson: WhetherSaidByAPerson.notKnown),
        ]),
        isFalse,
        reason: 'a message that may be a person\'s counts as a person\'s',
      );
      expect(
        mayEndTurnWithoutPosting([_bot('b1'), _user('u1', startsTurn: false)]),
        isFalse,
        reason: 'a person spoke since the turn began',
      );
      expect(
        mayEndTurnWithoutPosting([_user('u1'), _bot('b1', startsTurn: false)]),
        isFalse,
        reason: 'the turn was begun by a person',
      );
      expect(mayEndTurnWithoutPosting([_user('u1'), _bot('b1')]), isTrue);
    });

    test('offeredTools adds it last only when asked to', () {
      List<String> names(bool may) => [
        for (final t in offeredTools(
          _tools.values,
          mayEndTurnWithoutPosting: may,
        ))
          t.name.value,
      ];
      expect(names(false), ['list_documents']);
      expect(names(true), ['list_documents', 'end_turn_without_posting']);
    });

    test(
      'a given tool by its name is not run, so the name means one thing',
      () {
        final impostor = givenTool('end_turn_without_posting');
        expect(runnableTools({impostor.name: impostor, ..._tools}).keys, [
          _listDocuments.name,
        ]);
      },
    );

    final ended = [
      _bot('b1'),
      _proposed('p1', 0),
      _agent('a1', 'p1', calls: [endsTurn]),
    ];

    test('called alone when offered, the step is over: nothing is owed, '
        'not even after a restart, until another message starts a turn', () {
      expect(
        stepOwed(ended, tools: _tools, latestOwn: lastPlace(ended)),
        isNull,
      );
      expect(
        stepOwed(
          [...ended, _bot('b2', startsTurn: false)],
          tools: _tools,
          latestOwn: lastPlace(ended),
        ),
        isNull,
      );
      final next = [...ended, _bot('b2')];
      expect(
        stepOwed(next, tools: _tools, latestOwn: lastPlace(next)),
        isA<ModelCallOwed>().having((s) => s.after, 'after', _id('b2')),
      );
    });

    test('the model is told its turn ended', () {
      expect(trajectoryInput(ended, tools: _tools).map(_show), [
        'user:b1',
        'calls:toolu_9 end_turn_without_posting',
        'answer:toolu_9 ran ${turnEndedWithoutPosting.text}',
      ]);
    });

    test(
      'called on a person\'s turn, where it was never offered, it ends '
      'nothing: the model hears there is no such tool and is asked again',
      () {
        final history = [
          _user('u1'),
          _proposed('p1', 0),
          _agent('a1', 'p1', calls: [endsTurn]),
        ];
        expect(
          stepOwed(history, tools: _tools, latestOwn: lastPlace(history)),
          isA<ModelCallOwed>().having((s) => s.after, 'after', _id('a1')),
        );
        expect(
          trajectoryInput(history, tools: _tools).map(_show).last,
          'answer:toolu_9 failed no tool named "end_turn_without_posting"',
        );
      },
    );

    test('called beside another tool, it ends nothing: the other runs, the '
        'model hears to call it alone, and is asked again', () {
      final asked = [
        _bot('b1'),
        _proposed('p1', 0),
        _agent('a1', 'p1', calls: [endsTurn, ..._callsListDocuments]),
      ];
      expect(
        stepOwed(asked, tools: _tools, latestOwn: lastPlace(asked)),
        isA<ToolActionOwed>().having(
          (s) => s.place,
          'place',
          ProposedForAnIntent.at(0, 1, 0),
        ),
      );
      final ran = [
        ...asked,
        _fetch('f1', 0, call: 1),
        _fetched(_threeFiles, 'f1'),
      ];
      expect(
        stepOwed(ran, tools: _tools, latestOwn: lastPlace(ran)),
        isA<ModelCallOwed>().having((s) => s.after, 'after', _id('a1')),
      );
      expect(trajectoryInput(ran, tools: _tools).map(_show).skip(2), [
        'answer:toolu_9 failed ${endTurnNotAlone.text}',
        'answer:toolu_1 ran 3 files',
      ]);
    });
  });

  test('the latest place is by step, then the post after the model call; '
      'none used is null', () {
    expect(lastPlace([]), isNull);
    expect(
      lastPlace([
        _proposed('p1', 1),
        _proposed('p3', 3),
        _proposed('p2', 2, action: 5, model: false),
      ]),
      ProposedForTheModelCall.at(3),
    );
    expect(
      lastPlace([_proposed('p1', 2), _proposed('p2', 2, model: false)]),
      ProposedForThePost.at(2, 0),
    );
  });
}
