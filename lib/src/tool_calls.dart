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

import 'package:checked_json/checked_json.dart' show JsonFieldException;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show NothingRan, Outcome, Ran, StoppedPartway;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show
        BodyNotKept,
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

import 'package:is_airlock_api/is_airlock_api.dart'
    show
        NotAProgramWithInput,
        Program,
        ProgramWithInput,
        ReadOfProgramWithInput,
        WebFetch;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show AirlockProgramName, OneActionTool;
import 'package:is_tool_expression_language/is_tool_expression_language.dart'
    show evaluate;

final _fetch = AirlockProgramName.parse(Program.fetch.name)!;

/// The tools among [given] this loop runs, keyed by name: those that
/// propose a fetch, the one program whose outcome this loop knows how to
/// tell the model ([fetchResult]).
Map<ToolName, OneActionTool> runnableTools(
  Map<ToolName, OneActionTool> given,
) => {
  for (final MapEntry(:key, :value) in given.entries)
    if (value.program == _fetch) key: value,
};

/// [tools] as the model is shown them: name, description and input schema
/// only. A tool's action, such as the address it fetches and who it goes
/// as, is a person's choice and never reaches the model.
List<OfferedTool> offeredTools(Iterable<OneActionTool> tools) => [
  for (final tool in tools) tool.offered,
];

/// Whether a call the model made can run: [CallRuns] or [CallCannotRun].
sealed class CallToTool {
  const CallToTool();
}

/// The call names [tool], its input reads as the tool's input, and the
/// tool's expression, worked out from that input, is [fetch].
final class CallRuns extends CallToTool {
  const CallRuns(this.tool, {required this.fetch});

  final OneActionTool tool;

  /// What the call proposes, read by the airlock's own reader of a
  /// proposal, so the loop proposes only what the airlock can read.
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
/// run; nor can a call whose proposal TEL refuses, or that the airlock's
/// reader wouldn't read as a fetch. Every step is pure, so a replay comes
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
  final Object? proposed;
  try {
    proposed = evaluate(
      tool.programInput,
      arguments: tool.argumentsFor(call.input.object),
    ).toJson();
  } on JsonFieldException catch (e) {
    return CallCannotRun(ToolFailed("${tool.name}'s input: ${e.message}"));
  } on FormatException catch (e) {
    // TEL 0.1.0 refuses by throwing one of these three; any other throw is
    // a bug in TEL and propagates.
    return _refusedByTel(tool, e.message);
    // ignore: avoid_catching_errors, TEL 0.1.0 refuses a missing argument or an oversized result with ArgumentError.
  } on ArgumentError catch (e) {
    return _refusedByTel(tool, '${e.message}');
  } on Exception catch (e) {
    return _refusedByTel(tool, '$e');
  }
  return switch (_readAsTheAirlockWould(tool.program, proposed)) {
    ProgramWithInput<WebFetch, WebResponse>(:final input) => CallRuns(
      tool,
      fetch: input,
    ),
    NotAProgramWithInput(:final why) => CallCannotRun(
      ToolFailed("${tool.name}'s proposal isn't one the airlock reads: $why"),
    ),
    ProgramWithInput() => CallCannotRun(
      ToolFailed(
        '${tool.name} proposes ${tool.program}, which this loop '
        "doesn't run",
      ),
    ),
  };
}

ReadOfProgramWithInput _readAsTheAirlockWould(
  AirlockProgramName program,
  Object? input,
) => ProgramWithInput.read(program.value, input);

CallCannotRun _refusedByTel(OneActionTool tool, String why) => CallCannotRun(
  ToolFailed(
    "${tool.name}'s proposal couldn't be worked "
    'out from the call: $why',
  ),
);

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
};

/// What the model hears about a call the loop never ran: nothing ran, but
/// nothing was refused, so it is a [ToolFailed]. Every call is answered,
/// since a provider refuses a request with a call left unanswered.
const notRun = ToolFailed('it was not run');
