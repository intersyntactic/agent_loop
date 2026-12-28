// An action that needs a person's approval gets one card, and is proposed
// again only after someone judges that card, for as long as the flight
// director says approval is what it lacks.
import 'dart:typed_data';

import 'package:is_action_vocabulary/is_action_vocabulary.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        AddressInExternalSystem,
        ApprovedVerdict,
        HeldOffVerdict,
        PostContent,
        PostText,
        ServerAssignedMessageId,
        VerdictOnShownMessage;
import 'package:is_model_vocabulary/is_model_vocabulary.dart';
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show ActorId, EntryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show WhetherSaidByAPerson;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show Origin;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show BodyToKeep, WebFetch;
import 'package:test/test.dart';

import 'given_tool.dart';

ObjectId _id(String seed) => ObjectId.of(Uint8List.fromList(seed.codeUnits));

final _tool = givenTool('list_documents', description: 'Lists a folder.');
final _tools = {_tool.name: _tool};
final _fetch = FetchOfToolCall(
  WebFetch(Origin.parse('https://graph.microsoft.com')!, keep: BodyToKeep.text),
);
final _post = PostAction(PostContent(text: PostText.parse('the answer')!));

final _callPlace = ProposedForAnIntent.at(0, 0, 0);
final _postPlace = ProposedForThePost.at(0, 0);

SaidByUser _user(String seed) => SaidByUser(
  hash: _id(seed),
  author: ActorId.parse('teams:u1')!,
  text: seed,
  startsTurn: true,
  address: AddressInExternalSystem.parse('teams:c1')!,
  byAPerson: WhetherSaidByAPerson.saidByAPerson,
);

ActionProposed _proposed(
  String seed,
  PlaceInTrajectory place,
  ProposalPurpose purpose,
) => ActionProposed(hash: _id(seed), place: place, purpose: purpose);

ActionProposed _model(int step) => _proposed(
  'model$step',
  ProposedForTheModelCall.at(step),
  ProposalPurpose.askTheModel,
);

SaidByAgent _answered(int step, String text) => SaidByAgent(
  hash: _id('answer$step'),
  proposed: _id('model$step'),
  output: FinishedModelOutput(text: text),
);

/// The model's call to the tool at step 0, with [text] beside it.
List<TrajectoryEvent> _called({String text = 'The customer asked.'}) => [
  _user('u1'),
  _model(0),
  SaidByAgent(
    hash: _id('answer0'),
    proposed: _id('model0'),
    output: ProposedToolCalls(
      text: text,
      calls: [
        ToolCall(
          id: ToolCallId.parse('toolu_1')!,
          name: CalledToolName.fromSent('list_documents'),
          input: ToolInput.parse('{}')!,
        ),
      ],
    ),
  ),
  _proposed('first', _callPlace, ProposalPurpose.toolAction),
];

ToolActionEnded _callEnded(
  String proposed,
  ToolResult result, {
  bool needsApproval = false,
}) => ToolActionEnded(
  hash: _id('end of $proposed'),
  proposed: _id(proposed),
  action: _fetch,
  result: result,
  needsApproval: needsApproval,
);

ToolActionEnded _callWaits(String proposed) =>
    _callEnded(proposed, const ToolRefused('needs a yes'), needsApproval: true);

ActionProposed _card(FirstProposalOfAnAction first) => _proposed(
  'card',
  ProposedForAnApprovalCard.of(first),
  ProposalPurpose.approvalCard,
);

final _cardPosted = ApprovalCardEnded.posted(
  hash: _id('end of card'),
  proposed: _id('card'),
  posted: {ServerAssignedMessageId.parse('m-card')!},
);

ApprovalCardEnded _cardNotPosted(String why) => ApprovalCardEnded.notPosted(
  hash: _id('end of card'),
  proposed: _id('card'),
  why: why,
);

ShownMessageJudgedByUser _tick(
  String seed, {
  String on = 'm-card',
  VerdictOnShownMessage verdict = const ApprovedVerdict(),
}) => ShownMessageJudgedByUser(
  hash: _id(seed),
  from: ActorId.parse('teams:$seed')!,
  to: ServerAssignedMessageId.parse(on)!,
  verdict: verdict,
);

ActionProposed _again(
  int time, {
  FirstProposalOfAnAction? first,
  ProposalPurpose purpose = ProposalPurpose.toolAction,
}) => _proposed(
  'again$time',
  ProposedAgainAfterVerdict.at(first ?? _callPlace, time),
  purpose,
);

/// A call that waits, its card posted, and the model told so and done.
List<TrajectoryEvent> _waiting() => [
  ..._called(),
  _callWaits('first'),
  _card(_callPlace),
  _cardPosted,
  _model(1),
  _answered(1, 'I have asked.'),
  _proposed('post1', ProposedForThePost.at(1, 0), ProposalPurpose.post),
  PostEnded(
    hash: _id('end of post1'),
    proposed: _id('post1'),
    arrival: PostArrival.inFull,
  ),
];

StepOwed? _owed(List<TrajectoryEvent> history) =>
    stepOwed(history, tools: _tools, latestOwn: null);

List<String> _input(List<TrajectoryEvent> history) => [
  for (final item in trajectoryInput(requestWindow(history), tools: _tools))
    switch (item) {
      UserSaid(:final text) => 'user:$text',
      AgentSaid(:final text) => 'agent:$text',
      AgentCalledTools() => 'calls',
      ToolAnswered(result: ToolRan(:final text)) => 'ran:$text',
      ToolAnswered(result: ToolFailed(:final text)) => 'failed:$text',
      ToolAnswered(result: ToolRefused(:final why)) => 'refused:$why',
      NamedToolsDefined() => 'named tools',
    },
];

void main() {
  test('only an outcome that approval would fix needs approval', () {
    bool needs(Outcome<Object> outcome) =>
        needsApproval(_post, outcome.toJson((_) => const <Object>[]));

    expect(
      needs(const NothingRan('no', whatWouldFixIt: WhatWouldFixIt.getApproval)),
      isTrue,
    );
    for (final fix in [null, ...WhatWouldFixIt.values]) {
      if (fix == WhatWouldFixIt.getApproval) continue;
      expect(needs(NothingRan('no', whatWouldFixIt: fix)), isFalse);
    }
    expect(
      needs(
        const StoppedPartway(
          why: 'no',
          done: null,
          whatWouldFixIt: WhatWouldFixIt.getApproval,
        ),
      ),
      isFalse,
      reason: 'something may have happened, so it is never proposed again',
    );
    expect(needsApproval(_post, null), isFalse);
  });

  group('the card', () {
    test('is owed before anything else, naming the denied proposal and '
        'giving what the model wrote beside its call', () {
      final owed = _owed([..._called(), _callWaits('first'), _user('u2')]);

      expect(
        owed,
        isA<ApprovalCardOwed>()
            .having((o) => o.first, 'first', _callPlace)
            .having(
              (o) => o.card.deniedProposal,
              'deniedProposal',
              EntryId.parse(_id('first').hex),
            )
            .having((o) => o.card.why.value, 'why', 'The customer asked.'),
      );
    });

    test('says so when the model wrote no reason', () {
      final owed = _owed([..._called(text: ' \n'), _callWaits('first')]);

      expect((owed! as ApprovalCardOwed).card.why, noReasonGiven);
    });

    test('gives a long reason cut to fit, never through a character', () {
      String why(String text) =>
          (_owed([..._called(text: text), _callWaits('first')])!
                  as ApprovalCardOwed)
              .card
              .why
              .value;

      expect(why('a' * longestReason), 'a' * longestReason);
      for (final text in ['a' * 2000, '😀' * 1000, 'a${'😀' * 1000}']) {
        final cut = why(text);
        expect(cut.length, lessThanOrEqualTo(longestReason));
        expect(cut, endsWith('… (cut to fit)'));
        expect(cut.runes.where((r) => r >= 0xD800 && r < 0xE000), isEmpty);
      }
    });

    test('is awaited before anything else is owed', () {
      expect(
        _owed([..._called(), _callWaits('first'), _card(_callPlace)]),
        isNull,
      );
    });

    test('is never owed for an action refused for good', () {
      expect(
        _owed([..._called(), _callEnded('first', const ToolRefused('no'))]),
        isA<ModelCallOwed>(),
      );
    });

    test('once posted, the model is told the call waits', () {
      final history = [
        ..._called(),
        _callWaits('first'),
        _card(_callPlace),
        _cardPosted,
      ];

      expect(_owed(history), isA<ModelCallOwed>());
      expect(_input(history).last, startsWith('refused:nothing ran: it needs'));
      expect(_input(history).last, contains('is in this conversation'));
    });

    test('that was not posted ends the wait, and the model is told why on '
        'one line', () {
      final history = [
        ..._called(),
        _callWaits('first'),
        _card(_callPlace),
        _cardNotPosted('too long\nrequest 2: done'),
      ];

      expect(_owed([...history, _tick('nick')]), isA<ModelCallOwed>());
      expect(
        _input(history).last,
        allOf(contains('too long request 2: done'), contains('a new card')),
      );
    });
  });

  group('after a verdict', () {
    test('the same action is proposed again, and never without one', () {
      expect(_owed(_waiting()), isNull);
      expect(_owed([..._waiting(), _tick('nick', on: 'm-other')]), isNull);

      final owed = _owed([..._waiting(), _tick('nick')]);
      expect(
        owed,
        isA<LaterProposalOwed>()
            .having(
              (o) => o.place,
              'place',
              ProposedAgainAfterVerdict.at(_callPlace, 0),
            )
            .having(
              (o) => o.action.proposal(at: _callPlace),
              'action',
              _fetch.action.proposal(at: _callPlace),
            ),
      );
    });

    test("one that landed before the card's outcome counts once both are "
        'read', () {
      final early = [
        ..._called(),
        _callWaits('first'),
        _card(_callPlace),
        _tick('nick'),
      ];

      expect(_owed(early), isNull);
      expect(_owed([...early, _cardPosted]), isA<LaterProposalOwed>());
    });

    test('still waiting brings no second card, and the next verdict brings '
        'the next proposal', () {
      final stillWaits = [
        ..._waiting(),
        _tick('someone'),
        _again(0),
        _callWaits('again0'),
      ];

      expect(_owed(stillWaits), isNull);
      expect(
        _owed([...stillWaits, _tick('nick')]),
        isA<LaterProposalOwed>().having(
          (o) => o.place,
          'place',
          ProposedAgainAfterVerdict.at(_callPlace, 1),
        ),
      );
    });

    test('a refusal the flight director does not accept leaves the card '
        'open, and the model hears of no verdict', () {
      final refused = [
        ..._waiting(),
        _tick('forger', verdict: const HeldOffVerdict()),
      ];
      expect(_owed(refused), isA<LaterProposalOwed>());
      expect(_input(refused), _input(_waiting()));

      final stillWaits = [...refused, _again(0), _callWaits('again0')];
      expect(_owed(stillWaits), isNull);
      expect(_input(stillWaits), _input(_waiting()));
      expect(_owed([...stillWaits, _tick('nick')]), isA<LaterProposalOwed>());
    });

    test('two verdicts before one proposal bring one proposal', () {
      expect(
        _owed([
          ..._waiting(),
          _tick('someone'),
          _tick('nick'),
          _again(0),
          _callWaits('again0'),
        ]),
        isNull,
      );
    });

    test('a verdict logged after a proposal, before its outcome, is not '
        'covered by it', () {
      expect(
        _owed([
          ..._waiting(),
          _tick('someone'),
          _again(0),
          _tick('nick'),
          _callWaits('again0'),
        ]),
        isA<LaterProposalOwed>().having(
          (o) => o.place,
          'place',
          ProposedAgainAfterVerdict.at(_callPlace, 1),
        ),
      );
    });

    for (final (how, result) in [
      ('ran', const ToolRan('3 files')),
      ('failed', const ToolFailed('the site answered 500')),
      (
        'refused since the rules changed',
        const ToolRefused('the rules changed since the card was posted'),
      ),
    ]) {
      test('an action that $how is never proposed again, whatever verdicts '
          'follow, and the model hears once', () {
        final ended = [
          ..._waiting(),
          _tick('nick'),
          _again(0),
          _callEnded('again0', result),
        ];

        expect(_owed(ended), isA<ModelCallOwed>());
        expect(_owed([...ended, _tick('sam')]), isA<ModelCallOwed>());
        expect(
          _owed([
            ...ended,
            _model(2),
            _answered(2, 'Done.'),
            _proposed(
              'post2',
              ProposedForThePost.at(2, 0),
              ProposalPurpose.post,
            ),
            PostEnded(
              hash: _id('end of post2'),
              proposed: _id('post2'),
              arrival: PostArrival.inFull,
            ),
            _tick('sam'),
          ]),
          isNull,
        );
      });
    }

    test("a result goes only where the call is answered, never in a user's "
        'words', () {
      final input = _input([
        ..._waiting(),
        _tick('nick'),
        _again(0),
        _callEnded('again0', const ToolRan('text a site wrote')),
      ]);

      expect(input, [
        'user:u1',
        'calls',
        'ran:text a site wrote',
        'agent:I have asked.',
        allOf(
          startsWith('user:[From the program that runs you, not from a person'),
          contains('at step 0'),
          contains('it ran'),
          isNot(contains('text a site wrote')),
        ),
      ]);
    });

    test("a call a summary now covers still gets its result, as the call's "
        'answer', () {
      final input = _input([
        ..._waiting(),
        SummaryByAgent(
          hash: _id('summary'),
          proposed: _id('summary call'),
          output: const FinishedModelOutput(text: 'so far'),
          upTo: _id('end of post1'),
        ),
        _tick('nick'),
        _again(0),
        _callEnded('again0', const ToolRan('3 files')),
      ]);

      expect(input, [
        endsWith('so far'),
        'calls',
        'ran:3 files',
        contains('it ran. Its result now stands'),
      ]);
    });

    test('a call a summary covers stays out of view while it waits', () {
      final input = _input([
        ..._waiting(),
        SummaryByAgent(
          hash: _id('summary'),
          proposed: _id('summary call'),
          output: const FinishedModelOutput(text: 'so far'),
          upTo: _id('end of post1'),
        ),
        _tick('someone'),
        _again(0),
        _callWaits('again0'),
      ]);

      expect(input, [endsWith('so far')]);
    });

    test("the model can't end its turn in silence, though a bot began it", () {
      final byABot = [
        SaidByUser(
          hash: _id('b1'),
          author: ActorId.parse('teams:bot')!,
          text: 'b1',
          startsTurn: true,
          address: AddressInExternalSystem.parse('teams:c1')!,
          byAPerson: WhetherSaidByAPerson.saidByABot,
        ),
        ..._waiting().skip(1),
      ];
      expect(mayEndTurnWithoutPosting(byABot), isTrue);
      expect(
        mayEndTurnWithoutPosting([
          ...byABot,
          _tick('nick'),
          _again(0),
          _callEnded('again0', const ToolRan('3 files')),
        ]),
        isFalse,
      );
    });

    test('the calls the model may make for a message count afresh', () {
      final history = [
        _user('u1'),
        for (var step = 10; step < 10 + maxModelCallsPerMessage; step++) ...[
          _model(step),
          _answered(step, 'x'),
        ],
        ..._called().skip(1),
      ];
      expect(_owed(history..removeLast()), isA<ModelCallsSpent>());

      expect(
        _owed([
          ...history,
          _proposed('first', _callPlace, ProposalPurpose.toolAction),
          _callWaits('first'),
          _card(_callPlace),
          _cardPosted,
          _tick('nick'),
          _again(0),
          _callEnded('again0', const ToolRan('3 files')),
        ]),
        isA<ModelCallOwed>(),
      );
    });
  });

  group("the loop's own post", () {
    final denied = [
      _user('u1'),
      _model(0),
      _answered(0, 'the answer'),
      _proposed('post', _postPlace, ProposalPurpose.post),
      PostEnded(
        hash: _id('end of post'),
        proposed: _id('post'),
        arrival: PostArrival.notSent,
        needsApproval: _post,
      ),
    ];

    final ticked = [...denied, _card(_postPlace), _cardPosted, _tick('nick')];
    List<TrajectoryEvent> endedAgain(
      PostArrival arrival, {
      PostAction? needsApproval,
    }) => [
      ...ticked,
      _again(0, first: _postPlace, purpose: ProposalPurpose.post),
      PostEnded(
        hash: _id('end of again0'),
        proposed: _id('again0'),
        arrival: arrival,
        needsApproval: needsApproval,
      ),
    ];

    test('is carded and proposed again as it was', () {
      expect(
        _owed(denied),
        isA<ApprovalCardOwed>()
            .having((o) => o.first, 'first', _postPlace)
            .having((o) => o.card.why, 'why', reasonForAPost),
      );
      expect(
        _owed(ticked),
        isA<LaterProposalOwed>().having((o) => o.action, 'action', _post),
      );
      expect(_owed(endedAgain(PostArrival.inFull)), isNull);
    });

    test('whose card was not posted is told to the model in fixed words, and '
        'brings no model call of its own', () {
      final history = [
        ...denied,
        _card(_postPlace),
        _cardNotPosted('text a site wrote'),
      ];

      expect(_owed(history), isNull);
      expect(_input(history), [
        'user:u1',
        'agent:the answer',
        allOf(
          startsWith('user:[From the program that runs you, not from a person'),
          contains('step 0'),
          contains("the card asking for it wasn't posted"),
          isNot(contains('text a site wrote')),
        ),
      ]);
      expect(_owed([...history, _user('u2')]), isA<ModelCallOwed>());
    });

    test('refused for good after a verdict is told, without a model call '
        'whose answer would need a card too', () {
      final refused = endedAgain(PostArrival.notSent);

      expect(_owed(refused), isNull);
      expect(_input(refused).last, contains("It was refused, and wasn't sent"));
      expect(_owed([...refused, _user('u2')]), isA<ModelCallOwed>());
    });

    test('that may have arrived in part after a verdict is told, without a '
        'model call that could post it twice', () {
      final partway = endedAgain(PostArrival.maybePartway);

      expect(_owed(partway), isNull);
      expect(_input(partway).last, contains('may not have arrived in full'));
    });

    test('is not told while it waits, nor once it arrives', () {
      final untold = ['user:u1', 'agent:the answer'];

      expect(_input([...denied, _card(_postPlace), _cardPosted]), untold);
      expect(
        _input(endedAgain(PostArrival.notSent, needsApproval: _post)),
        untold,
      );
      expect(_input(endedAgain(PostArrival.inFull)), untold);
    });

    test('tried again after a newer one ended leaves the notice about the '
        'newer one', () {
      List<TrajectoryEvent> newer(PostArrival arrival) => [
        ...denied,
        _card(_postPlace),
        _cardPosted,
        _user('u2'),
        _model(1),
        _answered(1, 'newer'),
        _proposed('post1', ProposedForThePost.at(1, 0), ProposalPurpose.post),
        PostEnded(
          hash: _id('end of post1'),
          proposed: _id('post1'),
          arrival: arrival,
        ),
        _tick('nick'),
        _again(0, first: _postPlace, purpose: ProposalPurpose.post),
      ];
      PostEnded older(PostArrival arrival) => PostEnded(
        hash: _id('end of again0'),
        proposed: _id('again0'),
        arrival: arrival,
      );

      expect(
        noticeOfPreviousPost([
          ...newer(PostArrival.notSent),
          older(PostArrival.inFull),
        ]),
        contains("wasn't sent"),
      );
      expect(
        noticeOfPreviousPost([
          ...newer(PostArrival.inFull),
          older(PostArrival.notSent),
        ]),
        isNull,
      );
    });

    test('is said to be waiting, not unsent, while its card is up', () {
      expect(
        noticeOfPreviousPost([...denied, _card(_postPlace), _cardPosted]),
        contains('waiting for someone to approve it'),
      );
      expect(
        noticeOfPreviousPost([
          ...denied,
          _card(_postPlace),
          _cardNotPosted('no'),
        ]),
        contains("wasn't sent"),
      );
    });
  });
}
