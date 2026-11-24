/// 对外库绑定。用户代码只依赖这一份接口；
/// 加载、查符号、调用由底层扩展完成（Dart VM 与转译后的 C++ 各一套实现）。
library dart2cpp.native;

export 'native/native_bytes.dart';
export 'native/native_library.dart';
