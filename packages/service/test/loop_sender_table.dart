// The sender table a test logbook runs with, built from KindTheLoopWrites
// and kindsTheLoopReads so a test can never grant the loop a kind the live
// table doesn't.
import 'dart:typed_data';

import 'package:is_agent_loop_service/is_agent_loop_service.dart'
    show KindTheLoopWrites, kindsTheLoopReads;
import 'package:is_logbook_service/is_logbook_service.dart' show SenderTable;

/// [uid] may write every kind the loop writes, as the live table grants
/// `loop-N`, plus [standIns]: the kinds the test writes in place of the
/// programs that write them live, such as an assignment or an outcome.
/// It may read every kind the loop reads, plus [readsAlso]: kinds a test
/// reads back to check what the loop wrote. With [oneUser], the table is a
/// one-person box's, where every trajectory is assigned that user.
/// [lines] are added as they are, such as a `driver:` line.
SenderTable loopSenderTable(
  String uid, {
  List<String> standIns = const [],
  List<String> readsAlso = const [],
  String? oneUser,
  List<String> lines = const [],
}) => SenderTable.parse(
  Uint8List.fromList(
    ('$uid ${[for (final k in KindTheLoopWrites.values) k.wireName, ...standIns].join(' ')}\n'
            'reads: $uid ${[for (final k in kindsTheLoopReads) k.name, ...readsAlso].join(' ')}\n'
            '${oneUser == null ? '' : 'one-user: $oneUser\n'}'
            '${[for (final line in lines) '$line\n'].join()}')
        .codeUnits,
  ),
);
