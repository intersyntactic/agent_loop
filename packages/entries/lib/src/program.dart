part of 'entries.dart';

/// A program an action may run: what it takes, [I], and what it gives
/// back, [O].
///
/// A closed set: [ReadFile], [ReadFileBytes], [WriteFile], [Executable],
/// [MakeWebRequests], [FetchFromWeb], [AskTheModel] and
/// [PostToTrajectoryConversation]. Whoever carries one out implements
/// [CarriesOutEachProgram], which names each, so a new kind of action is a
/// new program here and a new method there.
///
/// A model call is one too, [AskTheModel]: the model is outside the
/// station, so the case's words leave the machine with every call.
sealed class Program<I, O extends Object> {
  const Program();

  static const read = ReadFile();
  static const readBytes = ReadFileBytes();
  static const write = WriteFile();
  static const makeWebRequests = MakeWebRequests();
  static const fetch = FetchFromWeb();
  static const askTheModel = AskTheModel();
  static const postToTrajectoryConversation = PostToTrajectoryConversation();

  /// For the model and the logbook; an [Executable] is compared by it.
  String get name;

  /// What [input] would do to the world, as far as the input alone says:
  /// what the airlock decides and the logbook keeps.
  Reach reachOf(I input);

  /// This program with [input], typed by the program it is called on, so
  /// `Program.write.withInput('text')` doesn't compile.
  ProgramWithInput<I, O> withInput(I input) => ProgramWithInput._(this, input);

  /// The body of an [ActionProposedByAgentLoop.kind] logbook entry
  /// proposing this program on [input] at [at].
  String proposal(I input, {required PlaceInTrajectory at}) => jsonEncode({
    'place': at.toJson(),
    ..._wire.program,
    'input': _wire.inputToJson(input),
  });

  /// [outcome] as the airlock writes it in an
  /// [outcomeOfProposedActionKind] logbook entry, by this program's codec.
  Object? outcomeToJson(Outcome<O> outcome) =>
      outcome.toJson(_wire.outputToJson);

  /// [json], as [outcomeToJson] wrote it, read back. Throws a
  /// [JsonFieldException] for the outcome's own fields and a
  /// [FormatException] naming the field for its output's.
  Outcome<O> outcomeFromJson(JsonValue json) => Outcome.fromJson(
    json,
    (output) => _wire.outputFromJson(output.toJson(), '${output.path}'),
  );

  /// How this program, its input and its output travel between the agent
  /// loop and the airlock.
  _Wire<I, O> get _wire;

  /// This program with the input [json] holds. Throws a [FormatException]
  /// when it holds none.
  ProgramWithInput<I, O> _work(Object? json, [String field = 'input']) =>
      ProgramWithInput._(this, _wire.inputFromJson(json, field));
}

/// Reads the file at a path under the file driver's root.
final class ReadFile extends Program<RelativePath, ReadResult> {
  const ReadFile();

  @override
  String get name => 'read';

  @override
  Reach reachOf(RelativePath path) => Reads(path);

  @override
  _Wire<RelativePath, ReadResult> get _wire => _Wire(
    {'program': 'read'},
    inputToJson: (path) => path.toJson(),
    inputFromJson: _namingField(RelativePath.fromJson),
    outputToJson: (result) => result.toJson(),
    outputFromJson: _namingField(ReadResult.fromJson),
  );
}

/// Reads the exact bytes of the file at a path under the file driver's root,
/// such as a .docx's zip. Every byte returned goes into the logbook, so the
/// driver refuses a file over its size limit.
final class ReadFileBytes extends Program<RelativePath, BytesReadResult> {
  const ReadFileBytes();

  @override
  String get name => 'read-bytes';

  @override
  Reach reachOf(RelativePath path) => Reads(path, as: ReadsAs.bytes);

  @override
  _Wire<RelativePath, BytesReadResult> get _wire => _Wire(
    {'program': 'read-bytes'},
    inputToJson: (path) => path.toJson(),
    inputFromJson: _namingField(RelativePath.fromJson),
    outputToJson: (result) => result.toJson(),
    outputFromJson: _namingField(BytesReadResult.fromJson),
  );
}

/// Writes a file, creating its folder.
final class WriteFile extends Program<FileText, Wrote> {
  const WriteFile();

  @override
  String get name => 'write';

  @override
  Reach reachOf(FileText file) => Writes(file);

  @override
  _Wire<FileText, Wrote> get _wire => _Wire(
    {'program': 'write'},
    inputToJson: (file) => file.toJson(),
    inputFromJson: _namingField(FileText.fromJson),
    outputToJson: (wrote) => wrote.toJson(),
    outputFromJson: _namingField(Wrote.fromJson),
  );
}

/// A program started as a process, such as `git`: its input is plain
/// arguments, and it reaches whatever the process can.
final class Executable extends Program<Args, ExecResult> {
  const Executable(this.program);

  /// [raw] as a program, or null when it is not a [ProgramName].
  static Executable? parse(String raw) => switch (ProgramName.parse(raw)) {
    final program? => Executable(program),
    null => null,
  };

  final ProgramName program;

  @override
  String get name => program.value;

  @override
  Reach reachOf(Args args) => Runs(program, args);

  @override
  _Wire<Args, ExecResult> get _wire => _Wire(
    {'program': 'run', 'executable': program.value},
    inputToJson: (args) => args.toJson(),
    inputFromJson: _namingField(_fromPlain(Args.fromJson)),
    outputToJson: (result) => result.toJson(),
    outputFromJson: _namingField(_fromPlain(ExecResult.fromJson)),
  );

  /// By [program], so a rule naming a program matches every action that
  /// runs it.
  @override
  bool operator ==(Object other) =>
      other is Executable && other.program == program;

  @override
  int get hashCode => program.hashCode;
}

/// Makes [ProposedRequest]s to the web, exactly these, in order, each to
/// its origin as its sign-in: what the tool that proposed them built.
///
/// The airlock knows no chat and no module. It decides the exact requests,
/// so the decision is about exactly what will be sent and can refuse any
/// of it before a byte leaves. It checks where a body goes, never what it
/// says. A request carries no headers, only a body with its content type.
/// Once allowed, the web driver is given the requests the [Allow] itself
/// holds, each bound to its redirect rule ([GrantedWebRequests]). It sends
/// them in order and stops at the first that fails, without retrying.
final class MakeWebRequests
    extends Program<ChangingRequests, List<WebResponse>> {
  const MakeWebRequests();

  @override
  String get name => 'make-web-requests';

  @override
  Reach reachOf(ChangingRequests requests) => MakesWebRequests(requests);

  @override
  _Wire<ChangingRequests, List<WebResponse>> get _wire => _Wire(
    {'program': 'make-web-requests'},
    inputToJson: (requests) => requests.toJson(),
    inputFromJson: ChangingRequests.fromJson,
    outputToJson: _webResponsesToJson,
    outputFromJson: _webResponsesFromJson,
  );
}

/// Fetches from a site, through the sign-in it names, with a GET that sends
/// no body and no headers, and keeps the response's body as [WebFetch.keep]
/// asks: a document's bytes, or a listing's text.
///
/// Nothing is drawn from the logbook, since nothing is sent but the
/// address. The path is decided as written, so what the model chose for it
/// reaches only the origin the rules grant with that sign-in; a rule can
/// bound it further by prefix. Once allowed, the driver is given the GET
/// the [Allow] itself holds, bound to its redirect rule ([GrantedFetch]).
/// Every byte kept goes into the logbook in the outcome.
final class FetchFromWeb extends Program<WebFetch, WebResponse> {
  const FetchFromWeb();

  @override
  String get name => 'fetch';

  @override
  Reach reachOf(WebFetch fetch) => FetchesFromWeb(fetch);

  @override
  _Wire<WebFetch, WebResponse> get _wire => _Wire(
    {'program': 'fetch'},
    inputToJson: (fetch) => fetch.toJson(),
    inputFromJson: WebFetch.fromJson,
    outputToJson: encodeWebResponse,
    outputFromJson: _namingField(_fromPlain(decodeWebResponse)),
  );
}

/// Posts into the trajectory's conversation, the one its starting message
/// came from: the [PostContent] goes there and nowhere else, as the
/// sign-in the flight director chose.
///
/// The model gives the content alone. Where it goes and as whom are the
/// flight director's grant: the endpoint the docking station recorded when
/// it admitted the event that started the trajectory, and the sign-in the
/// rules let a post to it go as. The outcome is each [PostedMessage],
/// answering the granted endpoint, so the conversation the logbook records
/// is the grant's.
final class PostToTrajectoryConversation
    extends Program<PostContent, List<PostedMessage>> {
  const PostToTrajectoryConversation();

  @override
  String get name => 'post-to-trajectory-conversation';

  @override
  Reach reachOf(PostContent content) => PostsToTrajectoryConversation(content);

  @override
  _Wire<PostContent, List<PostedMessage>> get _wire => _Wire(
    {'program': 'post-to-trajectory-conversation'},
    inputToJson: encodePostContent,
    inputFromJson: _namingField(_fromPlain(decodePostContent)),
    outputToJson: _postedMessagesToJson,
    outputFromJson: _postedMessagesFromJson,
  );
}

/// Asks the model, through the model driver, with the system prompt and
/// request its [ModelRequestFromPieces] entry holds.
///
/// The one action the loop proposes for itself rather than drawing from an
/// intent in the model's output: the loop holds no sign-in and has no
/// network, so this is its only way to reach the model. It names no
/// sign-in, model or effort: the airlock allows it as an
/// [AllowedModelCall], with the settings the person's newest allowed
/// choice names, or the rules' starting model when there is none.
///
/// To decide it, the airlock reads the [ModelRequestFromPieces] and each
/// of its pieces from this trajectory's own chain and hands their stored
/// bytes over in [GrantModelCall.entries]. Deciding checks them against
/// the call with [ModelRequestAsRead.of], naming each entry by its bytes:
/// any entry missing, on another chain, of another kind or unreadable, or
/// a text not joining to its sha256, denies the call as a
/// [ModelRequestNotAsNamed]. The allow lists those entries as its
/// [Allow.reads], the only entries its driver may read. The whole
/// [ModelReply] is the outcome, written once.
final class AskTheModel extends Program<ModelRequestEntryId, ModelReply> {
  const AskTheModel();

  @override
  String get name => 'model';

  @override
  Reach reachOf(ModelRequestEntryId call) => CallsTheModel(call);

  @override
  _Wire<ModelRequestEntryId, ModelReply> get _wire => _Wire(
    {'program': 'model'},
    inputToJson: (call) => call.toJson(),
    inputFromJson: ModelRequestEntryId.fromJson,
    outputToJson: _modelReplyToJson,
    outputFromJson: _modelReplyFromJson,
  );
}

Object? _modelReplyToJson(ModelReply reply) => reply.toJson();

ModelReply _modelReplyFromJson(Object? json, String field) =>
    _at(field, () => ModelReply.fromJson(json));

/// How a program, its input and its output travel in an
/// [ActionProposedByAgentLoop] and its result, by each action vocabulary's codecs. A
/// decoder throws a [FormatException] naming the field, as a dotted path
/// from [field].
final class _Wire<I, O extends Object> {
  const _Wire(
    this.program, {
    required this.inputToJson,
    required this.inputFromJson,
    required this.outputToJson,
    required this.outputFromJson,
  });

  /// The keys that name the program in a proposal.
  final Map<String, Object?> program;
  final Object? Function(I input) inputToJson;
  final I Function(Object? json, String field) inputFromJson;
  final Object? Function(O output) outputToJson;
  final O Function(Object? json, String field) outputFromJson;
}

/// [fromJson] as a [_Wire] reader: what it throws names the field it read,
/// as a plain [FormatException], so an [Outcome] reading it as its output
/// doesn't name the field twice. A value that carries its route, such as
/// an output read from an outcome, is refused on that route, which already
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

/// An action an agent loop proposes, not yet decided: its program and
/// input, read from a [kind] entry and checked.
///
/// It names no trajectory: the airlock takes the path from the chain the
/// entry is on, whose entries the logbook service takes only from that
/// path's loop user. So a loop cannot claim another path, since there is no
/// claim to make.
///
/// What leaves the loop is a proposal; the airlock decides it, and only a
/// driver carries an action out.
final class ActionProposedByAgentLoop implements Received {
  ActionProposedByAgentLoop._(this.place, this._work);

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
    final program = json.raw('program');
    if (program is! String) return const Rejected('not a proposal');
    final place = PlaceInTrajectory.parse(json.raw('place'));
    switch (ProgramWithInput.read(
      program,
      json.raw('input'),
      executable: json.raw('executable'),
    )) {
      case NotAProgramWithInput(:final why):
        return Rejected(why);
      case final ProgramWithInput<Object?, Object> work:
        if (place == null) return const Rejected('not a place');
        return ActionProposedByAgentLoop._(place, work);
    }
  }

  /// Where in its trajectory the loop proposed it.
  final PlaceInTrajectory place;

  /// The program this proposes, as a type: a reader tells a model call from
  /// a web request by it, as `program: AskTheModel()` in a pattern.
  Program<Object?, Object> get program => _work.program;

  /// What this proposes to do, which its input says in full: for a
  /// [MakesWebRequests], the exact requests the decision will hold.
  Reach get reach => _work.reach;

  /// [f] given the program and its input, each with its own type: how the
  /// airlock carries out what was proposed without a cast.
  T open<T>(
    T Function<I, O extends Object>(Program<I, O> program, I input) f,
  ) => _work.open(f);

  final ProgramWithInput<Object?, Object> _work;
}

/// What reading a program and its input came to: a [ProgramWithInput], or
/// [NotAProgramWithInput] with why.
sealed class ReadOfProgramWithInput {}

/// A program with its input, decoded together so the input is the
/// program's own type.
///
/// Read by [read], the check the airlock makes of every proposal, so an
/// agent loop can make it first, on what it built, before writing anything.
final class ProgramWithInput<I, O extends Object>
    implements ReadOfProgramWithInput {
  ProgramWithInput._(this.program, this.input);

  /// The program [program] names, with [executable] the program's name
  /// when it is `start`, and [input] decoded by that program's codec, or
  /// why they are not one. The same reading [ActionProposedByAgentLoop.read]
  /// gives a proposal's `program`, `executable` and `input`.
  static ReadOfProgramWithInput read(
    String program,
    Object? input, {
    Object? executable,
  }) {
    final p = _parseProgram(program, executable);
    if (p == null) return NotAProgramWithInput('not a program');
    try {
      return p._work(input);
    } on FormatException catch (e) {
      return NotAProgramWithInput(e.message);
    }
  }

  final Program<I, O> program;
  final I input;

  /// What [input] would do to the world.
  Reach get reach => program.reachOf(input);

  /// The body of an [ActionProposedByAgentLoop.kind] logbook entry
  /// proposing this at [at].
  String proposal({required PlaceInTrajectory at}) =>
      program.proposal(input, at: at);

  /// [f] given the program and its input, each with its own type.
  T open<T>(
    T Function<I2, O2 extends Object>(Program<I2, O2> program, I2 input) f,
  ) => f<I, O>(program, input);
}

/// A program and input that are not a [ProgramWithInput], because [why]:
/// no program has that name, or the input is not that program's.
final class NotAProgramWithInput implements ReadOfProgramWithInput {
  const NotAProgramWithInput(this.why);

  final String why;
}

/// The program [name] names, or null when none does, with [executable] the
/// program's name when it is `run`.
Program<Object?, Object>? _parseProgram(String name, Object? executable) =>
    switch ((name, executable)) {
      ('read', null) => Program.read,
      ('read-bytes', null) => Program.readBytes,
      ('write', null) => Program.write,
      ('make-web-requests', null) => Program.makeWebRequests,
      ('fetch', null) => Program.fetch,
      ('model', null) => Program.askTheModel,
      ('post-to-trajectory-conversation', null) =>
        Program.postToTrajectoryConversation,
      ('run', final String program) => Executable.parse(program),
      _ => null,
    };

/// An [ActionProposedByAgentLoop.kind] logbook entry that is not a
/// proposal, because [why]. The airlock service keeps its
/// [AirlockRefusalOfUndecidedEntry] and the outcome extending it, so the
/// loop that wrote it is answered and no other path is stalled.
final class Rejected implements Received {
  const Rejected(this.why);

  final String why;
}

Object? _postedMessagesToJson(List<PostedMessage> posted) => [
  for (final message in posted) encodePostedMessage(message),
];

List<PostedMessage> _postedMessagesFromJson(Object? json, String field) =>
    switch (json) {
      final List<Object?> list => [
        for (final (i, message) in list.indexed)
          _namingField(_fromPlain(decodePostedMessage))(message, '$field[$i]'),
      ],
      _ => throw FormatException('$field: not a list'),
    };

Object? _webResponsesToJson(List<WebResponse> responses) => [
  for (final r in responses) encodeWebResponse(r),
];

List<WebResponse> _webResponsesFromJson(Object? json, [String field = '']) =>
    switch (json) {
      final List<Object?> list => [
        for (final (i, r) in list.indexed)
          _at('$field[$i]', () => decodeWebResponse(JsonValue.parse(r))),
      ],
      _ => throw FormatException('$field: not a list'),
    };

/// [reach] as the program and input that make it.
Object? reachToJson(Reach reach) {
  Map<String, Object?> as<I>(Program<I, Object> program, I input) => {
    ...program._wire.program,
    'input': program._wire.inputToJson(input),
  };
  return switch (reach) {
    Reads(:final path, as: ReadsAs.text) => as(Program.read, path),
    Reads(:final path, as: ReadsAs.bytes) => as(Program.readBytes, path),
    Writes(:final file) => as(Program.write, file),
    Runs(:final program, :final args) => as(Executable(program), args),
    MakesWebRequests(:final changingRequests) => as(
      Program.makeWebRequests,
      changingRequests,
    ),
    FetchesFromWeb(:final fetch) => as(Program.fetch, fetch),
    CallsTheModel(:final call) => as(Program.askTheModel, call),
    PostsToTrajectoryConversation(:final content) => as(
      Program.postToTrajectoryConversation,
      content,
    ),
  };
}

/// [json] read back as the reach [reachToJson] wrote. Throws a
/// [FormatException] naming the part, from [field].
Reach reachFromJson(JsonObject json, String field) {
  _exactly(field, json, const {'program', 'executable', 'input'});
  final name = json.string('program');
  final program =
      _parseProgram(name, json.raw('executable')) ??
      (throw FormatException('$field.program: not a program'));
  return program._work(json.raw('input'), '$field.input').reach;
}
