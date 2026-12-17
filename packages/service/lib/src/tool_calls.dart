/// How the model's own tool calls meet a trajectory's given tools: the
/// tools it is offered ([offeredTools]), the tool each call names
/// ([toolCalled]), and what it hears back about a fetch ([fetchResult]).
///
/// What the model hears is the loop's to decide, since only it knows what
/// success means for each kind of action. One rule holds for every kind:
/// [ToolRefused] comes only from [NothingRan], so the model is never told
/// a call was refused when something ran.
library;

import 'dart:convert' show jsonEncode;

import 'package:checked_json/checked_json.dart'
    show JsonFieldException, JsonObject;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show NothingRan, Outcome, Ran, StoppedPartway;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show
        BodyNotKept,
        BodyTooLargeToRecord,
        BytesBody,
        NoBody,
        RedirectNotFollowedResponse,
        SuccessfulResponse,
        TextBody,
        UnsuccessfulResponse,
        WebResponse;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show
        IllFormedName,
        OfferedTool,
        ToolCall,
        ToolFailed,
        ToolName,
        ToolRan,
        ToolRefused,
        ToolResult,
        WellFormedName;

import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show Action, ActionCase, FetchAction, NotAnAction;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show OneActionTool, ParameterName, Value;
import 'package:is_tool_expression_language/is_tool_expression_language.dart'
    show Evaluated, Refused, evaluate;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show WebFetch;

/// The tools among [given] this loop runs, keyed by name: those that
/// propose a fetch, the one action whose outcome this loop knows how to
/// tell the model ([fetchResult]). A given tool named as the loop's own
/// [endTurnWithoutPosting] is left out, so a call by that name means one
/// thing.
Map<ToolName, OneActionTool> runnableTools(
  Map<ToolName, OneActionTool> given,
) => {
  for (final MapEntry(:key, :value) in given.entries)
    if (ActionCase.parse(value.action.value) == ActionCase.fetch &&
        key != endTurnWithoutPosting.name)
      key: value,
};

/// [tools] as the model is shown them: name, description and input schema
/// only. A tool's action, the expression that works out the address it
/// fetches and who it goes as, is a person's choice: the model only fills
/// in the call's fields the expression reads, and is never shown it.
/// [endTurnWithoutPosting] comes last when [mayEndTurnWithoutPosting].
List<OfferedTool> offeredTools(
  Iterable<OneActionTool> tools, {
  required bool mayEndTurnWithoutPosting,
}) => [
  for (final tool in tools) tool.offered,
  if (mayEndTurnWithoutPosting) endTurnWithoutPosting,
];

/// The loop's own tool for ending a turn with nothing posted. No action is
/// proposed for it: the loop reads the call from the model's answer, and
/// the step is over. It is offered only on a turn every message of which
/// was said by a bot.
final endTurnWithoutPosting = OfferedTool(
  name: ToolName.of('end_turn_without_posting'),
  description:
      'End your turn without posting. Use it when the latest message needs '
      'nothing from you: another agent acknowledging or thanking you, an '
      'answer that settles the matter, or a post that would only repeat '
      'what has been said. Call it alone: your turn ends '
      'and nothing is posted. It is offered only when the messages you are '
      'answering came from bots, never when a person may be waiting on you.',
  inputSchema: JsonObject.of({
    'type': 'object',
    'properties': <String, Object?>{},
  }),
);

/// Whether [call] names [endTurnWithoutPosting].
bool callsEndTurnWithoutPosting(ToolCall call) => switch (call.name) {
  WellFormedName(:final name) => name == endTurnWithoutPosting.name,
  IllFormedName() => false,
};

/// What the model hears for its [endTurnWithoutPosting] call, made alone:
/// the turn ended, and nothing was posted.
const turnEndedWithoutPosting = ToolRan(
  'Your turn ended. Nothing was posted.',
);

/// What the model hears for an [endTurnWithoutPosting] call made beside
/// other calls: it ended nothing, and the other calls ran.
final endTurnNotAlone = ToolFailed(
  '${endTurnWithoutPosting.name} ends a turn only as the one call in an '
  'answer, so nothing was ended. If there is still nothing to say once '
  "you have the other calls' results, call it alone.",
);

/// Whether a call the model made can run: [CallRuns] or [CallCannotRun].
sealed class CallToTool {
  const CallToTool();
}

/// The call names [tool], its input reads as the tool's input, and the
/// tool's expression, worked out from that input, is [fetch].
final class CallRuns extends CallToTool {
  const CallRuns(this.tool, {required this.fetch});

  final OneActionTool tool;

  /// What the call proposes, read by the flight director's own reader of
  /// an action, so the loop proposes only what the flight director can
  /// read.
  final WebFetch fetch;
}

/// The call can't run, and [result] tells the model why: nothing ran, but
/// nothing was refused either, so it is a [ToolFailed].
final class CallCannotRun extends CallToTool {
  const CallCannotRun(this.result);

  final ToolFailed result;
}

/// The tool among [tools], keyed by name, that [call] names, with its input
/// read by the tool's own [OneActionTool.input] and its proposal worked
/// out by TEL. A name that was never offered, well formed or not, can't
/// run; nor can a call whose proposal TEL refuses, or that the flight
/// director's reader wouldn't read as a fetch. Every step is pure, so a replay comes
/// to the same answer without anything written for it.
CallToTool toolCalled(ToolCall call, Map<ToolName, OneActionTool> tools) {
  final tool = switch (call.name) {
    WellFormedName(:final name) => tools[name],
    IllFormedName() => null,
  };
  if (tool == null) {
    return CallCannotRun(
      ToolFailed('no tool named ${jsonEncode(call.name.asSent)}'),
    );
  }
  final Map<ParameterName, Value> arguments;
  try {
    arguments = tool.argumentsFor(call.input.object);
  } on JsonFieldException catch (e) {
    return CallCannotRun(ToolFailed("${tool.name}'s input: ${e.message}"));
  }
  return switch (evaluate(tool.actionInput, arguments: arguments)) {
    Refused(:final reason) => CallCannotRun(
      ToolFailed(
        "${tool.name}'s proposal couldn't be worked out from the call: "
        '$reason',
      ),
    ),
    Evaluated(:final value) => _asFetch(tool, value.toJson()),
  };
}

/// [proposed], what [tool]'s expression worked out to, read by the flight
/// director's own reader of an action: a [CallRuns] only when it reads as a
/// fetch.
CallToTool _asFetch(OneActionTool tool, Object proposed) {
  final JsonObject json;
  try {
    json = JsonObject.of({'action': tool.action.value, 'input': proposed});
  } on JsonFieldException catch (e) {
    return CallCannotRun(
      ToolFailed("${tool.name}'s proposal isn't JSON: ${e.message}"),
    );
  }
  return switch (Action.read(json)) {
    FetchAction(:final fetch) => CallRuns(tool, fetch: fetch),
    NotAnAction(:final why) => CallCannotRun(
      ToolFailed(
        "${tool.name}'s proposal isn't one the flight director reads: $why",
      ),
    ),
    Action() => CallCannotRun(
      ToolFailed(
        '${tool.name} proposes ${tool.action}, which this loop '
        "doesn't run",
      ),
    ),
  };
}

/// What the model hears about a fetch whose outcome is [outcome], or null
/// when the outcome couldn't be read.
ToolResult fetchResult(Outcome<WebResponse>? outcome) => switch (outcome) {
  null => const ToolFailed(
    "its outcome couldn't be read, so it may have run; don't retry it",
  ),
  NothingRan(:final why) => ToolRefused(why),
  StoppedPartway(:final why) => ToolFailed(
    "it stopped partway, so it may have partly happened; don't retry it: "
    '$why',
  ),
  Ran(output: UnsuccessfulResponse(:final status, :final refusedBecause)) =>
    ToolFailed(
      'the site answered $status: ${refusedBecause ?? 'no reason given'}',
    ),
  // Neither where the redirect pointed nor why the driver stopped is told:
  // the site chose the first, and the second describes the tool's grant or
  // how a name resolves, which are not the model's to know.
  Ran(output: RedirectNotFollowedResponse(:final status)) => ToolFailed(
    'the site answered $status, a redirect this tool does not follow; '
    "the request reached the site, so don't repeat it",
  ),
  Ran(output: SuccessfulResponse(body: TextBody(:final text))) => ToolRan(text),
  Ran(output: SuccessfulResponse(body: NoBody() || BytesBody())) =>
    const ToolFailed('the site answered with no text'),
  Ran(output: SuccessfulResponse(body: BodyNotKept())) => const ToolFailed(
    "the site's answer wasn't the shape this tool keeps",
  ),
  Ran(output: SuccessfulResponse(body: BodyTooLargeToRecord())) =>
    const ToolFailed(
      "the site's answer was too large to keep, so it was left out",
    ),
};

/// What the model hears about a call the loop never ran: nothing ran, but
/// nothing was refused, so it is a [ToolFailed]. Every call is answered,
/// since a provider refuses a request with a call left unanswered.
const notRun = ToolFailed('it was not run');
