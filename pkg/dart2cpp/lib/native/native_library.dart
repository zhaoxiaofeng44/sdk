/// 一套绑定代码。业务类只写库名和全局函数签名。
///
/// 只调用库导出的全局函数，没有原生类方法。方法名就是导出符号名。
/// 签名没有方法体时，Dart VM 经 [noSuchMethod] 转发；转成 C++ 后，
/// 发射器按方法名和参数直接发出同样的调用。
///
/// 参数和返回值只支持：
/// int、double、bool，以及这三种类型的 [List]，[Bytes]，还有 [String]。
/// 字符串按 UTF-8 字节传给库，再按字节还原。不支持命名参数。
///
/// 库函数按统一槽位约定读写参数和返回值，见 dart2cpp_native_abi.h。
/// 返回值的 kind 必须和签名一致。
///
/// ```dart
/// class DemoLib extends NativeLibrary {
///   DemoLib() : super('libdemo.dylib');
///
///   static final DemoLib instance = DemoLib();
///
///   int demo_add(int a, int b);
///   double demo_scale(double x, double factor);
///   String demo_echo(String text);
/// }
/// ```
///
/// `instance` 只是包装对象。库在这个对象上的第一个方法被调用时才加载。
import 'native_host.dart';

abstract class NativeLibrary {
  /// [libraryName] 是 dlopen 路径、soname，或 wasm 宿主登记的模块名。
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

  /// 子类里只声明签名、不写方法体时，VM 会把调用转到这里。
  /// 转 C++ 时不走这个方法，发射器直接按签名生成调用。
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (!invocation.isMethod ||
        invocation.isGetter ||
        invocation.isSetter ||
        invocation.namedArguments.isNotEmpty) {
      return super.noSuchMethod(invocation);
    }
    return dart2cppHostInvoke(
        _bind().resolve(_symbolText(invocation.memberName)),
        invocation.positionalArguments);
  }

  static String _symbolText(Symbol symbol) {
    final text = symbol.toString();
    const prefix = 'Symbol("';
    if (text.startsWith(prefix) && text.endsWith('")')) {
      return text.substring(prefix.length, text.length - 2);
    }
    return text;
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
