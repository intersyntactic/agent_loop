// Proves a reply is one replyToOwnConversation proposal at the step's
// first reply place, carrying its text and footer and naming no sign-in or
// place, and that a refused or blank reply sends nothing.
import 'dart:convert';

import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_airlock_api/is_airlock_api.dart'
    show
        ActionProposedByAgentLoop,
        Done,
        Failed,
        PlaceInTrajectory,
        Program,
        ProposedForThePost,
        RepliesToOwnConversation,
        ReplyToOwnConversation,
        outcomeOfProposedActionToJson;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        PostedMessage,
        PostedUnderWebAddress,
        RepliesUnderWebAddress,
        PostContent,
        PostText,
        ServerAssignedMessageId,
        encodePostedMessage;
import 'package:is_model_vocabulary/is_model_vocabulary.dart' show ModelUsage;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show NothingRan, Ran;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;
import 'package:is_node_vocabulary/testing.dart' show fixtureEntryId;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show AddressPrefix, Origin, PathPrefix;
import 'package:test/test.dart';

final _endpoint = RepliesUnderWebAddress(
  AddressPrefix.of(
    Origin.parse('https://smba.trafficmanager.net')!,
    PathPrefix.parse('/amer/v3/conversations/c1/')!,
  ),
);

/// Writes each proposal it is handed, and answers it with the next of
/// [outcomes], given the proposal's id.
final class _FakeLink implements ProposesActionsThroughTheLogbook {
  _FakeLink(this.outcomes);

  final List<Object? Function(EntryId proposed)> outcomes;
  final proposals = <ActionProposedByAgentLoop>[];

  @override
  Future<EntryId> writeProposal<I, O extends Object>(
    Program<I, O> program,
    I input, {
    required PlaceInTrajectory at,
  }) async {
    switch (ActionProposedByAgentLoop.read(program.proposal(input, at: at))) {
      case final ActionProposedByAgentLoop proposal:
        proposals.add(proposal);
      case final other:
        throw StateError('not a proposal: $other');
    }
    return fixtureEntryId('proposal ${proposals.length}');
  }

  @override
  Future<String> outcomeNaming(EntryId proposed) async => jsonEncode(
    outcomeOfProposedActionToJson(
      proposed,
      outcomes[proposals.length - 1](proposed),
    ),
  );
}

Object? _posted(int count) => Ran<List<PostedMessage>>([
  for (var i = 0; i < count; i++)
    PostedUnderWebAddress.answering(
      _endpoint,
      ServerAssignedMessageId.parse('m$i')!,
    ),
]).toJson((ms) => [for (final m in ms) encodePostedMessage(m)]);

void main() {
  group('postFooter', () {
    test('the turn and step count from 1, then the context', () {
      expect(
        postFooter(
          turnAndStep: (turn: 2, step: 6),
          usage: const ModelUsage(
            input: 2000,
            cacheRead: 150000,
            output: 900,
            contextWindow: 200000,
          ),
        ),
        '3.7 · context 152k of 200k (76%)',
      );
    });

    test('says what it knows, and is null when it knows nothing', () {
      expect(postFooter(turnAndStep: (turn: 0, step: 0), usage: null), '1.1');
      expect(
        postFooter(
          turnAndStep: null,
          usage: const ModelUsage(input: 1100000, cacheRead: 0, output: 1),
        ),
        'context 1.1M',
      );
      expect(postFooter(turnAndStep: null, usage: null), isNull);
    });
  });

  group('postAction', () {
    test('proposes the text and footer at the step\'s first reply place, '
        'naming no sign-in or place', () async {
      final link = _FakeLink([(_) => _posted(2)]);

      final result = await runToEnd(
        postAction(text: 'hi', usage: null, turnAndStep: (turn: 0, step: 3)),
        ProposesAtNextPlace.forThePost(link, step: 4),
      );

      expect(result, isA<Done<int>>().having((d) => d.value, 'posted', 2));
      final [proposal] = link.proposals;
      expect(proposal.place, ProposedForThePost.at(4, 0));
      expect(proposal.program, isA<ReplyToOwnConversation>());
      expect(
        proposal.reach,
        isA<RepliesToOwnConversation>().having(
          (r) => r.content,
          'content',
          PostContent(
            text: PostText.parse('hi')!,
            footer: PostText.parse('1.4'),
          ),
        ),
      );
    });

    test('a refused reply is the reply failing', () async {
      final link = _FakeLink([
        (_) =>
            const NothingRan('allowed with no reply granted')
                .toJson((_) => null),
      ]);

      final result = await runToEnd(
        postAction(text: 'hi', usage: null, turnAndStep: null),
        ProposesAtNextPlace.forThePost(link, step: 2),
      );

      expect(
        result,
        isA<Failed>().having((f) => f.why, 'why', contains('reply granted')),
      );
    });

    test('a notice opens the text, a blank line before it, and leaves the '
        'footer alone; a blank answer still says why', () async {
      final link = _FakeLink([(_) => _posted(1), (_) => _posted(1)]);
      const notice = '⚠️ My previous message wasn\'t sent.';

      for (final text in ['hi', ' ']) {
        await runToEnd(
          postAction(
            text: text,
            usage: null,
            turnAndStep: (turn: 0, step: 0),
            notice: notice,
          ),
          ProposesAtNextPlace.forThePost(link, step: 0),
        );
      }

      expect(
        [
          for (final p in link.proposals)
            switch (p.reach) {
              RepliesToOwnConversation(:final content) => content,
              final other => throw StateError('not a reply: $other'),
            },
        ],
        [
          PostContent(
            text: PostText.parse('$notice\n\nhi')!,
            footer: PostText.parse('1.1'),
          ),
          PostContent(
            text: PostText.parse('$notice\n\n${emptyPostNotice.value}')!,
            footer: PostText.parse('1.1'),
          ),
        ],
      );
    });

    test('blank text is said as the empty-answer notice, so a turn never '
        'ends in silence', () async {
      final link = _FakeLink([(_) => _posted(1)]);

      await runToEnd(
        postAction(text: ' \n', usage: null, turnAndStep: null),
        ProposesAtNextPlace.forThePost(link, step: 0),
      );

      expect(
        link.proposals.single.reach,
        isA<RepliesToOwnConversation>().having(
          (r) => r.content.text,
          'text',
          emptyPostNotice,
        ),
      );
    });
  });
}
