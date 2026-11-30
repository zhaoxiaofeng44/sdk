/// 一套绑定代码。业务类只写库名和 `external` 函数签名。
///
/// 只调用库导出的全局函数，没有原生类方法。方法名就是导出符号名。
/// 子类用 `external` 声明签名；转成 C 后，发射器按方法名和参数直接发出
/// 同样的宿主调用。这些声明不能在 Dart VM 上执行。
///
/// 参数和返回值只支持：
/// int、double、bool，以及这三种类型的 [List]，[Bytes]，还有 [String]。
/// 字符串按 UTF-8 字节传给库，再按字节还原。不支持命名参数。
///
/// 库函数按统一槽位约定读写参数和返回值，见运行时 `dart2cpp_slot`。
/// 返回值的 kind 必须和签名一致。
///
/// ```dart
/// class DemoLib extends NativeLibrary {
///   DemoLib() : super('libdemo');
///
///   static final DemoLib instance = DemoLib();
///
///   external int demo_add(int a, int b);
///   external double demo_scale(double x, double factor);
///   external String demo_echo(String text);
/// }
/// ```
///
/// `instance` 只是包装对象。库在这个对象上的第一个方法被调用时才加载。
import 'native_runtime.dart';

abstract class NativeLibrary {
  /// [libraryName] 是宿主登记的模块名（测试宿主按子串匹配库名）。
  /// 构造时不加载，第一次调用方法时才加载。
  NativeLibrary(this.libraryName);

  final String libraryName;

  NativeCalls? _calls;

  /// 第一次调用时加载库，之后复用已打开的包装。
  NativeCalls _bind() {
    final existing = _calls;
    if (existing != null) return existing;
    final opened = LibraryManager.open(libraryName);
    _calls = opened;
    return opened;
  }
}

/// 按库名缓存已加载的调用包装。同一进程、同一库名只加载一次。
class LibraryManager {
  static final Map<String, NativeCalls> _loaded = <String, NativeCalls>{};

  /// 当前进程已经成功加载的库个数。
  static int loadedCount() => dart2cppHostLoadedCount();

  static NativeCalls open(String libraryName) {
    final cached = _loaded[libraryName];
    if (cached != null) return cached;
    final handle = dart2cppHostLoadLibrary(libraryName);
    if (handle == 0) {
      throw StateError('failed to load library: ' + libraryName);
    }
    final calls = NativeCalls(libraryName, handle);
    _loaded[libraryName] = calls;
    return calls;
  }
}

/// 某个已加载库上的符号缓存。只解析全局符号，不查类方法。
class NativeCalls {
  NativeCalls(this.libraryName, this._handle);

  final String libraryName;
  final int _handle;
  final List<String> _symbolNames = <String>[];
  final List<int> _symbolFns = <int>[];

  /// 解析全局符号。找不到时抛出 [StateError]。重复解析直接返回已有句柄。
  int resolve(String method) {
    for (var i = 0; i < _symbolNames.length; i++) {
      if (_symbolNames[i] == method) return _symbolFns[i];
    }
    final fn = dart2cppHostLookup(_handle, method);
    if (fn == 0) {
      throw StateError('symbol not found: ' + libraryName + '::' + method);
    }
    _symbolNames.add(method);
    _symbolFns.add(fn);
    return fn;
  }
}
