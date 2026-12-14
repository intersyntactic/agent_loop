/// A trajectory's history as the loop actually sees it, live: the user's
/// own messages arrive as `event-admitted-to-mission` entries (the docking
/// station's own kind), never on the loop's chain; the loop's own entries,
/// its proposals and summary markers, are read off its chain; this reads
/// both, merged in logbook order.
///
/// A prior agent reply is read from the airlock's outcome of the model call
/// that produced it ([SaidByAgent]): a loop writes no reply of its own.
///
/// A summary call (lib/src/history_compaction.dart) is a step of its own:
/// its [HistorySummaryAsked] marker arrives as [SummaryAsked], its proposal
/// as an [ActionProposed] for [ProposedProgram.askTheModelForASummary], and
/// its reply as a [SummaryByAgent], never a [SaidByAgent].
library;

import 'dart:async';
import 'dart:convert' show utf8;

import 'package:is_airlock_api/is_airlock_api.dart'
    show
        ActionProposedByAgentLoop,
        AskTheModel,
        Executable,
        FetchFromWeb,
        MakeWebRequests,
        PlaceInTrajectory,
        ProposedForAnIntent,
        ProposedForTheModelCall,
        ProposedForTheReply,
        Program,
        ReadFile,
        ReadFileBytes,
        ReplyToOwnConversation,
        WebFetch,
        WriteFile,
        outcomeOfProposedActionKind,
        readOutcomeOfProposedAction;
import 'package:is_docking_station_api/is_docking_station_api.dart'
    show
        DockingStationEntryKind,
        MessageSaid,
        MessageSaidAdmitted,
        SaidOnTrajectory,
        SaidStartsTrajectory,
        WhetherSaidByAPerson,
        decodeDecision;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show AddressInExternalSystem;
import 'package:checked_json/checked_json.dart' show JsonObject, JsonValue;
import 'package:is_flight_rules/is_flight_rules.dart' show TrajectoryMakeup;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_client/is_logbook_client.dart'
    show CaughtUp, Entry, LogbookReader;
import 'package:is_logbook_format/is_logbook_format.dart' show Kind;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show
        CalledToolName,
        CutOffReply,
        FinishedReply,
        ModelReply,
        ProposedToolCalls,
        ToolCall,
        ToolFailed,
        ToolRan,
        ToolRefused;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show NothingRan, Outcome, Ran, StoppedPartway;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show WebResponse;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show
        AgentCalledTools,
        AgentSaid,
        ModelTurn,
        ToolAnswered,
        ToolName,
        ToolResult,
        UserSaid;
import 'package:is_shapes/is_shapes.dart' show ActorId, EntryId, TrajectoryId;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show OneActionTool, ProposalCheck;

import 'history_compaction.dart'
    show HistorySummaryAsked, replyOverTheLine, requestWindow;
import 'kind_the_loop_writes.dart';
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
/// [SaidByUser] (an admitted message), [SaidByAgent] (the model's reply to
/// a call the loop proposed), [FetchEnded] (a tool's fetch the loop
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

  /// Where this was said, in the external system it came from: a reply to
  /// this turn goes back here.
  final AddressInExternalSystem address;
}

/// The model's reply to a call this loop proposed, read from the airlock's
/// outcome entry for it: [hash] is that outcome entry, which is what the
/// model's later requests were built from, and [proposed] the call it
/// answers. [reply] says whether the model finished or was cut off, and
/// what the call used when the driver could tell.
final class SaidByAgent extends TrajectoryEvent {
  const SaidByAgent({
    required super.hash,
    required this.proposed,
    required this.reply,
  });

  final ObjectId proposed;
  final ModelReply reply;

  String get text => reply.text;
}

/// The airlock's outcome for a model call this loop proposed, [proposed],
/// when it brought back no reply: the model did not run, stopped partway,
/// or the outcome does not read. The call has ended, with nothing said,
/// because [why].
final class ModelCallEndedUnanswered extends TrajectoryEvent {
  const ModelCallEndedUnanswered({
    required super.hash,
    required this.proposed,
    required this.why,
  });

  final ObjectId proposed;
  final String why;
}

/// The airlock's outcome for a tool's fetch this loop proposed, [proposed],
/// as the model hears it: [result] ([fetchResult]).
final class FetchEnded extends TrajectoryEvent {
  const FetchEnded({
    required super.hash,
    required this.proposed,
    required this.result,
  });

  final ObjectId proposed;
  final ToolResult result;
}

/// The summary the model gave in a summary call, [proposed], which a
/// [SummaryAsked] marked first: [hash] is the airlock's outcome entry for
/// it, and [upTo] the last event it covers. Never part of the conversation
/// itself; what a request shows of it is [requestWindow]'s to decide.
final class SummaryByAgent extends TrajectoryEvent {
  const SummaryByAgent({
    required super.hash,
    required this.proposed,
    required this.reply,
    required this.upTo,
  });

  final ObjectId proposed;
  final ModelReply reply;
  final ObjectId upTo;
}

/// How far a reply this loop proposed got, as the airlock's outcome for it
/// says.
enum ReplyArrival {
  /// It ran: every message was posted.
  inFull,

  /// It stopped partway, or its outcome doesn't read: some of it may have
  /// been posted, and some not.
  maybePartway,

  /// Nothing ran: nothing was posted.
  notSent,
}

/// The airlock's outcome for a reply this loop proposed, [proposed]: how
/// far it got.
final class ReplyEnded extends TrajectoryEvent {
  const ReplyEnded({
    required super.hash,
    required this.proposed,
    required this.arrival,
  });

  final ObjectId proposed;
  final ReplyArrival arrival;
}

/// A [HistorySummaryAsked] marker, read back off the loop's own chain.
final class SummaryAsked extends TrajectoryEvent {
  const SummaryAsked({required super.hash, required this.asked});

  final HistorySummaryAsked asked;
}

/// The program a proposal runs, as far as the loop tells them apart: a
/// model call is either answering the conversation or summarizing it.
enum ProposedProgram {
  askTheModel,
  askTheModelForASummary,
  fetchFromWeb,
  reply,
  other,
}

/// An action this loop proposed: [place] is the place it named, and
/// [program] what it runs. A replayed history needs both: whether a message
/// was already answered, whether a tool call was already run, and which
/// step the next proposal starts.
final class ActionProposed extends TrajectoryEvent {
  const ActionProposed({
    required super.hash,
    required this.place,
    required this.program,
  });

  final PlaceInTrajectory place;
  final ProposedProgram program;

  bool get asksTheModel => program == ProposedProgram.askTheModel;
}

/// The admission that started this trajectory, and the [makeup] it was
/// admitted with: the tools its model is given. What its calls go out as
/// is the airlock's to decide at each call, from the live rules.
final class TrajectoryStarted extends TrajectoryEvent {
  const TrajectoryStarted({required super.hash, required this.makeup});

  final TrajectoryMakeup makeup;

  /// The trajectory's id: the hash of the admission that started it, never
  /// the loop's own chain root, which is its loop user's assignment.
  TrajectoryId get trajectory => TrajectoryId.parse(hash.hex)!;
}

final _proposedKind = KindTheLoopWrites.actionProposed.kind;
final _summaryAskedKind = KindTheLoopWrites.historySummaryAsked.kind;
final _outcomeKind = Kind.parse(outcomeOfProposedActionKind)!;

/// The kinds [followTrajectoryHistory] subscribes to.
final _historyKinds = {
  _summaryAskedKind,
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
/// summary markers and proposals, and every `MessageSaid` the docking
/// station admitted to it. trajectory_runner's feed hands each loop only its
/// own trajectory, but the logbook itself grants reads by kind, never by
/// trajectory, so each entry is kept only when it is this one's: a
/// proposal or marker when the service
/// says its chain is [trajectory]'s, an admission when it names
/// [trajectory] (or, starting one, is it). An admission whose reading is
/// not something said (a join, a change) is skipped: this loop has nothing
/// to render for it yet.
///
/// The relay's raw events are not subscribed to: what the loop needs of an
/// event is in its admission, and a raw event's kind is its source's.
///
/// The loop's own proposals arrive too, each as an [ActionProposed], and
/// the airlock's outcome of each: an outcome answering a proposal that
/// asked the model, if the model ran, becomes a [SaidByAgent], or a
/// [SummaryByAgent] when a [HistorySummaryAsked] marker named its step
/// first. A proposal the airlock could not read as one is skipped.
///
/// Built with [Stream.expand] rather than `async*`: an `async*` generator's
/// own cancel waits for its next yield, which never comes while a live
/// subscription is idle; `expand` passes a cancel straight through to
/// [LogbookReader.subscribe].
Stream<TrajectoryFeedItem> followTrajectoryHistory(
  LogbookReader reader, {
  required TrajectoryId trajectory,
}) {
  // Each model call proposed, to the last event it summarizes; null for an
  // answer.
  final modelCalls = <EntryId, ObjectId?>{};
  final fetches = <EntryId>{};
  final replies = <EntryId>{};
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
          case ActionProposedByAgentLoop(:final place, :final program)) {
        final id = entry.entryId;
        final upTo = place is ProposedForTheModelCall
            ? summariesAsked[place.step]
            : null;
        final proposed = switch (program) {
          AskTheModel() when upTo != null =>
            ProposedProgram.askTheModelForASummary,
          AskTheModel() => ProposedProgram.askTheModel,
          FetchFromWeb() => ProposedProgram.fetchFromWeb,
          ReplyToOwnConversation() => ProposedProgram.reply,
          ReadFile() ||
          ReadFileBytes() ||
          WriteFile() ||
          Executable() ||
          MakeWebRequests() => ProposedProgram.other,
        };
        switch (proposed) {
          case ProposedProgram.askTheModel ||
              ProposedProgram.askTheModelForASummary:
            modelCalls[id] = upTo;
          case ProposedProgram.fetchFromWeb:
            fetches.add(id);
          case ProposedProgram.reply:
            replies.add(id);
          case ProposedProgram.other:
        }
        return [
          ActionProposed(hash: entry.id, place: place, program: proposed),
        ];
      }
      return const [];
    }
    if (entry.kind == _outcomeKind) {
      if (_fetchEndIn(entry.body, fetches) case (
        :final proposed,
        :final result,
      )) {
        return [FetchEnded(hash: entry.id, proposed: proposed, result: result)];
      }
      if (_replyEndIn(entry.body, replies) case (
        :final proposed,
        :final arrival,
      )) {
        return [
          ReplyEnded(hash: entry.id, proposed: proposed, arrival: arrival),
        ];
      }
      return switch (_modelCallEndIn(entry.body, modelCalls)) {
        null => const [],
        (:final proposed, outcome: Ran(output: final reply), upTo: null) => [
          SaidByAgent(hash: entry.id, proposed: proposed, reply: reply),
        ],
        (:final proposed, outcome: Ran(output: final reply), :final upTo?) => [
          SummaryByAgent(
            hash: entry.id,
            proposed: proposed,
            reply: reply,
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
    if (entry.kind == _summaryAskedKind) {
      if (entry.trajectory != trajectory) return const [];
      // Without its marker, a summary call's reply would read as an
      // ordinary answer, so a marker the loop can't read stops the follower,
      // as an unreadable admission does.
      final asked =
          HistorySummaryAsked.decode(entry.body) ??
          (throw FormatException(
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
      throw FormatException(
        'admission ${entry.id.hex} does not read as a docking station '
        'decision',
      );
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
          text: node.text,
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
TrajectoryStarted _startedWith(ObjectId hash, JsonObject makeup) {
  try {
    return TrajectoryStarted(
      hash: hash,
      makeup: TrajectoryMakeup.fromJson(makeup, check: ProposalCheck.none),
    );
  } on FormatException catch (e) {
    throw FormatException(
      'admission ${hash.hex} started the trajectory with a makeup that '
      'does not read: ${e.message}',
    );
  }
}

/// The end of one of [modelCalls] in [body], an outcome entry's: the call
/// it answers, the model's reply, or null when the model did not run or
/// stopped partway, and
/// the last event the call summarizes, null for an answer. Null for an
/// outcome of anything else. An outcome whose result does not decode ends
/// its call too, with no reply.
({ObjectId proposed, Outcome<ModelReply>? outcome, ObjectId? upTo})?
_modelCallEndIn(List<int> body, Map<EntryId, ObjectId?> modelCalls) {
  final outcome = readOutcomeOfProposedAction(_text(body));
  if (outcome == null || !modelCalls.containsKey(outcome.proposed)) {
    return null;
  }
  final proposed = ObjectId.parse(outcome.proposed.hex)!;
  final upTo = modelCalls[outcome.proposed];
  try {
    return (
      proposed: proposed,
      outcome: Program.askTheModel.outcomeFromJson(outcome.result),
      upTo: upTo,
    );
  } on FormatException {
    return (proposed: proposed, outcome: null, upTo: upTo);
  }
}

/// The end of one of [fetches] in [body], an outcome entry's: the fetch it
/// answers, and what the model hears about it. Null for an outcome of
/// anything else.
({ObjectId proposed, ToolResult result})? _fetchEndIn(
  List<int> body,
  Set<EntryId> fetches,
) {
  final outcome = readOutcomeOfProposedAction(_text(body));
  if (outcome == null || !fetches.contains(outcome.proposed)) return null;
  return (
    proposed: ObjectId.parse(outcome.proposed.hex)!,
    result: fetchResult(_decodedFetch(outcome.result)),
  );
}

/// The end of one of [replies] in [body], an outcome entry's: the reply it
/// answers, and how far it got. Null for an outcome of anything else.
({ObjectId proposed, ReplyArrival arrival})? _replyEndIn(
  List<int> body,
  Set<EntryId> replies,
) {
  final outcome = readOutcomeOfProposedAction(_text(body));
  if (outcome == null || !replies.contains(outcome.proposed)) return null;
  final ReplyArrival arrival;
  try {
    arrival = switch (Program.replyToOwnConversation.outcomeFromJson(
      outcome.result,
    )) {
      Ran() => ReplyArrival.inFull,
      StoppedPartway() => ReplyArrival.maybePartway,
      NothingRan() => ReplyArrival.notSent,
    };
  } on FormatException {
    return (
      proposed: ObjectId.parse(outcome.proposed.hex)!,
      arrival: ReplyArrival.maybePartway,
    );
  }
  return (proposed: ObjectId.parse(outcome.proposed.hex)!, arrival: arrival);
}

/// What the next reply opens with, from how the latest reply in [history]
/// got on: null when it arrived in full or there is none. A fixed sentence,
/// never the airlock's reason, which goes only to the logbook.
String? noticeOfPreviousReply(List<TrajectoryEvent> history) =>
    switch (history.whereType<ReplyEnded>().lastOrNull?.arrival) {
      null || ReplyArrival.inFull => null,
      ReplyArrival.maybePartway =>
        '⚠️ My previous message may not have arrived in full.',
      ReplyArrival.notSent => "⚠️ My previous message wasn't sent.",
    };

/// [result] read as a fetch's outcome, or null when it doesn't decode.
Outcome<WebResponse>? _decodedFetch(JsonValue result) {
  try {
    return Program.fetch.outcomeFromJson(result);
  } on FormatException {
    return null;
  }
}

/// An entry's body as the text the airlock's readers take; a body that is
/// not UTF-8 reads as text they then refuse, rather than throwing here.
String _text(List<int> body) => utf8.decode(body, allowMalformed: true);

/// [history], oldest first, as a model request's turns: one per message
/// and reply. A [SummaryByAgent] is a user turn standing in for what it
/// covers, so pass a [requestWindow], never a whole history once a summary
/// exists. A reply goes where the call it answers was proposed, not
/// where its outcome arrived, so a message admitted while the model was
/// answering comes after that answer, as the model saw it.
///
/// A reply that calls tools is followed by one answer per call, in the
/// order it made them: its fetch's result, why it can't run, or that it was
/// never run. [tools] are the trajectory's, by name. A fetch's result that
/// a model call was already sent in an earlier turn (before the latest
/// message that starts one) goes as [shortenedEarlierResult]: the model has
/// answered with it. One that ended after a new message arrived, before
/// any model call saw it, goes whole.
List<ModelTurn> trajectoryInput(
  List<TrajectoryEvent> history, {
  required Map<ToolName, OneActionTool> tools,
}) {
  final replies = {
    for (final event in history)
      if (event case SaidByAgent(:final proposed, :final reply))
        proposed: reply,
  };
  final sentInAnEarlierTurn = _fetchesSentInAnEarlierTurn(history);
  final endingOfferedAt = _endingTheTurnOffered(history).offeredAt;
  ToolResult answer(
    ObjectId proposal,
    int step,
    List<ToolCall> calls,
    int index,
  ) {
    final call = calls[index];
    if (callsEndTurnWithoutReplying(call) &&
        endingOfferedAt.contains(proposal)) {
      return calls.length == 1 ? turnEndedWithoutReply : endTurnNotAlone;
    }
    final result = _answerTo(history, step, index, call, tools);
    final ended = switch (_fetchAt(history, _callPlace(step, index))) {
      final fetch? => _fetchEnd(history, fetch),
      null => null,
    };
    return ended != null && sentInAnEarlierTurn.contains(ended.hash)
        ? shortenedEarlierResult(result, tool: call.name, step: step)
        : result;
  }

  return [
    for (final event in history)
      ...switch (event) {
        SaidByUser(:final text) => [UserSaid(text)],
        ActionProposed(asksTheModel: true, :final hash, :final place) => [
          if (replies[hash] case final reply?)
            ...switch (reply) {
              FinishedReply() || CutOffReply() => [AgentSaid(shownText(reply))],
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
        SummaryByAgent(:final reply) => [
          UserSaid('$_summaryLead${reply.text}'),
        ],
        ActionProposed() ||
        SaidByAgent() ||
        ModelCallEndedUnanswered() ||
        FetchEnded() ||
        ReplyEnded() ||
        SummaryAsked() ||
        TrajectoryStarted() => const [],
      },
  ];
}

/// Leads a summary's text, so the model reads it as its own earlier notes
/// rather than something the user just said.
const _summaryLead = 'Your summary of this conversation before this point:\n\n';

/// The fetch ends in [history] that a model call came after, before the
/// latest message that starts a turn: each was sent to the model whole.
Set<ObjectId> _fetchesSentInAnEarlierTurn(List<TrajectoryEvent> history) {
  final currentTurnFrom = history.lastIndexWhere(
    (e) => e is SaidByUser && e.startsTurn,
  );
  final ended = <ObjectId>{};
  final sent = <ObjectId>{};
  for (final event in history.take(currentTurnFrom < 0 ? 0 : currentTurnFrom)) {
    switch (event) {
      case FetchEnded(:final hash):
        ended.add(hash);
      case ActionProposed(asksTheModel: true):
        sent.addAll(ended);
      case SaidByUser() ||
          SaidByAgent() ||
          ModelCallEndedUnanswered() ||
          ReplyEnded() ||
          SummaryByAgent() ||
          SummaryAsked() ||
          ActionProposed() ||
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
/// in the same variant so the model still knows whether it ran. Tokens are
/// estimated as four characters each.
ToolResult shortenedEarlierResult(
  ToolResult result, {
  required CalledToolName tool,
  required int step,
}) {
  String stub(String text) =>
      '[Not repeated: in an earlier turn, ${tool.asSent} at step $step '
      'returned about ${_estimatedTokens(text)} tokens. Call ${tool.asSent} '
      'again if you need it.]';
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

/// What the model hears about [call], the [index]th call of [step]'s reply,
/// read against [tools]: why it can't run, its fetch's result once ended,
/// or [notRun].
ToolResult _answerTo(
  List<TrajectoryEvent> history,
  int step,
  int index,
  ToolCall call,
  Map<ToolName, OneActionTool> tools,
) => switch (_fetchAt(history, _callPlace(step, index))) {
  // A call that was proposed is answered by what the log says it did, so a
  // tool dropped from the kit since never rewrites a call that ran.
  final fetch? => _fetchEnd(history, fetch)?.result ?? notRun,
  null => switch (toolCalled(call, tools)) {
    CallCannotRun(:final result) => result,
    CallRuns() => notRun,
  },
};

/// Whether the loop's next model call on [history] offers
/// [endTurnWithoutReplying]: only when the latest message that starts a
/// turn, and every message since, was said by a bot. A message that may
/// be a person's ([WhetherSaidByAPerson.notKnown]) counts as one, so an
/// agent never goes quiet on a person.
bool mayEndTurnWithoutReplying(List<TrajectoryEvent> history) =>
    _endingTheTurnOffered(history).next;

/// The model calls in [history], by their proposal's hash, that were
/// offered [endTurnWithoutReplying], read as [mayEndTurnWithoutReplying]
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
      case ActionProposed() ||
          SaidByAgent() ||
          ModelCallEndedUnanswered() ||
          FetchEnded() ||
          ReplyEnded() ||
          SummaryByAgent() ||
          SummaryAsked() ||
          TrajectoryStarted():
        continue;
    }
  }
  return (offeredAt: offeredAt, next: offered);
}

/// The calls [reply] makes, or null when it makes none.
List<ToolCall>? _callsIn(ModelReply reply) => switch (reply) {
  ProposedToolCalls(:final calls) => calls,
  FinishedReply() || CutOffReply() => null,
};

/// Where the [index]th call of [step]'s reply proposes its tool's one
/// action: each call is its own intent, and a one-action tool's action is 0.
ProposedForAnIntent _callPlace(int step, int index) =>
    ProposedForAnIntent.at(step, index, 0);

/// The fetch this loop proposed at [place] in [history], if any.
ActionProposed? _fetchAt(
  List<TrajectoryEvent> history,
  PlaceInTrajectory place,
) => history
    .whereType<ActionProposed>()
    .where((e) => e.place == place && e.program == ProposedProgram.fetchFromWeb)
    .firstOrNull;

/// [fetch]'s end in [history], if it has ended.
FetchEnded? _fetchEnd(List<TrajectoryEvent> history, ActionProposed fetch) =>
    history
        .whereType<FetchEnded>()
        .where((e) => e.proposed == fetch.hash)
        .firstOrNull;

/// Follows a cut-off reply's text, so neither the model nor the person
/// reads that reply as finished.
const _cutOffNote = '(This reply was cut off before it finished.)';

/// What [reply] says, as both the person and the model's own history show
/// it: a cut-off reply's text is followed by [_cutOffNote].
String shownText(ModelReply reply) => switch (reply) {
  CutOffReply(:final text) => '$text\n\n$_cutOffNote',
  FinishedReply(:final text) || ProposedToolCalls(:final text) => text,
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
          SaidByAgent() ||
          ModelCallEndedUnanswered() ||
          FetchEnded() ||
          ReplyEnded() ||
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
/// proposal reaches [history] only after its reply is said.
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
          FetchEnded() ||
          ReplyEnded() ||
          SummaryByAgent() ||
          SummaryAsked() ||
          ActionProposed() ||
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
          FetchEnded() ||
          ReplyEnded() ||
          SummaryByAgent() ||
          SummaryAsked() ||
          ActionProposed() ||
          TrajectoryStarted():
        continue;
    }
  }
  return null;
}

/// The latest entry this loop wrote on its own chain that [history] holds:
/// a proposal or a summary marker. A restarted loop's chain resumes after
/// it.
ObjectId? lastOwnEntry(List<TrajectoryEvent> history) => [
  for (final event in history)
    if (event is ActionProposed || event is SummaryAsked) event.hash,
].lastOrNull;

/// Whether every model call and fetch this loop has proposed has ended in
/// [history], its proposal and its outcome both read: [latestOwn] is the
/// latest place the loop itself has proposed at, so it counts even before
/// its proposal arrives. Until then the loop does nothing next, since a
/// reply or a result still on its way decides what that is.
bool actionsSettled(
  List<TrajectoryEvent> history, {
  required PlaceInTrajectory? latestOwn,
}) {
  final awaited = [
    for (final event in history)
      if (event case ActionProposed(
        program: ProposedProgram.askTheModel ||
            ProposedProgram.askTheModelForASummary ||
            ProposedProgram.fetchFromWeb ||
            ProposedProgram.reply,
      ))
        event,
  ];
  final ended = {
    for (final event in history)
      if (event
          case SaidByAgent(:final proposed) ||
              SummaryByAgent(:final proposed) ||
              ModelCallEndedUnanswered(:final proposed) ||
              FetchEnded(:final proposed) ||
              ReplyEnded(:final proposed))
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
/// The calls the latest reply makes are run first, one at a time in the
/// order it made them, so their results are in the request that follows,
/// even when a message arrived meanwhile. Then a message still unanswered
/// is owed a model call, and so are the calls' results, until the message
/// has caused [maxModelCallsPerMessage] calls.
///
/// With a [compactMargin], a summary is owed too: first one whose
/// [SummaryAsked] marker was written but whose call never went out, at the
/// marker's step; otherwise, when nothing else is owed, one up to a final
/// reply that left less than [compactMargin] tokens of the context window
/// ([replyOverTheLine]). Never in the middle of a tool loop, so a summary's
/// boundary never parts a reply's tool calls from their results.
StepOwed? stepOwed(
  List<TrajectoryEvent> history, {
  required Map<ToolName, OneActionTool> tools,
  required PlaceInTrajectory? latestOwn,
  int? compactMargin,
}) {
  if (!actionsSettled(history, latestOwn: latestOwn)) return null;
  if (compactMargin == null) return _conversationStepOwed(history, tools);
  if (_summaryNeverProposed(history) case final asked?) {
    return SummaryOwed(upTo: asked.upTo, step: asked.step);
  }
  if (_conversationStepOwed(history, tools) case final owed?) return owed;
  return switch (replyOverTheLine(history, compactMargin)) {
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
  // The latest model step, unless a reply was proposed at it: a step whose
  // reply was said is over and owes nothing more, so a later message that
  // resets the count of model calls can't bring its calls back.
  final latest = history
      .whereType<ActionProposed>()
      .where((e) => e.asksTheModel)
      .lastOrNull;
  final call = latest != null && !_repliedAt(history, latest.place.step)
      ? latest
      : null;
  final reply = call == null
      ? null
      : history
            .whereType<SaidByAgent>()
            .where((e) => e.proposed == call.hash)
            .firstOrNull;
  final calls = reply == null ? null : _callsIn(reply.reply);
  // The model ended its turn without replying: the step is over, as one
  // whose reply was said, until another message starts a turn.
  final endedWithoutReply =
      call != null &&
      calls != null &&
      calls.length == 1 &&
      callsEndTurnWithoutReplying(calls.single) &&
      _endingTheTurnOffered(history).offeredAt.contains(call.hash);
  final spent = _modelCallsSinceMessage(history) >= maxModelCallsPerMessage;
  if (call != null && calls != null && !spent) {
    for (final (i, toolCall) in calls.indexed) {
      if (toolCalled(toolCall, tools) case CallRuns(
        :final tool,
        :final fetch,
      )) {
        final place = _callPlace(call.place.step, i);
        if (_fetchAt(history, place) == null) {
          return ToolActionOwed(place: place, tool: tool, fetch: fetch);
        }
      }
    }
  }
  if (call != null && call.program == ProposedProgram.askTheModel) {
    final step = call.place.step;
    final turnAndStep = turnAndStepOfNextCall(
      history.sublist(0, history.indexOf(call)),
    );
    if (reply != null && calls == null) {
      return ReplyOwed(step: step, reply: reply, turnAndStep: turnAndStep);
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
  if (call == null || reply == null || calls == null) return null;
  if (endedWithoutReply) return null;
  if (spent) return ModelCallsSpent(step: call.place.step);
  return ModelCallOwed(after: reply.hash);
}

/// Whether this loop has proposed [step]'s reply in [history].
bool _repliedAt(List<TrajectoryEvent> history, int step) => history
    .whereType<ActionProposed>()
    .any((e) => e.place is ProposedForTheReply && e.place.step == step);

/// How many model calls this loop has proposed since the latest message
/// that starts a turn.
int _modelCallsSinceMessage(List<TrajectoryEvent> history) {
  var calls = 0;
  for (final event in history.reversed) {
    if (event case SaidByUser(startsTurn: true)) break;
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

/// Propose [tool]'s action, [fetch], at [place]: a call in the latest reply
/// named it, and [fetch] is what its expression worked out to.
final class ToolActionOwed extends StepOwed {
  const ToolActionOwed({
    required this.place,
    required this.tool,
    required this.fetch,
  });

  final ProposedForAnIntent place;
  final OneActionTool tool;
  final WebFetch fetch;
}

/// Say [reply], the model's final or cut-off reply at [step], as [step]'s
/// reply: the model answered, and its answer hasn't been proposed yet.
/// [turnAndStep] is where the call sat in the conversation.
final class ReplyOwed extends StepOwed {
  const ReplyOwed({
    required this.step,
    required this.reply,
    required this.turnAndStep,
  });

  final int step;
  final SaidByAgent reply;
  final ({int turn, int step})? turnAndStep;
}

/// Say that [step]'s model call ended unanswered, because [why], as
/// [step]'s reply: no notice has been proposed yet. [turnAndStep] is where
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
/// [step]'s reply still calls tools: say so, as [step]'s reply, and ask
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
