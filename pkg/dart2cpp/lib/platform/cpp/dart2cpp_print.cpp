// dart2cpp_print.cpp — dart_print / StringBuffer 实现。
// dart_print<T*> 模板保持头内 inline（见 dart2cpp_print.h）。

#include "dart2cpp_lowered.h"

// ── dart_print 非模板重载 ──

void dart_print(int64_t value) {
    string s = _toStr(value);
    PlatformIO::printLine(s.c_str(), s.size());
}

void dart_print(double value) {
    string s = _toStr(value);
    PlatformIO::printLine(s.c_str(), s.size());
}

void dart_print(bool value) {
    PlatformIO::printLine(value ? "true" : "false");
}

void dart_print(const string& value) {
    PlatformIO::printLine(value.c_str(), value.size());
}

void dart_print(const char* value) {
    PlatformIO::printLine(value);
}

void dart_print(AnyGC* value) {
    string s = value ? _anyToString(value) : string("null");
    PlatformIO::printLine(s.c_str(), s.size());
}

void dart_print(const std::exception& e) {
    PlatformIO::printLine(e.what());
}

void dart_print(std::nullptr_t) {
    PlatformIO::printLine("null");
}

// ── StringBuffer ClassInfo dispatch ──

AnyGC* StringBuffer::_vptr_toString(AnyGC* self) {
    return _box(static_cast<StringBuffer*>(self)->_buf.str());
}
AnyGC* StringBuffer::_vptr_runtimeType(AnyGC* self) {
    return _box(string("StringBuffer"));
}
int64_t StringBuffer::_vptr_length(AnyGC* self) {
    return static_cast<int64_t>(static_cast<StringBuffer*>(self)->_buf.tellp());
}
bool StringBuffer::_vptr_isEmpty(AnyGC* self) {
    return static_cast<StringBuffer*>(self)->_buf.tellp() <= 0;
}
bool StringBuffer::_vptr_isNotEmpty(AnyGC* self) {
    return static_cast<StringBuffer*>(self)->_buf.tellp() > 0;
}
void StringBuffer::_vptr_write(AnyGC* self, AnyGC* value) {
    static_cast<StringBuffer*>(self)->_buf << _anyToString(value);
}
void StringBuffer::_vptr_writeln(AnyGC* self, AnyGC* value) {
    auto* sb = static_cast<StringBuffer*>(self);
    if (value) sb->_buf << _anyToString(value);
    sb->_buf << "\n";
}
void StringBuffer::_vptr_writeAll(AnyGC* self, AnyGC* objects, AnyGC* separator) {
    auto* sb = static_cast<StringBuffer*>(self);
    auto* objs = static_cast<List<AnyGC*>*>(objects);
    string sep = separator ? dynAs<string>(separator) : "";
    if (!objs) return;
    for (int i = 0; i < objs->_data->_storage.size(); i++) {
        if (i > 0) sb->_buf << sep;
        sb->_buf << _anyToString(objs->_data->_storage[i]);
    }
}
void StringBuffer::_vptr_writeCharCode(AnyGC* self, AnyGC* charCode) {
    static_cast<StringBuffer*>(self)->_buf << static_cast<char>(dynAs<int64_t>(charCode));
}
void StringBuffer::_vptr_clear(AnyGC* self) {
    auto* sb = static_cast<StringBuffer*>(self);
    sb->_buf.str("");
    sb->_buf.clear();
}

// ── string_buffer_* 自由函数重载 ──

void string_buffer_write(StringBuffer* sb, const string& value) {
    sb->_buf << value;
}
void string_buffer_write(StringBuffer* sb, int64_t value) {
    sb->_buf << value;
}
void string_buffer_write(StringBuffer* sb, double value) {
    sb->_buf << value;
}
void string_buffer_write(StringBuffer* sb, bool value) {
    sb->_buf << (value ? "true" : "false");
}
void string_buffer_writeln(StringBuffer* sb) {
    sb->_buf << "\n";
}
void string_buffer_writeln(StringBuffer* sb, const string& value) {
    sb->_buf << value << "\n";
}
void string_buffer_write(StringBuffer* sb, AnyGC* value) {
    if (value) sb->_buf << _anyToString(value);
}
void string_buffer_writeln(StringBuffer* sb, AnyGC* value) {
    if (value) sb->_buf << _anyToString(value);
    sb->_buf << "\n";
}
void string_buffer_clear(StringBuffer* sb) {
    sb->_buf.str("");
    sb->_buf.clear();
}
