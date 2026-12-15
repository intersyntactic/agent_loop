import 'dart:convert';

import 'package:checked_json/checked_json.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart'
    show
        ChangingRequests,
        FetchesFromWeb,
        MakesWebRequests,
        ModelRequestEntryId,
        Reach,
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

/// One input for every program.
final _each =
    <
      ({String Function(PlaceInTrajectory at) proposal, Reach Function() reach})
    >[
      _one(Program.read, RelativePath('a.dart')),
      _one(Program.readBytes, RelativePath('a.docx')),
      _one(Program.write, FileText(RelativePath('a'), 'x')),
      _one(Executable.parse('git')!, const Args(['status'])),
      _one(Program.makeWebRequests, ChangingRequests.of([teamsPost('hi')])!),
      _one(Program.fetch, WebFetch(teams, keep: BodyToKeep.text, signIn: hart)),
      _one(
        Program.askTheModel,
        ModelRequestEntryId(request: fixtureEntryId('the request')),
      ),
      _one(
        Program.replyToOwnConversation,
        ReplyContent(text: ReplyText.parse('done')!),
      ),
    ];

/// [program] on [input], kept typed together: the pair a tool would build.
({String Function(PlaceInTrajectory at) proposal, Reach Function() reach})
_one<I, O extends Object>(Program<I, O> program, I input) => (
  proposal: (at) => program.proposal(input, at: at),
  reach: () => program.reachOf(input),
);

void main() {
  test(
    'a proposal reads back as the same program on the same input, typed',
    () {
      final at = ProposedForAnIntent.at(1, 0, 2);
      for (final p in _each) {
        final written = p.proposal(at);
        final proposal = switch (ActionProposedByAgentLoop.read(written)) {
          final ActionProposedByAgentLoop proposal => proposal,
          Rejected(:final why) => fail('$written rejected: $why'),
        };
        expect(proposal.place, at);
        expect(
          proposal.open(
            <I, O extends Object>(program, input) =>
                program.proposal(input, at: at),
          ),
          written,
        );
        expect(proposal.reach.runtimeType, p.reach().runtimeType);
      }
    },
  );

  test('an outcome reads back with the program that was proposed', () {
    final outcomes = <Outcome<Wrote>>[
      const Ran(Wrote(replaced: true)),
      const NothingRan('denied'),
      const StoppedPartway(why: 'disk full', done: null),
    ];
    for (final outcome in outcomes) {
      final json = JsonValue.decode(
        jsonEncode(Program.write.outcomeToJson(outcome)),
      );
      expect(
        jsonEncode(
          Program.write.outcomeToJson(Program.write.outcomeFromJson(json)),
        ),
        jsonEncode(Program.write.outcomeToJson(outcome)),
      );
    }
    expect(
      () => Program.write.outcomeFromJson(JsonValue.decode('{"kind":"maybe"}')),
      throwsFormatException,
    );
  });

  test('a bad output is refused by the field it was read from, named once', () {
    String refusal(Program<Object?, Object> program, String json) {
      try {
        program.outcomeFromJson(JsonValue.decode(json));
      } on FormatException catch (e) {
        return e.message;
      }
      return 'read';
    }

    final git = Executable.parse('git')!;
    expect(
      [
        refusal(Program.write, '{"kind":"ran","output":7}'),
        refusal(
          Program.write,
          '{"kind":"stoppedPartway","why":"disk full","done":7}',
        ),
        refusal(Program.write, '{"kind":"ran","output":{"replaced":7}}'),
        refusal(
          Program.write,
          '{"kind":"stoppedPartway","why":"disk full","done":{"replaced":7}}',
        ),
        refusal(
          git,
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

  test('a reply a driver sent reads back as posted to its address', () {
    final to = RepliesThroughDriverToAddress(
      AddressInExternalSystem.parse('whatsapp:61400000000@s.whatsapp.net')!,
    );
    final posted = PostedThroughDriverToAddress.answering(
      to,
      SourceMessageId.parse('3EB0C767D26A1D9B')!,
    );
    final program = Program.replyToOwnConversation;
    final json = JsonValue.decode(
      jsonEncode(program.outcomeToJson(Ran([posted]))),
    );
    final back = switch (program.outcomeFromJson(json)) {
      Ran(:final output) => output,
      NothingRan() || StoppedPartway() => null,
    };
    expect(back, [posted]);
  });

  test('a posted reply that does not read is refused by its field, never '
      'by a key the sender chose', () {
    final posted = PostedThroughDriverToAddress.answering(
      RepliesThroughDriverToAddress(
        AddressInExternalSystem.parse('whatsapp:61400000000@s.whatsapp.net')!,
      ),
      SourceMessageId.parse('3EB0C767D26A1D9B')!,
    );
    final program = Program.replyToOwnConversation;
    final written = jsonEncode(program.outcomeToJson(Ran([posted])));
    String refusal(String json) {
      try {
        program.outcomeFromJson(JsonValue.decode(json));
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
          {...proposal, 'program': 'delete'},
          {...proposal, 'program': 'run'},
          {...proposal, 'program': 'start', 'executable': 'dart'},
          {...proposal, 'program': 'read', 'place': 'first'},
          {
            ...proposal,
            'program': 'read',
            'place': [1, 0],
          },
        ])
          _rejected(request is String ? request : jsonEncode(request)),
      ],
      [
        'not a proposal',
        'not a proposal',
        'not a program',
        'not a program',
        'not a program',
        'not a place',
        'not a place',
      ],
    );
  });

  test('a fetch proposal is written to these bytes, and they read back', () {
    const written =
        '{"place":[0,"reply",1],"program":"fetch","input":{"origin":'
        '"https://smba.trafficmanager.net","path":"/v3/conversations/c/'
        'activities","signIn":"hart-bot","keep":"text"}}';
    expect(
      Program.fetch.proposal(
        WebFetch(
          teams,
          path: conversation,
          keep: BodyToKeep.text,
          signIn: hart,
        ),
        at: ProposedForTheReply.at(0, 1),
      ),
      written,
    );
    expect(
      ActionProposedByAgentLoop.read(written),
      isA<ActionProposedByAgentLoop>().having(
        (p) => p.reach,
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
              'program': 'fetch',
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
            'program': 'fetch',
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
      'program': 'make-web-requests',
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
      Program.makeWebRequests.proposal(
        ChangingRequests.of([teamsPost('open')])!,
        at: ProposedForTheReply.at(0, 1),
      ),
    );
    expect(
      proposal,
      isA<ActionProposedByAgentLoop>().having(
        (p) => p.reach,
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
      'program': 'model',
      'place': [1, 'model-call'],
      'input': input,
    });
    expect(switch (ActionProposedByAgentLoop.read(wire(input))) {
      ActionProposedByAgentLoop(program: AskTheModel()) => 'a model call',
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
      'the reply, read back strictly', () {
    final places = [
      ProposedForTheModelCall.at(2),
      ProposedForAnIntent.at(2, 1, 5),
      ProposedForTheReply.at(2, 1),
    ];
    expect(
      [for (final p in places) p.toJson()],
      [
        [2, 'model-call'],
        [2, 1, 5],
        [2, 'reply', 1],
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
      [0, 'reply'],
      [0, 'reply', -1],
      [0, 'model-call', 0],
      [0, 'open-card'],
      [0, 'modelCall'],
      ['1', '2', '3'],
    ]) {
      expect(PlaceInTrajectory.parse(json), isNull, reason: '$json');
    }
    expect(() => ProposedForAnIntent.at(0, -1, 0), throwsArgumentError);
    expect(() => ProposedForTheModelCall.at(-1), throwsArgumentError);
    expect(() => ProposedForTheReply.at(0, -1), throwsArgumentError);
    expect(
      ProposedForAnIntent.at(1, 0, 0),
      isNot(ProposedForAnIntent.at(1, 1, 0)),
    );
    expect(ProposedForTheReply.at(1, 0), isNot(ProposedForTheReply.at(1, 1)));
    expect(ProposedForTheModelCall.at(1), isNot(ProposedForTheModelCall.at(2)));
  });

  test('within a step the model call comes first, then each intent, then the '
      "reply's actions", () {
    final inOrder = <PlaceInTrajectory>[
      ProposedForTheModelCall.at(1),
      ProposedForAnIntent.at(1, 0, 0),
      ProposedForAnIntent.at(1, 0, 9),
      ProposedForAnIntent.at(1, 1, 0),
      ProposedForTheReply.at(1, 0),
      ProposedForTheReply.at(1, 1),
      ProposedForTheModelCall.at(2),
    ];
    expect(inOrder.reversed.toList()..sort(), inOrder);
  });

  test('the logbook kinds name what they hold', () {
    expect(ActionProposedByAgentLoop.kind, 'action-proposed-by-agent-loop');
  });

  test('withInput writes the same proposal and reach as the program does', () {
    final fetch = WebFetch(teams, keep: BodyToKeep.text, signIn: hart);
    final work = Program.fetch.withInput(fetch);
    final at = ProposedForTheReply.at(2, 0);

    expect(work.program, Program.fetch);
    expect(work.proposal(at: at), Program.fetch.proposal(fetch, at: at));
    expect(work.reach, isA<FetchesFromWeb>());
  });

  group('ProgramWithInput.read', () {
    final place = ProposedForTheReply.at(2, 0);

    test('reads a program and its input as the airlock reads a proposal', () {
      final read = ProgramWithInput.read('read', 'reports/q3.txt');
      expect(
        read,
        isA<ProgramWithInput<Object?, Object>>()
            .having((w) => w.program, 'program', Program.read)
            .having((w) => w.reach, 'reach', isA<Reads>()),
      );
      final body = switch (read) {
        final ProgramWithInput<Object?, Object> work => work.proposal(
          at: place,
        ),
        NotAProgramWithInput(:final why) => fail(why),
      };
      expect(switch (ActionProposedByAgentLoop.read(body)) {
        ActionProposedByAgentLoop(:final place, program: ReadFile()) => place,
        _ => null,
      }, place);
    });

    test('reads `run` by its executable', () {
      expect(
        ProgramWithInput.read('run', {
          'args': ['--version'],
        }, executable: 'dart'),
        isA<ProgramWithInput<Object?, Object>>().having(
          (w) => w.program,
          'program',
          Executable.parse('dart'),
        ),
      );
      expect(
        ProgramWithInput.read('run', {
          'args': ['--version'],
        }),
        isA<NotAProgramWithInput>(),
        reason: 'run without an executable',
      );
      expect(
        ProgramWithInput.read('run', ['--version'], executable: 'dart'),
        isA<NotAProgramWithInput>(),
      );
      expect(
        ProgramWithInput.read('start', {
          'args': ['--version'],
        }, executable: 'dart'),
        isA<NotAProgramWithInput>(),
        reason: '`start` is no longer a program',
      );
    });

    test('writes a program it runs under `run`', () {
      final written = JsonValue.decode(
        Executable.parse('dart')!.proposal(
          const Args(['--version']),
          at: ProposedForAnIntent.at(1, 0, 2),
        ),
      ).asObject();
      expect(written.string('program'), 'run');
      expect(written.string('executable'), 'dart');
    });

    test('says why what it was given is not one, as the airlock would', () {
      String? why(String program, Object? input) =>
          switch (ProgramWithInput.read(program, input)) {
            NotAProgramWithInput(:final why) => why,
            ProgramWithInput() => null,
          };
      final unknown = why('delete', 'x');
      expect(unknown, 'not a program');
      expect(why('marker-SENTINEL', 'x'), 'not a program');
      final badInput = why('fetch', {'origin': 'https://example.com'});
      expect(badInput, isNotNull);
      for (final (program, input, reason) in [
        ('delete', 'x', unknown),
        ('fetch', {'origin': 'https://example.com'}, badInput),
      ]) {
        expect(
          _rejected(
            jsonEncode({
              'program': program,
              'place': place.toJson(),
              'input': input,
            }),
          ),
          reason,
        );
      }
    });
  });

  test('names are checked once, at the boundary', () {
    expect(
      ['', ' ', 'git status', 'git\tlog'].map(Executable.parse),
      everyElement(isNull),
    );
    expect(Executable.parse('git'), Executable.parse('git'));
    expect(Executable.parse('git'), isNot(Executable.parse('dart')));
  });
}

/// Why [body] is not a proposal; fails the test when it is one.
String _rejected(String body) => switch (ActionProposedByAgentLoop.read(body)) {
  Rejected(:final why) => why,
  ActionProposedByAgentLoop() => fail('read as a proposal: $body'),
};
