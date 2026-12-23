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
    show JsonFieldException, JsonObject, JsonValue;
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
    show Action, ActionCase, FetchAction, MakeWebRequestsAction, NotAnAction;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show OneActionTool, ParameterName, Value;
import 'package:is_tool_expression_language/is_tool_expression_language.dart'
    show Evaluated, Refused, evaluate;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show ChangingRequests, ResponseBody, WebFetch, TextCut, TextWindow;

/// The tools among [given] this loop runs, keyed by name: those whose one
/// action is a fetch or web requests that change something, the actions
/// whose outcome this loop knows how to tell the model
/// ([ActionOfToolCall.heardFrom]). A given tool named as the loop's own
/// [endTurnWithoutPosting] is left out, so a call by that name means one
/// thing.
Map<ToolName, OneActionTool> runnableTools(
  Map<ToolName, OneActionTool> given,
) => {
  for (final MapEntry(:key, :value) in given.entries)
    if (switch (ActionCase.parse(value.action.value)) {
          ActionCase.fetch || ActionCase.makeWebRequests => true,
          ActionCase.read ||
          ActionCase.readBytes ||
          ActionCase.write ||
          ActionCase.run ||
          ActionCase.post ||
          ActionCase.askTheModel ||
          null => false,
        } &&
        key != endTurnWithoutPosting.name)
      key: value,
};

/// The action a tool call proposes, of the kinds this loop runs: a
/// [FetchOfToolCall] or a [WebRequestsOfToolCall].
sealed class ActionOfToolCall {
  const ActionOfToolCall();

  /// The action as the flight director reads it.
  Action<Object> get action;

  /// What the model hears about this action given its outcome's [result],
  /// or null when the outcome couldn't be read.
  ToolResult heardFrom(JsonValue? result);
}

/// A tool call's fetch.
final class FetchOfToolCall extends ActionOfToolCall {
  const FetchOfToolCall(this.fetch);

  final WebFetch fetch;

  @override
  FetchAction get action => FetchAction(fetch);

  @override
  ToolResult heardFrom(JsonValue? result) {
    final outcome = result == null ? null : _decoded(action, result);
    return switch ((fetch.readAs, outcome)) {
      (
        final window?,
        Ran(output: SuccessfulResponse(textCut: final cut?, :final body)),
      ) =>
        textResult(window, cut, body),
      // The fetch was done but its text wasn't read, so nothing changed.
      (_?, StoppedPartway(:final why, done: SuccessfulResponse())) =>
        ToolFailed("the document's text couldn't be read: $why"),
      _ => fetchResult(outcome),
    };
  }
}

/// What the model hears about a window of a fetched document's text: the
/// [body] cut from the document [cut] describes, for [window], with where
/// it sits and how to read on, with the fingerprint the model compares
/// across reads to see the document changed; or why there is none.
ToolResult textResult(TextWindow window, TextCut cut, ResponseBody body) {
  final total = cut.totalChars;
  final fingerprint = cut.sha256.hex;
  final changed = switch (window.cutFrom) {
    final asked? => asked != cut.sha256,
    null => false,
  };
  return switch (body) {
    // The reader may start a window one character after the offset asked
    // for, so it never splits an escape: where the window sits comes from
    // the answer's own start, never the request's offset.
    // The driver counts a window in code points, as the reader does.
    TextBody(:final text) when text.isNotEmpty => ToolRan(
      '${cut.start > 0 ? _midTextLead : ''}$text\n\n'
      '${_whereTheWindowSits(cut.start, text.runes.length, total, fingerprint)}',
    ),
    TextBody() || NoBody() when changed => ToolFailed(
      'the document changed since the window you read: it is now $total '
      'characters, fingerprint $fingerprint. Start again from offset 0, '
      'since earlier offsets may point at different text',
    ),
    TextBody() || NoBody() => ToolRan(
      '[Nothing from offset ${window.offset}: the document has $total '
      'characters, fingerprint $fingerprint.]',
    ),
    BodyTooLargeToRecord() => ToolFailed(
      'the window was too large to keep; ask for fewer characters with '
      'maxChars. The document has $total characters, fingerprint '
      '$fingerprint',
    ),
    BytesBody() ||
    BodyNotKept() => const ToolFailed("the document's text wasn't kept"),
  };
}

/// Opens a window whose answer starts past the document's beginning. The reader
/// escapes a stranger's text only at real line starts in the whole
/// document, so a window cut mid-line could otherwise open with text such
/// as `# Fake heading` that reads as a line start.
const _midTextLead = '…';

/// The line after a window of [length] characters from [offset] of a
/// document of [total], fingerprinted [fingerprint]: where it ends, and how
/// to read on when it doesn't reach the end.
String _whereTheWindowSits(
  int offset,
  int length,
  int total,
  String fingerprint,
) {
  final end = offset + length;
  return end >= total
      ? '[Characters $offset to $end of $total: the end of the document. '
            'Fingerprint $fingerprint.]'
      : '[Characters $offset to $end of $total, fingerprint $fingerprint. '
            'To read on, call again with offset $end. If a later read shows '
            'a different fingerprint, the document changed: start again from '
            'offset 0.]';
}

/// A tool call's web requests that change something, such as saving a file.
final class WebRequestsOfToolCall extends ActionOfToolCall {
  const WebRequestsOfToolCall(this.requests);

  final ChangingRequests requests;

  @override
  MakeWebRequestsAction get action => MakeWebRequestsAction(requests);

  @override
  ToolResult heardFrom(JsonValue? result) => webRequestsResult(
    result == null ? null : _decoded(action, result),
    requestCount: requests.requests.length,
  );
}

/// [result] read as [action]'s outcome, or null when it doesn't decode.
Outcome<O>? _decoded<O extends Object>(Action<O> action, JsonValue result) {
  try {
    return action.outcomeFromJson(result);
  } on FormatException {
    return null;
  }
}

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
const turnEndedWithoutPosting = ToolRan('Your turn ended. Nothing was posted.');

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
/// tool's expression, worked out from that input, is [action].
final class CallRuns extends CallToTool {
  const CallRuns(this.tool, {required this.action});

  final OneActionTool tool;

  /// What the call proposes, read by the flight director's own reader of
  /// an action, so the loop proposes only what the flight director can
  /// read.
  final ActionOfToolCall action;
}

/// The call can't run, and [result] tells the model why: nothing ran, but
/// nothing was refused either, so it is a [ToolFailed].
final class CallCannotRun extends CallToTool {
  const CallCannotRun(this.result);

  final ToolFailed result;
}

/// The tool among [tools], keyed by name, that [call] names, with its input
/// read by the tool's own [OneActionTool.input] and its proposal worked out by
/// TEL. A name that was never offered, well formed or not, can't run; nor can a
/// call whose proposal TEL refuses, or that the flight director's reader
/// wouldn't read as an action this loop runs. Every step is pure, so a replay comes to the same
/// answer without anything written for it.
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
    Evaluated(:final value) => _asRunnable(tool, value.toJson()),
  };
}

/// [proposed], what [tool]'s expression worked out to, read by the flight
/// director's own reader of an action: a [CallRuns] only when it reads as an
/// action this loop runs.
CallToTool _asRunnable(OneActionTool tool, Object proposed) {
  final JsonObject json;
  try {
    json = JsonObject.of({'action': tool.action.value, 'input': proposed});
  } on JsonFieldException catch (e) {
    return CallCannotRun(
      ToolFailed("${tool.name}'s proposal isn't JSON: ${e.message}"),
    );
  }
  return switch (Action.read(json)) {
    FetchAction(:final fetch) => CallRuns(tool, action: FetchOfToolCall(fetch)),
    MakeWebRequestsAction(:final requests) => CallRuns(
      tool,
      action: WebRequestsOfToolCall(requests),
    ),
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

/// What the model hears about a tool's [requestCount] web requests that
/// change something, whose outcome is [outcome], or null when the outcome
/// couldn't be read. Unlike a fetch, a change that succeeded with no body
/// kept still happened, so it is a [ToolRan]; one that stopped says which
/// requests went through, since those changes stand.
ToolResult webRequestsResult(
  Outcome<List<WebResponse>>? outcome, {
  required int requestCount,
}) => switch (outcome) {
  null => const ToolFailed(
    "its outcome couldn't be read, so it may have changed something; "
    "don't retry it",
  ),
  NothingRan(:final why) => ToolRefused(why),
  StoppedPartway(:final why, :final done) => _stoppedHeard(
    why,
    done ?? const [],
    requestCount,
  ),
  Ran(output: [final only]) => _changeHeard(only),
  Ran(:final output) => _changesHeard(output),
};

/// Requests that stopped after [answered] of [requestCount]: each answered
/// one as heard; then, unless the last answer is the refusal it stopped at,
/// the request it stopped in, whose effect is unknown; then each one never
/// sent. Numbered from 1 when there is more than one line.
ToolFailed _stoppedHeard(
  String why,
  List<WebResponse> answered,
  int requestCount,
) {
  final stoppedAtAnAnswer = switch (answered.lastOrNull) {
    SuccessfulResponse() || null => false,
    UnsuccessfulResponse() || RedirectNotFollowedResponse() => true,
  };
  final lines = [
    for (final response in answered) _textOf(_changeHeard(response)),
    if (!stoppedAtAnAnswer)
      "it stopped partway, so it may have changed something; don't retry "
          'it: $why',
    for (
      var n = answered.length + (stoppedAtAnAnswer ? 1 : 2);
      n <= requestCount;
      n++
    )
      'not sent',
  ];
  return ToolFailed(
    lines.length == 1
        ? lines.single
        : [for (final (i, line) in lines.indexed) 'request ${i + 1}: $line']
              .join('\n'),
  );
}

/// [responses], more than one, each numbered from 1; a [ToolFailed] when
/// any failed, naming which went through.
ToolResult _changesHeard(List<WebResponse> responses) {
  final heard = [for (final r in responses) _changeHeard(r)];
  final lines = [
    for (final (i, h) in heard.indexed) 'request ${i + 1}: ${_textOf(h)}',
  ].join('\n');
  return heard.every((h) => h is ToolRan) ? ToolRan(lines) : ToolFailed(lines);
}

String _textOf(ToolResult result) => switch (result) {
  ToolRan(:final text) || ToolFailed(:final text) => text,
  ToolRefused(:final why) => why,
};

/// What the model hears about one change's [response].
ToolResult _changeHeard(WebResponse response) => switch (response) {
  UnsuccessfulResponse(:final status, :final refusedBecause) => ToolFailed(
    'the site answered $status: ${refusedBecause ?? 'no reason given'}',
  ),
  RedirectNotFollowedResponse(:final status) => ToolFailed(
    'the site answered $status, a redirect this tool does not follow; '
    "the request reached the site, so don't repeat it",
  ),
  SuccessfulResponse(body: TextBody(:final text)) when text.isNotEmpty =>
    ToolRan(text),
  SuccessfulResponse(:final status) => ToolRan(
    'done: the site answered $status',
  ),
};
