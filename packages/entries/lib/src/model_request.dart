part of 'entries.dart';

// A model call is an action the loop proposes for itself, decided by the
// flight director like any other. What a step sends is in the logbook
// before it is sent: the loop writes each text it drew from its messages,
// the system prompt and the request, as pieces, byte ranges of the exact
// bytes sent, whole when a text won't split, then a [ModelRequestFromPieces]
// naming them. The flight director joins each text's pieces, checks the
// join against its sha256, and hands the model driver exactly those bytes,
// so what it allows is what is sent.

/// One run of a text a model request sends, in the order
/// [TextFromPieces.pieces] names it: an entry of its own in the logbook, and
/// named by that entry, so the request shows the logbook accepted each
/// piece, from a sender it allows, before it was sent. A piece repeated from
/// an earlier request (the history so far) is a new entry with a new id,
/// since an entry's id hashes its previous too, but its bytes are kept once:
/// the logbook stores an entry's content as an object, by sha256, however
/// many entries name it.
///
/// Its text is a run of the exact text the loop drew from its messages: of
/// the system prompt, or of the request (the API's JSON, or the message a
/// program reads). A message's entry is never a piece, since its bytes are
/// not the text's.
final class ModelRequestPiece {
  const ModelRequestPiece._(this.text);

  /// [text] as a piece; null when JSON can't carry it, as when a cut falls
  /// between the halves of a surrogate pair.
  static ModelRequestPiece? of(String text) =>
      isInterchangeText(text) ? ModelRequestPiece._(text) : null;

  /// The entry's kind in the logbook.
  static final kind = Kind.parse('model-request-piece')!;

  /// [json] read back, strictly: anything but exactly a `text` throws a
  /// [JsonFieldException] at the part's path.
  static ModelRequestPiece fromJson(JsonObject json) =>
      json.strictly((r) => ModelRequestPiece._(r.string('text')));

  final String text;

  JsonObject toJson() => JsonObject.of({'text': text});
}

/// One text a model request sends, as the logbook keeps it: the
/// [ModelRequestPiece] entries it is made of, in order, and the sha256 of
/// its UTF-8 bytes, which is what is sent.
final class TextFromPieces {
  TextFromPieces._(List<EntryId> pieces, this.sha256)
    : pieces = List.unmodifiable(pieces);

  /// The text made of [pieces], in order, whose UTF-8 bytes hash to
  /// [sha256]; null when there are no pieces, since a text has one.
  static TextFromPieces? of({
    required Iterable<EntryId> pieces,
    required ObjectId sha256,
  }) => pieces.isEmpty ? null : TextFromPieces._(pieces.toList(), sha256);

  static const _anEntryId = WantedPhrase('an entry id');
  static const _onePieceOrMore = WantedPhrase('a list of one piece or more');
  static const _aSha256 = WantedPhrase('a sha256');

  /// [json] read back, strictly, as [ModelRequestFromPieces.fromJson] reads
  /// its parts. Throws a [JsonFieldException] at the part's path.
  static TextFromPieces fromJson(JsonObject json) => json.strictly((r) {
    final pieces = _entryIds(json.path.named('pieces'), r.strings('pieces'));
    if (pieces.isEmpty) {
      throw JsonFieldException.at(json.path.named('pieces'), _onePieceOrMore);
    }
    return TextFromPieces._(
      pieces,
      r.parsed('sha256', ObjectId.parse, _aSha256),
    );
  });

  /// The [ModelRequestPiece] entries, in order; one, when the text is not
  /// split.
  final List<EntryId> pieces;

  /// The sha256 of the text's UTF-8 bytes: what [join] checks the pieces
  /// against.
  final ObjectId sha256;

  /// The text, from [texts], the text of each of [pieces] in order, joined;
  /// or [NothingRan] with why it is not the text this names. The flight
  /// director gives the model driver nothing else.
  Outcome<String> join(List<String> texts) {
    if (texts.length != pieces.length) {
      return NothingRan(
        '${texts.length} pieces given, the request names ${pieces.length}',
      );
    }
    final joined = texts.join();
    return ObjectId.of(utf8.encode(joined)) == sha256
        ? Ran(joined)
        : const NothingRan(
            'the pieces do not join to the text the request names',
          );
  }

  JsonObject toJson() => JsonObject.of({
    'pieces': [for (final id in pieces) id.hex],
    'sha256': sha256.hex,
  });
}

/// What a step sends the model, written to the logbook before it is sent:
/// its [systemPrompt] and its [request], each as a [TextFromPieces], and the
/// messages they were drawn from.
///
/// Written by the loop on its trajectory's chain, which only its loop user
/// writes, so it names no trajectory, as an [ActionProposedByAgentLoop]
/// names none.
final class ModelRequestFromPieces {
  ModelRequestFromPieces({
    required this.systemPrompt,
    required this.request,
    Iterable<EntryId> builtFrom = const [],
  }) : builtFrom = List.unmodifiable(builtFrom);

  /// The entry's kind in the logbook.
  static final kind = Kind.parse('model-request')!;

  /// [json] read back, strictly: a key it does not know, or a part that is
  /// not what it names, throws a [JsonFieldException] at the part's path.
  static ModelRequestFromPieces fromJson(JsonObject json) => json.strictly(
    (r) => ModelRequestFromPieces(
      systemPrompt: TextFromPieces.fromJson(r.object('systemPrompt')),
      request: TextFromPieces.fromJson(r.object('request')),
      builtFrom: _entryIds(
        json.path.named('builtFrom'),
        r.strings('builtFrom'),
      ),
    ),
  );

  /// The system prompt the model is given in place of its own.
  final TextFromPieces systemPrompt;

  /// What it is asked: the API's JSON, or the one message a program reads.
  final TextFromPieces request;

  /// The messages the texts were drawn from, in order: where they came
  /// from, for a reader of the logbook. Not checked here: the texts are what
  /// is sent.
  final List<EntryId> builtFrom;

  JsonObject toJson() => JsonObject.of({
    'systemPrompt': systemPrompt.toJson(),
    'request': request.toJson(),
    'builtFrom': [for (final id in builtFrom) id.hex],
  });
}

/// [hexes], the list at [at], as entry ids; one that isn't is refused at
/// its own place in the list.
List<EntryId> _entryIds(FieldPath at, List<String> hexes) => [
  for (final (i, hex) in hexes.indexed)
    EntryId.parse(hex) ??
        (throw JsonFieldException.at(at.element(i), TextFromPieces._anEntryId)),
];
