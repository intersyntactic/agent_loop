import 'dart:convert';

import 'package:checked_json/checked_json.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart'
    show
        ChangingRequests,
        FetchesFromWeb,
        MakesWebRequests,
        ModelRequestEntryId,
        Reads,
        WebFetch;
import 'package:is_shapes/testing.dart';
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_sign_in_vocabulary/is_sign_in_vocabulary.dart';
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart';
import 'package:test/test.dart';

final hart = SignIn.parse('hart-bot')!;
final teams = Origin.parse('https://smba.trafficmanager.net')!;
final conversation = WebPath.parse('/v3/conversations/c/activities')!;

/// A POST of the Teams message [text] to [conversation] as [hart], as a tool
/// builds one.
ProposedRequest teamsPost(String text) => ProposedRequest.change(
  teams,
  method: ChangingMethod.post,
  path: conversation,
  signIn: hart,
  body: RequestBody(teamsMessageOf(text), ContentType.json),
);

String teamsMessageOf(String text) =>
    jsonEncode({'type': 'message', 'text': text});

final git = ProgramName.parse('git')!;
final aWrite = WriteAction(FileText(RelativePath('a'), 'x'));

/// One action of every case.
final _each = <Action<Object>>[
  ReadAction(RelativePath('a.dart')),
  ReadBytesAction(RelativePath('a.docx')),
  aWrite,
  RunAction(git, const Args(['status'])),
  MakeWebRequestsAction(ChangingRequests.of([teamsPost('hi')])!),
  FetchAction(WebFetch(teams, keep: BodyToKeep.text, signIn: hart)),
  AskTheModelAction(
    ModelRequestEntryId(request: fixtureEntryId('the request')),
  ),
  PostAction(PostContent(text: PostText.parse('done')!)),
];

void main() {
  test('a proposal reads back as the same action, of the same case', () {
    final at = ProposedForAnIntent.at(1, 0, 2);
    expect(
      {for (final a in _each) a.actionCase},
      ActionCase.values.toSet(),
      reason: 'one of every case',
    );
    for (final a in _each) {
      final written = a.proposal(at: at);
      final proposal = switch (ActionProposedByAgentLoop.read(written)) {
        final ActionProposedByAgentLoop proposal => proposal,
        Rejected(:final why) => fail('$written rejected: $why'),
      };
      expect(proposal.place, at);
      expect(proposal.action.runtimeType, a.runtimeType);
      expect(proposal.action.proposal(at: at), written);
      expect(proposal.action.reach.runtimeType, a.reach.runtimeType);
    }
  });

  test('open hands the action over with its own output type', () {
    final proposal = switch (ActionProposedByAgentLoop.read(
      aWrite.proposal(at: ProposedForAnIntent.at(0, 0, 0)),
    )) {
      final ActionProposedByAgentLoop proposal => proposal,
      Rejected(:final why) => fail(why),
    };
    expect(proposal.action.open(<O extends Object>(_) => O), Wrote);
  });

  test('an outcome reads back with the action that was proposed', () {
    final outcomes = <Outcome<Wrote>>[
      const Ran(Wrote(replaced: true)),
      const NothingRan('denied'),
      const StoppedPartway(why: 'disk full', done: null),
    ];
    for (final outcome in outcomes) {
      final json = JsonValue.decode(jsonEncode(aWrite.outcomeToJson(outcome)));
      expect(
        jsonEncode(aWrite.outcomeToJson(aWrite.outcomeFromJson(json))),
        jsonEncode(aWrite.outcomeToJson(outcome)),
      );
    }
    expect(
      () => aWrite.outcomeFromJson(JsonValue.decode('{"kind":"maybe"}')),
      throwsFormatException,
    );
  });

  test('a bad output is refused by the field it was read from, named once', () {
    String refusal(Action<Object> action, String json) {
      try {
        action.outcomeFromJson(JsonValue.decode(json));
      } on FormatException catch (e) {
        return e.message;
      }
      return 'read';
    }

    expect(
      [
        refusal(aWrite, '{"kind":"ran","output":7}'),
        refusal(aWrite, '{"kind":"stoppedPartway","why":"disk full","done":7}'),
        refusal(aWrite, '{"kind":"ran","output":{"replaced":7}}'),
        refusal(
          aWrite,
          '{"kind":"stoppedPartway","why":"disk full","done":{"replaced":7}}',
        ),
        refusal(
          RunAction(git, const Args([])),
          '{"kind":"ran","output":{"kind":"exited","exitCode":"x",'
          '"stdout":"","stderr":""}}',
        ),
      ],
      [
        'output: not a write result',
        'done: not a write result',
        'output.replaced: not true or false',
        'done.replaced: not true or false',
        'output.exitCode: not an integer',
      ],
    );
  });

  test('a post a driver sent reads back as posted to its address', () {
    final to = PostsThroughDriverToAddress(
      AddressInExternalSystem.parse('whatsapp:61400000000@s.whatsapp.net')!,
    );
    final posted = PostedThroughDriverToAddress.answering(
      to,
      SourceMessageId.parse('3EB0C767D26A1D9B')!,
    );
    final post = PostAction(PostContent(text: PostText.parse('done')!));
    final json = JsonValue.decode(
      jsonEncode(post.outcomeToJson(Ran([posted]))),
    );
    final back = switch (post.outcomeFromJson(json)) {
      Ran(:final output) => output,
      NothingRan() || StoppedPartway() => null,
    };
    expect(back, [posted]);
  });

  test('a post that does not read is refused by its field, never '
      'by a key the sender chose', () {
    final posted = PostedThroughDriverToAddress.answering(
      PostsThroughDriverToAddress(
        AddressInExternalSystem.parse('whatsapp:61400000000@s.whatsapp.net')!,
      ),
      SourceMessageId.parse('3EB0C767D26A1D9B')!,
    );
    final post = PostAction(PostContent(text: PostText.parse('done')!));
    final written = jsonEncode(post.outcomeToJson(Ran([posted])));
    String refusal(String json) {
      try {
        post.outcomeFromJson(JsonValue.decode(json));
      } on FormatException catch (e) {
        return e.message;
      }
      return 'read';
    }

    final unknownSource = refusal(
      written.replaceFirst('whatsapp:', 'test-chat:'),
    );
    expect(unknownSource, startsWith('output[0]'));
    expect(unknownSource, isNot(contains('test-chat')));

    final extraKey = refusal(
      written.replaceFirst('{', '{"sendersOwnKey":1,', written.indexOf('[')),
    );
    expect(extraKey, startsWith('output[0]'));
    expect(extraKey, isNot(contains('sendersOwnKey')));
  });

  test('what is not a proposal is rejected', () {
    final proposal = {
      'place': [1, 0, 0],
      'input': 'a.dart',
    };
    expect(
      [
        for (final request in <Object?>[
          null,
          'read a.dart',
          {...proposal, 'program': 'read'},
          {...proposal, 'action': 'delete'},
          {...proposal, 'action': 'run'},
          {...proposal, 'action': 'start', 'executable': 'dart'},
          {...proposal, 'action': 'read', 'place': 'first'},
          {
            ...proposal,
            'action': 'read',
            'place': [1, 0],
          },
        ])
          _rejected(request is String ? request : jsonEncode(request)),
      ],
      [
        'not a proposal',
        'not a proposal',
        'not a proposal',
        'not an action',
        'not an action',
        'not an action',
        'not a place',
        'not a place',
      ],
    );
  });

  test('a fetch proposal is written to these bytes, and they read back', () {
    const written =
        '{"place":[0,"post",1],"action":"fetch","input":{"origin":'
        '"https://smba.trafficmanager.net","path":"/v3/conversations/c/'
        'activities","signIn":"hart-bot","keep":"text"}}';
    expect(
      FetchAction(
        WebFetch(
          teams,
          path: conversation,
          keep: BodyToKeep.text,
          signIn: hart,
        ),
      ).proposal(at: ProposedForThePost.at(0, 1)),
      written,
    );
    expect(
      ActionProposedByAgentLoop.read(written),
      isA<ActionProposedByAgentLoop>().having(
        (p) => p.action.reach,
        'reach',
        isA<FetchesFromWeb>(),
      ),
    );
  });

  test('a fetch carrying a body or headers is rejected, not stripped', () {
    final fetch = {
      'origin': '$teams',
      'path': '/x',
      'signIn': 'hart-bot',
      'keep': 'text',
    };
    expect(
      [
        for (final extra in [
          {'body': 'case words'},
          {'headers': <String, String>{}},
          {'keep': 'everything'},
          {'path': '//evil.example/x'},
          {'path': '/a/../b'},
        ])
          _rejected(
            jsonEncode({
              'place': [1, 0, 0],
              'action': 'fetch',
              'input': {...fetch, ...extra},
            }),
          ),
      ],
      [
        startsWith('input: carries a key not expected here'),
        startsWith('input: carries a key not expected here'),
        startsWith('input.keep'),
        startsWith('input.path'),
        startsWith('input.path'),
      ],
    );
  });

  test('a bad origin or path is refused by its field, never quoting it', () {
    final fetch = {
      'origin': '$teams',
      'path': '/x',
      'signIn': 'hart-bot',
      'keep': 'text',
    };
    final refusals = [
      for (final bad in [
        {'origin': 'ftp://marker-SENTINEL.example'},
        {'origin': 7},
        {'path': 'marker-SENTINEL-no-slash'},
      ])
        _rejected(
          jsonEncode({
            'place': [1, 0, 0],
            'action': 'fetch',
            'input': {...fetch, ...bad},
          }),
        ),
    ];
    expect(refusals, [
      'input.origin: not an origin',
      'input.origin: not an origin',
      'input.path: not a web path',
    ]);
    expect(refusals, everyElement(isNot(contains('SENTINEL'))));
  });

  test('a GET, any headers, a granted redirect rule, or no requests at all '
      'is rejected, naming the part', () {
    String propose(Object? input) => jsonEncode({
      'place': [1, 0, 0],
      'action': 'make-web-requests',
      'input': input,
    });
    final post = switch (encodeProposedRequest(teamsPost('hi'))) {
      final Map<String, Object?> json => json,
      _ => throw StateError('a request is written as an object'),
    };
    expect(
      [
        for (final input in <Object?>[
          [
            encodeProposedRequest(
              ProposedRequest.get(teams, path: conversation, signIn: hart),
            ),
          ],
          [
            {
              ...post,
              'headers': {'authorization': 'Bearer x'},
            },
          ],
          <Object?>[],
          post,
          // A tool can't say what redirects it was granted, even none.
          [
            {
              ...post,
              'redirects': {'rule': 'none'},
            },
          ],
          // Nor the old prefix grant.
          [
            {...post, 'grantedPathPrefix': '/'},
          ],
        ])
          _rejected(propose(input)),
      ],
      [
        startsWith('input[0].method'),
        'input[0]: not limited to the fields its decoder reads (1 more)',
        startsWith('input: no requests'),
        startsWith('input: not a list'),
        'input[0]: not limited to the fields its decoder reads (1 more)',
        'input[0]: not limited to the fields its decoder reads (1 more)',
      ],
    );
    expect(
      ActionProposedByAgentLoop.read(propose([post])),
      isA<ActionProposedByAgentLoop>(),
      reason: 'a POST with a body and its content type is read',
    );
  });

  test('a proposal to make web requests read back says exactly what it would '
      'send', () {
    final proposal = ActionProposedByAgentLoop.read(
      MakeWebRequestsAction(ChangingRequests.of([teamsPost('open')])!)
          .proposal(at: ProposedForThePost.at(0, 1)),
    );
    expect(
      proposal,
      isA<ActionProposedByAgentLoop>().having(
        (p) => p.action.reach,
        'reach',
        isA<MakesWebRequests>().having(
          (r) => r.requests.single.body?.text,
          'body',
          teamsMessageOf('open'),
        ),
      ),
    );
  });

  test('a model call is proposed as `model` naming only its request, and '
      'read back strictly', () {
    final request = fixtureEntryId('the request');
    final input = {'request': request.hex};
    String wire(Object? input) => jsonEncode({
      'action': 'model',
      'place': [1, 'model-call'],
      'input': input,
    });
    expect(switch (ActionProposedByAgentLoop.read(wire(input))) {
      ActionProposedByAgentLoop(action: AskTheModelAction()) => 'a model call',
      _ => 'not one',
    }, 'a model call');
    for (final bad in <Object?>[
      {...input, 'request': 'nope'},
      {...input, 'body': 'words of its own'},
      // What the loop proposed before the settings were the airlock's.
      {...input, 'signIn': 'nick-claude-team', 'model': 'claude-opus-5-5'},
      {...input, 'effort': 'high'},
      <String, Object?>{},
    ]) {
      expect(
        ActionProposedByAgentLoop.read(wire(bad)),
        isA<Rejected>(),
        reason: '$bad',
      );
    }
  });

  test('a place is the model call, an action of an intent, or an action of '
      'the post, read back strictly', () {
    final places = [
      ProposedForTheModelCall.at(2),
      ProposedForAnIntent.at(2, 1, 5),
      ProposedForThePost.at(2, 1),
    ];
    expect(
      [for (final p in places) p.toJson()],
      [
        [2, 'model-call'],
        [2, 1, 5],
        [2, 'post', 1],
      ],
    );
    for (final place in places) {
      expect(
        PlaceInTrajectory.parse(jsonDecode(jsonEncode(place.toJson()))),
        place,
      );
    }
    for (final json in [
      null,
      1,
      'first',
      [1],
      [1, 2],
      [1, 2, 3, 4],
      [1.0, 2, 3],
      [-1, 0, 0],
      [0, -1, 0],
      [0, 0, -1],
      [-1, 'model-call'],
      [0, 'post'],
      [0, 'post', -1],
      [0, 'model-call', 0],
      [0, 'open-card'],
      [0, 'modelCall'],
      ['1', '2', '3'],
    ]) {
      expect(PlaceInTrajectory.parse(json), isNull, reason: '$json');
    }
    expect(() => ProposedForAnIntent.at(0, -1, 0), throwsArgumentError);
    expect(() => ProposedForTheModelCall.at(-1), throwsArgumentError);
    expect(() => ProposedForThePost.at(0, -1), throwsArgumentError);
    expect(
      ProposedForAnIntent.at(1, 0, 0),
      isNot(ProposedForAnIntent.at(1, 1, 0)),
    );
    expect(ProposedForThePost.at(1, 0), isNot(ProposedForThePost.at(1, 1)));
    expect(ProposedForTheModelCall.at(1), isNot(ProposedForTheModelCall.at(2)));
  });

  test('within a step the model call comes first, then each intent, then the '
      "post's actions", () {
    final inOrder = <PlaceInTrajectory>[
      ProposedForTheModelCall.at(1),
      ProposedForAnIntent.at(1, 0, 0),
      ProposedForAnIntent.at(1, 0, 9),
      ProposedForAnIntent.at(1, 1, 0),
      ProposedForThePost.at(1, 0),
      ProposedForThePost.at(1, 1),
      ProposedForTheModelCall.at(2),
    ];
    expect(inOrder.reversed.toList()..sort(), inOrder);
  });

  test('the logbook kinds name what they hold', () {
    expect(ActionProposedByAgentLoop.kind, 'action-proposed-by-agent-loop');
  });

  group('Action.read', () {
    final place = ProposedForThePost.at(2, 0);

    test('reads an action as the flight director reads a proposal', () {
      final read = Action.read('read', 'reports/q3.txt');
      expect(
        read,
        isA<ReadAction>().having((a) => a.reach, 'reach', isA<Reads>()),
      );
      final body = switch (read) {
        final Action<Object> action => action.proposal(at: place),
        NotAnAction(:final why) => fail(why),
      };
      expect(switch (ActionProposedByAgentLoop.read(body)) {
        ActionProposedByAgentLoop(:final place, action: ReadAction()) => place,
        _ => null,
      }, place);
    });

    test('reads `run` by its executable', () {
      expect(
        Action.read('run', {
          'args': ['--version'],
        }, executable: 'dart'),
        isA<RunAction>().having(
          (a) => a.program,
          'program',
          ProgramName.parse('dart'),
        ),
      );
      expect(
        Action.read('run', {
          'args': ['--version'],
        }),
        isA<NotAnAction>(),
        reason: 'run without an executable',
      );
      expect(
        Action.read('run', ['--version'], executable: 'dart'),
        isA<NotAnAction>(),
      );
      expect(
        Action.read('read', 'a.dart', executable: 'dart'),
        isA<NotAnAction>(),
        reason: 'only run names an executable',
      );
      expect(
        Action.read('start', {
          'args': ['--version'],
        }, executable: 'dart'),
        isA<NotAnAction>(),
        reason: '`start` is not an action',
      );
    });

    test('writes a run with its executable beside the case', () {
      final written = JsonValue.decode(
        RunAction(
          ProgramName.parse('dart')!,
          const Args(['--version']),
        ).proposal(at: ProposedForAnIntent.at(1, 0, 2)),
      ).asObject();
      expect(written.string('action'), 'run');
      expect(written.string('executable'), 'dart');
    });

    test('says why what it was given is not one, as the flight director '
        'would', () {
      String? why(String actionCase, Object? input) =>
          switch (Action.read(actionCase, input)) {
            NotAnAction(:final why) => why,
            Action() => null,
          };
      final unknown = why('delete', 'x');
      expect(unknown, 'not an action');
      expect(why('marker-SENTINEL', 'x'), 'not an action');
      final badInput = why('fetch', {'origin': 'https://example.com'});
      expect(badInput, isNotNull);
      for (final (actionCase, input, reason) in [
        ('delete', 'x', unknown),
        ('fetch', {'origin': 'https://example.com'}, badInput),
      ]) {
        expect(
          _rejected(
            jsonEncode({
              'action': actionCase,
              'place': place.toJson(),
              'input': input,
            }),
          ),
          reason,
        );
      }
    });
  });

  test('a reach goes to the wire and back as the action that makes it', () {
    for (final a in _each) {
      final json = JsonValue.decode(jsonEncode(reachToJson(a.reach)))
          .asObject();
      expect(reachFromJson(json, 'reach').runtimeType, a.reach.runtimeType);
    }
    expect(
      () => reachFromJson(
        JsonValue.decode('{"action":"delete","input":"x"}').asObject(),
        'reach',
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          'reach.action: not an action',
        ),
      ),
    );
  });
}

/// Why [body] is not a proposal; fails the test when it is one.
String _rejected(String body) => switch (ActionProposedByAgentLoop.read(body)) {
  Rejected(:final why) => why,
  ActionProposedByAgentLoop() => fail('read as a proposal: $body'),
};
