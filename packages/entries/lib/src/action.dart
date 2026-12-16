part of 'entries.dart';

/// An action the agent loop may propose, with its input, giving back [O]
/// when it runs.
///
/// A closed set: [ReadAction], [ReadBytesAction], [WriteAction],
/// [RunAction], [MakeWebRequestsAction], [FetchAction], [PostAction] and
/// [AskTheModelAction]. Each case carries its own input, so an action
/// cannot be built with an input of another case's type.
///
/// A model call is one too, [AskTheModelAction]: the model is outside the
/// station, so the case's words leave the machine with every call.
sealed class Action<O extends Object> implements ReadOfAction {
  const Action._();

  /// [input] read as the action [actionCase] names, with [executable] the
  /// executable's name when it is [ActionCase.run], or why it is not one.
  /// The same reading [ActionProposedByAgentLoop.read] gives a proposal.
  static ReadOfAction read(
    String actionCase,
    Object? input, {
    Object? executable,
  }) {
    try {
      return _read(
        actionCase,
        input,
        executable,
        field: _inputKey,
        notAnAction: 'not an action',
      );
    } on FormatException catch (e) {
      return NotAnAction(e.message);
    }
  }

  /// Which case this is, as its wire name.
  ActionCase get actionCase;

  /// What this would do to the world, as far as its input alone says: what
  /// the flight director decides and the logbook keeps.
  Reach get reach;

  /// The body of an [ActionProposedByAgentLoop.kind] logbook entry
  /// proposing this at [at].
  String proposal({required PlaceInTrajectory at}) =>
      jsonEncode({'place': at.toJson(), ..._toJson()});

  /// [outcome] as the flight director writes it in an
  /// [outcomeOfProposedActionKind] logbook entry, by this action's codec.
  Object? outcomeToJson(Outcome<O> outcome) => outcome.toJson(_outputToJson);

  /// [json], as [outcomeToJson] wrote it, read back. Throws a
  /// [JsonFieldException] for the outcome's own fields and a
  /// [FormatException] naming the field for its output's.
  Outcome<O> outcomeFromJson(JsonValue json) => Outcome.fromJson(
    json,
    (output) => _outputFromJson(output.toJson(), '${output.path}'),
  );

  /// [f] given this action with its own output type, so a caller holding an
  /// `Action<Object>` can carry it out typed.
  T open<T>(T Function<O2 extends Object>(Action<O2> action) f) => f<O>(this);

  /// The keys that name this case on the wire, then its input.
  Map<String, Object?> _toJson() => {
    _caseKey: actionCase.wire,
    if (this case RunAction(:final program)) _executableKey: program.value,
    _inputKey: _inputToJson(),
  };

  Object? _inputToJson();
  Object? _outputToJson(O output);
  O _outputFromJson(Object? json, String field);
}

/// The wire name of each [Action] case.
enum ActionCase {
  read('read'),
  readBytes('read-bytes'),
  write('write'),
  run('run'),
  makeWebRequests('make-web-requests'),
  fetch('fetch'),
  post('post-to-trajectory-conversation'),
  askTheModel('model');

  const ActionCase(this.wire);

  /// [raw] as a case, or null when no case has that wire name.
  static ActionCase? parse(String raw) {
    for (final c in values) {
      if (c.wire == raw) return c;
    }
    return null;
  }

  final String wire;
}

const _caseKey = 'program';
const _executableKey = 'executable';
const _inputKey = 'input';

/// What reading an action and its input came to: an [Action], or
/// [NotAnAction] with why.
sealed class ReadOfAction {}

/// A case name and input that are not an [Action], because [why]: no case
/// has that name, or the input is not that case's.
final class NotAnAction implements ReadOfAction {
  const NotAnAction(this.why);

  final String why;
}

/// The action [name] names with [input], [executable] the executable's
/// name when it is `run`. Throws a [FormatException] saying [notAnAction]
/// when no case is named, or naming the input's field, from [field], when
/// the input is not that case's.
Action<Object> _read(
  String name,
  Object? input,
  Object? executable, {
  required String field,
  required String notAnAction,
}) {
  final actionCase =
      ActionCase.parse(name) ?? (throw FormatException(notAnAction));
  if (actionCase != ActionCase.run && executable != null) {
    throw FormatException(notAnAction);
  }
  return switch (actionCase) {
    ActionCase.read => ReadAction(
      _namingField(RelativePath.fromJson)(input, field),
    ),
    ActionCase.readBytes => ReadBytesAction(
      _namingField(RelativePath.fromJson)(input, field),
    ),
    ActionCase.write => WriteAction(
      _namingField(FileText.fromJson)(input, field),
    ),
    ActionCase.run => RunAction(
      switch (executable) {
            final String raw => ProgramName.parse(raw),
            _ => null,
          } ??
          (throw FormatException(notAnAction)),
      _namingField(_fromPlain(Args.fromJson))(input, field),
    ),
    ActionCase.makeWebRequests => MakeWebRequestsAction(
      ChangingRequests.fromJson(input, field),
    ),
    ActionCase.fetch => FetchAction(WebFetch.fromJson(input, field)),
    ActionCase.post => PostAction(
      _namingField(_fromPlain(decodePostContent))(input, field),
    ),
    ActionCase.askTheModel => AskTheModelAction(
      ModelRequestEntryId.fromJson(input, field),
    ),
  };
}

/// Reads the file at [path] under the file driver's root.
final class ReadAction extends Action<ReadResult> {
  const ReadAction(this.path) : super._();

  final RelativePath path;

  @override
  ActionCase get actionCase => ActionCase.read;

  @override
  Reach get reach => Reads(path);

  @override
  Object? _inputToJson() => path.toJson();

  @override
  Object? _outputToJson(ReadResult output) => output.toJson();

  @override
  ReadResult _outputFromJson(Object? json, String field) =>
      _namingField(ReadResult.fromJson)(json, field);
}

/// Reads the exact bytes of the file at [path] under the file driver's
/// root, such as a .docx's zip. Every byte returned goes into the logbook,
/// so the driver refuses a file over its size limit.
final class ReadBytesAction extends Action<BytesReadResult> {
  const ReadBytesAction(this.path) : super._();

  final RelativePath path;

  @override
  ActionCase get actionCase => ActionCase.readBytes;

  @override
  Reach get reach => Reads(path, as: ReadsAs.bytes);

  @override
  Object? _inputToJson() => path.toJson();

  @override
  Object? _outputToJson(BytesReadResult output) => output.toJson();

  @override
  BytesReadResult _outputFromJson(Object? json, String field) =>
      _namingField(BytesReadResult.fromJson)(json, field);
}

/// Writes [file], creating its folder.
final class WriteAction extends Action<Wrote> {
  const WriteAction(this.file) : super._();

  final FileText file;

  @override
  ActionCase get actionCase => ActionCase.write;

  @override
  Reach get reach => Writes(file);

  @override
  Object? _inputToJson() => file.toJson();

  @override
  Object? _outputToJson(Wrote output) => output.toJson();

  @override
  Wrote _outputFromJson(Object? json, String field) =>
      _namingField(Wrote.fromJson)(json, field);
}

/// Starts [program], such as `git`, as a process with [args]; it reaches
/// whatever the process can.
final class RunAction extends Action<ExecResult> {
  const RunAction(this.program, this.args) : super._();

  final ProgramName program;
  final Args args;

  @override
  ActionCase get actionCase => ActionCase.run;

  @override
  Reach get reach => Runs(program, args);

  @override
  Object? _inputToJson() => args.toJson();

  @override
  Object? _outputToJson(ExecResult output) => output.toJson();

  @override
  ExecResult _outputFromJson(Object? json, String field) =>
      _namingField(_fromPlain(ExecResult.fromJson))(json, field);
}

/// Makes [requests] to the web, exactly these, in order, each to its origin
/// as its sign-in: what the tool that proposed them built.
///
/// The flight director knows no chat and no module. It decides the exact
/// requests, so the decision is about exactly what will be sent and can
/// refuse any of it before a byte leaves. It checks where a body goes,
/// never what it says. A request carries no headers, only a body with its
/// content type. Once allowed, the web driver is given the requests the
/// [Allow] itself holds, each bound to its redirect rule
/// ([GrantedWebRequests]). It sends them in order and stops at the first
/// that fails, without retrying.
final class MakeWebRequestsAction extends Action<List<WebResponse>> {
  const MakeWebRequestsAction(this.requests) : super._();

  final ChangingRequests requests;

  @override
  ActionCase get actionCase => ActionCase.makeWebRequests;

  @override
  Reach get reach => MakesWebRequests(requests);

  @override
  Object? _inputToJson() => requests.toJson();

  @override
  Object? _outputToJson(List<WebResponse> output) => [
    for (final r in output) encodeWebResponse(r),
  ];

  @override
  List<WebResponse> _outputFromJson(Object? json, String field) =>
      switch (json) {
        final List<Object?> list => [
          for (final (i, r) in list.indexed)
            _at('$field[$i]', () => decodeWebResponse(JsonValue.parse(r))),
        ],
        _ => throw FormatException('$field: not a list'),
      };
}

/// Fetches [fetch] from a site, through the sign-in it names, with a GET
/// that sends no body and no headers, and keeps the response's body as
/// [WebFetch.keep] asks: a document's bytes, or a listing's text.
///
/// Nothing is drawn from the logbook, since nothing is sent but the
/// address. The path is decided as written, so what the model chose for it
/// reaches only the origin the rules grant with that sign-in; a rule can
/// bound it further by prefix. Once allowed, the driver is given the GET
/// the [Allow] itself holds, bound to its redirect rule ([GrantedFetch]).
/// Every byte kept goes into the logbook in the outcome.
final class FetchAction extends Action<WebResponse> {
  const FetchAction(this.fetch) : super._();

  final WebFetch fetch;

  @override
  ActionCase get actionCase => ActionCase.fetch;

  @override
  Reach get reach => FetchesFromWeb(fetch);

  @override
  Object? _inputToJson() => fetch.toJson();

  @override
  Object? _outputToJson(WebResponse output) => encodeWebResponse(output);

  @override
  WebResponse _outputFromJson(Object? json, String field) =>
      _namingField(_fromPlain(decodeWebResponse))(json, field);
}

/// Posts [content] into the trajectory's conversation, the one its starting
/// message came from, and nowhere else, as the sign-in the flight director
/// chose.
///
/// The model gives the content alone. Where it goes and as whom are the
/// flight director's grant: the endpoint the docking station recorded when
/// it admitted the event that started the trajectory, and the sign-in the
/// rules let a post to it go as. The outcome is each [PostedMessage],
/// answering the granted endpoint, so the conversation the logbook records
/// is the grant's.
final class PostAction extends Action<List<PostedMessage>> {
  const PostAction(this.content) : super._();

  final PostContent content;

  @override
  ActionCase get actionCase => ActionCase.post;

  @override
  Reach get reach => PostsToTrajectoryConversation(content);

  @override
  Object? _inputToJson() => encodePostContent(content);

  @override
  Object? _outputToJson(List<PostedMessage> output) => [
    for (final message in output) encodePostedMessage(message),
  ];

  @override
  List<PostedMessage> _outputFromJson(Object? json, String field) =>
      switch (json) {
        final List<Object?> list => [
          for (final (i, message) in list.indexed)
            _namingField(_fromPlain(decodePostedMessage))(
              message,
              '$field[$i]',
            ),
        ],
        _ => throw FormatException('$field: not a list'),
      };
}

/// Asks the model, through the model driver, with the system prompt and
/// request the [ModelRequestFromPieces] entry at [requestEntry] holds.
///
/// The one action the loop proposes for itself rather than drawing from an
/// intent in the model's output: the loop holds no sign-in and has no
/// network, so this is its only way to reach the model. It names no
/// sign-in, model or effort: the flight director allows it as an
/// [AllowedModelCall], with the settings the person's newest allowed
/// choice names, or the rules' starting model when there is none.
///
/// To decide it, the flight director reads the [ModelRequestFromPieces] and
/// each of its pieces from this trajectory's own chain and hands their
/// stored bytes over in [GrantModelCall.entries]. Deciding checks them
/// against the call with [ModelRequestAsRead.of], naming each entry by its
/// bytes: any entry missing, on another chain, of another kind or
/// unreadable, or a text not joining to its sha256, denies the call as a
/// [ModelRequestNotAsNamed]. The allow lists those entries as its
/// [Allow.reads], the only entries its driver may read. The whole
/// [ModelReply] is the outcome, written once.
final class AskTheModelAction extends Action<ModelReply> {
  const AskTheModelAction(this.requestEntry) : super._();

  final ModelRequestEntryId requestEntry;

  @override
  ActionCase get actionCase => ActionCase.askTheModel;

  @override
  Reach get reach => CallsTheModel(requestEntry);

  @override
  Object? _inputToJson() => requestEntry.toJson();

  @override
  Object? _outputToJson(ModelReply output) => output.toJson();

  @override
  ModelReply _outputFromJson(Object? json, String field) =>
      _at(field, () => ModelReply.fromJson(json));
}

/// [fromJson] as a wire reader: what it throws names the field it read, as
/// a plain [FormatException], so an [Outcome] reading it as its output
/// doesn't name the field twice. A value that carries its route, such as an
/// output read from an outcome, is refused on that route, which already
/// names [field].
T Function(Object? json, String field) _namingField<T>(
  T Function(Object? json) fromJson,
) => (json, field) {
  try {
    return fromJson(json);
  } on JsonFieldException catch (e) {
    final routed = json is JsonValue && !json.path.isEmpty;
    throw FormatException(
      '${routed
          ? e.path
          : e.path.isEmpty
          ? field
          : '$field.${e.path}'}: not ${e.wanted}',
    );
  } on FormatException catch (e) {
    throw FormatException('$field: ${e.message}');
  }
};

/// [fromJson], which reads a [JsonValue], as a reader of a plain decoded
/// value; one that is not JSON is a [JsonFieldException] at its root.
T Function(Object? json) _fromPlain<T>(T Function(JsonValue json) fromJson) =>
    (json) => fromJson(JsonValue.parse(json));

/// What an [ActionProposedByAgentLoop.kind] logbook entry came to, once
/// read: an [ActionProposedByAgentLoop] to consider, or [Rejected].
sealed class Received {}

/// An action an agent loop proposes, not yet decided, read from a [kind]
/// entry and checked.
///
/// It names no trajectory: the flight director takes the path from the
/// chain the entry is on, whose entries the logbook service takes only from
/// that path's loop user. So a loop cannot claim another path, since there
/// is no claim to make.
///
/// What leaves the loop is a proposal; the flight director decides it, and
/// only a driver carries an action out.
final class ActionProposedByAgentLoop implements Received {
  ActionProposedByAgentLoop._(this.place, this.action);

  /// The entry's kind in the logbook.
  static const kind = 'action-proposed-by-agent-loop';

  /// [body], a [kind] logbook entry's body, read as a proposal, or
  /// [Rejected] with why it is not one; never a throw, so the loop that
  /// wrote it is answered. Every part is checked here, as its type's own
  /// `parse` checks it, since a loop is not to be trusted to have gone
  /// through it.
  static Received read(String body) {
    final JsonObject json;
    try {
      json = JsonObject.decode(body);
    } on FormatException {
      return const Rejected('not a proposal');
    }
    final actionCase = json.raw(_caseKey);
    if (actionCase is! String) return const Rejected('not a proposal');
    final place = PlaceInTrajectory.parse(json.raw('place'));
    switch (Action.read(
      actionCase,
      json.raw(_inputKey),
      executable: json.raw(_executableKey),
    )) {
      case NotAnAction(:final why):
        return Rejected(why);
      case final Action<Object> action:
        if (place == null) return const Rejected('not a place');
        return ActionProposedByAgentLoop._(place, action);
    }
  }

  /// Where in its trajectory the loop proposed it.
  final PlaceInTrajectory place;

  /// What it proposes, as a type: a reader tells a model call from a web
  /// request by it, as `action: AskTheModelAction()` in a pattern, and
  /// carries it out typed with [Action.open].
  final Action<Object> action;
}

/// An [ActionProposedByAgentLoop.kind] logbook entry that is not a
/// proposal, because [why]. The flight director keeps its refusal of the
/// undecided entry and the outcome extending it, so the loop that wrote it
/// is answered and no other path is stalled.
final class Rejected implements Received {
  const Rejected(this.why);

  final String why;
}

/// [reach] as the action that makes it, on the wire.
Object? reachToJson(Reach reach) => _actionOf(reach)._toJson();

/// [json] read back as the reach [reachToJson] wrote. Throws a
/// [FormatException] naming the part, from [field].
Reach reachFromJson(JsonObject json, String field) {
  _exactly(field, json, const {_caseKey, _executableKey, _inputKey});
  return _read(
    json.string(_caseKey),
    json.raw(_inputKey),
    json.raw(_executableKey),
    field: '$field.$_inputKey',
    notAnAction: '$field.$_caseKey: not an action',
  ).reach;
}

/// The action whose reach is [reach].
Action<Object> _actionOf(Reach reach) => switch (reach) {
  Reads(:final path, as: ReadsAs.text) => ReadAction(path),
  Reads(:final path, as: ReadsAs.bytes) => ReadBytesAction(path),
  Writes(:final file) => WriteAction(file),
  Runs(:final program, :final args) => RunAction(program, args),
  MakesWebRequests(:final changingRequests) => MakeWebRequestsAction(
    changingRequests,
  ),
  FetchesFromWeb(:final fetch) => FetchAction(fetch),
  CallsTheModel(:final call) => AskTheModelAction(call),
  PostsToTrajectoryConversation(:final content) => PostAction(content),
};
