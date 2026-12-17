/// HTTP statuses of each kind for test fixtures, made the only way the
/// vocabulary allows: by parsing a code.
library;

import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show RedirectStatus, ResponseStatus, SuccessfulStatus, UnsuccessfulStatus;

SuccessfulStatus successful(int code) => switch (ResponseStatus.parse(code)) {
  final SuccessfulStatus s => s,
  _ => throw ArgumentError.value(code, 'code', 'not 2xx'),
};

RedirectStatus redirect(int code) => switch (ResponseStatus.parse(code)) {
  final RedirectStatus s => s,
  _ => throw ArgumentError.value(code, 'code', 'not 3xx'),
};

UnsuccessfulStatus unsuccessful(int code) =>
    switch (ResponseStatus.parse(code)) {
      final UnsuccessfulStatus s => s,
      _ => throw ArgumentError.value(code, 'code', 'not 1xx, 4xx or 5xx'),
    };
