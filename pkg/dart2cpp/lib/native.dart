/// 对外库绑定。用户代码只依赖这一份接口。
///
/// 加载、查符号由 C 运行时完成。业务类用 `external` 声明全局符号，
/// 发射器把调用降成宿主槽位调用。没有 Dart VM 上的另一套实现。
library dart2cpp.native;

export 'native/native_bytes.dart';
export 'native/native_library.dart';
