import 'dart:convert';

import 'package:checked_json/checked_json.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_content_id/is_content_id.dart';
import 'package:is_node_vocabulary/testing.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:test/test.dart';

/// [texts] as the logbook would keep them, each a piece entry, and the
/// [TextFromPieces] naming them.
TextFromPieces piecesOf(List<String> texts) => TextFromPieces.of(
  pieces: [
    for (final (i, text) in texts.indexed)
      fixtureEntryId('$i ${jsonEncode(ModelRequestPiece.of(text)!.toJson())}'),
  ],
  sha256: ObjectId.of(utf8.encode(texts.join())),
)!;

/// What [read] refuses [json] with: the refusal's path and what it wanted.
String refusal(Object? Function() read) {
  try {
    read();
  } on JsonFieldException catch (e) {
    return '${e.path}: ${e.wanted}';
  }
  return 'read';
}

void main() {
  // A request cut where it won't split mid-message: the history so far,
  // then the new message. The system prompt is whole.
  const system = ['You are reviewing a case file. Héllo, naïve café.'];
  const asked = [
    'Message 1: what does clause 4 say?\n',
    'Message 2: and how does it bear on the lease?\n',
  ];
  final request = ModelRequestFromPieces(
    systemPrompt: piecesOf(system),
    request: piecesOf(asked),
    builtFrom: [fixtureEntryId('message 1')],
  );

  String? joined(Outcome<String> outcome) => switch (outcome) {
    Ran(:final output) => output,
    NothingRan() || StoppedPartway() => null,
  };

  test('each text joins only as its pieces hold it, in order', () {
    expect(joined(request.request.join(asked)), asked.join());
    expect(joined(request.systemPrompt.join(system)), system.join());
    for (final wrong in [
      [asked[0], '${asked[1]} '],
      asked.reversed.toList(),
      [asked[0]],
      [...asked, ''],
    ]) {
      expect(request.request.join(wrong), isA<NothingRan>(), reason: '$wrong');
    }
    // Each half is checked against its own hash, never the other's.
    expect(request.request.join(system), isA<NothingRan>());
    expect(request.systemPrompt.join(asked), isA<NothingRan>());
  });

  test('a model request and its pieces read back as written', () {
    final back = ModelRequestFromPieces.fromJson(
      JsonObject.decode(jsonEncode(request.toJson())),
    );
    expect(back.request.pieces, request.request.pieces);
    expect(back.request.sha256, request.request.sha256);
    expect(back.systemPrompt.pieces, request.systemPrompt.pieces);
    expect(back.systemPrompt.sha256, request.systemPrompt.sha256);
    expect(back.builtFrom, request.builtFrom);
    expect(back.request.join(asked), isA<Ran<String>>());
    expect(
      ModelRequestPiece.fromJson(
        JsonObject.decode(jsonEncode(ModelRequestPiece.of(asked[1])!.toJson())),
      ).text,
      asked[1],
    );
    expect(ModelRequestFromPieces.kind.name, 'model-request');
    expect(ModelRequestPiece.kind.name, 'model-request-piece');
  });

  test('what JSON cannot carry is never a piece, and no text has none', () {
    expect(ModelRequestPiece.of('a\u{FFFE}b'), isNull);
    expect(ModelRequestPiece.of('cut 😀'.substring(0, 5)), isNull);
    expect(
      TextFromPieces.of(pieces: const [], sha256: ObjectId.of(utf8.encode(''))),
      isNull,
    );
  });

  test('a model request is refused at the path of its bad part, named '
      'once', () {
    final good = request.toJson();
    final text = good.object('request');
    ModelRequestFromPieces read(Map<String, Object?> fields) =>
        ModelRequestFromPieces.fromJson(
          JsonObject.decode(jsonEncode(good.withFields(fields))),
        );
    expect(
      [
        refusal(() => read({'trajectory': 'x'})),
        refusal(() => read({'systemPrompt': null})),
        refusal(() => read({'builtFrom': null})),
        refusal(
          () => read({
            'builtFrom': ['nope'],
          }),
        ),
        refusal(
          () => read({
            'request': text.withFields({'pieces': <Object?>[]}),
          }),
        ),
        refusal(
          () => read({
            'request': text.withFields({
              'pieces': ['nope'],
            }),
          }),
        ),
        refusal(
          () => read({
            'request': text.withFields({'pieces': 7}),
          }),
        ),
        refusal(
          () => read({
            'request': text.withFields({'sha256': 'nope'}),
          }),
        ),
        refusal(
          () => read({
            'request': text.withFields({'body': 'x'}),
          }),
        ),
      ],
      [
        ': limited to the fields its decoder reads (1 more)',
        'systemPrompt: an object',
        'builtFrom: a list of strings',
        'builtFrom[0]: an entry id',
        'request.pieces: a list of one piece or more',
        'request.pieces[0]: an entry id',
        startsWith('request.pieces:'),
        'request.sha256: a sha256',
        'request: limited to the fields its decoder reads (1 more)',
      ],
    );
  });

  test('a piece is read strictly', () {
    for (final json in [
      <String, Object?>{},
      {'text': 7},
      {'text': 'x', 'role': 'user'},
    ]) {
      expect(
        () => ModelRequestPiece.fromJson(JsonObject.decode(jsonEncode(json))),
        throwsA(isA<JsonFieldException>()),
        reason: '$json',
      );
    }
  });
}
