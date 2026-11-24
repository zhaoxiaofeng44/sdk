// dart2cpp_native.cpp — 对外库扩展的 C++ 实现。
// 原生：dlopen / dlsym。wasm：只认 dart2cpp_host_register 登记的符号。

#include "dart2cpp_lowered.h"

#include <cstddef>
#include <cstring>
#include <string>
#include <vector>

static_assert(offsetof(dart2cpp_slot, kind) == 0, "slot.kind");
static_assert(offsetof(dart2cpp_slot, count) == 4, "slot.count");
static_assert(offsetof(dart2cpp_slot, i) == 8, "slot.i");
static_assert(offsetof(dart2cpp_slot, d) == 16, "slot.d");
static_assert(offsetof(dart2cpp_slot, ptr) == 24, "slot.ptr");

#if defined(__EMSCRIPTEN__)
#elif defined(_WIN32)
#include <direct.h>
#include <windows.h>
#else
#include <dlfcn.h>
#include <unistd.h>
#endif

struct LoadedLib {
    void* osHandle;
    std::string name;
};

struct RegSymbol {
    std::string library;
    std::string symbol;
    void* fn;
};

static std::vector<LoadedLib> g_libs;
static std::vector<RegSymbol> g_regs;

static std::string toStd(const string& value) {
    return std::string(value.c_str(), value.size());
}

// 与 native_host.dart 的 _libraryPath 同一规则：相对路径补 cwd，soname 保持原样。
static std::string resolveLibraryName(const std::string& key) {
    const bool hasSep = key.find('/') != std::string::npos || key.find('\\') != std::string::npos;
    if (!hasSep || key.empty()) return key;
    if (key[0] == '/' || key[0] == '\\') return key;
    if (key.size() >= 2 && key[1] == ':') return key;
#if defined(__EMSCRIPTEN__)
    return key;
#elif defined(_WIN32)
    char buf[4096];
    if (_getcwd(buf, sizeof(buf)) == nullptr) return key;
    return std::string(buf) + "/" + key;
#else
    char buf[4096];
    if (getcwd(buf, sizeof(buf)) == nullptr) return key;
    return std::string(buf) + "/" + key;
#endif
}

static bool sameLibrary(const std::string& registered, const std::string& loaded) {
    return registered == loaded || resolveLibraryName(registered) == loaded;
}

static bool hasRegistry(const std::string& library) {
    for (const RegSymbol& entry : g_regs) {
        if (sameLibrary(entry.library, library)) return true;
    }
    return false;
}

extern "C" void dart2cpp_host_register(const char* library, const char* symbol, void* fn) {
    if (library == nullptr || symbol == nullptr || fn == nullptr) return;
    g_regs.push_back(RegSymbol{library, symbol, fn});
}

int64_t dart2cppHostLoadedCount() {
    return static_cast<int64_t>(g_libs.size());
}

int64_t dart2cppHostLoadLibrary(string name) {
    const std::string key = resolveLibraryName(toStd(name));
    for (size_t i = 0; i < g_libs.size(); ++i) {
        if (g_libs[i].name == key) return static_cast<int64_t>(i + 1);
    }

    void* os = nullptr;
#if defined(_WIN32)
    os = static_cast<void*>(LoadLibraryA(key.c_str()));
#elif !defined(__EMSCRIPTEN__)
    os = dlopen(key.c_str(), RTLD_NOW);
#endif
    if (os == nullptr && !hasRegistry(key)) return 0;

    g_libs.push_back(LoadedLib{os, key});
    return static_cast<int64_t>(g_libs.size());
}

int64_t dart2cppHostLookup(int64_t handle, string symbol) {
    if (handle <= 0 || static_cast<size_t>(handle) > g_libs.size()) return 0;
    const LoadedLib& lib = g_libs[static_cast<size_t>(handle - 1)];
    const std::string sym = toStd(symbol);

    for (const RegSymbol& entry : g_regs) {
        if (sameLibrary(entry.library, lib.name) && entry.symbol == sym) {
            return static_cast<int64_t>(reinterpret_cast<uintptr_t>(entry.fn));
        }
    }
    if (lib.osHandle == nullptr) return 0;

#if defined(_WIN32)
    void* fn = reinterpret_cast<void*>(GetProcAddress(static_cast<HMODULE>(lib.osHandle), sym.c_str()));
    if (fn == nullptr) return 0;
    return static_cast<int64_t>(reinterpret_cast<uintptr_t>(fn));
#elif !defined(__EMSCRIPTEN__)
    void* fn = dlsym(lib.osHandle, sym.c_str());
    if (fn == nullptr) return 0;
    return static_cast<int64_t>(reinterpret_cast<uintptr_t>(fn));
#else
    return 0;
#endif
}

void dart2cppHostCall(int64_t fn, const dart2cpp_slot* args, int64_t argc, dart2cpp_slot* out) {
    if (out == nullptr) return;
    std::memset(out, 0, sizeof(*out));
    if (fn == 0) return;
    auto* f = reinterpret_cast<dart2cpp_native_fn>(static_cast<uintptr_t>(fn));
    f(args, static_cast<int32_t>(argc), out);
}
