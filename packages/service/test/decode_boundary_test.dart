// Proves the model's text reaches a post only through checked_json's
// decode, which refuses a noncharacter or a lone surrogate: an outcome
// carrying one is not read, so it is never an answer the loop could post,
// and PostText never holds text Action.toJson would throw on.
import 'dart:convert' show jsonEncode;

import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show Action, AskTheModelAction, ModelRequestEntryId;
import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show FinishedModelOutput;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show
        NothingRan,
        Outcome,
        Ran,
        outcomeOfProposedActionToJson,
        readOutcomeOfProposedAction;
import 'package:is_tool_call_handler/is_tool_call_handler.dart'
    show CarriesOutActions;
import 'package:test/test.dart';

final _call = AskTheModelAction(
  ModelRequestEntryId(request: EntryId.parse('ab' * 32)!),
);
final _proposed = EntryId.parse('cd' * 32)!;

/// The outcome entry's body for a model call that answered `a MARK b`,
/// with `MARK` in the JSON then replaced by [escape], as a driver that let
/// it through would write it.
String _outcomeBodyHolding(String escape) => jsonEncode(
  outcomeOfProposedActionToJson(
    _proposed,
    _call.outcomeToJson(const Ran(FinishedModelOutput(text: 'a MARK b'))),
  ),
).replaceFirst('MARK', escape);

void main() {
  for (final (what, escape) in [
    ('the noncharacter U+FFFE', r'￾'),
    ('a lone high surrogate', r'\ud800'),
    ('a lone low surrogate', r'\udc00'),
  ]) {
    test('model output holding $what is refused at decode', () {
      final body = _outcomeBodyHolding(escape);
      expect(body, contains(escape), reason: 'the escape is in the body');
      expect(readOutcomeOfProposedAction(body), isNull);
    });
  }

  group('readOutcomeBody', () {
    test('an outcome holding them still names its proposal, so its call '
        'ends rather than waiting', () {
      expect(
        readOutcomeBody(_outcomeBodyHolding(r'\ufffe')),
        isA<UnreadableOutcome>().having(
          (o) => o.proposed,
          'proposed',
          _proposed,
        ),
      );
    });

    test('a clean outcome reads whole', () {
      expect(
        readOutcomeBody(_outcomeBodyHolding('fine')),
        isA<ReadableOutcome>().having((o) => o.proposed, 'proposed', _proposed),
      );
    });

    test('a body that names no proposal is no outcome at all', () {
      expect(readOutcomeBody(r'{"result": "\ufffe"}'), isNull);
      expect(readOutcomeBody('not json'), isNull);
    });
  });

  test('the same outcome without them reads, so the refusal is theirs', () {
    final read = readOutcomeOfProposedAction(_outcomeBodyHolding('fine'))!;
    expect(read.proposed, _proposed);
    expect(
      _call.outcomeFromJson(read.result),
      isA<Ran<Object>>().having(
        (r) => (r.output as FinishedModelOutput).text, // cast-ok: the test's own outcome, written as a finished output above
        'text',
        'a fine b',
      ),
    );
  });

  test('a post of text that did read writes as JSON', () async {
    final read = readOutcomeOfProposedAction(_outcomeBodyHolding('ok'))!;
    final text = switch (_call.outcomeFromJson(read.result)) {
      Ran(output: final FinishedModelOutput finished) => finished.text,
      final other => fail('not a finished output: $other'),
    };
    final carrier = _WritesEachAction();
    await runToEnd(
      postAction(text: text, usage: null, turnAndStep: (turn: 0, step: 0)),
      carrier,
    );
    expect(carrier.written, [contains('a ok b')]);
  });
}

/// Writes each action it is handed as JSON, as the loop's proposal does,
/// and answers that nothing ran.
final class _WritesEachAction implements CarriesOutActions {
  final written = <String>[];

  @override
  Future<Outcome<O>> carryOut<O extends Object>(Action<O> action) async {
    written.add(jsonEncode(action.toJson()));
    return const NothingRan('not carried out in this test');
  }
}
