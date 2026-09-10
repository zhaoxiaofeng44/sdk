// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含；
// 标准库 include 由伞头统一提供。

#ifndef DART2CPP_PRINT_H
#define DART2CPP_PRINT_H

#include "dart2cpp_async.h"

// ============================================================================
// 9. 语义包装 — dart_print / StringBuffer
// ============================================================================

// _toStr 数值格式化重载（定义在 dart2cpp_string_ops.cpp；非 inline 声明与其定义一致）
string _toStr(int64_t v);
string _toStr(double v);

/// 替代 Dart 的 print()，支持各种类型；输出统一经 PlatformIO（可重定向）。
/// 非模板重载定义见 dart2cpp_print.cpp；dart_print<T*> 模板保持头内。
void dart_print(int64_t value);
void dart_print(double value);
void dart_print(bool value);
void dart_print(const string& value);
void dart_print(const char* value);

/// dart_print 重载 — 任意 GC 管理的对象指针（List*, Map* 等）
template<typename T>
inline typename std::enable_if<std::is_base_of<AnyGC, T>::value &&
    !std::is_same<T, AnyGC>::value && !std::is_same<T, string>::value, void>::type
dart_print(T* value) {
    string s = value ? dart_str(value) : string("null");
    PlatformIO::printLine(s.c_str(), s.size());
}

/// dart_print 重载 — AnyGC* 基类指针
void dart_print(AnyGC* value);

/// dart_print 重载 — 异常类型
void dart_print(const std::exception& e);

/// dart_print 重载 — nullptr
void dart_print(std::nullptr_t);

struct StringBufferClassInfo : ClassInfo {
    constexpr StringBufferClassInfo();
    void(*write)(AnyGC*, AnyGC*) = nullptr;
    void(*writeln)(AnyGC*, AnyGC*) = nullptr;
    void(*writeAll)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    void(*writeCharCode)(AnyGC*, AnyGC*) = nullptr;
    void(*clear)(AnyGC*) = nullptr;
};

/// StringBuffer — 替代 Dart 的 StringBuffer
/// 注意：_buf 使用 std::ostringstream 是对外契约 —— cpp_emitter 生成的代码
/// 会直接访问 sb->_buf.str()，不可更换存储类型。
struct StringBuffer : AnyGC {
    static const StringBufferClassInfo _classInfo;
    std::ostringstream _buf;

    StringBuffer() {
        AnyGC::_classInfo = &_classInfo;
        GC::allocateLocal(this);
    }

    // ── ClassInfo dispatch（定义见 dart2cpp_print.cpp）──
    static AnyGC* _vptr_toString(AnyGC* self);
    static AnyGC* _vptr_runtimeType(AnyGC* self);
    static int64_t _vptr_length(AnyGC* self);
    static bool _vptr_isEmpty(AnyGC* self);
    static bool _vptr_isNotEmpty(AnyGC* self);
    static void _vptr_write(AnyGC* self, AnyGC* value);
    static void _vptr_writeln(AnyGC* self, AnyGC* value);
    static void _vptr_writeAll(AnyGC* self, AnyGC* objects, AnyGC* separator);
    static void _vptr_writeCharCode(AnyGC* self, AnyGC* charCode);
    static void _vptr_clear(AnyGC* self);
    static void _gcMark_impl(AnyGC* self, int flag) {}
};

// Free functions for C++-specific write overloads（定义见 dart2cpp_print.cpp）
void string_buffer_write(StringBuffer* sb, const string& value);
void string_buffer_write(StringBuffer* sb, int64_t value);
void string_buffer_write(StringBuffer* sb, double value);
void string_buffer_write(StringBuffer* sb, bool value);
void string_buffer_writeln(StringBuffer* sb);
void string_buffer_writeln(StringBuffer* sb, const string& value);
void string_buffer_write(StringBuffer* sb, AnyGC* value);
void string_buffer_writeln(StringBuffer* sb, AnyGC* value);
void string_buffer_clear(StringBuffer* sb);

inline constexpr StringBufferClassInfo::StringBufferClassInfo() {
    typeId = dart2cpp_type_id("StringBuffer");
    typeName = "StringBuffer";
    destroy = &_gcDestroy<StringBuffer>;
    gcMark = &StringBuffer::_gcMark_impl;
    toString = &StringBuffer::_vptr_toString;
    get_runtimeType = &StringBuffer::_vptr_runtimeType;
    get_length = &StringBuffer::_vptr_length;
    get_isEmpty = &StringBuffer::_vptr_isEmpty;
    get_isNotEmpty = &StringBuffer::_vptr_isNotEmpty;
    write = &StringBuffer::_vptr_write;
    writeln = &StringBuffer::_vptr_writeln;
    writeAll = &StringBuffer::_vptr_writeAll;
    writeCharCode = &StringBuffer::_vptr_writeCharCode;
    clear = &StringBuffer::_vptr_clear;
}

inline constexpr StringBufferClassInfo StringBuffer::_classInfo{};

#endif  // DART2CPP_PRINT_H
