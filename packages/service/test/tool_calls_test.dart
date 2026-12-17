// Proves what the model is offered and what it hears back: a tool is shown
// by name, description and schema only; a call names an offered tool or is
// answered that it can't run; and a fetch's outcome maps to a result where
// ToolRefused comes only from NothingRan.
import 'dart:typed_data' show Uint8List;

import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:checked_json/checked_json.dart'
    show JsonObject, JsonValue, VouchedJsonValue;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show NothingRan, Outcome, Ran, StoppedPartway;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show
        WebFetch,
        BodyNotJson,
        BodyToKeep,
        BytesBody,
        HopRefused,
        NoHop,
        RedirectNotFollowed,
        RedirectNotFollowedResponse,
        SuccessfulResponse,
        TextBody,
        UnsuccessfulResponse,
        WebResponse,
        WhyHopRefused,
        WhyNoHop;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show CalledToolName, ToolCall, ToolCallId, ToolInput;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show Origin, WebPath;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show ToolFailed, ToolName, ToolRan, ToolRefused, ToolResult;
import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show Expression, Input, OneActionTool;
import 'package:is_tool_expression_vocabulary/is_tool_expression_vocabulary.dart'
    show parseDecoded;
import 'package:test/test.dart';

import 'given_tool.dart';
import 'response_statuses.dart';

final _listDocuments = ToolName.of('list_documents');

OneActionTool _tool(
  String name, {
  Input<Object?>? input,
  Expression? proposes,
}) => givenTool(name, input: input, proposes: proposes);

/// An input of one required string field, `folder`.
final _folderInput = Input.parse(
  VouchedJsonValue.notWrittenBySender(
    JsonObject.of({
      'type': 'object',
      'properties': {
        'folder': {'type': 'string'},
      },
      'required': ['folder'],
      'additionalProperties': false,
    }),
  ),
)!;

ToolCall _call(String name, {String input = '{}'}) => ToolCall(
  id: ToolCallId.parse('toolu_1')!,
  name: CalledToolName.fromSent(name),
  input: ToolInput.parse(input)!,
);

void main() {
  group('offeredTools', () {
    test('shows a tool by its name, description and input schema', () {
      final [offered] = offeredTools([
        _tool('list_documents'),
      ], mayEndTurnWithoutPosting: false);

      expect(offered.name.value, 'list_documents');
      expect(offered.description, 'Lists the channel folder.');
      expect(
        offered.inputSchema.asUncheckedMap(),
        Input.none.schema.asUncheckedMap(),
      );
    });
  });

  group('toolCalled', () {
    final tools = {_listDocuments: _tool('list_documents')};

    test('a call naming a given tool runs it', () {
      expect(
        toolCalled(_call('list_documents'), tools),
        isA<CallRuns>().having((c) => c.tool, 'tool', same(tools.values.first)),
      );
    });

    test('a name never offered, well formed or not, fails: nothing ran, but '
        'nothing was refused', () {
      for (final name in ['read_documents', 'functions.list_documents']) {
        expect(
          toolCalled(_call(name), tools),
          isA<CallCannotRun>().having(
            (c) => c.result.text,
            'text',
            contains(name),
          ),
        );
      }
    });

    test("input the tool can't read fails, naming the tool", () {
      final strict = {
        _listDocuments: _tool(
          'list_documents',
          input: Input.parse(
            VouchedJsonValue.notWrittenBySender(
              JsonObject.of({
                'type': 'object',
                'properties': {
                  'folder': {'type': 'string'},
                },
                'required': ['folder'],
                'additionalProperties': false,
              }),
            ),
          )!,
        ),
      };

      expect(
        toolCalled(_call('list_documents'), strict),
        isA<CallCannotRun>().having(
          (c) => c.result.text,
          'text',
          startsWith("list_documents's input"),
        ),
      );
    });

    test(
      "TEL works the call's fields into the fetch the flight director reads",
      () {
        final byFolder = {
          _listDocuments: _tool(
            'list_documents',
            input: _folderInput,
            proposes: parseDecoded(
              JsonValue.parse({
                'recordOf': {
                  'entries': {
                    ...listChannelFolder,
                    'path': {
                      'parameterReference': {'parameter': 'folder'},
                    },
                  },
                },
              }),
            ),
          ),
        };

        expect(
          toolCalled(
            _call('list_documents', input: '{"folder":"/v1.0/me/drive"}'),
            byFolder,
          ),
          isA<CallRuns>().having(
            (c) => switch (c.fetch) {
              WebFetch(
                :final origin,
                :final path,
                :final account,
                :final keep,
              ) =>
                (origin, path, account, keep),
            },
            'fetch',
            (
              Origin.parse('https://graph.microsoft.com')!,
              WebPath.parse('/v1.0/me/drive')!,
              Account.parse('enspyr-test')!,
              BodyToKeep.text,
            ),
          ),
        );
      },
    );

    test('a proposal TEL refuses fails with its reason, naming the tool', () {
      final lowersANumber = {
        _listDocuments: _tool(
          'list_documents',
          input: Input.parse(
            VouchedJsonValue.notWrittenBySender(
              JsonObject.of({
                'type': 'object',
                'properties': {
                  'page': {'type': 'integer'},
                },
                'required': ['page'],
                'additionalProperties': false,
              }),
            ),
          )!,
          proposes: parseDecoded(
            JsonValue.parse({
              'recordOf': {
                'entries': {
                  ...listChannelFolder,
                  'path': {
                    'lower': {
                      'text': {
                        'parameterReference': {'parameter': 'page'},
                      },
                    },
                  },
                },
              },
            }),
          ),
        ),
      };

      expect(
        toolCalled(_call('list_documents', input: '{"page":2}'), lowersANumber),
        isA<CallCannotRun>().having(
          (c) => c.result.text,
          'text',
          "list_documents's proposal couldn't be worked out from the call: "
              'lower can only be used on text',
        ),
      );
    });

    test(
      "a proposal the flight director wouldn't read fails, naming the tool",
      () {
        final badPath = {
          _listDocuments: _tool(
            'list_documents',
            input: _folderInput,
            proposes: parseDecoded(
              JsonValue.parse({
                'recordOf': {
                  'entries': {
                    ...listChannelFolder,
                    'path': {
                      'parameterReference': {'parameter': 'folder'},
                    },
                  },
                },
              }),
            ),
          ),
        };

        expect(
          toolCalled(
            _call('list_documents', input: '{"folder":"not a path"}'),
            badPath,
          ),
          isA<CallCannotRun>().having(
            (c) => c.result.text,
            'text',
            startsWith(
              "list_documents's proposal isn't one the flight director reads",
            ),
          ),
        );
      },
    );
  });

  test('runnableTools keeps only tools that propose a fetch', () {
    final fetches = _tool('list_documents');
    final reads = givenTool('read_notes', action: 'read');
    expect(runnableTools({fetches.name: fetches, reads.name: reads}).keys, [
      fetches.name,
    ]);
  });

  // Of an action's inputs, only a web request body can still make
  // Action.toJson throw, so no tool of this loop may propose web requests.
  group('a tool that proposes web requests', () {
    final posts = givenTool('post_note', action: 'make-web-requests');

    test('is never offered or run', () {
      final fetches = _tool('list_documents');
      expect(runnableTools({fetches.name: fetches, posts.name: posts}).keys, [
        fetches.name,
      ]);
    });

    test('cannot run even when called by name', () {
      expect(
        toolCalled(_call('post_note'), {posts.name: posts}),
        isA<CallCannotRun>(),
      );
    });

    test('nor can any action but a fetch that reads as one', () {
      final reads = givenTool(
        'read_notes',
        action: 'read',
        proposes: parseDecoded(JsonValue.parse('notes.md')),
      );
      expect(
        toolCalled(_call('read_notes'), {reads.name: reads}),
        isA<CallCannotRun>().having(
          (c) => c.result.text,
          'text',
          "read_notes proposes read, which this loop doesn't run",
        ),
      );
    });
  });

  group('fetchResult', () {
    final outcomes = <String, (Outcome<WebResponse>?, Matcher)>{
      'nothing ran': (
        const NothingRan('the flight director denied it'),
        isA<ToolRefused>().having(
          (r) => r.why,
          'why',
          'the flight director denied it',
        ),
      ),
      'stopped partway': (
        const StoppedPartway<WebResponse>(why: 'the socket closed', done: null),
        isA<ToolFailed>().having(
          (r) => r.text,
          'text',
          contains("don't retry"),
        ),
      ),
      'a 2xx with text': (
        Ran(
          SuccessfulResponse(successful(200), body: const TextBody('3 files')),
        ),
        isA<ToolRan>().having((r) => r.text, 'text', '3 files'),
      ),
      'a non-2xx': (
        Ran(
          UnsuccessfulResponse(
            unsuccessful(403),
            refusedBecause: 'accessDenied',
          ),
        ),
        isA<ToolFailed>().having(
          (r) => r.text,
          'text',
          'the site answered 403: accessDenied',
        ),
      ),
      'a redirect to another site, not followed': (
        Ran(
          RedirectNotFollowedResponse(
            redirect(302),
            HopRefused(
              WhyHopRefused.otherOrigin,
              to: Origin.parse('https://login.microsoftonline.com')!,
            ),
          ),
        ),
        isA<ToolFailed>().having(
          (r) => r.text,
          'text',
          'the site answered 302, a redirect this tool does not follow; '
              "the request reached the site, so don't repeat it",
        ),
      ),
      'a 2xx with no text': (
        Ran(SuccessfulResponse(successful(200), body: BytesBody(Uint8List(2)))),
        isA<ToolFailed>(),
      ),
      'a 2xx whose body was not kept': (
        Ran(SuccessfulResponse(successful(200), body: const BodyNotJson())),
        isA<ToolFailed>(),
      ),
      'an outcome that does not read': (null, isA<ToolFailed>()),
    };

    for (final MapEntry(key: what, value: (outcome, heard))
        in outcomes.entries) {
      test('$what: ${heard.describe(StringDescription())}', () {
        expect(fetchResult(outcome), heard);
      });
    }

    test('ToolRefused comes only from NothingRan', () {
      for (final MapEntry(key: what, value: (outcome, _)) in outcomes.entries) {
        final ToolResult heard = fetchResult(outcome);
        expect(
          heard is ToolRefused,
          outcome is NothingRan,
          reason:
              '$what: the model must never hear "refused" when '
              'something ran',
        );
      }
    });

    test('a redirect not followed sounds the same whatever the driver\'s '
        'reason, and never names where it pointed', () {
      final internal = Origin.parse('https://internal-db.corp.example')!;
      final heard = {
        for (final RedirectNotFollowed why in [
          for (final why in WhyHopRefused.values) HopRefused(why, to: internal),
          for (final why in WhyNoHop.values) NoHop(why),
        ])
          switch (fetchResult(
            Ran(RedirectNotFollowedResponse(redirect(302), why)),
          )) {
            ToolFailed(:final text) => text,
            final other => fail('$why: heard $other, not a ToolFailed'),
          },
      };

      expect(heard, hasLength(1));
      expect(heard.single, isNot(contains('internal-db')));
    });
  });
}
