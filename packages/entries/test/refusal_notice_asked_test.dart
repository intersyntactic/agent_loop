import 'dart:convert' show utf8;

import 'package:checked_json/checked_json.dart' show JsonObject;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;
import 'package:test/test.dart';

void main() {
  final proposed = EntryId.parse('a1' * 32)!;
  final asked = RefusalNoticeAsked(proposed);

  test('is written as its shape and the proposal, and nothing else', () {
    expect(RefusalNoticeAsked.kind.name, 'refusal-notice-asked');
    expect(
      utf8.decode(asked.encode()),
      '{"proposed":"${'a1' * 32}","shape":"RefusalNoticeAsked"}',
    );
    expect(RefusalNoticeAsked.decode(asked.encode())!.proposed, proposed);
  });

  test('reads nothing else as one', () {
    for (final json in [
      JsonObject.of({'shape': 'HistorySummaryAsked', 'proposed': proposed.hex}),
      JsonObject.of({'shape': 'RefusalNoticeAsked'}),
      asked.toJson().withFields({'proposed': 'not an id'}),
      // Words for the notice, say: the loop never supplies any.
      asked.toJson().withFields({'why': 'no rule allows it'}),
    ]) {
      expect(RefusalNoticeAsked.fromJson(json), isNull, reason: '$json');
    }
    expect(RefusalNoticeAsked.decode([0xff]), isNull);
    expect(RefusalNoticeAsked.decode(utf8.encode('[]')), isNull);
  });
}
