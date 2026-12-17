import 'dart:typed_data' show Uint8List;

import 'package:checked_json/checked_json.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:test/test.dart';

ObjectId _id(String seed) => ObjectId.of(Uint8List.fromList(seed.codeUnits));

void main() {
  test('HistorySummaryAsked round-trips and reads no other node as one', () {
    final asked = HistorySummaryAsked.at(step: 7, upTo: _id('a1'))!;
    final back = HistorySummaryAsked.decode(asked.encode())!;

    expect((back.step, back.upTo), (7, _id('a1')));
    expect(HistorySummaryAsked.kind.name, 'history-summary-asked');
    expect(
      HistorySummaryAsked.fromJson(JsonObject.of({'shape': 'UserSaid'})),
      isNull,
    );
    expect(
      HistorySummaryAsked.fromJson(
        asked.toJson().withFields({'upTo': 'not a hash'}),
      ),
      isNull,
    );
    expect(
      HistorySummaryAsked.fromJson(asked.toJson().withFields({'step': -1})),
      isNull,
    );
    expect(
      HistorySummaryAsked.fromJson(asked.toJson().withFields({'stepp': 7})),
      isNull,
      reason: 'a field toJson never writes is refused',
    );
  });

  test('a step below 0 is never built, so every one written reads back', () {
    expect(HistorySummaryAsked.at(step: -1, upTo: _id('a1')), isNull);
  });
}
