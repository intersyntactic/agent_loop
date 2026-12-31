/// A trajectory's history as the loop actually sees it, live: the user's
/// own messages arrive as `event-admitted-to-mission` entries (the docking
/// station's own kind), never on the loop's chain; the loop's own entries,
/// its proposals and summary markers, are read off its chain; this reads
/// both, merged in logbook order.
///
/// A prior answer of the agent's is read from the flight director's
/// outcome of the model call that produced it ([SaidByAgent]): a loop
/// writes no copy of it.
///
/// A summary call (lib/src/history_compaction.dart) is a step of its own:
/// its [HistorySummaryAsked] marker arrives as [SummaryAsked], its proposal
/// as an [ActionProposed] for [ProposalPurpose.askTheModelForASummary], and
/// its output as a [SummaryByAgent], never a [SaidByAgent].
library;

import 'dart:async';
import 'dart:convert' show utf8;

import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show
        Action,
        AskTheModelAction,
        ChangeClosedApprovalCardAction,
        FetchAction,
        MakeWebRequestsAction,
        PostAction,
        PostApprovalCardAction,
        ReadAction,
        ReadBytesAction,
        RunAction,
        WriteAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show
        ActionProposedByAgentLoop,
        HistorySummaryAsked,
        PlaceInTrajectory,
        FirstProposalOfAnAction,
        ProposedAgainAfterVerdict,
        ProposedForAnApprovalCard,
        ProposedForAnIntent,
        ProposedForTheModelCall,
        ProposedForThePost,
        RefusalNoticeAsked;
import 'package:is_docking_station_entries/is_docking_station_entries.dart'
    show
        DockingStationEntryKind,
        MessageSaidAdmitted,
        SaidOnTrajectory,
        SaidStartsTrajectory,
        ShownMessageJudgedOnTrajectory,
        decodeDecision;
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show MessageSaid, ShownMessageJudged, WhetherSaidByAPerson;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        AddressInExternalSystem,
        PostContent,
        PostedMessage,
        ServerAssignedMessageId,
        VerdictOnShownMessage;
import 'package:checked_json/checked_json.dart'
    show JsonObject, VouchedJsonValue;
import 'package:is_flight_rules/is_flight_rules.dart' show TrajectoryMakeup;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_client/is_logbook_client.dart'
    show CaughtUp, Entry, LogbookReader;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show Kind;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show
        CalledToolName,
        CutOffModelOutput,
        FinishedModelOutput,
        ModelOutput,
        ProposedToolCalls,
        ToolCall,
        ToolFailed,
        ToolRan,
        ToolRefused;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show NothingRan, Outcome, Ran, StoppedPartway;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show
        AgentCalledTools,
        AgentSaid,
        ModelInputItem,
        ToolAnswered,
        ToolName,
        ToolResult,
        UserSaid;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show ActorId, EntryId, TrajectoryId;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show OneActionTool, ProposalCheck;

import 'approval.dart';
import 'history_compaction.dart' show outputOverTheLine, requestWindow;
import 'kind_the_loop_writes.dart';
import 'outcome_body.dart';
import 'post.dart' show emptyPostNotice;
import 'proposes_at_next_place.dart' show EntryUnreadable;
import 'tool_calls.dart';

/// What [followTrajectoryHistory] hands on: each [TrajectoryEvent] in
/// order, and one [CaughtUpWithTrajectory] once the backlog has been read.
sealed class TrajectoryFeedItem {
  const TrajectoryFeedItem();
}

/// The backlog is read: every item before this one had already happened
/// when the loop started; every item after it is live.
final class CaughtUpWithTrajectory extends TrajectoryFeedItem {
  const CaughtUpWithTrajectory();
}

/// One event in a trajectory's history, in the order it actually happened:
/// [SaidByUser] (an admitted message), [SaidByAgent] (the model's output to
/// a call the loop proposed), [ToolActionEnded] (a tool's action the loop
/// proposed), [ActionProposed] (a proposal this loop wrote) or
/// [SummaryAsked] (a summary marker this loop wrote), among others.
sealed class TrajectoryEvent extends TrajectoryFeedItem {
  const TrajectoryEvent({required this.hash});

  /// The logbook entry this event was read from: what a
  /// [ModelRequestFromPieces.builtFrom] names for it.
  final ObjectId hash;
}

/// A message the docking station admitted, read from its
/// `event-admitted-to-mission` entry, never from a turn: [startsTurn] is
/// whether the turn rule said the agent should answer it, false for
/// something admitted as context only.
final class SaidByUser extends TrajectoryEvent {
  const SaidByUser({
    required super.hash,
    required this.author,
    required this.text,
    required this.startsTurn,
    required this.address,
    required this.byAPerson,
  });

  final ActorId author;
  final String text;
  final bool startsTurn;

  /// Whether a person or a bot said it, as the module that translated it
  /// could tell. The loop counts [WhetherSaidByAPerson.notKnown] as a
  /// person.
  final WhetherSaidByAPerson byAPerson;

  /// Where this was said, in the external system it came from: a post answering
  /// this turn goes back here.
  final AddressInExternalSystem address;
}

/// Someone's [verdict] on [to], a message the agent posted, such as a press
/// of a card's button, read from its `event-admitted-to-mission` entry. It
/// can reach the logbook before the outcome that records [to] as posted,
/// since a person can press while the post's driver is still writing.
///
/// The model is shown nothing of it: whether [from] may approve anything is
/// the flight director's to say, and this alone doesn't.
final class ShownMessageJudgedByUser extends TrajectoryEvent {
  const ShownMessageJudgedByUser({
    required super.hash,
    required this.from,
    required this.to,
    required this.verdict,
  });

  final ActorId from;

  /// The id its platform's server gave the message, as the post's outcome
  /// records it.
  final ServerAssignedMessageId to;

  final VerdictOnShownMessage verdict;
}

/// The model's output to a call this loop proposed, read from the flight
/// director's outcome entry for it: [hash] is that outcome entry, which is what
/// the model's later requests were built from, and [proposed] the call it
/// answers. [output] says whether the model finished or was cut off, and what
/// the call used when the driver could tell.
final class SaidByAgent extends TrajectoryEvent {
  const SaidByAgent({
    required super.hash,
    required this.proposed,
    required this.output,
  });

  final ObjectId proposed;
  final ModelOutput output;

  String get text => output.text;
}

/// The flight director's outcome for a model call this loop proposed,
/// [proposed], when it brought back no output: the model did not run, stopped
/// partway, or the outcome does not read. The call has ended, with nothing
/// said, because [why].
final class ModelCallEndedUnanswered extends TrajectoryEvent {
  const ModelCallEndedUnanswered({
    required super.hash,
    required this.proposed,
    required this.why,
  });

  final ObjectId proposed;
  final String why;
}

/// The flight director's outcome for a tool's [action] this loop proposed,
/// [proposed], as the model hears it: [result]
/// ([ActionOfToolCall.heardFrom]).
final class ToolActionEnded extends TrajectoryEvent {
  const ToolActionEnded({
    required super.hash,
    required this.proposed,
    required this.action,
    required this.result,
    this.needsApproval = false,
  });

  final ObjectId proposed;
  final ActionOfToolCall action;
  final ToolResult result;

  /// Whether nothing ran only because a person hasn't approved it.
  final bool needsApproval;
}

/// The summary the model gave in a summary call, [proposed], which a
/// [SummaryAsked] marked first: [hash] is the flight director's outcome entry
/// for it, and [upTo] the last event it covers. Never part of the conversation
/// itself; what a request shows of it is [requestWindow]'s to decide.
final class SummaryByAgent extends TrajectoryEvent {
  const SummaryByAgent({
    required super.hash,
    required this.proposed,
    required this.output,
    required this.upTo,
  });

  final ObjectId proposed;
  final ModelOutput output;
  final ObjectId upTo;
}

/// How far a post this loop proposed got, as the flight director's
/// outcome for it says.
enum PostArrival {
  /// It ran: every message was posted.
  inFull,

  /// It stopped partway, or its outcome doesn't read: some of it may have
  /// been posted, and some not.
  maybePartway,

  /// Nothing ran: nothing was posted.
  notSent,
}

/// The flight director's outcome for a post this loop proposed,
/// [proposed]: how far it got.
final class PostEnded extends TrajectoryEvent {
  const PostEnded({
    required super.hash,
    required this.proposed,
    required this.arrival,
    this.needsApproval,
  });

  final ObjectId proposed;
  final PostArrival arrival;

  /// The post itself, to propose again, when nothing was posted only
  /// because a person hasn't approved it; null otherwise.
  final PostAction? needsApproval;
}

/// The flight director's outcome for an approval card this loop proposed,
/// [proposed]: the messages it was [posted] as, or why it wasn't.
final class ApprovalCardEnded extends TrajectoryEvent {
  const ApprovalCardEnded.posted({
    required super.hash,
    required this.proposed,
    required this.posted,
  }) : notPostedBecause = null;

  /// Not posted in full, because [why]. One that stopped partway may show in
  /// the conversation, but the flight director counts no verdict on it.
  const ApprovalCardEnded.notPosted({
    required super.hash,
    required this.proposed,
    required String why,
  }) : posted = const {},
       notPostedBecause = why;

  final ObjectId proposed;
  final Set<ServerAssignedMessageId> posted;
  final String? notPostedBecause;
}

/// A [HistorySummaryAsked] marker, read back off the loop's own chain.
final class SummaryAsked extends TrajectoryEvent {
  const SummaryAsked({required super.hash, required this.asked});

  final HistorySummaryAsked asked;
}

/// A [RefusalNoticeAsked] this loop wrote, read back off its own chain: it
/// asked for the conversation to be told that [proposed] came to nothing.
final class NoticeAsked extends TrajectoryEvent {
  const NoticeAsked({required super.hash, required this.proposed});

  final ObjectId proposed;
}

/// The outcome of the notice asked for by the entry [asked]. The notice is the
/// flight director's words, so the model is never shown it as its own.
final class NoticeEnded extends TrajectoryEvent {
  const NoticeEnded({
    required super.hash,
    required this.asked,
    required this.posted,
  });

  final ObjectId asked;

  /// Whether it was posted in full, as far as its outcome says.
  final bool posted;
}

/// What a proposal is for, as far as the loop tells them apart: a model
/// call is either answering the conversation or summarizing it.
enum ProposalPurpose {
  askTheModel,
  askTheModelForASummary,
  toolAction,
  post,
  approvalCard,
  other,
}

/// An action this loop proposed: [place] is the place it named, and
/// [purpose] what it is for. A replayed history needs both: whether a message
/// was already answered, whether a tool call was already run, and which
/// step the next proposal starts.
final class ActionProposed extends TrajectoryEvent {
  const ActionProposed({
    required super.hash,
    required this.place,
    required this.purpose,
  });

  final PlaceInTrajectory place;
  final ProposalPurpose purpose;

  bool get asksTheModel => purpose == ProposalPurpose.askTheModel;
}

/// The admission that started this trajectory, and the [makeup] it was
/// admitted with: the tools its model is given. What its calls go out as
/// is the flight director's to decide at each call, from the live rules.
final class TrajectoryStarted extends TrajectoryEvent {
  const TrajectoryStarted({required super.hash, required this.makeup});

  final TrajectoryMakeup makeup;

  /// The trajectory's id: the hash of the admission that started it, never
  /// the loop's own chain root, which is its loop user's assignment.
  TrajectoryId get trajectory => TrajectoryId.parse(hash.hex)!;
}

final _proposedKind = KindTheLoopWrites.actionProposed.kind;
final _summaryAskedKind = KindTheLoopWrites.historySummaryAsked.kind;
final _noticeAskedKind = KindTheLoopWrites.refusalNoticeAsked.kind;
final _outcomeKind = Kind.outcomeOfProposedAction;

/// The kinds [followTrajectoryHistory] subscribes to.
final _historyKinds = {
  _summaryAskedKind,
  _noticeAskedKind,
  DockingStationEntryKind.eventAdmittedToMission,
  _proposedKind,
  _outcomeKind,
};

/// Every kind the loop reads from the logbook: its assignment
/// ([findTrajectoryRoot]), its trajectory's history, and the outcomes
/// [followResults] hands on. The logbook's sender table must grant its loop
/// user these in a `reads:` line, or every read is refused.
final Set<Kind> kindsTheLoopReads = {
  Kind.usersAssignedToTrajectory,
  ..._historyKinds,
};

/// Every event on [trajectory], live, in logbook order: the loop's own
/// summary markers and proposals, and every `MessageSaid` and
/// `ShownMessageJudged` the docking station admitted to it. trajectory_runner's feed hands each loop only its
/// own trajectory, but the logbook itself grants reads by kind, never by
/// trajectory, so each entry is kept only when it is this one's: a
/// proposal or marker when the service
/// says its chain is [trajectory]'s, an admission when it names
/// [trajectory] (or, starting one, is it). An admission whose reading is
/// neither (a join, a change) is skipped: this loop has nothing
/// to render for it yet.
///
/// The relay's raw events are not subscribed to: what the loop needs of an
/// event is in its admission, and a raw event's kind is its source's.
///
/// The loop's own proposals arrive too, each as an [ActionProposed], and
/// the flight director's outcome of each: an outcome answering a proposal that
/// asked the model, if the model ran, becomes a [SaidByAgent], or a
/// [SummaryByAgent] when a [HistorySummaryAsked] marker named its step
/// first. A proposal the flight director could not read as one is skipped.
///
/// Built with [Stream.expand] rather than `async*`: an `async*` generator's
/// own cancel waits for its next yield, which never comes while a live
/// subscription is idle; `expand` passes a cancel straight through to
/// [LogbookReader.subscribe].
Stream<TrajectoryFeedItem> followTrajectoryHistory(
  LogbookReader reader, {
  required TrajectoryId trajectory,
}) {
  // Each model call proposed, with the last event it summarizes; null for
  // an answer. Each proposal's own action reads its outcome.
  final modelCalls = <EntryId, ({AskTheModelAction action, ObjectId? upTo})>{};
  final toolActions = <EntryId, ActionOfToolCall>{};
  final posts = <EntryId, PostAction>{};
  final cards = <EntryId, PostApprovalCardAction>{};
  final noticesAsked = <EntryId>{};
  // Each summary marker's step, to the last event it summarizes.
  final summariesAsked = <int, ObjectId>{};
  return reader.subscribe(kinds: _historyKinds).expand((item) {
    final Entry entry;
    switch (item) {
      case CaughtUp():
        return const [CaughtUpWithTrajectory()];
      case Entry():
        entry = item;
    }
    if (entry.kind == _proposedKind) {
      if (entry.trajectory != trajectory) return const [];
      if (ActionProposedByAgentLoop.read(_text(entry.body))
          case ActionProposedByAgentLoop(:final place, :final action)) {
        final id = entry.entryId;
        final upTo = place is ProposedForTheModelCall
            ? summariesAsked[place.step]
            : null;
        final ProposalPurpose purpose;
        switch (action) {
          case final AskTheModelAction call:
            modelCalls[id] = (action: call, upTo: upTo);
            purpose = upTo != null
                ? ProposalPurpose.askTheModelForASummary
                : ProposalPurpose.askTheModel;
          case FetchAction() ||
              MakeWebRequestsAction() ||
              RunAction() ||
              ReadAction() ||
              ReadBytesAction() ||
              WriteAction():
            switch (ActionOfToolCall.of(action)) {
              case final tool?:
                toolActions[id] = tool;
                purpose = ProposalPurpose.toolAction;
              case null:
                purpose = ProposalPurpose.other;
            }
          case final PostAction post:
            posts[id] = post;
            purpose = ProposalPurpose.post;
          case final PostApprovalCardAction card:
            cards[id] = card;
            purpose = ProposalPurpose.approvalCard;
          case ChangeClosedApprovalCardAction():
            purpose = ProposalPurpose.other;
        }
        return [ActionProposed(hash: entry.id, place: place, purpose: purpose)];
      }
      return const [];
    }
    if (entry.kind == _outcomeKind) {
      if (_toolActionEndIn(entry.body, toolActions) case (
        :final proposed,
        :final action,
        :final result,
        :final needsApproval,
      )) {
        return [
          ToolActionEnded(
            hash: entry.id,
            proposed: proposed,
            action: action,
            result: result,
            needsApproval: needsApproval,
          ),
        ];
      }
      if (_postEndIn(entry.body, posts) case (
        :final proposed,
        :final arrival,
        :final needsApproval,
      )) {
        return [
          PostEnded(
            hash: entry.id,
            proposed: proposed,
            arrival: arrival,
            needsApproval: needsApproval,
          ),
        ];
      }
      if (_cardEndIn(entry, cards) case final ended?) return [ended];
      if (_noticeEndIn(entry, noticesAsked) case final ended?) return [ended];
      return switch (_modelCallEndIn(entry.body, modelCalls)) {
        null => const [],
        (:final proposed, outcome: Ran(:final output), upTo: null) => [
          SaidByAgent(hash: entry.id, proposed: proposed, output: output),
        ],
        (:final proposed, outcome: Ran(:final output), :final upTo?) => [
          SummaryByAgent(
            hash: entry.id,
            proposed: proposed,
            output: output,
            upTo: upTo,
          ),
        ],
        (:final proposed, :final outcome, upTo: _) => [
          ModelCallEndedUnanswered(
            hash: entry.id,
            proposed: proposed,
            why: switch (outcome) {
              NothingRan(:final why) => why,
              StoppedPartway(:final why) => 'stopped partway: $why',
              Ran() || null => "its outcome couldn't be read",
            },
          ),
        ],
      };
    }
    if (entry.kind == _noticeAskedKind) {
      if (entry.trajectory != trajectory) return const [];
      final asked = RefusalNoticeAsked.decode(entry.body);
      if (asked == null) return const [];
      noticesAsked.add(entry.entryId);
      return [
        NoticeAsked(
          hash: entry.id,
          proposed: ObjectId.parse(asked.proposed.hex)!,
        ),
      ];
    }
    if (entry.kind == _summaryAskedKind) {
      if (entry.trajectory != trajectory) return const [];
      // Without its marker, a summary call's output would read as an
      // ordinary answer, so a marker the loop can't read stops the follower,
      // as an unreadable admission does.
      final asked =
          HistorySummaryAsked.decode(entry.body) ??
          (throw EntryUnreadable(
            'summary marker ${entry.id.hex} does not read as a '
            '${HistorySummaryAsked.shapeName}',
          ));
      summariesAsked[asked.step] = asked.upTo;
      return [SummaryAsked(hash: entry.id, asked: asked)];
    }
    final decision = decodeDecision(entry.kind, entry.body);
    if (decision == null) {
      // Only admissions reach here, so this one is in a format the loop
      // can't read. A follower stops on one, as is_docking_station_api
      // says, rather than answer on a history missing it.
      throw EntryUnreadable(
        'admission ${entry.id.hex} does not read as a docking station '
        'decision',
      );
    }
    if (decision case ShownMessageJudgedOnTrajectory(
      trajectory: final on,
      translatedEvent: ShownMessageJudged(
        :final from,
        :final to,
        :final verdict,
      ),
    )) {
      return [
        if (on == trajectory)
          ShownMessageJudgedByUser(
            hash: entry.id,
            from: from,
            to: to,
            verdict: verdict,
          ),
      ];
    }
    if (decision is! MessageSaidAdmitted) return const [];
    final onThisTrajectory = switch (decision) {
      SaidStartsTrajectory() =>
        TrajectoryId.startedBy(entry.entryId) == trajectory,
      SaidOnTrajectory(trajectory: final on) => on == trajectory,
    };
    if (!onThisTrajectory) return const [];
    return [
      if (decision case SaidStartsTrajectory(:final trajectoryMakeup))
        _startedWith(entry.id, trajectoryMakeup),
      if (decision case MessageSaidAdmitted(
        translatedEvent: MessageSaid(
          :final node,
          :final addressInExternalSystem,
          :final byAPerson,
        ),
        :final startsTurn,
      ))
        SaidByUser(
          hash: entry.id,
          author: node.author,
          text: node.text.text,
          startsTurn: startsTurn,
          address: addressInExternalSystem,
          byAPerson: byAPerson,
        ),
    ];
  });
}

/// The admission [hash] started this trajectory with [makeup], read once,
/// strictly, as [TrajectoryMakeup]. One that doesn't read stops the feed,
/// as an admission that doesn't decode does: the loop can't say which
/// tools its model is given. Each given tool is read unchecked, since
/// [runnableTools] decides which of them the loop runs.
///
/// Vouched for as written by no sender, so a refusal may repeat its text:
/// only the docking station writes an admission, and it copies the makeup
/// whole from its operator's file, so no relayed event or sender wrote any
/// part of it. A sender picks only which makeup, by the mission's address.
TrajectoryStarted _startedWith(ObjectId hash, JsonObject makeup) {
  try {
    return TrajectoryStarted(
      hash: hash,
      makeup: TrajectoryMakeup.fromJson(
        VouchedJsonValue.notWrittenBySender(makeup),
        check: ProposalCheck.none,
      ),
    );
  } on FormatException catch (e) {
    throw EntryUnreadable(
      'admission ${hash.hex} started the trajectory with a makeup that '
      'does not read: ${e.message}',
    );
  }
}

/// The end of one of [modelCalls] in [body], an outcome entry's: the call
/// it answers, the model's output, or null when the model did not run or
/// stopped partway, and
/// the last event the call summarizes, null for an answer. Null for an
/// outcome of anything else. An outcome whose result does not decode ends
/// its call too, with no output.
({ObjectId proposed, Outcome<ModelOutput>? outcome, ObjectId? upTo})?
_modelCallEndIn(
  List<int> body,
  Map<EntryId, ({AskTheModelAction action, ObjectId? upTo})> modelCalls,
) {
  final outcome = readOutcomeBody(_text(body));
  if (outcome == null) return null;
  final call = modelCalls[outcome.proposed];
  if (call == null) return null;
  final proposed = ObjectId.parse(outcome.proposed.hex)!;
  final upTo = call.upTo;
  if (outcome case ReadableOutcome(:final result)) {
    try {
      return (
        proposed: proposed,
        outcome: call.action.outcomeFromJson(result),
        upTo: upTo,
      );
    } on FormatException {
      // Ends its call with no output, as an unreadable result does below.
    }
  }
  return (proposed: proposed, outcome: null, upTo: upTo);
}

/// The end of one of [toolActions] in [body], an outcome entry's: the
/// action it answers, and what the model hears about it. Null for an
/// outcome of anything else.
({
  ObjectId proposed,
  ActionOfToolCall action,
  ToolResult result,
  bool needsApproval,
})?
_toolActionEndIn(List<int> body, Map<EntryId, ActionOfToolCall> toolActions) {
  final outcome = readOutcomeBody(_text(body));
  if (outcome == null) return null;
  final action = toolActions[outcome.proposed];
  if (action == null) return null;
  final result = switch (outcome) {
    ReadableOutcome(:final result) => result,
    UnreadableOutcome() => null,
  };
  return (
    proposed: ObjectId.parse(outcome.proposed.hex)!,
    action: action,
    result: action.heardFrom(result),
    needsApproval: needsApproval(action.action, result),
  );
}

/// The end of one of [cards] that [entry], an outcome, records; null for an
/// outcome of anything else.
ApprovalCardEnded? _cardEndIn(
  Entry entry,
  Map<EntryId, PostApprovalCardAction> cards,
) {
  final outcome = readOutcomeBody(_text(entry.body));
  if (outcome == null) return null;
  final card = cards[outcome.proposed];
  if (card == null) return null;
  final proposed = ObjectId.parse(outcome.proposed.hex)!;
  ApprovalCardEnded notPosted(String why) =>
      ApprovalCardEnded.notPosted(hash: entry.id, proposed: proposed, why: why);
  if (outcome case ReadableOutcome(:final result)) {
    try {
      return switch (card.outcomeFromJson(result)) {
        Ran(output: [_, ...] && final List<PostedMessage> output) =>
          ApprovalCardEnded.posted(
            hash: entry.id,
            proposed: proposed,
            posted: {for (final message in output) message.id},
          ),
        Ran() => notPosted('it was posted as no message'),
        NothingRan(:final why) => notPosted(why),
        StoppedPartway(:final why) => notPosted('it stopped partway: $why'),
      };
    } on FormatException {
      // Not posted as far as anyone can tell, as an unreadable result below.
    }
  }
  return notPosted("its outcome couldn't be read");
}

/// The end of one of [posts] in [body], an outcome entry's: the post it
/// answers, and how far it got. Null for an outcome of anything else.
({ObjectId proposed, PostArrival arrival, PostAction? needsApproval})?
_postEndIn(List<int> body, Map<EntryId, PostAction> posts) {
  final outcome = readOutcomeBody(_text(body));
  if (outcome == null) return null;
  final post = posts[outcome.proposed];
  if (post == null) return null;
  final result = switch (outcome) {
    ReadableOutcome(:final result) => result,
    UnreadableOutcome() => null,
  };
  if (result == null) {
    return (
      proposed: ObjectId.parse(outcome.proposed.hex)!,
      arrival: PostArrival.maybePartway,
      needsApproval: null,
    );
  }
  final PostArrival arrival;
  try {
    arrival = switch (post.outcomeFromJson(result)) {
      Ran() => PostArrival.inFull,
      StoppedPartway() => PostArrival.maybePartway,
      NothingRan() => PostArrival.notSent,
    };
  } on FormatException {
    return (
      proposed: ObjectId.parse(outcome.proposed.hex)!,
      arrival: PostArrival.maybePartway,
      needsApproval: null,
    );
  }
  return (
    proposed: ObjectId.parse(outcome.proposed.hex)!,
    arrival: arrival,
    needsApproval: needsApproval(post, result) ? post : null,
  );
}

/// The end in [entry], an outcome's, of one of the notices [asked] for; null
/// for an outcome of anything else. A notice is sent as a post is, so its
/// outcome reads as a post's.
NoticeEnded? _noticeEndIn(Entry entry, Set<EntryId> asked) {
  final outcome = readOutcomeBody(_text(entry.body));
  if (outcome == null || !asked.contains(outcome.proposed)) return null;
  var posted = false;
  if (outcome case ReadableOutcome(:final result)) {
    try {
      // One that ran but was posted as no message shows nothing.
      posted = switch (_aPost.outcomeFromJson(result)) {
        Ran(output: [_, ...]) => true,
        Ran() || StoppedPartway() || NothingRan() => false,
      };
    } on FormatException {
      // Not known to be posted.
    }
  }
  return NoticeEnded(
    hash: entry.id,
    asked: ObjectId.parse(outcome.proposed.hex)!,
    posted: posted,
  );
}

/// Any post: every post's outcome reads alike.
final _aPost = PostAction(PostContent(text: emptyPostNotice));

/// What the next post opens with, from how the latest post in [history]
/// got on: null when it arrived in full or there is none, and when a notice
/// already told the conversation that it wasn't sent. A fixed sentence, never the flight director's reason, which goes only to the logbook.
String? noticeOfPreviousPost(List<TrajectoryEvent> history) {
  final end = _endOfNewestPost(history);
  return switch (end?.arrival) {
    null || PostArrival.inFull => null,
    PostArrival.notSent when _waits(history, end!) =>
      '⚠️ My previous message is waiting for someone to approve it.',
    PostArrival.maybePartway =>
      '⚠️ My previous message may not have arrived in full.',
    PostArrival.notSent when _toldByNotice(history, end!) => null,
    PostArrival.notSent => "⚠️ My previous message wasn't sent.",
  };
}

/// Whether a notice was posted about the step whose post [end] ended: about
/// that post, or about the failed model call it was to tell of.
bool _toldByNotice(List<TrajectoryEvent> history, PostEnded end) {
  final step = _proposalOf(history, end.proposed)?.place.step;
  if (step == null) return false;
  final posted = {
    for (final ended in history.whereType<NoticeEnded>())
      if (ended.posted) ended.asked,
  };
  return history.whereType<NoticeAsked>().any(
    (asked) =>
        posted.contains(asked.hash) &&
        _proposalOf(history, asked.proposed)?.place.step == step,
  );
}

/// The latest end in [history] of the post first proposed last. An older
/// post tried again after a verdict can end after a newer one did.
PostEnded? _endOfNewestPost(List<TrajectoryEvent> history) {
  PostEnded? newest;
  var newestStep = -1;
  for (final end in history.whereType<PostEnded>()) {
    final step = _proposalOf(history, end.proposed)?.place.step ?? newestStep;
    if (step < newestStep) continue;
    newest = end;
    newestStep = step;
  }
  return newest;
}

/// Whether the post [end] ended still waits for a person's approval, its
/// card posted.
bool _waits(List<TrajectoryEvent> history, PostEnded end) {
  if (end.needsApproval == null) return false;
  final first = _proposalOf(history, end.proposed)?.place.first;
  if (first == null) return false;
  final cardEnd = ActionNeedingApproval.at(history, first)?.cardEnd;
  return cardEnd != null && cardEnd.notPostedBecause == null;
}

/// The proposal in [history] written as [hash].
ActionProposed? _proposalOf(List<TrajectoryEvent> history, ObjectId hash) =>
    history
        .whereType<ActionProposed>()
        .where((e) => e.hash == hash)
        .firstOrNull;

extension on PlaceInTrajectory {
  /// Where the action proposed here was first proposed; null for a model
  /// call and an approval card, which are proposed once.
  FirstProposalOfAnAction? get first => switch (this) {
    final FirstProposalOfAnAction first ||
    ProposedAgainAfterVerdict(:final first) => first,
    ProposedForTheModelCall() || ProposedForAnApprovalCard() => null,
  };
}

/// An entry's body as the text the flight director's readers take; a body that
/// is not UTF-8 reads as text they then refuse, rather than throwing here.
String _text(List<int> body) => utf8.decode(body, allowMalformed: true);

/// [history], oldest first, as a model request's items: one per message
/// and answer. A [SummaryByAgent] is a user turn standing in for what it
/// covers, so pass a [requestWindow], never a whole history once a summary
/// exists. An answer goes where the call it answers was proposed, not
/// where its outcome arrived, so a message admitted while the model was
/// answering comes after that answer, as the model saw it.
///
/// An answer that calls tools is followed by one answer per call, in the
/// order it made them: its action's result, why it can't run, or that it was
/// never run. [tools] are the trajectory's, by name. An action's result that
/// a model call was already sent in an earlier turn (before the latest
/// message that starts one) goes as [shortenedEarlierResult]: the model has
/// answered with it. One that ended after a new message arrived, before
/// any model call saw it, goes whole.
List<ModelInputItem> trajectoryInput(
  List<TrajectoryEvent> history, {
  required Map<ToolName, OneActionTool> tools,
}) {
  final outputs = {
    for (final event in history)
      if (event case SaidByAgent(:final proposed, :final output))
        proposed: output,
  };
  final sentInAnEarlierTurn = _toolResultsSentInAnEarlierTurn(history);
  final endingOfferedAt = _endingTheTurnOffered(history).offeredAt;
  ToolResult answer(
    ObjectId proposal,
    int step,
    List<ToolCall> calls,
    int index,
  ) {
    final call = calls[index];
    if (callsEndTurnWithoutPosting(call) &&
        endingOfferedAt.contains(proposal)) {
      return calls.length == 1 ? turnEndedWithoutPosting : endTurnNotAlone;
    }
    final result = _answerTo(history, step, index, call, tools);
    final ended = _callEnd(history, _callPlace(step, index));
    return ended != null && sentInAnEarlierTurn.contains(ended.hash)
        ? shortenedEarlierResult(
            result,
            tool: call.name,
            step: step,
            action: ended.action,
          )
        : result;
  }

  return [
    for (final event in history)
      ...switch (event) {
        SaidByUser(:final text) => [UserSaid(text)],
        ActionProposed(asksTheModel: true, :final hash, :final place) => [
          if (outputs[hash] case final output?)
            ...switch (output) {
              FinishedModelOutput() ||
              CutOffModelOutput() => [AgentSaid(shownText(output))],
              ProposedToolCalls(
                :final text,
                :final calls,
                :final continuation,
              ) =>
                [
                  AgentCalledTools(
                    text: text,
                    calls: calls,
                    continuation: continuation,
                  ),
                  for (final (i, call) in calls.indexed)
                    ToolAnswered(
                      callId: call.id,
                      result: answer(hash, place.step, calls, i),
                    ),
                ],
            },
        ],
        SummaryByAgent(:final output) => [
          UserSaid('$_summaryLead${output.text}'),
        ],
        ToolActionEnded() when _endedAfterVerdict(history, event) != null => [
          UserSaid(_toldAfterVerdict(history, event)),
        ],
        final ApprovalCardEnded end => [
          if (_toldOfUnpostedCard(history, end) case final told?)
            UserSaid(told),
        ],
        final PostEnded end => [
          if (_toldOfPostTriedAgain(history, end) case final told?)
            UserSaid(told),
        ],
        ActionProposed() ||
        SaidByAgent() ||
        ModelCallEndedUnanswered() ||
        ToolActionEnded() ||
        SummaryAsked() ||
        ShownMessageJudgedByUser() ||
        NoticeAsked() ||
        NoticeEnded() ||
        TrajectoryStarted() => const [],
      },
  ];
}

/// Where [end]'s action was first proposed, when [end] settles a proposal
/// made after a verdict on its approval card; null for any other end, and
/// for one that still needs approval.
FirstProposalOfAnAction? _endedAfterVerdict(
  List<TrajectoryEvent> history,
  ToolActionEnded end,
) {
  final place = _proposalOf(history, end.proposed)?.place;
  return !end.needsApproval && place is ProposedAgainAfterVerdict
      ? place.first
      : null;
}

/// Tells the model, where it happened, that a call which waited for
/// approval has [end]ed. The result itself goes only where the call is
/// answered, since it can hold a site's or a program's text, which must
/// never read as something a person said. It says nothing of the verdict,
/// which may be forged or from someone who may not approve.
String _toldAfterVerdict(List<TrajectoryEvent> history, ToolActionEnded end) {
  final step = _endedAfterVerdict(history, end)!.step;
  final how = switch (end.result) {
    ToolRan() => 'it ran',
    ToolFailed() => 'it failed, and may have partly run',
    ToolRefused() => 'it was refused, and nothing ran',
  };
  return '[From the program that runs you, not from a person: the tool call '
      'you made at step $step, which was waiting for approval, was tried '
      'again: $how. Its result now stands where that call is answered.]';
}

/// Tells the model, where it happened, that the card for a post of the
/// loop's own wasn't posted; null for a card that was, and for a tool call's,
/// which the call's answer tells of. It gives no reason, since a reason can
/// hold a platform's text, which must never read as something a person said.
String? _toldOfUnpostedCard(
  List<TrajectoryEvent> history,
  ApprovalCardEnded end,
) {
  if (end.notPostedBecause == null) return null;
  if (_proposalOf(history, end.proposed)?.place case ProposedForAnApprovalCard(
    first: ProposedForThePost(:final step),
  )) {
    return _toldOfPost(
      step,
      "the card asking for it wasn't posted. The post wasn't sent, and nobody "
      'will be asked to approve it',
    );
  }
  return null;
}

/// Tells the model, where it happened, that a post tried again after a
/// verdict didn't arrive in full; null for any other end of a post. Like
/// [_toldOfUnpostedCard], it gives no reason.
String? _toldOfPostTriedAgain(List<TrajectoryEvent> history, PostEnded end) {
  final step = _postEndedAfterVerdict(history, end)?.step;
  if (step == null) return null;
  return switch (end.arrival) {
    PostArrival.inFull => null,
    PostArrival.maybePartway => _toldOfPost(
      step,
      'it was tried again after someone answered the card. It may not have '
      'arrived in full',
    ),
    PostArrival.notSent => _toldOfPost(
      step,
      'it was tried again after someone answered the card. It was refused, '
      "and wasn't sent",
    ),
  };
}

String _toldOfPost(int step, String how) =>
    '[From the program that runs you, not from a person: the post for '
    "step $step needed a person's approval, and $how.]";

/// Where [end]'s post was first proposed, when [end] settles a proposal made
/// after a verdict on its approval card; null for any other end, and for one
/// that still needs approval.
FirstProposalOfAnAction? _postEndedAfterVerdict(
  List<TrajectoryEvent> history,
  PostEnded end,
) {
  final place = _proposalOf(history, end.proposed)?.place;
  return end.needsApproval == null && place is ProposedAgainAfterVerdict
      ? place.first
      : null;
}

/// Leads a summary's text, so the model reads it as its own earlier notes
/// rather than something the user just said.
const _summaryLead = 'Your summary of this conversation before this point:\n\n';

/// The tool action ends in [history] that a model call came after, before the
/// latest message that starts a turn: each was sent to the model whole.
Set<ObjectId> _toolResultsSentInAnEarlierTurn(List<TrajectoryEvent> history) {
  final currentTurnFrom = history.lastIndexWhere(
    (e) => e is SaidByUser && e.startsTurn,
  );
  final ended = <ObjectId>{};
  final sent = <ObjectId>{};
  for (final event in history.take(currentTurnFrom < 0 ? 0 : currentTurnFrom)) {
    switch (event) {
      case ToolActionEnded(:final hash):
        ended.add(hash);
      case ActionProposed(asksTheModel: true):
        sent.addAll(ended);
      case SaidByUser() ||
          SaidByAgent() ||
          ModelCallEndedUnanswered() ||
          PostEnded() ||
          SummaryByAgent() ||
          SummaryAsked() ||
          ActionProposed() ||
          ShownMessageJudgedByUser() ||
          ApprovalCardEnded() ||
          NoticeAsked() ||
          NoticeEnded() ||
          TrajectoryStarted():
        continue;
    }
  }
  return sent;
}

/// A result over this many tokens, from an earlier turn, goes as a stub.
/// The stub itself is about 40.
const shortenResultsOverTokens = 100;

/// [result], a tool's answer from an earlier turn, as the model is sent it:
/// whole when it is under [shortenResultsOverTokens] or a refusal, which
/// is short already; otherwise a stub naming [tool], [step] and its size,
/// in the same variant so the model still knows whether it ran. A stub for
/// an [action] that changes something says calling again changes it again.
/// Tokens are estimated as four characters each.
ToolResult shortenedEarlierResult(
  ToolResult result, {
  required CalledToolName tool,
  required int step,
  required ActionOfToolCall action,
}) {
  String stub(String text) => switch (action) {
    FetchOfToolCall() =>
      '[Not repeated: in an earlier turn, ${tool.asSent} at step $step '
          'returned about ${_estimatedTokens(text)} tokens. Call '
          '${tool.asSent} again if you need it.]',
    RunOfToolCall() =>
      '[Not repeated: in an earlier turn, ${tool.asSent} at step $step '
          'returned about ${_estimatedTokens(text)} tokens. Calling '
          '${tool.asSent} again runs its program again.]',
    WebRequestsOfToolCall() =>
      '[Not repeated: in an earlier turn, ${tool.asSent} at step $step '
          'answered with about ${_estimatedTokens(text)} tokens. It changes '
          'something, so calling ${tool.asSent} again would make the change '
          'again.]',
  };
  return switch (result) {
    ToolRan(:final text)
        when _estimatedTokens(text) > shortenResultsOverTokens =>
      ToolRan(stub(text)),
    ToolFailed(:final text)
        when _estimatedTokens(text) > shortenResultsOverTokens =>
      ToolFailed(stub(text)),
    ToolRan() || ToolFailed() || ToolRefused() => result,
  };
}

int _estimatedTokens(String text) => (text.length / 4).ceil();

/// What the model hears about [call], the [index]th call of [step]'s answer,
/// read against [tools]: why it can't run, its action's result once ended,
/// or [notRun].
ToolResult _answerTo(
  List<TrajectoryEvent> history,
  int step,
  int index,
  ToolCall call,
  Map<ToolName, OneActionTool> tools,
) => switch (_toolActionAt(history, _callPlace(step, index))) {
  // A call that was proposed is answered by what the log says it did, so a
  // tool dropped from the kit since never rewrites a call that ran.
  _? => switch (_callEnd(history, _callPlace(step, index))) {
    ToolActionEnded(needsApproval: true) => waitingForApproval(
      ActionNeedingApproval.at(history, _callPlace(step, index))?.cardEnd,
    ),
    final ended => ended?.result ?? notRun,
  },
  null => switch (toolCalled(call, tools)) {
    CallCannotRun(:final result) => result,
    CallRuns() => notRun,
  },
};

/// Whether the loop's next model call on [history] offers
/// [endTurnWithoutPosting]: only when the latest message that starts a
/// turn, and every message since, was said by a bot, and nothing was
/// proposed again since after someone answered its approval card. A message
/// that may be a person's ([WhetherSaidByAPerson.notKnown]) counts as one,
/// so an agent never goes quiet on a person.
bool mayEndTurnWithoutPosting(List<TrajectoryEvent> history) =>
    _endingTheTurnOffered(history).next;

/// The model calls in [history], by their proposal's hash, that were
/// offered [endTurnWithoutPosting], read as [mayEndTurnWithoutPosting]
/// read the history up to each one; and whether the next call would be.
({Set<ObjectId> offeredAt, bool next}) _endingTheTurnOffered(
  List<TrajectoryEvent> history,
) {
  var offered = false;
  final offeredAt = <ObjectId>{};
  for (final event in history) {
    switch (event) {
      case SaidByUser(startsTurn: true, :final byAPerson):
        offered = byAPerson == WhetherSaidByAPerson.saidByABot;
      case SaidByUser(:final byAPerson):
        if (byAPerson != WhetherSaidByAPerson.saidByABot) offered = false;
      case ActionProposed(asksTheModel: true, :final hash):
        if (offered) offeredAt.add(hash);
      case ActionProposed(place: ProposedAgainAfterVerdict()):
        offered = false;
      case ActionProposed() ||
          SaidByAgent() ||
          ModelCallEndedUnanswered() ||
          ToolActionEnded() ||
          PostEnded() ||
          SummaryByAgent() ||
          SummaryAsked() ||
          ShownMessageJudgedByUser() ||
          ApprovalCardEnded() ||
          NoticeAsked() ||
          NoticeEnded() ||
          TrajectoryStarted():
        continue;
    }
  }
  return (offeredAt: offeredAt, next: offered);
}

/// The calls [output] makes, or null when it makes none.
List<ToolCall>? _callsIn(ModelOutput output) => switch (output) {
  ProposedToolCalls(:final calls) => calls,
  FinishedModelOutput() || CutOffModelOutput() => null,
};

/// Where the [index]th call of [step]'s answer proposes its tool's one
/// action: each call is its own intent, and a one-action tool's action is 0.
ProposedForAnIntent _callPlace(int step, int index) =>
    ProposedForAnIntent.at(step, index, 0);

/// The tool action this loop proposed at [place] in [history], if any.
ActionProposed? _toolActionAt(
  List<TrajectoryEvent> history,
  PlaceInTrajectory place,
) => history
    .whereType<ActionProposed>()
    .where((e) => e.place == place && e.purpose == ProposalPurpose.toolAction)
    .firstOrNull;

/// The latest end in [history] of the tool action first proposed at
/// [place]: of its last proposal after a verdict when one has ended, else of
/// its first.
ToolActionEnded? _callEnd(
  List<TrajectoryEvent> history,
  ProposedForAnIntent place,
) => [
  for (final event in history)
    if (event case ActionProposed(place: final at)
        when at == place ||
            (at is ProposedAgainAfterVerdict && at.first == place))
      ?_toolActionEnd(history, event),
].lastOrNull;

/// [proposed]'s end in [history], if it has ended.
ToolActionEnded? _toolActionEnd(
  List<TrajectoryEvent> history,
  ActionProposed proposed,
) => history
    .whereType<ToolActionEnded>()
    .where((e) => e.proposed == proposed.hash)
    .firstOrNull;

/// Follows a cut-off answer's text, so neither the model nor the person
/// reads that answer as finished.
const _cutOffNote = '(This answer was cut off before it finished.)';

/// What [output] says, as both the person and the model's own history show
/// it: a cut-off answer's text is followed by [_cutOffNote].
String shownText(ModelOutput output) => switch (output) {
  CutOffModelOutput(:final text) => '$text\n\n$_cutOffNote',
  FinishedModelOutput(:final text) || ProposedToolCalls(:final text) => text,
};

/// The makeup [history]'s trajectory was admitted with, from the admission
/// that started it, or why there is none. A loop asks the model nothing
/// without one.
({TrajectoryMakeup? makeup, String? why}) admittedMakeup(
  List<TrajectoryEvent> history,
) {
  for (final event in history) {
    switch (event) {
      case TrajectoryStarted(:final makeup):
        return (makeup: makeup, why: null);
      case SaidByUser() ||
          ApprovalCardEnded() ||
          NoticeAsked() ||
          NoticeEnded() ||
          ShownMessageJudgedByUser() ||
          SaidByAgent() ||
          ModelCallEndedUnanswered() ||
          ToolActionEnded() ||
          PostEnded() ||
          SummaryByAgent() ||
          SummaryAsked() ||
          ActionProposed():
        continue;
    }
  }
  return (makeup: null, why: 'no admission started it');
}

/// Where the model call this loop proposes next sits in the conversation,
/// both counted from 0: its turn, how many messages that start a turn are
/// in [history] less one, and its step within that turn, how many model
/// calls this loop proposed since the latest of them. Null when [history]
/// has no such message. Asked before the call is proposed, since the
/// proposal reaches [history] only after its post is proposed.
({int turn, int step})? turnAndStepOfNextCall(List<TrajectoryEvent> history) {
  var started = 0;
  var calls = 0;
  for (final event in history) {
    switch (event) {
      case SaidByUser(startsTurn: true):
        started++;
        calls = 0;
      case ActionProposed(asksTheModel: true):
        calls++;
      case SaidByUser() ||
          SaidByAgent() ||
          ModelCallEndedUnanswered() ||
          ToolActionEnded() ||
          PostEnded() ||
          SummaryByAgent() ||
          SummaryAsked() ||
          ActionProposed() ||
          ShownMessageJudgedByUser() ||
          ApprovalCardEnded() ||
          NoticeAsked() ||
          NoticeEnded() ||
          TrajectoryStarted():
        continue;
    }
  }
  return started == 0 ? null : (turn: started - 1, step: calls);
}

/// The message a loop started on [history] still owes an answer: the
/// latest one that starts a turn, unless this loop has proposed a model
/// call after it. Null when every such message was answered, or there is
/// none. Only the latest counts: one answer, built from the whole history,
/// covers any earlier ones that arrived while the loop was down.
SaidByUser? unansweredTurn(List<TrajectoryEvent> history) {
  for (final event in history.reversed) {
    switch (event) {
      case ActionProposed(asksTheModel: true):
        return null;
      case SaidByUser(startsTurn: true):
        return event;
      case SaidByUser() ||
          SaidByAgent() ||
          ModelCallEndedUnanswered() ||
          ToolActionEnded() ||
          PostEnded() ||
          SummaryByAgent() ||
          SummaryAsked() ||
          ActionProposed() ||
          ShownMessageJudgedByUser() ||
          ApprovalCardEnded() ||
          NoticeAsked() ||
          NoticeEnded() ||
          TrajectoryStarted():
        continue;
    }
  }
  return null;
}

/// The latest entry this loop wrote on its own chain that [history] holds:
/// a proposal, a summary marker or a notice asked for. A restarted loop's chain resumes after
/// it.
ObjectId? lastOwnEntry(List<TrajectoryEvent> history) => [
  for (final event in history)
    if (event is ActionProposed ||
        event is SummaryAsked ||
        event is NoticeAsked)
      event.hash,
].lastOrNull;

/// Whether every model call and tool action this loop has proposed has ended in
/// [history], its proposal and its outcome both read: [latestOwn] is the
/// latest place the loop itself has proposed at, so it counts even before
/// its proposal arrives. Until then the loop does nothing next, since a
/// answer or a result still on its way decides what that is.
bool actionsSettled(
  List<TrajectoryEvent> history, {
  required PlaceInTrajectory? latestOwn,
}) {
  final awaited = [
    for (final event in history)
      if (event case ActionProposed(
        purpose: ProposalPurpose.askTheModel ||
            ProposalPurpose.askTheModelForASummary ||
            ProposalPurpose.toolAction ||
            ProposalPurpose.post ||
            ProposalPurpose.approvalCard,
      ))
        event,
  ];
  final ended = {
    for (final event in history)
      if (event
          case SaidByAgent(:final proposed) ||
              SummaryByAgent(:final proposed) ||
              ModelCallEndedUnanswered(:final proposed) ||
              ToolActionEnded(:final proposed) ||
              PostEnded(:final proposed) ||
              ApprovalCardEnded(:final proposed))
        proposed,
  };
  return (latestOwn == null ||
          history.any((e) => e is ActionProposed && e.place == latestOwn)) &&
      awaited.every((call) => ended.contains(call.hash));
}

/// How many model calls one message may cause, the call answering it
/// included, before the loop stops running tools for it and says so.
const maxModelCallsPerMessage = 8;

/// What a loop owes next on [history], whose trajectory gives it [tools]:
/// null while anything it proposed, up to [latestOwn], is still under way,
/// and when nothing is owed.
///
/// The calls the latest answer makes are run first, one at a time in the
/// order it made them, so their results are in the request that follows,
/// even when a message arrived meanwhile. Then a message still unanswered
/// is owed a model call, and so are the calls' results, until the message
/// has caused [maxModelCallsPerMessage] calls.
///
/// Before any of these comes an approval card, or a proposal after a verdict
/// on one ([approvalStepOwed]). A tool action that ended after a verdict is
/// owed a model call as a message is, so the model hears how it ended. A
/// post is owed none, whether its card wasn't posted or it was refused after
/// a verdict: the answer would be another post needing another card, so
/// someone who refused one would be asked again without end.
///
/// With a [compactMargin], a summary is owed too: first one whose
/// [SummaryAsked] marker was written but whose call never went out, at the
/// marker's step; otherwise, when nothing else is owed, one up to a final
/// answer that left less than [compactMargin] tokens of the context window
/// ([outputOverTheLine]). Never in the middle of a tool loop, so a summary's
/// boundary never parts an answer's tool calls from their results.
StepOwed? stepOwed(
  List<TrajectoryEvent> history, {
  required Map<ToolName, OneActionTool> tools,
  required PlaceInTrajectory? latestOwn,
  int? compactMargin,
}) {
  if (!actionsSettled(history, latestOwn: latestOwn)) return null;
  if (approvalStepOwed(history) case final owed?) return owed;
  if (compactMargin == null) return _conversationStepOwed(history, tools);
  if (_summaryNeverProposed(history) case final asked?) {
    return SummaryOwed(upTo: asked.upTo, step: asked.step);
  }
  if (_conversationStepOwed(history, tools) case final owed?) return owed;
  return switch (outputOverTheLine(history, compactMargin)) {
    final over? => SummaryOwed(upTo: over.hash, step: null),
    null => null,
  };
}

/// The latest [HistorySummaryAsked] marker in [history] whose step has no
/// model call proposed: the loop wrote it, then stopped before proposing.
HistorySummaryAsked? _summaryNeverProposed(List<TrajectoryEvent> history) {
  final asked = history.whereType<SummaryAsked>().lastOrNull?.asked;
  if (asked == null) return null;
  final place = ProposedForTheModelCall.at(asked.step);
  final proposed = history.any((e) => e is ActionProposed && e.place == place);
  return proposed ? null : asked;
}

/// What [stepOwed] says is owed to the conversation itself, once settled.
StepOwed? _conversationStepOwed(
  List<TrajectoryEvent> history,
  Map<ToolName, OneActionTool> tools,
) {
  // The latest model step, unless a post was proposed at it: a step whose
  // post was proposed is over and owes nothing more, so a later message that
  // resets the count of model calls can't bring its calls back.
  final latest = history
      .whereType<ActionProposed>()
      .where((e) => e.asksTheModel)
      .lastOrNull;
  final call = latest != null && !_postProposedAt(history, latest.place.step)
      ? latest
      : null;
  final said = call == null
      ? null
      : history
            .whereType<SaidByAgent>()
            .where((e) => e.proposed == call.hash)
            .firstOrNull;
  final calls = said == null ? null : _callsIn(said.output);
  // The model ended its turn without posting: the step is over, as one
  // whose post was proposed, until another message starts a turn.
  final endedWithoutPosting =
      call != null &&
      calls != null &&
      calls.length == 1 &&
      callsEndTurnWithoutPosting(calls.single) &&
      _endingTheTurnOffered(history).offeredAt.contains(call.hash);
  final spent = _modelCallsSinceMessage(history) >= maxModelCallsPerMessage;
  if (call != null && calls != null && !spent) {
    for (final (i, toolCall) in calls.indexed) {
      if (toolCalled(toolCall, tools) case CallRuns(
        :final tool,
        :final action,
      )) {
        final place = _callPlace(call.place.step, i);
        if (_toolActionAt(history, place) == null) {
          return ToolActionOwed(place: place, tool: tool, action: action);
        }
      }
    }
  }
  if (call != null && call.purpose == ProposalPurpose.askTheModel) {
    final step = call.place.step;
    final turnAndStep = turnAndStepOfNextCall(
      history.sublist(0, history.indexOf(call)),
    );
    if (said != null && calls == null) {
      return PostOwed(step: step, said: said, turnAndStep: turnAndStep);
    }
    if (history
            .whereType<ModelCallEndedUnanswered>()
            .where((e) => e.proposed == call.hash)
            .firstOrNull
        case final ended?) {
      return FailureNoticeOwed(
        step: step,
        why: ended.why,
        turnAndStep: turnAndStep,
      );
    }
  }
  if (unansweredTurn(history) case final message?) {
    return ModelCallOwed(after: message.hash);
  }
  if (_untoldAfterVerdict(history) case final end?) {
    return ModelCallOwed(after: end.hash);
  }
  if (call == null || said == null || calls == null) return null;
  if (endedWithoutPosting) return null;
  if (spent) return ModelCallsSpent(step: call.place.step);
  return ModelCallOwed(after: said.hash);
}

/// The latest tool action in [history] that ended after a verdict on its
/// approval card with no model call proposed since: the model hasn't heard.
ToolActionEnded? _untoldAfterVerdict(List<TrajectoryEvent> history) => history
    .reversed
    .takeWhile((e) => !(e is ActionProposed && e.asksTheModel))
    .whereType<ToolActionEnded>()
    .where((e) => _endedAfterVerdict(history, e) != null)
    .firstOrNull;

/// Whether this loop has proposed [step]'s post in [history].
bool _postProposedAt(List<TrajectoryEvent> history, int step) => history
    .whereType<ActionProposed>()
    .any((e) => e.place is ProposedForThePost && e.place.step == step);

/// How many model calls this loop has proposed since the latest message
/// that starts a turn, or the latest proposal after a verdict, which is
/// someone's doing too.
int _modelCallsSinceMessage(List<TrajectoryEvent> history) {
  var calls = 0;
  for (final event in history.reversed) {
    if (event
        case SaidByUser(startsTurn: true) ||
            ActionProposed(place: ProposedAgainAfterVerdict())) {
      break;
    }
    if (event case ActionProposed(asksTheModel: true)) calls++;
  }
  return calls;
}

/// What [stepOwed] says a loop does next.
sealed class StepOwed {
  const StepOwed();
}

/// Ask the model, at the loop's next step: what it last said or was told,
/// the entry [after], is the model's to answer.
final class ModelCallOwed extends StepOwed {
  const ModelCallOwed({required this.after});

  final ObjectId after;
}

/// Propose [tool]'s action, [action], at [place]: a call in the latest answer
/// named it, and [action] is what its expression worked out to.
final class ToolActionOwed extends StepOwed {
  const ToolActionOwed({
    required this.place,
    required this.tool,
    required this.action,
  });

  final ProposedForAnIntent place;
  final OneActionTool tool;
  final ActionOfToolCall action;
}

/// Propose [card], the approval card for the action first proposed at
/// [first], which needs a person's approval.
final class ApprovalCardOwed extends StepOwed {
  const ApprovalCardOwed({required this.first, required this.card});

  final FirstProposalOfAnAction first;
  final PostApprovalCardAction card;
}

/// Propose [action] again, at [place], exactly as it was first proposed:
/// someone judged its approval card.
final class LaterProposalOwed extends StepOwed {
  const LaterProposalOwed({required this.place, required this.action});

  final ProposedAgainAfterVerdict place;
  final Action<Object> action;
}

/// Post [said], the model's final or cut-off answer at [step], as [step]'s
/// post: the model answered, and its answer hasn't been proposed yet.
/// [turnAndStep] is where the call sat in the conversation.
final class PostOwed extends StepOwed {
  const PostOwed({
    required this.step,
    required this.said,
    required this.turnAndStep,
  });

  final int step;
  final SaidByAgent said;
  final ({int turn, int step})? turnAndStep;
}

/// Say that [step]'s model call ended unanswered, because [why], as
/// [step]'s post: no notice has been proposed yet. [turnAndStep] is where
/// the call sat in the conversation.
final class FailureNoticeOwed extends StepOwed {
  const FailureNoticeOwed({
    required this.step,
    required this.why,
    required this.turnAndStep,
  });

  final int step;
  final String why;
  final ({int turn, int step})? turnAndStep;
}

/// The latest message has caused [maxModelCallsPerMessage] model calls, and
/// [step]'s answer still calls tools: say so, as [step]'s post, and ask
/// nothing more until another message arrives.
final class ModelCallsSpent extends StepOwed {
  const ModelCallsSpent({required this.step});

  final int step;
}

/// Ask the model to summarize the conversation up to and including the
/// event [upTo], as a step of its own: at [step] when its marker is
/// already written, otherwise at the loop's next step, marking it first.
final class SummaryOwed extends StepOwed {
  const SummaryOwed({required this.upTo, required this.step});

  final ObjectId upTo;
  final int? step;
}

/// The latest place this loop has proposed at in [history], or null for
/// none: a restarted loop's next step goes after it, never reusing a place.
PlaceInTrajectory? lastPlace(List<TrajectoryEvent> history) =>
    [
      for (final event in history)
        if (event case ActionProposed(:final place)) place,
    ].fold(
      null,
      (latest, place) =>
          latest == null || place.compareTo(latest) > 0 ? place : latest,
    );
