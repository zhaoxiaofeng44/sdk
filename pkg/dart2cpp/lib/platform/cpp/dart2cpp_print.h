// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含；
// 标准库 include 由伞头统一提供。

#ifndef DART2CPP_PRINT_H
#define DART2CPP_PRINT_H

#include "dart2cpp_async.h"

// ============================================================================
// 9. 语义包装 — dart_print / StringBuffer
// ============================================================================

// _toStr 数值格式化重载（定义见“10. 辅助函数”；此处提前声明供 dart_print 复用）
inline string _toStr(int64_t v);
inline string _toStr(double v);

/// 替代 Dart 的 print()，支持各种类型；输出统一经 PlatformIO（可重定向）
inline void dart_print(int64_t value) {
    string s = _toStr(value);
    PlatformIO::printLine(s.c_str(), s.size());
}

inline void dart_print(double value) {
    string s = _toStr(value);
    PlatformIO::printLine(s.c_str(), s.size());
}

inline void dart_print(bool value) {
    PlatformIO::printLine(value ? "true" : "false");
}

inline void dart_print(const string& value) {
    PlatformIO::printLine(value.c_str(), value.size());
}

inline void dart_print(const char* value) {
    PlatformIO::printLine(value);
}

/// dart_print 重载 — 任意 GC 管理的对象指针（List*, Map* 等）
template<typename T>
inline typename std::enable_if<std::is_base_of<AnyGC, T>::value &&
    !std::is_same<T, AnyGC>::value && !std::is_same<T, string>::value, void>::type
dart_print(T* value) {
    string s = value ? dart_str(value) : string("null");
    PlatformIO::printLine(s.c_str(), s.size());
}

/// dart_print 重载 — AnyGC* 基类指针
inline void dart_print(AnyGC* value) {
    string s = value ? _anyToString(value) : string("null");
    PlatformIO::printLine(s.c_str(), s.size());
}

/// dart_print 重载 — 异常类型
inline void dart_print(const std::exception& e) {
    PlatformIO::printLine(e.what());
}

/// dart_print 重载 — nullptr
inline void dart_print(std::nullptr_t) {
    PlatformIO::printLine("null");
}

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

    // ── ClassInfo dispatch ──
    static AnyGC* _vptr_toString(AnyGC* self) {
        return _box(static_cast<StringBuffer*>(self)->_buf.str());
    }
    static AnyGC* _vptr_runtimeType(AnyGC* self) {
        return _box(string("StringBuffer"));
    }
    static int64_t _vptr_length(AnyGC* self) {
        return static_cast<int64_t>(static_cast<StringBuffer*>(self)->_buf.tellp());
    }
    static bool _vptr_isEmpty(AnyGC* self) {
        return static_cast<StringBuffer*>(self)->_buf.tellp() <= 0;
    }
    static bool _vptr_isNotEmpty(AnyGC* self) {
        return static_cast<StringBuffer*>(self)->_buf.tellp() > 0;
    }
    static void _vptr_write(AnyGC* self, AnyGC* value) {
        static_cast<StringBuffer*>(self)->_buf << _anyToString(value);
    }
    static void _vptr_writeln(AnyGC* self, AnyGC* value) {
        auto* sb = static_cast<StringBuffer*>(self);
        if (value) sb->_buf << _anyToString(value);
        sb->_buf << "\n";
    }
    static void _vptr_writeAll(AnyGC* self, AnyGC* objects, AnyGC* separator) {
        auto* sb = static_cast<StringBuffer*>(self);
        auto* objs = static_cast<List<AnyGC*>*>(objects);
        string sep = separator ? dynAs<string>(separator) : "";
        if (!objs) return;
        for (int i = 0; i < objs->_data->_storage.size(); i++) {
            if (i > 0) sb->_buf << sep;
            sb->_buf << _anyToString(objs->_data->_storage[i]);
        }
    }
    static void _vptr_writeCharCode(AnyGC* self, AnyGC* charCode) {
        static_cast<StringBuffer*>(self)->_buf << static_cast<char>(dynAs<int64_t>(charCode));
    }
    static void _vptr_clear(AnyGC* self) {
        auto* sb = static_cast<StringBuffer*>(self);
        sb->_buf.str("");
        sb->_buf.clear();
    }
    static void _gcMark_impl(AnyGC* self, int flag) {}
};

// Free functions for C++-specific write overloads
inline void string_buffer_write(StringBuffer* sb, const string& value) {
    sb->_buf << value;
}
inline void string_buffer_write(StringBuffer* sb, int64_t value) {
    sb->_buf << value;
}
inline void string_buffer_write(StringBuffer* sb, double value) {
    sb->_buf << value;
}
inline void string_buffer_write(StringBuffer* sb, bool value) {
    sb->_buf << (value ? "true" : "false");
}
inline void string_buffer_writeln(StringBuffer* sb) {
    sb->_buf << "\n";
}
inline void string_buffer_writeln(StringBuffer* sb, const string& value) {
    sb->_buf << value << "\n";
}
inline void string_buffer_write(StringBuffer* sb, AnyGC* value) {
    if (value) sb->_buf << _anyToString(value);
}
inline void string_buffer_writeln(StringBuffer* sb, AnyGC* value) {
    if (value) sb->_buf << _anyToString(value);
    sb->_buf << "\n";
}
inline void string_buffer_clear(StringBuffer* sb) {
    sb->_buf.str("");
    sb->_buf.clear();
}

inline constexpr StringBufferClassInfo::StringBufferClassInfo() {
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
