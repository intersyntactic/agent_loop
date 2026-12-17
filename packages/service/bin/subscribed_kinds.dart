/// Prints the logbook kinds the loop subscribes to: `agent_loop` followed
/// by each kind, sorted, space-separated.
///
///     dart run bin/subscribed_kinds.dart
///
/// The kinds come from [kindsTheLoopReads], the set the loop's tests grant
/// it against a logbook that refuses a subscription naming any kind it
/// doesn't grant, so a `reads:` line checked against this output covers
/// what the loop asks for.
library;

import 'dart:io';

import 'package:is_agent_loop_service/is_agent_loop_service.dart'
    show kindsTheLoopReads;

void main() {
  final names = [for (final kind in kindsTheLoopReads) kind.name]..sort();
  stdout.writeln(['agent_loop', ...names].join(' '));
}
