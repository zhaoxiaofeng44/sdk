// Executable regression tests: checks remain active without --enable-asserts.
// Exercise runtime constructors and function expressions, not their alternatives.
// ignore_for_file: prefer_const_constructors, prefer_function_declarations_over_variables

String trace = '';

void check(bool condition, String name) {
  if (!condition) {
    throw StateError('FAILED: $name (trace=$trace)');
  }
  print('PASS: $name');
}

int evaluated(int value) {
  trace += 'eval;';
  return value;
}

int nestedPath(int mode) {
  try {
    try {
      trace += 'body;';
      if (mode == 1) return evaluated(11);
      if (mode == 2) throw StateError('nested');
      trace += 'normal;';
    } on FormatException {
      trace += 'wrong-catch;';
    } finally {
      trace += 'inner;';
    }
    trace += 'after;';
    return 12;
  } on StateError catch (e) {
    trace += 'caught:${e.message};';
    return 13;
  } finally {
    trace += 'outer;';
  }
}

int overrideExit(bool throwBody, bool throwFinally) {
  try {
    if (throwBody) throw StateError('body');
    return evaluated(1);
  } finally {
    trace += 'override;';
    if (throwFinally) throw FormatException('cleanup');
    // Deliberately override a pending return or exception.
    // ignore: control_flow_in_finally
    return 2;
  }
}

int cleanupOutsideCatch() {
  try {
    return 1;
  } on FormatException {
    trace += 'wrong-catch;';
    return 2;
  } finally {
    throw FormatException('outside');
  }
}

int throwingExpression() {
  trace += 'eval-throw;';
  throw ArgumentError('expression');
}

int returnThrowingExpression() {
  try {
    return throwingExpression();
  } finally {
    trace += 'cleanup;';
  }
}

void lexicalRethrow() {
  try {
    throw StateError('original');
  } on StateError {
    try {
      throw FormatException('pending');
    } finally {
      trace += 'rethrow;';
      // This must rethrow the source catch, not the synthetic catch-all.
      rethrow;
    }
  }
}

void catchRethrow() {
  try {
    throw ArgumentError('again');
  } on ArgumentError {
    trace += 'caught;';
    rethrow;
  } finally {
    trace += 'cleanup;';
  }
}

class SavedValue {
  final int value;
  SavedValue(this.value);
}

void allocateDuringCleanup() {
  final garbage = SavedValue(99);
  check(garbage.value == 99, 'cleanup allocation');
}

SavedValue pinnedReturn(bool first) {
  try {
    try {
      if (first) return SavedValue(21);
      return SavedValue(22);
    } finally {
      allocateDuringCleanup();
    }
  } finally {
    allocateDuringCleanup();
  }
}

int nestedFunctions() {
  try {
    int local() {
      try {
        return 3;
      } finally {
        trace += 'local;';
      }
    }

    final closure = () {
      try {
        return 4;
      } finally {
        trace += 'closure;';
      }
    };
    final immediate = (() {
      try {
        return 5;
      } finally {
        trace += 'iife;';
      }
    })();
    return local() + closure() + immediate;
  } finally {
    trace += 'outer;';
  }
}

void loopExits() {
  var updates = 0;
  try {
    for (var i = 0; i < 4; i++, updates++) {
      try {
        if (i == 0) continue;
        if (i == 2) break;
        trace += 'body$i;';
      } finally {
        trace += 'f$i;';
      }
    }
    check(updates == 2, 'continue executes for updates; break skips them');
    check(trace == 'f0;body1;f1;f2;',
        'internal loop does not exit outer finally');
    var j = 0;
    while (j < 3) {
      j++;
      if (j == 1) continue;
      break;
    }
    check(j == 2, 'internal while continue and break');
    trace += 'end;';
  } finally {
    trace += 'outer;';
  }
}

void labeledExits() {
  outer:
  for (var i = 0; i < 3; i++) {
    try {
      for (var j = 0; j < 2; j++) {
        try {
          if (i == 0) continue outer;
          if (j == 0) break outer;
        } finally {
          trace += 'inner$i;';
        }
      }
    } finally {
      trace += 'outer$i;';
    }
  }
}

void jumpOverridesThrow() {
  for (var i = 0; i < 2; i++) {
    try {
      throw StateError('discarded');
    } finally {
      trace += 'f$i;';
      // ignore: control_flow_in_finally
      if (i == 0) continue;
      // ignore: control_flow_in_finally
      break;
    }
  }
}

void switchExit(int value) {
  switch (value) {
    case 0:
      try {
        continue next;
      } finally {
        trace += 'switch-finally;';
      }
    next:
    case 1:
      trace += 'next;';
      break;
  }
}

void synchronousTests() {
  trace = '';
  check(nestedPath(0) == 12, 'normal result');
  check(trace == 'body;normal;inner;after;outer;', 'normal cleanup order');
  trace = '';
  check(nestedPath(1) == 11, 'nested return result');
  check(trace == 'body;eval;inner;outer;', 'evaluate before both finalizers');
  trace = '';
  check(nestedPath(2) == 13, 'typed outer catch result');
  check(trace == 'body;inner;caught:nested;outer;',
      'typed catch and throw cleanup');

  trace = '';
  check(overrideExit(false, false) == 2, 'finally return replaces return');
  check(trace == 'eval;override;', 'overridden return still evaluated');
  check(overrideExit(true, false) == 2, 'finally return replaces throw');
  for (var i = 0; i < 2; i++) {
    var message = '';
    try {
      overrideExit(i == 1, true);
    } on FormatException catch (e) {
      message = e.message;
    }
    check(message == 'cleanup', 'finally throw replaces exit $i');
  }
  trace = '';
  var outside = '';
  try {
    cleanupOutsideCatch();
  } on FormatException catch (e) {
    outside = e.message;
  }
  check(
      outside == 'outside' && trace == '', 'cleanup is outside original catch');
  var expressionError = '';
  try {
    returnThrowingExpression();
  } on ArgumentError catch (e) {
    expressionError = '${e.message}';
  }
  check(expressionError == 'expression' && trace == 'eval-throw;cleanup;',
      'throwing return expression runs finally');

  trace = '';
  var rethrown = '';
  try {
    lexicalRethrow();
  } on StateError catch (e) {
    rethrown = e.message;
  }
  check(
      rethrown == 'original' && trace == 'rethrow;', 'lexical rethrow context');
  trace = '';
  try {
    catchRethrow();
  } on ArgumentError catch (e) {
    rethrown = '${e.message}';
  }
  check(rethrown == 'again' && trace == 'caught;cleanup;',
      'catch rethrow and finally');
  check(pinnedReturn(true).value == 21, 'first pinned return slot');
  check(pinnedReturn(false).value == 22, 'second pinned return slot');
  trace = '';
  check(nestedFunctions() == 12, 'local function, closure and IIFE returns');
  check(
      trace == 'iife;local;closure;outer;', 'function-local cleanup contexts');
  trace = '';
  loopExits();
  check(trace == 'f0;body1;f1;f2;end;outer;', 'outer loop cleanup once');
  trace = '';
  labeledExits();
  check(trace == 'inner0;outer0;inner1;outer1;',
      'labeled exits cross both finalizers');
  trace = '';
  jumpOverridesThrow();
  check(trace == 'f0;f1;', 'finally continue and break replace throw');
  trace = '';
  switchExit(0);
  check(trace == 'switch-finally;next;', 'continue switch runs cleanup');
}

Future<int> failTopLevel() async {
  throw StateError('top');
}

Future<int> asyncReturn(bool failCleanup) async {
  try {
    return evaluated(31);
  } finally {
    trace += 'async-finally;';
    if (failCleanup) throw FormatException('async-cleanup');
  }
}

Future<void> asyncFallthrough(bool early) async {
  if (early) return;
  trace += 'fallthrough;';
}

class AsyncMember {
  Future<int> fail() async {
    throw ArgumentError('member');
  }
}

mixin AsyncMixin {
  Future<int> mixinFail() async {
    throw FormatException('mixin');
  }
}

class MixedAsync with AsyncMixin {}

Future<void> asynchronousTests() async {
  var returned = false;
  var message = '';
  try {
    final future = failTopLevel();
    returned = true;
    try {
      await future;
    } on StateError catch (e) {
      message = e.message;
    }
  } catch (_) {
    returned = false;
  }
  check(returned && message == 'top',
      'async failure returns a Future; await preserves kind/message');

  final recovered = await failTopLevel().catchError((Object error) {
    if (error is! StateError) {
      throw StateError('catchError lost kind');
    }
    if (!'$error'.endsWith(': top')) {
      throw StateError('catchError lost message');
    }
    return 41;
  });
  check(recovered == 41, 'catchError recovery preserves kind/message');
  trace = '';
  check(await asyncReturn(false) == 31, 'async return after finally');
  check(trace == 'eval;async-finally;', 'async return expression order');
  message = '';
  try {
    await asyncReturn(true);
  } on FormatException catch (e) {
    message = e.message;
  }
  check(message == 'async-cleanup', 'async finally throw replaces completion');
  trace = '';
  await asyncFallthrough(true);
  await asyncFallthrough(false);
  check(trace == 'fallthrough;',
      'both async early return and fallthrough complete');

  message = '';
  try {
    await AsyncMember().fail();
  } on ArgumentError catch (e) {
    message = '${e.message}';
  }
  check(message == 'member', 'async member preserves kind/message');
  message = '';
  try {
    await MixedAsync().mixinFail();
  } on FormatException catch (e) {
    message = e.message;
  }
  check(message == 'mixin', 'async mixin preserves kind/message');

  Future<int> Function() closure = () async {
    try {
      throw ArgumentError('closure');
    } finally {
      trace += 'closure-finally;';
    }
  };
  trace = '';
  returned = false;
  message = '';
  try {
    final future = closure();
    returned = true;
    try {
      await future;
    } on ArgumentError catch (e) {
      message = '${e.message}';
    }
  } catch (_) {
    returned = false;
  }
  check(returned && message == 'closure' && trace == 'closure-finally;',
      'async closure returns failure after finally');

  Future<int> localAsync() async {
    try {
      return 51;
    } finally {
      trace += 'local-async;';
    }
  }

  check(await localAsync() == 51, 'async local function');
  check(
      await (() async {
            try {
              return 61;
            } finally {
              trace += 'async-iife;';
            }
          })() ==
          61,
      'async IIFE');
}

Future<void> main() async {
  synchronousTests();
  await asynchronousTests();
  print('ALL exception semantics checks passed');
}
