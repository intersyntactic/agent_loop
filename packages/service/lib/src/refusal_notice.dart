/// Telling the conversation that something the agent tried came to nothing.
/// The loop only asks: it writes one [RefusalNoticeAsked] entry naming the
/// proposal, and waits for nothing. Which sentence is posted, if any, is the
/// flight director's to decide.
library;

import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show
        FirstProposalOfAnAction,
        PlaceInTrajectory,
        ProposedAgainAfterVerdict,
        ProposedForAnApprovalCard,
        ProposedForTheModelCall,
        RefusalNoticeAsked;
import 'package:is_content_id/is_content_id.dart' show ObjectId;

import 'approval.dart' show ActionNeedingApproval;
import 'trajectory_history.dart';

/// The proposals in [history] a [RefusalNoticeAsked] is still to be written
/// for, oldest first: each model call for an answer that brought none back,
/// and each post of which nothing was sent. Read from history alone, so a
/// restarted loop asks for the ones an earlier run didn't.
///
/// None for:
/// - a summary call, which nobody in the conversation is waiting on;
/// - a post waiting on its approval card, which tells people itself. One whose
///   card wasn't posted is asked for, since nobody will be asked to approve it;
/// - an approval card, or a post saying that a model call failed: that call is
///   asked for already.
List<ObjectId> refusalNoticesOwed(List<TrajectoryEvent> history) {
  final proposals = {
    for (final event in history.whereType<ActionProposed>()) event.hash: event,
  };
  final asked = {
    for (final event in history.whereType<NoticeAsked>()) event.proposed,
  };
  final failedSteps = <int>{};
  final owed = <ObjectId>[];
  for (final event in history) {
    if (event case ModelCallEndedUnanswered(:final proposed)) {
      final call = proposals[proposed];
      if (call == null || !call.asksTheModel) continue;
      failedSteps.add(call.place.step);
      owed.add(proposed);
    } else if (event case PostEnded(
      arrival: PostArrival.notSent,
      :final proposed,
    )) {
      final post = proposals[proposed];
      if (post == null || failedSteps.contains(post.place.step)) continue;
      if (_mayStillBeApproved(history, event, post.place)) continue;
      owed.add(proposed);
    }
  }
  return [
    for (final proposed in owed)
      if (!asked.contains(proposed)) proposed,
  ];
}

/// Whether the post [end] ended, proposed at [place], needs a person's approval
/// that someone may still give: its card is posted, or hasn't ended yet.
bool _mayStillBeApproved(
  List<TrajectoryEvent> history,
  PostEnded end,
  PlaceInTrajectory place,
) {
  if (end.needsApproval == null) return false;
  return switch (place) {
    final FirstProposalOfAnAction first =>
      ActionNeedingApproval.at(history, first)?.cardEnd?.notPostedBecause ==
          null,
    // Its card was posted, or nobody could have judged it.
    ProposedAgainAfterVerdict() => true,
    // Not a post's place.
    ProposedForTheModelCall() || ProposedForAnApprovalCard() => false,
  };
}
