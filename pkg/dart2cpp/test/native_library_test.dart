import 'package:dart2cpp/native.dart';

/// 业务侧只声明库名和 external 签名。方法名即导出符号名。
class DemoLib extends NativeLibrary {
  DemoLib() : super('.dart_tool/dart2cpp_tests/libdemo.dylib');

  static final DemoLib instance = DemoLib();

  external int demo_add(int a, int b);
  external int demo_scale(int x, int factor);
}

void main() {
  final demo = DemoLib.instance;
  final again = DemoLib.instance;
  print(identical(demo, again));
  print(demo.demo_add(2, 40));
  print(demo.demo_scale(7, 3));
  print(demo.demo_add(1, 2));
}
