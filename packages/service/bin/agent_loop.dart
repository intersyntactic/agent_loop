/// The loop's entry point: run as `agent-loop@<loop-user>`, one per trajectory,
/// with no arguments beyond the two logbook sockets — the loop itself gets no
/// account and no network of its own; the flight director makes the model call,
/// choosing its account, model and effort from the live rules and the person's
/// choice, so a call names only its request. It finds its own assignment in the
/// logbook rather than being told its trajectory (infra's polkit can start only
/// named template units, so trajectory_runner can pass no per-trajectory
/// argument), follows its trajectory's history live (the docking station's
/// admissions and its own chain, merged), and, whenever the turn rule says the
/// agent should answer, records a model request and proposes [AskTheModel]
/// through the logbook, naming it.
///
/// Each model call is one step, counted from 0: the call through
/// [ProposesAtNextPlace.forTheModelCall], then, when the model answers, a post
/// of its answer through [ProposesAtNextPlace.forThePost] at the same step. A
/// restarted loop's next step follows the latest place in its history.
///
/// A post is one action ([postAction]): its text and footer, which the flight
/// director posts to the post endpoint the trajectory's starting admission
/// recorded, as the account the live rules grant, drawn by that surface's
/// writer. So the loop knows no external system and holds no account.
///
/// When the model call is refused, the step's post says why, so its sender
/// decides what to do. A refused post is only logged: the way back to the
/// person is what failed.
///
/// The model is offered the tools among those the trajectory was admitted
/// with that the loop can run ([runnableTools]), inside the request
/// ([offeredTools]); it logs the rest once it has caught up. An answer that
/// calls tools ends its step with each call's action, worked out by TEL from
/// the call ([toolCalled]), one at a time, each at its own intent; the next
/// step asks the model again with every call's result. What to do next is
/// always read from the history ([stepOwed]), so a restarted loop picks up
/// its calls where it left off.
///
/// On a turn every message of which a bot said, the model is also offered
/// [endTurnWithoutPosting]: called alone, the step ends with nothing
/// posted, read from its answer in the history like any other step.
///
/// When a final answer leaves less than `--compact-margin` tokens of the
/// model's context window, the loop asks the model for a summary as a step
/// of its own, once nothing else is owed, and later requests send the
/// summary in place of what it covers (lib/src/history_compaction.dart).
///
/// What this program prints is kept outside the logbook, so it names entries
/// and never quotes text a person, the model, a tool or a platform wrote: a
/// refusal's or failure's reason can hold any of those, and is read in the
/// result entry that [TrajectoryProposalLink] prints the id of.
library;

import 'dart:io';

import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show
        CutOffModelOutput,
        FinishedModelOutput,
        ModelOutput,
        ModelRequest,
        ModelUsage,
        ProposedToolCalls,
        ToolName;
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show Action, AskTheModelAction, ModelRequestEntryId;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show
        HistorySummaryAsked,
        PlaceInTrajectory,
        ProposedAgainAfterVerdict,
        ProposedForAnApprovalCard,
        ProposedForAnIntent,
        ProposedForTheModelCall,
        ProposedForThePost;
import 'package:is_tool_call_handler/is_tool_call_handler.dart'
    show Done, Failed, NeedsAction, Result;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_client/is_logbook_client.dart' show LogbookReader;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show NothingRan, Outcome, Ran, StoppedPartway;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show LoopUser;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;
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
    'you propose an action: the flight director checks it against what '
    'this conversation allows, then carries it out or refuses it, and you '
    'are told which. Some actions need a person to approve them first: a '
    'card then asks for you, giving what you wrote beside the tool call as '
    'your reason, so say why when you call one. What you post goes back to '
    'the conversation you were asked in, through the flight director too. Every request to you, and '
    'every action and its outcome, is written to a logbook, so what you do '
    'here is seen and kept. You have only the tools offered to you, and '
    'none when none are offered. In a long conversation, earlier parts may '
    'come back to you as your own summary of them.\n'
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
      'agent_loop: exiting ${ending.name} (${ending.code}): '
      '${withoutQuotedText(error)}',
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

  // Posts [text] back to whoever started the trajectory, as [step]'s post,
  // footered with [turnAndStep] and with [usage] when the model call
  // reported it. Whether it may go, and where, is the flight director's to
  // decide, and its refusal is kept in the logbook; the loop also logs that
  // it did not go in full, since there is no other way back.
  Future<void> sayBack(
    int step,
    String text,
    String what, {
    ({int turn, int step})? turnAndStep,
    ModelUsage? usage,
  }) async {
    final post = postAction(
      text: text,
      usage: usage,
      turnAndStep: turnAndStep,
      notice: noticeOfPreviousPost(history),
    );
    stdout.writeln('agent_loop: proposing the $what at step $step');
    final sent = await runToEnd(
      post,
      ProposesAtNextPlace.forThePost(link, step: step),
    );
    latestOwn = ProposedForThePost.at(step, 0);
    switch (sent) {
      case Done(:final value):
        stdout.writeln('agent_loop: $what sent, in $value message(s)');
      // Refused, or stopped partway with some of it posted: its result says.
      case Failed():
        stderr.writeln('agent_loop: $what was not sent in full');
      case NeedsAction():
        throw StateError('runToEnd returned an action still needed');
    }
  }

  // Asks the model at the next step, to answer [after]: a message, or a
  // tool call's result. An answer that calls a tool is posted to no one:
  // the history then owes its tool's action.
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
        mayEndTurnWithoutPosting: mayEndTurnWithoutPosting(history),
      ),
      items: trajectoryInput(window, tools: given),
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
    final Result<ModelOutput> outcome = await runToEnd(
      _askTheModel(requestHash),
      ProposesAtNextPlace.forTheModelCall(link, step: step),
    );
    // What is said back, if anything, is owed by the history once the
    // outcome arrives there (PostOwed, FailureNoticeOwed), so a loop that
    // restarts in between still says it.
    switch (outcome) {
      case Done(:final value):
        stdout.writeln(
          'agent_loop: model answered, ${value.text.length} characters',
        );
      case Failed():
        stdout.writeln('agent_loop: model call failed');
      case NeedsAction():
        throw StateError('runToEnd returned an action still needed');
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
        // step counts up from 0, so at never refuses it.
        HistorySummaryAsked.at(step: step, upTo: upTo)!.encode(),
      );
    }
    final requestHash = await recordModelRequestOnTrajectory(
      chain,
      systemPrompt: _systemPrompt,
      request: ModelRequest(
        tools: offeredTools(
          given.values,
          mayEndTurnWithoutPosting: mayEndTurnWithoutPosting(history),
        ),
        items: summary.input,
      ).encode(),
      builtFrom: [for (final e in summary.covered) e.hash],
    );
    stdout.writeln(
      'agent_loop: summarizing up to ${upTo.hex} at step $step, '
      'model-request ${requestHash.hex}',
    );
    switch (await runToEnd(
      _askTheModel(requestHash),
      ProposesAtNextPlace.forTheModelCall(link, step: step),
    )) {
      case Done(value: FinishedModelOutput()):
        stdout.writeln('agent_loop: summarized');
      case Done(value: CutOffModelOutput() || ProposedToolCalls()):
        stderr.writeln('agent_loop: summary did not finish, not used');
      case Failed():
        stderr.writeln('agent_loop: summary call failed');
      case NeedsAction():
        throw StateError('runToEnd returned an action still needed');
    }
  }

  // Logs how [what] ended.
  void logEnd(String what, Outcome<Object> outcome) {
    switch (outcome) {
      case Ran():
        stdout.writeln('agent_loop: $what ran');
      case NothingRan():
        stderr.writeln('agent_loop: $what refused');
      case StoppedPartway():
        stderr.writeln('agent_loop: $what stopped partway');
    }
  }

  // Proposes [action], [tool]'s, at [place], and logs how it ended. What
  // the model hears of the outcome is read from history.
  Future<void> runTool(
    ProposedForAnIntent place,
    OneActionTool tool,
    ActionOfToolCall action,
  ) async {
    final ProposedForAnIntent(:step, :intent) = place;
    latestOwn = place;
    stdout.writeln('agent_loop: running tool ${tool.name} at $place');
    final proposing = ProposesAtNextPlace.forIntent(
      link,
      step: step,
      intent: intent,
    );
    final Outcome<Object> outcome = switch (action) {
      FetchOfToolCall(:final action) => await proposing.carryOut(action),
      WebRequestsOfToolCall(:final action) => await proposing.carryOut(action),
      RunOfToolCall(:final action) => await proposing.carryOut(action),
    };
    logEnd('tool ${tool.name} at $place', outcome);
  }

  // Proposes [owed]'s card. A person's verdict on it arrives in history.
  Future<void> askForApproval(ApprovalCardOwed owed) async {
    final ApprovalCardOwed(:first, :card) = owed;
    latestOwn = ProposedForAnApprovalCard.of(first);
    stdout.writeln('agent_loop: asking for approval of the action at $first');
    logEnd(
      'approval card for $first',
      await ProposesAtNextPlace.forTheApprovalCard(
        link,
        first: first,
      ).carryOut(card),
    );
  }

  // Proposes [action] again at [place], now that its card was judged. What
  // the model hears of the outcome is read from history.
  Future<void> proposeAgain(
    ProposedAgainAfterVerdict place,
    Action<Object> action,
  ) async {
    latestOwn = place;
    stdout.writeln('agent_loop: proposing again at $place');
    logEnd(
      'action proposed again at $place',
      await ProposesAtNextPlace.afterVerdict(
        link,
        place: place,
      ).carryOut(action),
    );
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
      case PostOwed(:final step, :final said, :final turnAndStep):
        await sayBack(
          step,
          shownText(said.output),
          'answer at step $step',
          turnAndStep: turnAndStep,
          usage: said.output.usage,
        );
      case FailureNoticeOwed(:final step, :final why, :final turnAndStep):
        await sayBack(
          step,
          'The model call failed: $why',
          'failure notice',
          turnAndStep: turnAndStep,
        );
      case ToolActionOwed(:final place, :final tool, :final action):
        await runTool(place, tool, action);
      case final ApprovalCardOwed owed:
        await askForApproval(owed);
      case LaterProposalOwed(:final place, :final action):
        await proposeAgain(place, action);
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
              name == endTurnWithoutPosting.name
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

/// The context, in tokens, a final answer may leave before the loop
/// summarizes: room for the summary call's own output, the next message and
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

/// A model call sending the model-request entry [requestHash], done with
/// the model's whole output.
Result<ModelOutput> _askTheModel(ObjectId requestHash) => NeedsAction.outputOf(
  AskTheModelAction(
    ModelRequestEntryId(request: EntryId.parse(requestHash.hex)!),
  ),
  then: Done.new,
);
