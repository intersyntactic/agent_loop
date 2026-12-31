// Which proposals that came to nothing the loop asks a notice for, read from
// history alone, and what the notice changes in what is said next.
import 'dart:typed_data';

import 'package:is_action_vocabulary/is_action_vocabulary.dart' show PostAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        AddressInExternalSystem,
        PostContent,
        PostText,
        ServerAssignedMessageId;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show FinishedModelOutput, UserSaid;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show ActorId;
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show WhetherSaidByAPerson;
import 'package:test/test.dart';

ObjectId _id(String seed) => ObjectId.of(Uint8List.fromList(seed.codeUnits));

final _postAt0 = ProposedForThePost.at(0, 0);
final _thePost = PostAction(PostContent(text: PostText.parse('the answer')!));

final _user = SaidByUser(
  hash: _id('u1'),
  author: ActorId.parse('teams:u1')!,
  text: 'u1',
  startsTurn: true,
  address: AddressInExternalSystem.parse('teams:c1')!,
  byAPerson: WhetherSaidByAPerson.saidByAPerson,
);

ActionProposed _proposed(
  String seed,
  PlaceInTrajectory place,
  ProposalPurpose purpose,
) => ActionProposed(hash: _id(seed), place: place, purpose: purpose);

final _call = _proposed(
  'call',
  ProposedForTheModelCall.at(0),
  ProposalPurpose.askTheModel,
);

final _callFailed = ModelCallEndedUnanswered(
  hash: _id('end of call'),
  proposed: _id('call'),
  why: 'no account',
);

PostEnded _ended(String post, PostArrival arrival, {PostAction? waits}) =>
    PostEnded(
      hash: _id('end of $post'),
      proposed: _id(post),
      arrival: arrival,
      needsApproval: waits,
    );

/// A message answered, and its answer proposed as a post.
final _answered = <TrajectoryEvent>[
  _user,
  _call,
  SaidByAgent(
    hash: _id('answer'),
    proposed: _id('call'),
    output: const FinishedModelOutput(text: 'the answer'),
  ),
  _proposed('post', _postAt0, ProposalPurpose.post),
];

/// The same post, needing approval, with its card proposed.
final _carded = <TrajectoryEvent>[
  ..._answered,
  _ended('post', PostArrival.notSent, waits: _thePost),
  _proposed(
    'card',
    ProposedForAnApprovalCard.of(_postAt0),
    ProposalPurpose.approvalCard,
  ),
];

final _cardPosted = ApprovalCardEnded.posted(
  hash: _id('end of card'),
  proposed: _id('card'),
  posted: {ServerAssignedMessageId.parse('m-card')!},
);

NoticeAsked _asked(String proposed) =>
    NoticeAsked(hash: _id('notice of $proposed'), proposed: _id(proposed));

NoticeEnded _told(String proposed, {bool posted = true}) => NoticeEnded(
  hash: _id('end of notice of $proposed'),
  asked: _id('notice of $proposed'),
  posted: posted,
);

void main() {
  group('a notice is asked for', () {
    test('a post of which nothing was sent, until it has been', () {
      final refused = [..._answered, _ended('post', PostArrival.notSent)];

      expect(refusalNoticesOwed(refused), [_id('post')]);
      expect(refusalNoticesOwed([...refused, _asked('post')]), isEmpty);
    });

    test('a model call that brought back no answer', () {
      expect(refusalNoticesOwed([_user, _call, _callFailed]), [_id('call')]);
    });

    test('a post whose approval card was not posted', () {
      expect(
        refusalNoticesOwed([
          ..._carded,
          ApprovalCardEnded.notPosted(
            hash: _id('end of card'),
            proposed: _id('card'),
            why: 'no rule for cards here',
          ),
        ]),
        [_id('post')],
      );
    });

    test('a post refused when proposed again after a verdict, by that later '
        'proposal', () {
      expect(
        refusalNoticesOwed([
          ..._carded,
          _cardPosted,
          _proposed(
            'again',
            ProposedAgainAfterVerdict.at(_postAt0, 0),
            ProposalPurpose.post,
          ),
          _ended('again', PostArrival.notSent),
        ]),
        [_id('again')],
      );
    });
  });

  group('no notice is asked for', () {
    test('a post that arrived, or may have in part', () {
      for (final arrival in [PostArrival.inFull, PostArrival.maybePartway]) {
        expect(
          refusalNoticesOwed([..._answered, _ended('post', arrival)]),
          isEmpty,
        );
      }
    });

    test('a post waiting for approval, before and after its card is up', () {
      expect(refusalNoticesOwed(_carded), isEmpty);
      expect(refusalNoticesOwed([..._carded, _cardPosted]), isEmpty);
      expect(
        refusalNoticesOwed([
          ..._carded,
          _cardPosted,
          _proposed(
            'again',
            ProposedAgainAfterVerdict.at(_postAt0, 0),
            ProposalPurpose.post,
          ),
          _ended('again', PostArrival.notSent, waits: _thePost),
        ]),
        isEmpty,
      );
    });

    test('a failed summary call', () {
      expect(
        refusalNoticesOwed([
          _proposed(
            'call',
            ProposedForTheModelCall.at(0),
            ProposalPurpose.askTheModelForASummary,
          ),
          _callFailed,
        ]),
        isEmpty,
      );
    });

    test('the refused post that was to tell of a failed model call: the call '
        'has its own', () {
      expect(
        refusalNoticesOwed([
          _user,
          _call,
          _callFailed,
          _asked('call'),
          _proposed('post', _postAt0, ProposalPurpose.post),
          _ended('post', PostArrival.notSent),
        ]),
        isEmpty,
      );
    });
  });

  test('a posted notice replaces the next post\'s opening, and one that was '
      'not posted leaves it', () {
    final refused = [
      ..._answered,
      _ended('post', PostArrival.notSent),
      _asked('post'),
    ];

    expect(noticeOfPreviousPost(refused), contains("wasn't sent"));
    expect(
      noticeOfPreviousPost([...refused, _told('post', posted: false)]),
      contains("wasn't sent"),
    );
    expect(noticeOfPreviousPost([...refused, _told('post')]), isNull);
  });

  test('a notice about a failed model call also covers the refused post that '
      'was to tell of it', () {
    expect(
      noticeOfPreviousPost([
        _user,
        _call,
        _callFailed,
        _asked('call'),
        _proposed('post', _postAt0, ProposalPurpose.post),
        _ended('post', PostArrival.notSent),
        _told('call'),
      ]),
      isNull,
    );
  });

  test('a notice starts no turn, holds nothing up, and is not shown to the '
      'model', () {
    final refused = [..._answered, _ended('post', PostArrival.notSent)];
    final told = [...refused, _asked('post'), _told('post')];
    final latestOwn = lastPlace(told);

    expect(stepOwed(told, tools: const {}, latestOwn: latestOwn), isNull);
    // Asked for and not answered: the next message is still answered.
    final next = SaidByUser(
      hash: _id('u2'),
      author: _user.author,
      text: 'u2',
      startsTurn: true,
      address: _user.address,
      byAPerson: _user.byAPerson,
    );
    expect(
      stepOwed(
        [...refused, _asked('post'), next],
        tools: const {},
        latestOwn: latestOwn,
      ),
      isA<ModelCallOwed>(),
    );
    final input = trajectoryInput(told, tools: const {});
    expect(input, hasLength(trajectoryInput(refused, tools: const {}).length));
    expect(input.whereType<UserSaid>().map((said) => said.text), ['u1']);
  });

  test('a restarted loop\'s chain resumes after the notice it asked for', () {
    expect(
      lastOwnEntry([
        ..._answered,
        _ended('post', PostArrival.notSent),
        _asked('post'),
      ]),
      _id('notice of post'),
    );
  });
}
