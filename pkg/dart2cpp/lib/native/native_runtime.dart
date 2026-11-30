/// tc 宿主 ABI。这些函数由 C 运行时实现，源码里只有声明。
///
/// 发射器不为 `external` 顶层函数生成函数体。调用点在降级时改写成
/// `dart2cpp_host_*`，定义在 `lib/platform/c`。
external int dart2cppHostLoadedCount();

external int dart2cppHostLoadLibrary(String name);

external int dart2cppHostLookup(int handle, String symbol);
