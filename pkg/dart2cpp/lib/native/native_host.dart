/// Dart VM 上的底层扩展：用 dart:ffi 加载动态库并按槽位约定调用。
///
/// 转 C++ 时发射器整库跳过本文件（见 CppEmitter._isNativeHostLibrary）。
/// 生成代码调用 dart2cppHostLoadLibrary / dart2cppHostLookup / dart2cppHostCall，
/// 定义在运行时 dart2cpp_native.cpp。本文件的 dart2cppHostInvoke 只给 VM 的
/// noSuchMethod 用，不会出现在生成代码里。
///
/// 槽位布局必须和 dart2cpp_native_abi.h 的 dart2cpp_slot 一致。
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'native_bytes.dart';

const int _kindInt = 1;
const int _kindDouble = 2;
const int _kindBool = 3;
const int _kindBytes = 4;
const int _kindText = 5;
const int _kindIntArray = 6;
const int _kindDoubleArray = 7;
const int _kindBoolArray = 8;

final class NativeSlot extends Struct {
  @Int32()
  external int kind;

  @Int32()
  external int count;

  @Int64()
  external int i;

  @Double()
  external double d;

  external Pointer<Void> ptr;
}

final Map<int, DynamicLibrary> _libraries = {};
final Map<int, void Function(Pointer<NativeSlot>, int, Pointer<NativeSlot>)>
    _functions = {};
int _nextLibrary = 1;
int _nextFunction = 1;

final Pointer<Void> Function(int count, int size) _calloc =
    DynamicLibrary.process().lookupFunction<
        Pointer<Void> Function(IntPtr, IntPtr),
        Pointer<Void> Function(int, int)>('calloc');

final void Function(Pointer<Void>) _free = DynamicLibrary.process()
    .lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
        'free');

typedef _NativeCall = Void Function(
    Pointer<NativeSlot> args, Int32 argc, Pointer<NativeSlot> out);
typedef _DartCall = void Function(
    Pointer<NativeSlot> args, int argc, Pointer<NativeSlot> out);

/// 带目录分隔符的相对路径补成绝对路径。
/// macOS 加固运行时拒绝 dlopen 相对路径；无分隔符的名字是 soname，保持原样。
String _libraryPath(String name) {
  final hasSep = name.contains('/') || name.contains('\\');
  if (!hasSep) return name;
  if (name.startsWith('/') || name.startsWith('\\')) return name;
  if (name.length >= 2 && name[1] == ':') return name;
  return File(name).absolute.path;
}

/// 已经成功加载的库个数。
int dart2cppHostLoadedCount() => _libraries.length;

/// 加载 [name]。成功返回非 0 句柄，失败返回 0。
int dart2cppHostLoadLibrary(String name) {
  try {
    final lib = DynamicLibrary.open(_libraryPath(name));
    final id = _nextLibrary;
    _nextLibrary = id + 1;
    _libraries[id] = lib;
    return id;
  } catch (e) {
    return 0;
  }
}

/// 在 [handle] 里按全局符号名取函数。成功返回非 0 句柄，失败返回 0。
int dart2cppHostLookup(int handle, String symbol) {
  final lib = _libraries[handle];
  if (lib == null) return 0;
  try {
    final fn = lib.lookupFunction<_NativeCall, _DartCall>(symbol);
    final id = _nextFunction;
    _nextFunction = id + 1;
    _functions[id] = fn;
    return id;
  } catch (e) {
    return 0;
  }
}

Pointer<Void> _allocBytes(int n, List<Pointer<Void>> buffers) {
  final count = n == 0 ? 1 : n;
  final raw = _calloc(count, 1);
  buffers.add(raw);
  return raw;
}

void _fillSlot(NativeSlot slot, Object? arg, List<Pointer<Void>> buffers) {
  slot.kind = 0;
  slot.count = 0;
  slot.i = 0;
  slot.d = 0;
  slot.ptr = nullptr;
  if (arg == null) {
    throw StateError('unsupported native value');
  }
  if (arg is bool) {
    slot.kind = _kindBool;
    slot.count = 1;
    slot.i = arg ? 1 : 0;
    return;
  }
  if (arg is int) {
    slot.kind = _kindInt;
    slot.count = 1;
    slot.i = arg;
    return;
  }
  if (arg is double) {
    slot.kind = _kindDouble;
    slot.count = 1;
    slot.d = arg;
    return;
  }
  if (arg is String) {
    final encoded = utf8.encode(arg);
    slot.kind = _kindText;
    slot.count = encoded.length;
    if (encoded.isEmpty) return;
    final raw = _allocBytes(encoded.length, buffers);
    final view = raw.cast<Uint8>();
    for (var i = 0; i < encoded.length; i++) {
      view[i] = encoded[i];
    }
    slot.ptr = raw;
    return;
  }
  if (arg is Bytes) {
    final data = arg.data;
    slot.kind = _kindBytes;
    slot.count = data.length;
    if (data.isEmpty) return;
    final raw = _allocBytes(data.length, buffers);
    final view = raw.cast<Uint8>();
    for (var i = 0; i < data.length; i++) {
      view[i] = data[i] & 0xff;
    }
    slot.ptr = raw;
    return;
  }
  if (arg is List<bool>) {
    slot.kind = _kindBoolArray;
    slot.count = arg.length;
    if (arg.isEmpty) return;
    final raw = _allocBytes(arg.length, buffers);
    final view = raw.cast<Uint8>();
    for (var i = 0; i < arg.length; i++) {
      view[i] = arg[i] ? 1 : 0;
    }
    slot.ptr = raw;
    return;
  }
  if (arg is List<int>) {
    slot.kind = _kindIntArray;
    slot.count = arg.length;
    if (arg.isEmpty) return;
    final raw = _calloc(arg.length, sizeOf<Int64>());
    buffers.add(raw);
    final view = raw.cast<Int64>();
    for (var i = 0; i < arg.length; i++) {
      view[i] = arg[i];
    }
    slot.ptr = raw;
    return;
  }
  if (arg is List<double>) {
    slot.kind = _kindDoubleArray;
    slot.count = arg.length;
    if (arg.isEmpty) return;
    final raw = _calloc(arg.length, sizeOf<Double>());
    buffers.add(raw);
    final view = raw.cast<Double>();
    for (var i = 0; i < arg.length; i++) {
      view[i] = arg[i];
    }
    slot.ptr = raw;
    return;
  }
  throw StateError('unsupported native value');
}

List<int> _copyBytes(NativeSlot slot) {
  if (slot.count <= 0 || slot.ptr == nullptr) return <int>[];
  final view = slot.ptr.cast<Uint8>();
  final out = <int>[];
  for (var i = 0; i < slot.count; i++) {
    out.add(view[i]);
  }
  return out;
}

Object? _decodeSlot(NativeSlot slot) {
  switch (slot.kind) {
    case _kindInt:
      return slot.i;
    case _kindDouble:
      return slot.d;
    case _kindBool:
      return slot.i != 0;
    case _kindBytes:
      return Bytes(_copyBytes(slot));
    case _kindText:
      if (slot.count <= 0 || slot.ptr == nullptr) return '';
      return utf8.decode(_copyBytes(slot));
    case _kindIntArray:
      if (slot.count <= 0 || slot.ptr == nullptr) return <int>[];
      final view = slot.ptr.cast<Int64>();
      final out = <int>[];
      for (var i = 0; i < slot.count; i++) {
        out.add(view[i]);
      }
      return out;
    case _kindDoubleArray:
      if (slot.count <= 0 || slot.ptr == nullptr) return <double>[];
      final view = slot.ptr.cast<Double>();
      final out = <double>[];
      for (var i = 0; i < slot.count; i++) {
        out.add(view[i]);
      }
      return out;
    case _kindBoolArray:
      if (slot.count <= 0 || slot.ptr == nullptr) return <bool>[];
      final view = slot.ptr.cast<Uint8>();
      final out = <bool>[];
      for (var i = 0; i < slot.count; i++) {
        out.add(view[i] != 0);
      }
      return out;
    default:
      throw StateError('native result kind mismatch');
  }
}

/// 按槽位调用 [fn]。返回值按 out.kind 还原。只用于 VM。
Object? dart2cppHostInvoke(int fn, List<Object?> args) {
  final f = _functions[fn];
  if (f == null) {
    throw StateError('native function missing');
  }
  final n = args.length;
  final slots = _calloc(n == 0 ? 1 : n, sizeOf<NativeSlot>()).cast<NativeSlot>();
  final out = _calloc(1, sizeOf<NativeSlot>()).cast<NativeSlot>();
  final buffers = <Pointer<Void>>[];
  try {
    for (var i = 0; i < n; i++) {
      _fillSlot((slots + i).ref, args[i], buffers);
    }
    f(n == 0 ? nullptr : slots, n, out);
    return _decodeSlot(out.ref);
  } finally {
    for (final buffer in buffers) {
      _free(buffer);
    }
    _free(slots.cast());
    _free(out.cast());
  }
}
