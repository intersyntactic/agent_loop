/// Keeping a trajectory's request inside the model's context window: once
/// a final answer says the context left has fallen below a margin, the loop
/// asks the model to summarize, and later requests send that summary in
/// place of everything it covers.
///
/// The summary call is a step of its own (one model call and what it
/// caused): the model call
/// at [ProposedForTheModelCall], with no intents and no post. It sends the
/// same system prompt, tools and input as the answer that crossed the line,
/// plus that answer's output and one final user item asking for the
/// summary, so the provider's cache of that prefix carries over. Its
/// outcome entry is the summary; nothing else holds it.
library;

import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show
        ProposedAgainAfterVerdict,
        ProposedForAnIntent,
        ProposedForTheModelCall;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show FinishedModelOutput, ModelInputItem, ToolName, UserSaid;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show OneActionTool;

import 'trajectory_history.dart';

/// The final user item of a summary call.
const summaryInstruction =
    'Summarize this conversation so far, so that you can carry on from your '
    'summary alone: who is involved, what was asked and decided, what is '
    'still open, and any names, numbers or wording that must be kept '
    'exactly. Answer with the summary only, and do not call any tools: an '
    'answer that calls one is not used as a summary.';

/// What the model is shown of [history]: everything, until a summary has
/// come back; after that, the latest finished summary in place of every
/// event it covers, then each covered step a tool call of which ended since,
/// after a verdict on its approval card, then the events after its boundary.
/// Such a step is kept so the result has a call to answer: anywhere else, a
/// site's text would read as something a person said. Summary calls' own
/// markers, proposals and outputs are never part of the conversation (one
/// that ended unanswered shows nothing anyway), so they are left out either
/// way. A summary whose boundary [history] does
/// not hold is passed over rather than trusted to drop what it cannot
/// place.
List<TrajectoryEvent> requestWindow(List<TrajectoryEvent> history) {
  final conversation = [
    for (final event in history)
      if (!_isSummaryCall(event)) event,
  ];
  for (final summary in history.reversed.whereType<SummaryByAgent>()) {
    if (summary.output is! FinishedModelOutput) continue;
    final upToAt = conversation.indexWhere((e) => e.hash == summary.upTo);
    if (upToAt < 0) continue;
    final covered = conversation.sublist(0, upToAt + 1);
    final since = conversation.sublist(upToAt + 1);
    return [summary, ..._stepsEndedSince(since, covered), ...since];
  }
  return conversation;
}

/// The events of each step in [covered] a tool call of which was proposed
/// again in [since] and has ended there for good: the model call, its answer,
/// and the tool actions and cards it led to.
Iterable<TrajectoryEvent> _stepsEndedSince(
  List<TrajectoryEvent> since,
  List<TrajectoryEvent> covered,
) {
  final ended = {
    for (final event in since)
      if (event case ToolActionEnded(needsApproval: false, :final proposed))
        proposed,
  };
  final steps = {
    for (final event in since)
      if (event
          case ActionProposed(
            :final hash,
            place: ProposedAgainAfterVerdict(
              first: ProposedForAnIntent(:final step),
            ),
          )
          when ended.contains(hash))
        step,
  };
  final proposed = {
    for (final event in covered)
      if (event case ActionProposed(:final hash, :final place)
          when steps.contains(place.step))
        hash,
  };
  return covered.where(
    (event) => switch (event) {
      ActionProposed(:final hash) => proposed.contains(hash),
      SaidByAgent(proposed: final of) ||
      ToolActionEnded(proposed: final of) ||
      ApprovalCardEnded(proposed: final of) => proposed.contains(of),
      SaidByUser() ||
      ModelCallEndedUnanswered() ||
      PostEnded() ||
      SummaryByAgent() ||
      SummaryAsked() ||
      NoticeAsked() ||
      NoticeEnded() ||
      ShownMessageJudgedByUser() ||
      TrajectoryStarted() => false,
    },
  );
}

/// Whether [event] belongs to a summary call rather than the conversation.
bool _isSummaryCall(TrajectoryEvent event) => switch (event) {
  SummaryAsked() || SummaryByAgent() => true,
  ActionProposed(purpose: ProposalPurpose.askTheModelForASummary) => true,
  SaidByUser() ||
  SaidByAgent() ||
  ModelCallEndedUnanswered() ||
  ToolActionEnded() ||
  PostEnded() ||
  ActionProposed() ||
  ShownMessageJudgedByUser() ||
  ApprovalCardEnded() ||
  NoticeAsked() ||
  NoticeEnded() ||
  TrajectoryStarted() => false,
};

/// The latest answer in [history]'s [requestWindow] when it left less than
/// [margin] tokens of the model's context window and no summary has been
/// asked for up to it yet: the next request would carry its context, its
/// own output and whatever is said next. Null when there is room, or when
/// the driver did not report the counts to tell, which it does only on a
/// model output that calls no tools.
SaidByAgent? outputOverTheLine(List<TrajectoryEvent> history, int margin) {
  final latest = requestWindow(history).whereType<SaidByAgent>().lastOrNull;
  if (latest == null) return null;
  final usage = latest.output.usage;
  final window = usage?.contextWindow;
  if (usage == null || window == null) return null;
  if (window - usage.context - usage.output >= margin) return null;
  final asked = history.any(
    (e) => e is SummaryAsked && e.asked.upTo == latest.hash,
  );
  return asked ? null : latest;
}

/// The summary call's input: [history]'s window up to and including
/// [upTo], as the answer that produced [upTo] sent it plus its output, then
/// [summaryInstruction]. Null when [upTo] is not in the window.
({List<TrajectoryEvent> covered, List<ModelInputItem> input})? summaryRequest(
  List<TrajectoryEvent> history,
  ObjectId upTo, {
  required Map<ToolName, OneActionTool> tools,
}) {
  final window = requestWindow(history);
  final upToAt = window.indexWhere((e) => e.hash == upTo);
  if (upToAt < 0) return null;
  final covered = window.sublist(0, upToAt + 1);
  return (
    covered: covered,
    input: [
      ...trajectoryInput(covered, tools: tools),
      const UserSaid(summaryInstruction),
    ],
  );
}
