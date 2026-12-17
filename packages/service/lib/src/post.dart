/// A post into the trajectory's conversation, as one action through
/// [ProposesAtNextPlace.forThePost]: a [PostAction] with its text and
/// footer. The flight director grants the trajectory's own post endpoint
/// and the account it goes as, and its surface's writer draws the requests,
/// so the loop names neither a place nor an account.
library;

import 'package:checked_json/checked_json.dart'
    show replaceNonInterchangeCharacters;
import 'package:is_action_vocabulary/is_action_vocabulary.dart' show PostAction;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show PostContent, PostText;
import 'package:is_model_vocabulary/is_model_vocabulary.dart' show ModelUsage;
import 'package:is_tool_call_handler/is_tool_call_handler.dart'
    show CarriesOutActions, Done, Failed, NeedsAction, Result;

import 'tool_calls.dart' show endTurnWithoutPosting;

/// A post saying [text], such as the model's answer or why its call was
/// refused, footered as [postFooter] says [turnAndStep] and [usage], and
/// opened by [notice] when there is one. A lone surrogate or noncharacter
/// in [text] is posted as U+FFFD, as received text is kept, since a post
/// can't carry one. Blank [text] is said as [emptyPostNotice]: a blank
/// answer is more often a failure than a choice, and the model chooses
/// silence by calling [endTurnWithoutPosting]. Done with how many messages
/// were posted; [Failed] when the flight director refuses it or it doesn't
/// post.
Result<int> postAction({
  required String text,
  required ModelUsage? usage,
  required ({int turn, int step})? turnAndStep,
  String? notice,
}) {
  final body =
      PostText.parse(replaceNonInterchangeCharacters(text)) ?? emptyPostNotice;
  final said = notice == null
      ? body
      // body isn't blank, so neither is the join: it always parses.
      : PostText.parse('$notice\n\n${body.value}')!;
  final footer = postFooter(turnAndStep: turnAndStep, usage: usage);
  return NeedsAction.outputOf(
    PostAction(
      PostContent(
        text: said,
        footer: footer == null ? null : PostText.parse(footer),
      ),
    ),
    then: (posted) => Done(posted.length),
  );
}

/// What a post says when the model's answer was blank.
final emptyPostNotice = PostText.parse(
  '(The model gave an empty answer.)',
)!; // A fixed text that isn't blank, so it always parses.

/// A post's footer: the turn and the step within it, both counted from 1,
/// as `3.7`, then how full the model's context is, joined by ` · `; null
/// when neither is known. [turnAndStep] counts from 0.
String? postFooter({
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

/// [result] carried on through [carrier] until it is no longer a
/// [NeedsAction]: each action a continuation leads to is carried out in
/// turn.
Future<Result<A>> runToEnd<A>(
  Result<A> result,
  CarriesOutActions carrier,
) async {
  var current = result;
  while (true) {
    switch (current) {
      case NeedsAction<A>():
        current = await current.next(carrier);
      case Done<A>() || Failed():
        return current;
    }
  }
}
