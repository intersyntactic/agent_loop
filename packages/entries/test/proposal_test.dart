import 'dart:convert';

import 'package:is_action_vocabulary/is_action_vocabulary.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_node_vocabulary/testing.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:is_account_vocabulary/is_account_vocabulary.dart';
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart';
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:test/test.dart';

final hart = Account.parse('hart-bot')!;
final teams = Origin.parse('https://smba.trafficmanager.net')!;
final conversation = WebPath.parse('/v3/conversations/c/activities')!;

/// A POST of the Teams message [text] to [conversation] as [hart], as a tool
/// builds one.
ProposedRequest teamsPost(String text) => ProposedRequest.change(
  teams,
  method: ChangingMethod.post,
  path: conversation,
  account: hart,
  body: TextRequestBody.of(
    jsonEncode({'type': 'message', 'text': text}),
    ContentType.json,
  )!,
);

/// One action of every case.
final _each = <Action<Object>>[
  ReadAction(RelativePath('a.dart')),
  ReadBytesAction(RelativePath('a.docx')),
  WriteAction(FileText(RelativePath('a'), 'x')),
  RunAction(ProgramName.parse('git')!, Args.parse(['status'])!),
  MakeWebRequestsAction(ChangingRequests.of([teamsPost('hi')])!),
  FetchAction(WebFetch(teams, keep: BodyToKeep.text, account: hart)),
  AskTheModelAction(
    ModelRequestEntryId(request: fixtureEntryId('the request')),
  ),
  PostAction(PostContent(text: PostText.parse('done')!)),
  PostApprovalCardAction(
    deniedProposal: fixtureEntryId('the denied proposal'),
    why: PostText.parse('the customer asked for it')!,
  ),
  ChangeClosedApprovalCardAction(cardProposal: fixtureEntryId('the card')),
];

void main() {
  test(
    'a proposal of every case reads back as the same action at its place',
    () {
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
      }
    },
  );

  test('a fetch proposal is written to these bytes, keys sorted', () {
    expect(
      FetchAction(
        WebFetch(
          teams,
          path: conversation,
          keep: BodyToKeep.text,
          account: hart,
        ),
      ).proposal(at: ProposedForThePost.at(0, 1)),
      '{"action":"fetch","input":{"account":"hart-bot","keep":"text",'
      '"origin":"https://smba.trafficmanager.net","path":"/v3/'
      'conversations/c/activities"},"place":[0,"post",1]}',
    );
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
          {...proposal, 'action': 'read', 'sendersOwnKey': 1},
          {...proposal, 'action': 'delete'},
          {...proposal, 'action': 'run'},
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
        'not a proposal',
        isNot(isEmpty),
        isNot(isEmpty),
        'not a place',
        'not a place',
      ],
    );
  });

  test('a model call reads as a model call, by its type', () {
    final written = AskTheModelAction(
      ModelRequestEntryId(request: fixtureEntryId('the request')),
    ).proposal(at: ProposedForTheModelCall.at(1));
    expect(switch (ActionProposedByAgentLoop.read(written)) {
      ActionProposedByAgentLoop(action: AskTheModelAction()) => 'a model call',
      _ => 'not one',
    }, 'a model call');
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

  test("an action's approval card and its later proposals have places named "
      'from its first, read back strictly', () {
    final call = ProposedForAnIntent.at(2, 1, 5);
    final post = ProposedForThePost.at(2, 1);
    final places = [
      ProposedForAnApprovalCard.of(call),
      ProposedForAnApprovalCard.of(post),
      ProposedAgainAfterVerdict.at(call, 0),
      ProposedAgainAfterVerdict.at(post, 3),
    ];
    expect(
      [for (final p in places) p.toJson()],
      [
        [2, 1, 5, 'approval-card'],
        [2, 'post', 1, 'approval-card'],
        [2, 1, 5, 'again', 0],
        [2, 'post', 1, 'again', 3],
      ],
    );
    for (final place in places) {
      expect(
        PlaceInTrajectory.parse(jsonDecode(jsonEncode(place.toJson()))),
        place,
      );
    }
    expect({...places, call, post}, hasLength(6));
    for (final json in [
      [2, 'model-call', 'approval-card'],
      [2, 'model-call', 'again', 0],
      [2, 1, 5, 'approval-card', 0],
      [2, 1, 5, 'approval-card', 'approval-card'],
      [2, 1, 5, 'again'],
      [2, 1, 5, 'again', -1],
      [2, 1, 5, 'again', '0'],
      [2, 1, 5, 'again', 0, 'again', 0],
      [2, -1, 5, 'approval-card'],
      [2, 'post', -1, 'again', 0],
    ]) {
      expect(PlaceInTrajectory.parse(json), isNull, reason: '$json');
    }
    expect(() => ProposedAgainAfterVerdict.at(call, -1), throwsArgumentError);
  });

  test('within a step the model call comes first, then each intent, then the '
      "post's actions", () {
    final inOrder = <PlaceInTrajectory>[
      ProposedForTheModelCall.at(1),
      ProposedForAnIntent.at(1, 0, 0),
      ProposedForAnApprovalCard.of(ProposedForAnIntent.at(1, 0, 0)),
      ProposedAgainAfterVerdict.at(ProposedForAnIntent.at(1, 0, 0), 0),
      ProposedAgainAfterVerdict.at(ProposedForAnIntent.at(1, 0, 0), 1),
      ProposedForAnIntent.at(1, 0, 9),
      ProposedForAnIntent.at(1, 1, 0),
      ProposedForThePost.at(1, 0),
      ProposedForThePost.at(1, 1),
      ProposedForTheModelCall.at(2),
    ];
    expect(inOrder.reversed.toList()..sort(), inOrder);
  });

  test('the logbook kinds name what they hold', () {
    expect(
      ActionProposedByAgentLoop.kind.name,
      'action-proposed-by-agent-loop',
    );
  });
}

/// Why [body] is not a proposal; fails the test when it is one.
String _rejected(String body) => switch (ActionProposedByAgentLoop.read(body)) {
  Rejected(:final why) => why,
  ActionProposedByAgentLoop() => fail('read as a proposal: $body'),
};
