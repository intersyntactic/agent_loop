// Proves the loop compacts on the context a final answer actually left, as a
// step of its own once nothing else is owed, shows the model a summary in
// place of what it covers, never mistakes a summary for an answer, and
// proposes a marked summary at the same step after a restart.
import 'dart:typed_data';

import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show HistorySummaryAsked, ProposedForTheModelCall, ProposedForThePost;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show AddressInExternalSystem;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show
        AgentCalledTools,
        NamedToolsDefined,
        AgentSaid,
        CutOffModelOutput,
        FinishedModelOutput,
        ModelOutput,
        ModelInputItem,
        ModelUsage,
        ToolAnswered,
        UserSaid;
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show WhetherSaidByAPerson;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show ActorId;
import 'package:test/test.dart';

/// [item] as one line, so a request's items read as a list.
String _show(ModelInputItem item) => switch (item) {
  UserSaid(:final text) => 'user:$text',
  AgentSaid(:final text) => 'agent:$text',
  AgentCalledTools() || ToolAnswered() => 'tools',
  NamedToolsDefined() => 'named tools',
};

ObjectId _id(String seed) => ObjectId.of(Uint8List.fromList(seed.codeUnits));

SaidByUser _user(String seed) => SaidByUser(
  hash: _id(seed),
  author: ActorId.parse('teams:u1')!,
  text: seed,
  startsTurn: true,
  address: AddressInExternalSystem.parse('teams:c1')!,
  byAPerson: WhetherSaidByAPerson.saidByAPerson,
);

/// The model call answering at [step].
ActionProposed _call(String seed, int step) => ActionProposed(
  hash: _id(seed),
  place: ProposedForTheModelCall.at(step),
  purpose: ProposalPurpose.askTheModel,
);

/// [step]'s post, sent.
ActionProposed _posted(String seed, int step) => ActionProposed(
  hash: _id(seed),
  place: ProposedForThePost.at(step, 0),
  purpose: ProposalPurpose.other,
);

/// The model's finished answer [seed] to the call proposed as [call].
SaidByAgent _agent(String seed, String call, {ModelUsage? usage}) =>
    SaidByAgent(
      hash: _id(seed),
      proposed: _id(call),
      output: FinishedModelOutput(text: seed, usage: usage),
    );

/// The marker for a summary at [step] up to [upTo].
SummaryAsked _asked(String seed, int step, String upTo) => SummaryAsked(
  hash: _id(seed),
  asked: HistorySummaryAsked.at(step: step, upTo: _id(upTo))!,
);

/// The summary call at [step].
ActionProposed _summaryCall(String seed, int step) => ActionProposed(
  hash: _id(seed),
  place: ProposedForTheModelCall.at(step),
  purpose: ProposalPurpose.askTheModelForASummary,
);

SummaryByAgent _summary(
  String seed,
  String call,
  String upTo, {
  ModelOutput? output,
}) => SummaryByAgent(
  hash: _id(seed),
  proposed: _id(call),
  output: output ?? FinishedModelOutput(text: seed),
  upTo: _id(upTo),
);

ModelUsage _used(int context, int output, {int? window = 1000}) => ModelUsage(
  input: context,
  cacheRead: 0,
  output: output,
  contextWindow: window,
);

List<ObjectId> _hashes(List<TrajectoryEvent> events) => [
  for (final e in events) e.hash,
];

/// A summary owed up to [upTo], at [step] when already marked.
Matcher _summaryOwed(String upTo, int? step) => isA<SummaryOwed>()
    .having((s) => s.upTo, 'upTo', _id(upTo))
    .having((s) => s.step, 'step', step);

/// A model call owed to answer [after].
Matcher _answerOwed(String after) =>
    isA<ModelCallOwed>().having((s) => s.after, 'after', _id(after));

/// Turn 0 answered with an answer that left 1000 - 900 - 50 = 50 tokens.
List<TrajectoryEvent> _answeredOverTheLine() => [
  _user('u1'),
  _call('p0', 0),
  _agent('a1', 'p0', usage: _used(900, 50)),
  _posted('r0', 0),
];

void main() {
  group('requestWindow', () {
    test('with no summary, everything but the summary call', () {
      final history = [
        ..._answeredOverTheLine(),
        _asked('k1', 1, 'a1'),
        _summaryCall('p1', 1),
        _user('u2'),
      ];

      expect(_hashes(requestWindow(history)), [
        _id('u1'),
        _id('p0'),
        _id('a1'),
        _id('r0'),
        _id('u2'),
      ]);
    });

    test('a summary stands in for its boundary and all before it; a message '
        'that arrived while summarizing is kept', () {
      final history = [
        ..._answeredOverTheLine(),
        _asked('k1', 1, 'a1'),
        _summaryCall('p1', 1),
        _user('u2'),
        _summary('s1', 'p1', 'a1'),
      ];

      expect(_hashes(requestWindow(history)), [
        _id('s1'),
        _id('r0'),
        _id('u2'),
      ]);
    });

    test('the latest summary wins', () {
      final history = [
        ..._answeredOverTheLine(),
        _summary('s1', 'p1', 'a1'),
        _user('u2'),
        _call('p2', 2),
        _agent('a2', 'p2'),
        _summary('s2', 'p3', 'a2'),
        _user('u3'),
      ];

      expect(_hashes(requestWindow(history)), [_id('s2'), _id('u3')]);
    });

    test('a cut-off summary is passed over for an earlier finished one', () {
      final history = [
        ..._answeredOverTheLine(),
        _summary('s1', 'p1', 'a1'),
        _user('u2'),
        _summary(
          's2',
          'p2',
          'u2',
          output: const CutOffModelOutput(text: 'half'),
        ),
      ];

      expect(_hashes(requestWindow(history)), [
        _id('s1'),
        _id('r0'),
        _id('u2'),
      ]);
    });

    test('a summary whose boundary the history does not hold is passed '
        'over, not trusted', () {
      final history = [_user('u1'), _summary('s1', 'p1', 'gone')];

      expect(_hashes(requestWindow(history)), [_id('u1')]);
    });

    test(
      'the model reads a summary as its own notes, then what came after',
      () {
        final history = [
          ..._answeredOverTheLine(),
          _asked('k1', 1, 'a1'),
          _summaryCall('p1', 1),
          _summary('s1', 'p1', 'a1'),
          _user('u2'),
        ];

        expect(
          trajectoryInput(requestWindow(history), tools: const {}).map(_show),
          [
            'user:Your summary of this conversation before this point:\n\ns1',
            'user:u2',
          ],
        );
      },
    );
  });

  group('outputOverTheLine', () {
    test('compacts when context plus output leaves less than the margin', () {
      final history = [
        _call('p0', 0),
        // 1000 - 700 - 150 = 150 left.
        _agent('a1', 'p0', usage: _used(700, 150)),
      ];

      expect(outputOverTheLine(history, 151)?.hash, _id('a1'));
      expect(outputOverTheLine(history, 150), isNull);
    });

    test('counts cache reads and writes as context', () {
      const usage = ModelUsage(
        input: 100,
        cacheRead: 500,
        cacheCreation: 200,
        output: 50,
        contextWindow: 1000,
      );
      // 1000 - 800 - 50 = 150 left.
      final history = [_call('p0', 0), _agent('a1', 'p0', usage: usage)];

      expect(outputOverTheLine(history, 151)?.hash, _id('a1'));
      expect(outputOverTheLine(history, 150), isNull);
    });

    test('never guesses: no usage, or no context window (an answer that calls '
        'tools), never compacts', () {
      expect(
        outputOverTheLine([_call('p0', 0), _agent('a1', 'p0')], 1 << 30),
        isNull,
      );
      expect(
        outputOverTheLine([
          _call('p0', 0),
          _agent('a1', 'p0', usage: _used(999, 0, window: null)),
        ], 1 << 30),
        isNull,
      );
    });

    test('an answer a summary was asked for is never over the line again, '
        'even when that summary call ended unanswered', () {
      final history = [
        ..._answeredOverTheLine(),
        _asked('k1', 1, 'a1'),
        _summaryCall('p1', 1),
        ModelCallEndedUnanswered(
          hash: _id('x1'),
          proposed: _id('p1'),
          why: 'rate limited',
        ),
      ];

      expect(outputOverTheLine(history, 200), isNull);
    });
  });

  group('stepOwed', () {
    StepOwed? owed(List<TrajectoryEvent> history, {int? margin = 200}) =>
        stepOwed(
          history,
          tools: const {},
          latestOwn: lastPlace(history),
          compactMargin: margin,
        );

    test('a final answer over the line owes a summary at the next step', () {
      expect(owed(_answeredOverTheLine()), _summaryOwed('a1', null));
    });

    test('without a margin, never', () {
      expect(owed(_answeredOverTheLine(), margin: null), isNull);
    });

    test('a waiting message is answered first: the margin leaves room for '
        'it', () {
      expect(owed([..._answeredOverTheLine(), _user('u2')]), _answerOwed('u2'));
    });

    test('a marker written but never proposed is proposed at its own step, '
        'before a waiting message', () {
      expect(
        owed([..._answeredOverTheLine(), _asked('k1', 1, 'a1'), _user('u2')]),
        _summaryOwed('a1', 1),
      );
    });

    test('nothing is owed while the summary call is out', () {
      final history = [
        ..._answeredOverTheLine(),
        _asked('k1', 1, 'a1'),
        _summaryCall('p1', 1),
        _user('u2'),
      ];

      expect(owed(history), isNull);
    });

    test('a summary call answers no message', () {
      final history = [
        ..._answeredOverTheLine(),
        _asked('k1', 1, 'a1'),
        _user('u2'),
        _summaryCall('p1', 1),
        _summary('s1', 'p1', 'a1'),
      ];

      expect(owed(history), _answerOwed('u2'));
    });

    test('a summary call that ended unanswered is not asked for again', () {
      final history = [
        ..._answeredOverTheLine(),
        _asked('k1', 1, 'a1'),
        _summaryCall('p1', 1),
        ModelCallEndedUnanswered(
          hash: _id('x1'),
          proposed: _id('p1'),
          why: 'rate limited',
        ),
      ];

      expect(owed(history), isNull);
    });

    test("a summary's step is used: the next answer goes after it", () {
      final history = [
        ..._answeredOverTheLine(),
        _asked('k1', 1, 'a1'),
        _summaryCall('p1', 1),
        _summary('s1', 'p1', 'a1'),
      ];

      expect(lastPlace(history), ProposedForTheModelCall.at(1));
    });

    test('a restarted chain resumes after a marker with no proposal', () {
      final history = [..._answeredOverTheLine(), _asked('k1', 1, 'a1')];

      expect(lastOwnEntry(history), _id('k1'));
    });
  });

  test('a summary call sends what the crossing answer sent, its output, then '
      'the instruction', () {
    final history = [..._answeredOverTheLine(), _user('u2')];

    final request = summaryRequest(history, _id('a1'), tools: const {})!;

    expect(_hashes(request.covered), [_id('u1'), _id('p0'), _id('a1')]);
    expect(request.input.map(_show), [
      'user:u1',
      'agent:a1',
      'user:$summaryInstruction',
    ]);
  });
}
