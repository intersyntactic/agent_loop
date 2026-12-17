/// A reply to the person who started a trajectory, as one action through
/// [ProposesAtNextPlace.forTheReply]: [Program.replyToOwnConversation] with
/// its text and footer. The airlock grants the trajectory's own reply
/// endpoint and the sign-in it goes as, and its surface's writer draws the
/// requests, so the loop names neither a place nor a sign-in.
library;

import 'package:is_airlock_api/is_airlock_api.dart'
    show Action, Done, Failed, Program, ProposesActions, Result;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show PostedMessage, ReplyContent, ReplyText;
import 'package:is_model_vocabulary/is_model_vocabulary.dart' show ModelUsage;

import 'tool_calls.dart' show endTurnWithoutReplying;

/// The action of a reply saying [text], such as the model's answer or why
/// its call was refused, footered as [replyFooter] says [turnAndStep] and
/// [usage], and opened by [notice] when there is one. Blank [text] is said
/// as [emptyReplyNotice]: a blank answer is more often a failure than a
/// choice, and the model chooses silence by calling
/// [endTurnWithoutReplying]. Done with how
/// many messages were posted; [Failed] when the airlock refuses it or it
/// doesn't post.
Action<int> replyAction({
  required String text,
  required ModelUsage? usage,
  required ({int turn, int step})? turnAndStep,
  String? notice,
}) {
  final body = ReplyText.parse(text) ?? emptyReplyNotice;
  final said = notice == null
      ? body
      // body isn't blank, so neither is the join: it always parses.
      : ReplyText.parse('$notice\n\n${body.value}')!;
  final footer = replyFooter(turnAndStep: turnAndStep, usage: usage);
  return Program.replyToOwnConversation.runOrFail(
    ReplyContent(
      text: said,
      footer: footer == null ? null : ReplyText.parse(footer),
    ),
    then: (List<PostedMessage> posted) => Done(posted.length),
  );
}

/// What a reply says when the model's answer was blank.
final emptyReplyNotice = ReplyText.parse(
  '(The model gave an empty answer.)',
)!; // A fixed text that isn't blank, so it always parses.

/// A reply's footer: the turn and the step within it, both counted from 1,
/// as `3.7`, then how full the model's context is, joined by ` · `; null
/// when neither is known. [turnAndStep] counts from 0.
String? replyFooter({
  required ({int turn, int step})? turnAndStep,
  required ModelUsage? usage,
}) {
  final parts = [
    if (turnAndStep case (:final turn, :final step)) '${turn + 1}.${step + 1}',
    if (usage != null) contextFooterOf(usage.context, usage.contextWindow),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// [used] tokens of a [window], such as `context 152k of 200k (76%)`, or
/// `context 152k` when the window isn't known. Rounded up, never down: it
/// is a warning.
String contextFooterOf(int used, int? window) {
  if (window == null || window <= 0) return 'context ${tokenCount(used)}';
  final percent = (used * 100 + window - 1) ~/ window;
  return 'context ${tokenCount(used)} of ${tokenCount(window)} ($percent%)';
}

/// [tokens] in thousands below a million and millions above, rounded up:
/// `152k`, `1.1M`, `2M`.
String tokenCount(int tokens) {
  final thousands = (tokens + 999) ~/ 1000;
  if (thousands < 1000) return '${thousands}k';
  final tenthsOfMillions = (tokens + 99999) ~/ 100000;
  final whole = tenthsOfMillions ~/ 10;
  final tenth = tenthsOfMillions % 10;
  return tenth == 0 ? '${whole}M' : '$whole.${tenth}M';
}

/// [result] carried on through [proposer] until it is no longer an
/// [Action]: each action a continuation leads to is proposed in turn.
Future<Result<A>> runToEnd<A>(
  Result<A> result,
  ProposesActions proposer,
) async {
  var current = result;
  while (true) {
    switch (current) {
      case Action<A>():
        current = await current.next(proposer);
      case Done<A>() || Failed():
        return current;
    }
  }
}
