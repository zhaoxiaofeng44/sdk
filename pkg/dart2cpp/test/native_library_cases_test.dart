import 'package:dart2cpp/native.dart';

/// 主库：覆盖参数个数、符号缓存和重复构造。
class ProbeLib extends NativeLibrary {
  ProbeLib() : super('.dart_tool/dart2cpp_tests/libprobe.dylib');

  static final ProbeLib instance = ProbeLib();

  external int probe_add(int a, int b);
  external int probe_add_calls();
  external int probe_sub(int a, int b);
  external int probe_mul(int a, int b);
  external int probe_div(int a, int b);
  external int probe_neg(int v);
  external int probe_answer();
  external int probe_argc0();
  external int probe_argc1(int a);
  external int probe_argc3(int a, int b, int c);
  external int probe_mid(int a, int b, int c);
  external int probe_mix(int a, int b, int c);
  external int probe_sum4(int a, int b, int c, int d);
  external int probe_missing(int x);
}

/// 同一个库上的第二个接口类。库管理器应按库名复用已加载的库。
class ProbeView extends NativeLibrary {
  ProbeView() : super('.dart_tool/dart2cpp_tests/libprobe.dylib');

  static final ProbeView instance = ProbeView();

  external int probe_answer();
  external int probe_add(int a, int b);
}

/// 另一个动态库。
class EchoLib extends NativeLibrary {
  EchoLib() : super('.dart_tool/dart2cpp_tests/libecho.dylib');

  static final EchoLib instance = EchoLib();

  external int echo_double(int v);
  external int echo_id(int v);
  external int echo_missing();
}

/// 标量、数组、字节和字符串。仍然只绑定这个库的全局符号。
class TypeLib extends NativeLibrary {
  TypeLib() : super('.dart_tool/dart2cpp_tests/libprobe.dylib');

  static final TypeLib instance = TypeLib();

  external double probe_add_f(double a, double b);
  external bool probe_and(bool a, bool b);
  external bool probe_not(bool v);
  external int probe_sum_ints(List<int> xs);
  external List<int> probe_ints_echo(List<int> xs);
  external double probe_sum_doubles(List<double> xs);
  external List<double> probe_doubles_echo(List<double> xs);
  external bool probe_all_bools(List<bool> xs);
  external List<bool> probe_bools_echo(List<bool> xs);
  external int probe_sum_bytes(Bytes data);
  external Bytes probe_bytes_echo(Bytes data);
  external int probe_text_len(String text);
  external String probe_text_echo(String text);
  external int probe_pack(int n, double x, bool flag, List<int> xs, Bytes data, String text);
  external int probe_unset();
}

/// 单独的库，用来确认单例本身不会加载。
class TickLib extends NativeLibrary {
  TickLib() : super('.dart_tool/dart2cpp_tests/libtick.dylib');

  static final TickLib instance = TickLib();

  external int tick_value();
}

/// 路径不存在的库。第一次调用方法时才失败。
class MissingLib extends NativeLibrary {
  MissingLib() : super('.dart_tool/dart2cpp_tests/no_such_native.dylib');

  static final MissingLib instance = MissingLib();

  external int probe_add(int a, int b);
}

void section(String name) {
  print('--- ' + name);
}

void main() {
  final probe = ProbeLib.instance;
  final again = ProbeLib.instance;

  section('singleton');
  print(identical(probe, again));
  print(probe.probe_add(2, 40));
  print(probe.probe_mul(7, 3));

  section('arity');
  print(probe.probe_answer());
  print(probe.probe_argc0());
  print(probe.probe_neg(-4));
  print(probe.probe_neg(0));
  print(probe.probe_argc1(9));
  print(probe.probe_mid(10, 20, 30));
  print(probe.probe_mix(10, 3, 1));
  print(probe.probe_argc3(1, 2, 3));
  print(probe.probe_sum4(1, 2, 3, 4));
  print(probe.probe_sum4(100, -40, 0, 7));

  section('edges');
  print(probe.probe_add(0, 0));
  print(probe.probe_sub(5, 8));
  print(probe.probe_add(-5, 8));
  print(probe.probe_mul(-3, -6));
  print(probe.probe_div(7, 2));
  print(probe.probe_div(-7, 2));
  print(probe.probe_add(1099511627776, 7));

  section('repeat');
  print(probe.probe_add_calls());
  print(probe.probe_add(1, 1));
  print(probe.probe_add(4, 5));
  print(probe.probe_add_calls());

  section('second-instance');
  final extra = ProbeLib();
  print(identical(probe, extra));
  print(extra.probe_add(2, 3));
  print(probe.probe_add_calls());

  section('same-library');
  final view = ProbeView.instance;
  print(view.probe_answer());
  print(view.probe_add(8, 9));
  print(probe.probe_add_calls());

  section('other-library');
  final echo = EchoLib.instance;
  print(identical(echo, EchoLib.instance));
  print(echo.echo_double(21));
  print(echo.echo_id(-9));
  print(echo.echo_id(0));
  print(probe.probe_add(1, 2));

  section('missing-symbol');
  try {
    print(probe.probe_missing(1));
    print('unexpected-symbol');
  } on StateError catch (e) {
    print(e.message);
  }
  try {
    print(echo.echo_missing());
    print('unexpected-echo');
  } on StateError catch (e) {
    print(e.message);
  }
  print(probe.probe_add(6, 1));
  print(echo.echo_double(4));

  section('missing-library');
  try {
    final missing = MissingLib();
    print(missing.probe_add(1, 1));
    print('unexpected-library');
  } on StateError catch (e) {
    print(e.message);
  }
  print(probe.probe_answer());
  print(echo.echo_id(5));

  section('types');
  final types = TypeLib.instance;
  print(types.probe_add_f(1.25, 2.5));
  print(types.probe_add_f(-1.0, -0.5));
  print(types.probe_sum_doubles(<double>[]));
  print(types.probe_and(true, false));
  print(types.probe_and(true, true));
  print(types.probe_not(true));
  print(types.probe_sum_ints(<int>[1, 2, 3]));
  print(types.probe_sum_ints(<int>[]));
  print(types.probe_sum_ints(<int>[10, -15]));
  print(types.probe_ints_echo(<int>[]));
  print(types.probe_ints_echo(<int>[4, 5]));
  print(types.probe_sum_doubles(<double>[1.5, 2.5]));
  print(types.probe_doubles_echo(<double>[1.5, 2.0]));
  print(types.probe_all_bools(<bool>[]));
  print(types.probe_all_bools(<bool>[true, false]));
  print(types.probe_bools_echo(<bool>[true, false]));
  print(types.probe_sum_bytes(Bytes(<int>[1, 2, 3])));
  print(types.probe_sum_bytes(Bytes(<int>[255, 1])));
  print(types.probe_bytes_echo(Bytes(<int>[])).data);
  print(types.probe_bytes_echo(Bytes(<int>[255, 1])).data);
  print(types.probe_bytes_echo(Bytes(<int>[-1])).data);
  print(types.probe_text_len('ab'));
  print(types.probe_text_len(''));
  print(types.probe_text_echo('ab'));
  print(types.probe_text_echo(''));
  print(types.probe_text_len('你好'));
  print(types.probe_text_echo('你好'));
  print(types.probe_pack(3, 1.5, true, <int>[1, 2], Bytes(<int>[9]), 'ab'));
  print(types.probe_pack(0, -1.0, false, <int>[], Bytes(<int>[]), ''));
  try {
    print(types.probe_unset());
    print('unexpected-unset');
  } on StateError catch (e) {
    print(e.message);
  }

  section('lazy');
  final beforeTick = LibraryManager.loadedCount();
  final tick = TickLib.instance;
  final tickAgain = TickLib.instance;
  print(identical(tick, tickAgain));
  print(LibraryManager.loadedCount() - beforeTick);
  print(tick.tick_value());
  print(LibraryManager.loadedCount() - beforeTick);
  final extraTick = TickLib();
  print(identical(tick, extraTick));
  print(extraTick.tick_value());
  print(LibraryManager.loadedCount() - beforeTick);

  final beforeMissing = LibraryManager.loadedCount();
  final pending = MissingLib.instance;
  print(identical(pending, MissingLib.instance));
  print(LibraryManager.loadedCount() - beforeMissing);
  try {
    print(pending.probe_add(1, 1));
    print('unexpected-lazy');
  } on StateError catch (e) {
    print(e.message);
  }
  print(LibraryManager.loadedCount() - beforeMissing);
  print(tick.tick_value());
}
