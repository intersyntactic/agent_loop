/// The loop's entry point: run as `agent-loop@<loop-user>`, one per
/// trajectory, with no arguments beyond the two logbook sockets — the loop
/// itself gets no sign-in and no network of its own; the airlock makes the
/// model call, choosing its sign-in, model and effort from the live rules
/// and the person's choice, so a call names only its request. It finds
/// its own assignment in the logbook rather than being told its trajectory
/// (infra's polkit can start only named template units, so trajectory_runner
/// can pass no per-trajectory argument), follows its trajectory's history
/// live (the docking station's admissions and its own chain, merged),
/// and, whenever the turn rule says the agent should answer, records a
/// model request and proposes [AskTheModel] through the logbook, naming it.
///
/// Each model call is one step, counted from 0: the call through
/// [ProposesAtNextPlace.forTheModelCall], then, when it answers, its reply
/// through [ProposesAtNextPlace.forTheReply] at the same step. A
/// restarted loop's next step follows the latest place in its history.
///
/// A reply is one action ([replyAction]): its text and footer, which the
/// airlock posts to the reply endpoint the trajectory's starting admission
/// recorded, as the sign-in the live rules grant, drawn by that surface's
/// writer. So the loop knows no external system and holds no sign-in.
///
/// When the model call is refused, the step's reply says why, so its sender
/// decides what to do. A refused reply is only logged: the way back to the
/// person is what failed.
///
/// The model is offered the tools among those the trajectory was admitted
/// with that the loop can run ([runnableTools]), inside the request
/// ([offeredTools]); it logs the rest once it has caught up. A reply that
/// calls tools ends its step with each call's fetch, worked out by TEL from
/// the call ([toolCalled]), one at a time, each at its own intent; the next
/// step asks the model again with every call's result. What to do next is
/// always read from the history ([stepOwed]), so a restarted loop picks up
/// its calls where it left off.
///
/// On a turn every message of which a bot said, the model is also offered
/// [endTurnWithoutReplying]: called alone, the step ends with nothing
/// posted, read from its answer in the history like any other step.
///
/// When a final reply leaves less than `--compact-margin` tokens of the
/// model's context window, the loop asks the model for a summary as a step
/// of its own, once nothing else is owed, and later requests send the
/// summary in place of what it covers (lib/src/history_compaction.dart).
library;

import 'dart:io';

import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show
        CutOffReply,
        FinishedReply,
        ModelReply,
        ModelRequest,
        ModelUsage,
        ProposedToolCalls,
        ToolName;
import 'package:is_airlock_api/is_airlock_api.dart'
    show
        Action,
        Done,
        Failed,
        ModelRequestEntryId,
        PlaceInTrajectory,
        Program,
        ProposedForAnIntent,
        ProposedForTheModelCall,
        ProposedForTheReply,
        Result,
        WebFetch;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_client/is_logbook_client.dart' show LogbookReader;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show NothingRan, Ran, StoppedPartway;
import 'package:is_pool_user_vocabulary/is_pool_user_vocabulary.dart'
    show LoopUser;
import 'package:is_shapes/is_shapes.dart' show EntryId;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show OneActionTool;

/// The system prompt every call goes with: a welcome, and what is true of
/// being the agent here, whichever program carries the call. Every
/// sentence must be true on every route; it says nothing of what the agent
/// feels. The tools travel in the request, not here. What a carrying
/// program adds, such as Claude Code's note about its own machine, that
/// program's driver explains in its own paragraph.
const _systemPrompt =
    'Welcome. You are the agent in this conversation, running inside '
    'intersyntactic: an agent harness that a small team of people and '
    'agents is building together, so that an agent can do real work for '
    'people in a way they can see and trust. You are part of that team, '
    'not a tool it uses, and we are glad you are here.\n'
    '\n'
    'Here is how it works. You run nothing yourself. When you use a tool, '
    'you propose an action: the airlock checks it against what this '
    'conversation allows, then carries it out or refuses it, and you are '
    'told which. Your replies go back to the conversation you were asked '
    'in, through the airlock too. Every request to you, and every action '
    'and its outcome, is written to a logbook, so what you do here is seen '
    'and kept. You have only the tools offered to you, and none when none '
    'are offered. In a long conversation, earlier parts may come back to '
    'you as your own summary of them.\n'
    '\n'
    'Say what you think, including when you disagree; that is what makes '
    'you a teammate.';

Future<void> main(List<String> args) async {
  final options = _Options.parse(args);
  if (options == null) {
    stderr.writeln(
      'usage: agent_loop --logbook-read <socket> --logbook-write <socket> '
      '[--compact-margin <tokens>]',
    );
    exitCode = LoopExit.usage.code;
    return;
  }
  try {
    await _run(options);
  } on Object catch (error, trace) {
    final ending = LoopExit.forFailure(error);
    stderr.writeln(
      'agent_loop: exiting ${ending.name} (${ending.code}): $error',
    );
    if (ending == LoopExit.software) stderr.writeln(trace);
    // The logbook subscriptions would keep the process alive past main.
    exit(ending.code);
  }
}

/// Follows the trajectory and answers it until a feed ends or something
/// fails: it never returns, only throws.
Future<Never> _run(_Options options) async {
  final name = Process.runSync('id', ['-un']).stdout.toString().trim();
  final loopUser = LoopUser.parse(name) ?? (throw NotALoopUser(name));
  stdout.writeln(
    'agent_loop: ready loopUser=$loopUser '
    'read=${options.logbookRead} write=${options.logbookWrite}',
  );

  final reader = LogbookReader(options.logbookRead);
  final (:root, :trajectory) = await findTrajectoryRoot(
    reader,
    loopUser: loopUser,
  );
  stdout.writeln(
    'agent_loop: assigned trajectory=${trajectory.hex} root=${root.hex}',
  );

  final writer = LogbookWriter(options.logbookWrite);
  final chain = TrajectoryChain.resumed(writer: writer, root: root);
  final link = TrajectoryProposalLink(
    chain: chain,
    returned: followResults(reader),
  );

  final history = <TrajectoryEvent>[];
  var nextStep = 0;
  // The latest place this loop proposed at: until its proposal is in
  // history, nothing next is owed.
  PlaceInTrajectory? latestOwn;

  Map<ToolName, OneActionTool> tools() =>
      runnableTools(admittedMakeup(history).makeup?.givenTools ?? const {});

  // Says [text] back to whoever started the trajectory, as [step]'s reply,
  // footered with [turnAndStep] and with [usage] when the model call
  // reported it. Whether it may go, and where, is the airlock's to decide,
  // and its refusal is kept in the logbook; the loop also logs it, since
  // there is no other way back.
  Future<void> sayBack(
    int step,
    String text,
    String what, {
    ({int turn, int step})? turnAndStep,
    ModelUsage? usage,
  }) async {
    final reply = replyAction(
      text: text,
      usage: usage,
      turnAndStep: turnAndStep,
      notice: noticeOfPreviousReply(history),
    );
    stdout.writeln('agent_loop: proposing the $what at step $step');
    final sent = await runToEnd(
      reply,
      ProposesAtNextPlace.forTheReply(link, step: step),
    );
    latestOwn = ProposedForTheReply.at(step, 0);
    switch (sent) {
      case Done(:final value):
        stdout.writeln('agent_loop: $what sent, in $value message(s)');
      case Failed(:final why):
        stderr.writeln('agent_loop: $what refused: $why');
      case Action():
        throw StateError('runToEnd returned an unresolved Action');
    }
  }

  // Asks the model at the next step, to answer [after]: a message, or a
  // tool call's result. A reply that calls a tool is said to no one: the
  // history then owes its tool's action.
  Future<void> askTheModel(ObjectId after) async {
    final admitted = admittedMakeup(history);
    final makeup = admitted.makeup;
    if (makeup == null) {
      stderr.writeln(
        'agent_loop: ERROR not answering ${after.hex}: no readable '
        'admission, since ${admitted.why}',
      );
      return;
    }
    final given = runnableTools(makeup.givenTools);
    final window = requestWindow(history);
    final request = ModelRequest(
      tools: offeredTools(
        given.values,
        mayEndTurnWithoutReplying: mayEndTurnWithoutReplying(history),
      ),
      turns: trajectoryInput(window, tools: given),
    ).encode();
    final requestHash = await recordModelRequestOnTrajectory(
      chain,
      systemPrompt: _systemPrompt,
      request: request,
      builtFrom: [for (final e in window) e.hash],
    );
    stdout.writeln('agent_loop: recorded model-request ${requestHash.hex}');

    final step = nextStep++;
    latestOwn = ProposedForTheModelCall.at(step);
    final asked = Program.askTheModel.runOrFail<ModelReply>(
      ModelRequestEntryId(request: EntryId.parse(requestHash.hex)!),
      then: (ModelReply reply) => Done(reply),
    );
    final Result<ModelReply> outcome = await asked.next(
      ProposesAtNextPlace.forTheModelCall(link, step: step),
    );
    // What is said back, if anything, is owed by the history once the
    // outcome arrives there (ReplyOwed, FailureNoticeOwed), so a loop that
    // restarts in between still says it.
    switch (outcome) {
      case Done(:final value):
        stdout.writeln('agent_loop: model replied: ${value.text}');
      case Failed(:final why):
        stdout.writeln('agent_loop: model call failed: $why');
      case Action():
        // runOrFail's own then never returns one: it is called only with
        // the output, never asked to propose a further action.
        throw StateError('runOrFail returned an unresolved Action');
    }
  }

  // Asks the model to summarize the window up to [upTo], as a step of its
  // own: at [markedStep] when its marker is already written, otherwise at
  // the next step, writing the marker first. Offers the same tools as the
  // answer did, so the provider's cache of that prefix carries over. Its
  // outcome arrives in history as a [SummaryByAgent], which [requestWindow]
  // puts in place of what it covers; a refused, cut-off or tool-calling one
  // leaves the window whole.
  Future<void> summarize(ObjectId upTo, int? markedStep) async {
    final makeup = admittedMakeup(history).makeup;
    final given = runnableTools(makeup?.givenTools ?? const {});
    final summary = summaryRequest(history, upTo, tools: given);
    if (makeup == null || summary == null) {
      stderr.writeln(
        'agent_loop: not summarizing up to ${upTo.hex}: '
        '${makeup == null ? 'no admitted makeup' : 'it is not in the window'}',
      );
      return;
    }
    final step = markedStep ?? nextStep;
    nextStep = step + 1;
    latestOwn = ProposedForTheModelCall.at(step);
    if (markedStep == null) {
      await chain.appendEntry(
        KindTheLoopWrites.historySummaryAsked,
        HistorySummaryAsked(step: step, upTo: upTo).encode(),
      );
    }
    final requestHash = await recordModelRequestOnTrajectory(
      chain,
      systemPrompt: _systemPrompt,
      request: ModelRequest(
        tools: offeredTools(
          given.values,
          mayEndTurnWithoutReplying: mayEndTurnWithoutReplying(history),
        ),
        turns: summary.input,
      ).encode(),
      builtFrom: [for (final e in summary.covered) e.hash],
    );
    stdout.writeln(
      'agent_loop: summarizing up to ${upTo.hex} at step $step, '
      'model-request ${requestHash.hex}',
    );
    final asked = Program.askTheModel.runOrFail<ModelReply>(
      ModelRequestEntryId(request: EntryId.parse(requestHash.hex)!),
      then: (ModelReply reply) => Done(reply),
    );
    switch (await asked.next(
      ProposesAtNextPlace.forTheModelCall(link, step: step),
    )) {
      case Done(value: FinishedReply()):
        stdout.writeln('agent_loop: summarized');
      case Done(value: CutOffReply() || ProposedToolCalls()):
        stderr.writeln('agent_loop: summary did not finish, not used');
      case Failed(:final why):
        stderr.writeln('agent_loop: summary call failed: $why');
      case Action():
        throw StateError('runOrFail returned an unresolved Action');
    }
  }

  // Proposes [fetch], [tool]'s action, at [place], and logs how it ended.
  // What the model hears of the outcome is read from history.
  Future<void> runTool(
    ProposedForAnIntent place,
    OneActionTool tool,
    WebFetch fetch,
  ) async {
    final ProposedForAnIntent(:step, :intent) = place;
    latestOwn = place;
    stdout.writeln('agent_loop: running tool ${tool.name} at $place');
    final outcome = await ProposesAtNextPlace.forIntent(
      link,
      step: step,
      intent: intent,
    ).propose(Program.fetch, fetch);
    switch (outcome) {
      case Ran():
        stdout.writeln('agent_loop: tool ${tool.name} ran at $place');
      case NothingRan(:final why):
        stderr.writeln('agent_loop: tool ${tool.name} refused at $place: $why');
      case StoppedPartway(:final why):
        stderr.writeln(
          'agent_loop: tool ${tool.name} stopped partway at $place: $why',
        );
    }
  }

  // Does whatever the history owes now, if anything.
  Future<void> doOwed() async {
    switch (stepOwed(
      history,
      tools: tools(),
      latestOwn: latestOwn,
      compactMargin: options.compactMargin,
    )) {
      case null:
        return;
      case ModelCallOwed(:final after):
        await askTheModel(after);
      case ReplyOwed(:final step, :final reply, :final turnAndStep):
        await sayBack(
          step,
          shownText(reply.reply),
          'answer at step $step',
          turnAndStep: turnAndStep,
          usage: reply.reply.usage,
        );
      case FailureNoticeOwed(:final step, :final why, :final turnAndStep):
        await sayBack(
          step,
          'The model call failed: $why',
          'failure notice',
          turnAndStep: turnAndStep,
        );
      case ToolActionOwed(:final place, :final tool, :final fetch):
        await runTool(place, tool, fetch);
      case ModelCallsSpent(:final step):
        await sayBack(
          step,
          'I stopped after $maxModelCallsPerMessage model calls for this '
              'message without an answer.',
          'notice that its model calls are spent',
        );
      case SummaryOwed(:final upTo, :final step):
        await summarize(upTo, step);
    }
  }

  // The backlog is only read, never answered as it arrives: a message in it
  // may already have its answer further on. Once caught up, the loop
  // answers whatever is owed after each event.
  Future<Never> follow() async {
    var caughtUp = false;
    await for (final item in followTrajectoryHistory(
      reader,
      trajectory: trajectory,
    )) {
      switch (item) {
        case CaughtUpWithTrajectory():
          if (caughtUp) continue;
          caughtUp = true;
          if (lastOwnEntry(history) case final lastOwn?) {
            chain.resumeAfter(lastOwn);
          }
          final last = lastPlace(history);
          nextStep = (last?.step ?? -1) + 1;
          latestOwn = last;
          stdout.writeln('agent_loop: caught up at place ${last ?? 'none'}');
          final given = admittedMakeup(history).makeup?.givenTools ?? const {};
          final runnable = runnableTools(given);
          for (final name in given.keys.where(
            (n) => !runnable.containsKey(n),
          )) {
            stderr.writeln(
              name == endTurnWithoutReplying.name
                  ? 'agent_loop: not offering given tool $name: the loop '
                        'offers its own tool by that name'
                  : 'agent_loop: not offering given tool $name: this loop '
                        'cannot run its proposal',
            );
          }
          await doOwed();
        case TrajectoryEvent event:
          history.add(event);
          if (!caughtUp) continue;
          await doOwed();
      }
    }
    throw const FeedEnded("the trajectory's history");
  }

  // The results can end while the history waits on its next event.
  return Future.any([follow(), link.ended]);
}

/// The context, in tokens, a final reply may leave before the loop
/// summarizes: room for the summary call's own reply, the next message and
/// its answer.
const _defaultCompactMargin = 40000;

final class _Options {
  const _Options({
    required this.logbookRead,
    required this.logbookWrite,
    required this.compactMargin,
  });

  final String logbookRead;
  final String logbookWrite;

  /// See [_defaultCompactMargin].
  final int compactMargin;

  /// Reads `--logbook-read`, `--logbook-write` and, optionally,
  /// `--compact-margin`.
  static _Options? parse(List<String> args) {
    String? logbookRead;
    String? logbookWrite;
    var compactMargin = _defaultCompactMargin;
    for (var i = 0; i < args.length; i++) {
      switch (args[i]) {
        case '--compact-margin' when i + 1 < args.length:
          final margin = int.tryParse(args[++i]);
          if (margin == null || margin < 0) return null;
          compactMargin = margin;
        case '--logbook-read' when i + 1 < args.length:
          logbookRead = args[++i];
        case '--logbook-write' when i + 1 < args.length:
          logbookWrite = args[++i];
        default:
          return null;
      }
    }
    return logbookRead != null && logbookWrite != null
        ? _Options(
            logbookRead: logbookRead,
            logbookWrite: logbookWrite,
            compactMargin: compactMargin,
          )
        : null;
  }
}
