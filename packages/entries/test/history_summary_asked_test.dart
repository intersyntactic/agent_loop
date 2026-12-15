import 'dart:typed_data' show Uint8List;

import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:test/test.dart';

ObjectId _id(String seed) => ObjectId.of(Uint8List.fromList(seed.codeUnits));

void main() {
  test('HistorySummaryAsked round-trips and reads no other node as one', () {
    final asked = HistorySummaryAsked(step: 7, upTo: _id('a1'));
    final back = HistorySummaryAsked.fromJson(asked.toJson())!;

    expect((back.step, back.upTo), (7, _id('a1')));
    expect(HistorySummaryAsked.fromJson({'shape': 'UserSaid'}), isNull);
    expect(
      HistorySummaryAsked.fromJson({
        'shape': HistorySummaryAsked.shapeName,
        'step': 7,
        'upTo': 'not a hash',
      }),
      isNull,
    );
    expect(
      HistorySummaryAsked.fromJson({
        'shape': HistorySummaryAsked.shapeName,
        'step': -1,
        'upTo': _id('a1').hex,
      }),
      isNull,
    );
    expect(
      HistorySummaryAsked.fromJson({...asked.toJson(), 'stepp': 7}),
      isNull,
      reason: 'a field toJson never writes is refused',
    );
  });
}
