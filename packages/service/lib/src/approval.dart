/// Actions that need a person's approval before they are granted. The
/// flight director denies one the first time it is proposed, with an
/// outcome only [WhatWouldFixIt.getApproval] would fix. The loop then posts
/// one approval card for it, and after each verdict on that card proposes
/// the same action again. Whether a verdict approves anything is the flight
/// director's to say, in the next outcome.
///
/// All of it is read from history, so a loop that restarts owes the same
/// card and the same proposals.
library;

import 'package:checked_json/checked_json.dart'
    show JsonValue, replaceNonInterchangeCharacters;
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show Action, PostApprovalCardAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show
        FirstProposalOfAnAction,
        ProposedAgainAfterVerdict,
        ProposedForAnApprovalCard,
        ProposedForAnIntent;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show PostText;
import 'package:is_model_vocabulary/is_model_vocabulary.dart' show ToolRefused;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show NothingRan, WhatWouldFixIt;

import 'trajectory_history.dart';

/// Whether [result], [action]'s outcome, says that nothing ran and a
/// person's approval would fix that. False when it doesn't read.
bool needsApproval(Action<Object> action, JsonValue? result) {
  if (result == null) return false;
  try {
    final outcome = action.outcomeFromJson(result);
    return outcome is NothingRan &&
        outcome.whatWouldFixIt == WhatWouldFixIt.getApproval;
  } on FormatException {
    return false;
  }
}

/// An action whose first proposal needed a person's approval, as far as
/// [history] tells.
final class ActionNeedingApproval {
  ActionNeedingApproval._(this._history, this.first, this.proposal);

  final List<TrajectoryEvent> _history;

  /// Where it was first proposed.
  final FirstProposalOfAnAction first;

  /// Its first proposal, the one the card names.
  final ObjectId proposal;

  /// The action [history] first proposed at [place], when that proposal
  /// needed approval; null otherwise.
  static ActionNeedingApproval? at(
    List<TrajectoryEvent> history,
    FirstProposalOfAnAction place,
  ) => allIn(history).where((a) => a.first == place).firstOrNull;

  /// Every such action in [history], in the order they were proposed.
  static Iterable<ActionNeedingApproval> allIn(
    List<TrajectoryEvent> history,
  ) sync* {
    for (final event in history) {
      if (event
          case ActionProposed(
            place: final FirstProposalOfAnAction first,
            :final hash,
          )
          when _waitingAction(_endOf(history, hash)) != null) {
        yield ActionNeedingApproval._(history, first, hash);
      }
    }
  }

  late final List<ActionProposed> _later = [
    for (final event in _history)
      if (event
          case ActionProposed(place: ProposedAgainAfterVerdict(:final first))
          when first == this.first)
        event,
  ];

  /// How its latest proposal ended, or null while that is under way.
  TrajectoryEvent? get _latestEnd =>
      _endOf(_history, _later.lastOrNull?.hash ?? proposal);

  /// The action to propose again, while its latest proposal still needs
  /// approval; null once one ended any other way, which ends the wait
  /// whatever verdicts follow.
  Action<Object>? get stillWaiting => _waitingAction(_latestEnd);

  /// Whether its approval card was proposed. It has one at most, however
  /// often the action is proposed.
  bool get cardProposed => _card != null;

  late final ActionProposed? _card = _history
      .whereType<ActionProposed>()
      .where((e) => e.place == ProposedForAnApprovalCard.of(first))
      .firstOrNull;

  /// How its card ended; null while it hasn't.
  late final ApprovalCardEnded? cardEnd = switch (_card) {
    final card? =>
      _history
          .whereType<ApprovalCardEnded>()
          .where((e) => e.proposed == card.hash)
          .firstOrNull,
    null => null,
  };

  /// How many times it was proposed after a verdict.
  int get timesProposedAgain => _later.length;

  /// Whether someone judged its card since it was last proposed. A verdict
  /// may be in the logbook before the card's own outcome is, so nothing is
  /// matched until both are read; one before the latest proposal was
  /// already in what the flight director judged that proposal by.
  bool get judgedSinceLastProposed {
    final posted = cardEnd?.posted ?? const {};
    final since = _later.isEmpty ? 0 : _history.indexOf(_later.last) + 1;
    return _history
        .skip(since)
        .any((e) => e is ShownMessageJudgedByUser && posted.contains(e.to));
  }
}

/// The end in [history] of the tool action or post proposed as [proposed].
TrajectoryEvent? _endOf(List<TrajectoryEvent> history, ObjectId proposed) {
  for (final event in history) {
    if (event
        case ToolActionEnded(proposed: final of) ||
            PostEnded(proposed: final of)
        when of == proposed) {
      return event;
    }
  }
  return null;
}

/// The action [end] ended, when it needs a person's approval.
Action<Object>? _waitingAction(TrajectoryEvent? end) {
  if (end case ToolActionEnded(needsApproval: true, :final action)) {
    return action.action;
  }
  if (end case PostEnded(:final needsApproval)) return needsApproval;
  return null;
}

/// The approval card or later proposal [history] owes, if any: a card for
/// each action that needs approval and has none, then a proposal of each
/// still waiting whose card someone judged since it was last proposed. A
/// card that wasn't posted ends the wait, since nobody can judge it.
StepOwed? approvalStepOwed(List<TrajectoryEvent> history) {
  for (final waiting in ActionNeedingApproval.allIn(history)) {
    final action = waiting.stillWaiting;
    if (action == null) continue;
    if (!waiting.cardProposed) {
      return ApprovalCardOwed(
        first: waiting.first,
        card: PostApprovalCardAction(
          deniedProposal: EntryId.parse(waiting.proposal.hex)!,
          why: _whyTheAgentAsks(history, waiting.first),
        ),
      );
    }
    if (waiting.judgedSinceLastProposed) {
      return LaterProposalOwed(
        place: ProposedAgainAfterVerdict.at(
          waiting.first,
          waiting.timesProposedAgain,
        ),
        action: action,
      );
    }
  }
  return null;
}

/// Why the agent asks to do the action first proposed at [first]: what it
/// wrote beside the tool call, cut to [longestReason], or [noReasonGiven];
/// for the loop's own post, which the model writes no reason for,
/// [reasonForAPost].
PostText _whyTheAgentAsks(
  List<TrajectoryEvent> history,
  FirstProposalOfAnAction first,
) {
  if (first is! ProposedForAnIntent) return reasonForAPost;
  final call = history
      .whereType<ActionProposed>()
      .where((e) => e.asksTheModel && e.place.step == first.step)
      .firstOrNull;
  final said = history
      .whereType<SaidByAgent>()
      .where((e) => e.proposed == call?.hash)
      .firstOrNull;
  final text = replaceNonInterchangeCharacters(said?.text ?? '').trim();
  return PostText.parse(_cutToFit(text)) ?? noReasonGiven;
}

/// The most of a reason a card carries, in UTF-16 units. A platform refuses
/// a whole card over its limit, and Teams allows a reason 1000 once
/// characters such as `*` are escaped, which can double them.
const longestReason = 500;

/// [text] whole when it fits in [longestReason], otherwise cut to fit and
/// ended by a note saying so. Never cuts a surrogate pair in two.
String _cutToFit(String text) {
  if (text.length <= longestReason) return text;
  const note = '… (cut to fit)';
  var end = longestReason - note.length;
  if (text.codeUnitAt(end - 1) & 0xFC00 == 0xD800) end--;
  return '${text.substring(0, end)}$note';
}

/// What a card gives as the agent's reason when the agent wrote none.
final noReasonGiven = PostText.parse(
  "I didn't say why.",
)!; // A fixed text that isn't blank, so it always parses.

/// What a card gives as the agent's reason for a post of the loop's own: an
/// answer, or a notice such as that a model call failed.
final reasonForAPost = PostText.parse(
  "This is my next message here, and I can't post it until someone approves "
  'it.',
)!; // A fixed text that isn't blank, so it always parses.

/// What the model hears for a call that needs approval it doesn't have yet.
/// [cardEnd] is how its card ended: the card is proposed before the model
/// is next asked, so this never changes between requests.
ToolRefused waitingForApproval(ApprovalCardEnded? cardEnd) =>
    switch (cardEnd?.notPostedBecause) {
      null => const ToolRefused(
        "nothing ran: it needs a person's approval first. A card asking for "
        "it is in this conversation. Don't call it again: once someone "
        'answers the card, the same call is tried again for you, and you are '
        'told how it ended. Until then, carry on with anything else, or end '
        'your turn.',
      ),
      final why => ToolRefused(
        "nothing ran: it needs a person's approval, and the card asking for "
        "it wasn't posted, so nobody will be asked: "
        '${why.replaceAll(_lineBreaks, ' ')}. Calling it again asks with a '
        'new card.',
      ),
    };

final _lineBreaks = RegExp(r'[\n\v\f\r\u0085\u2028\u2029]+');
