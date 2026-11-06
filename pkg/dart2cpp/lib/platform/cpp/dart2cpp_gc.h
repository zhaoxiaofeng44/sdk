// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含；
// 标准库 include 由伞头统一提供。

#ifndef DART2CPP_GC_H
#define DART2CPP_GC_H

#include "dart2cpp_string.h"

// ============================================================================
// 1. AnyGC — GC 管理基类
// ============================================================================

// AnyGC 是 POD：没有任何 C++ 虚函数，因此对象头部不含编译器 vptr。
// 多态（含析构）一律经 _classInfo 的函数指针槽派发，布局可 1:1 映射到 C struct。
//
// 内存布局：[GcHeader][AnyGC 派生对象...]
// 普通小对象从 Cheney 半空间 bump 分配；超大 / 不可移动对象走独立堆。

struct GcHeader {
    uint32_t size = 0;       // 对象体字节数（不含 header）
    uint32_t flags = 0;      // GC_HDR_*
    AnyGC* forward = nullptr; // 转发地址（整理时）
};

enum : uint32_t {
    GC_HDR_LARGE     = 1u << 0,  // 非半空间（超大或不可移动）
    GC_HDR_FORWARDED = 1u << 1,
    GC_HDR_AGED      = 1u << 2,  // 已在 nursery 中存活过一次；下次收集晋升老区
    /// 半空间对象 header 魔数（高 16 位）；区分真对象与偶然整数
    GC_HDR_MAGIC      = 0xA10Cu << 16,
    GC_HDR_MAGIC_MASK = 0xFFFFu << 16,
};

struct AnyGC {
    int gcFlag = 0;
    const ClassInfo* _classInfo = nullptr;

    static void* operator new(size_t size);
    static void* operator new(size_t size, const std::nothrow_t&) noexcept;
    static void operator delete(void* p) noexcept;
    static void operator delete(void* p, const std::nothrow_t&) noexcept;
};

// ============================================================================
// 2. GC — Nursery Cheney 拷贝回收 + 老对象标记清除（单线程）
//
// 概念（刻意保持简单，无写屏障 / 无多线程 / 无保守栈扫描）：
//   - 小对象 bump 分配进 nursery 半空间；半空间满才 Minor（不按分配次数再收一次）
//   - 存活一次的对象打上 AGED；再存活则晋升到不可移动老区，之后不再被 Cheney 反复拷贝
//   - 每 kFullEveryMinors 次 Minor 的下一次压力改走 Full；大对象在阈值关闭时按次数 Full
//   - Minor：精确根 + 调度器 + 全部老对象字段 → 拷贝/晋升 nursery；老对象本轮不回收
//   - Full：标记（精确根/全局根/调度器）→ 疏散存活 nursery → fixup → 清死老对象
//   - 无写屏障：Minor 把全部老对象当根；栈局部必须经 GC::RootPin 精确登记
//   - setAutoCollectThreshold(n>0) 恢复按次数收集，供测试把对象数压在确定上界
// ============================================================================

class GC {
public:
    /// 栈上精确根：构造时挂到链表，析构时摘除。持有局部 `T*` 槽的地址。
    /// 生成代码对每个 GC 指针局部/参数发射 `GC::RootPin _gc_pin_x(x);`
    struct RootPin {
        AnyGC** slot;
        RootPin* prev;
        template<typename T>
        explicit RootPin(T*& s) noexcept
            : slot(reinterpret_cast<AnyGC**>(&s)), prev(_preciseHead) {
            _preciseHead = this;
        }
        ~RootPin() noexcept { _preciseHead = prev; }
        RootPin(const RootPin&) = delete;
        RootPin& operator=(const RootPin&) = delete;
    };

private:
    static int _currentFlag;
    static std::vector<AnyGC*> _objects;
    static std::vector<AnyGC*> _roots;
    static std::unordered_set<AnyGC*> _registered;
    static GlobalScheduler _scheduler;
    static int _allocSinceCollect;
    static int _autoCollectThreshold;
    static bool _collecting;
    /// 迭代标记工作队列（避免长链递归 mark 爆栈）
    static std::vector<AnyGC*> _markQueue;
    /// Minor 次数；满 N 次触发一次带老堆清除的 Full
    static int _minorsSinceFull;
    /// 当前 nursery 对象数（不进 _registered，靠计数 + 线性遍历）
    static int _nurseryCount;
    /// 精确根链头（RootPin 栈上链表）
    static RootPin* _preciseHead;

    // Cheney 半空间
    static uint8_t* _space[2];
    static size_t _spaceCapacity;
    static int _fromSpace;          // 当前分配空间下标
    static uint8_t* _bump;          // from-space 分配游标
    static uint8_t* _scan;          // to-space 扫描游标（collect 期间）
    static uint8_t* _toBump;        // to-space 分配游标
    static int _gcVisitMode;        // mark / fixup / delta / copy
    static bool _deltaActive;
    static uint8_t* _deltaOldBase;
    static size_t _deltaOldCap;
    static ptrdiff_t _delta;
    /// Cheney copy 期间 from-space 已分配区间 [begin, end)
    static uint8_t* _copyFromBegin;
    static uint8_t* _copyFromEnd;
    /// 本轮 Minor 拷贝进 to-space 的对象数（晋升老区的不计入）
    static int _minorNurseryCopies;

    static constexpr size_t kAlign = alignof(std::max_align_t);
    static constexpr size_t kLargeThreshold = 4096;      // ≥ 此大小走大对象堆
    static constexpr size_t kDefaultSemiSize = 2 * 1024 * 1024;
    static constexpr int kFullEveryMinors = 8;
    /// 默认关闭按次数收集时，大对象/全局根每这么多次分配做一次 Full
    static constexpr int kOldAllocsPerFull = 1024;
    static size_t _configuredSemiSize;                   // 可测：初始/目标半空间大小

    static size_t alignUp(size_t n) {
        return (n + kAlign - 1) & ~(kAlign - 1);
    }

    static void ensureSpaces(size_t minCapacity);
    /// 在保留 from-space 存活对象的前提下扩容双半空间（字节整体搬迁 + 指针平移）
    static void growSemispaces(size_t newCapacity);
    static void* allocInNursery(size_t objSize);
    static void* allocRaw(size_t objSize, bool immovable);
    static AnyGC* evacuate(AnyGC* obj);
    static void markPreciseRoots(int flag);
    static void copyScanPreciseRoots();
    static void fixupPreciseRoots();
    static void fixupPreciseRootsDelta(uint8_t* oldBase, size_t oldCap, ptrdiff_t delta);
    static void cheneyDrain(int flag);
    static void visitFields(AnyGC* obj, int flag);
    static int collectMinorInternal();
    static void rebuildAfterMinor(uint8_t* fromBegin, uint8_t* fromEnd);
    static bool isInSpace(AnyGC* obj, int spaceIdx) {
        if (!obj || !_space[spaceIdx]) return false;
        auto* p = reinterpret_cast<uint8_t*>(obj);
        return p >= _space[spaceIdx] && p < _space[spaceIdx] + _spaceCapacity;
    }
    static GcHeader* headerOf(AnyGC* obj) {
        return reinterpret_cast<GcHeader*>(obj) - 1;
    }
    /// 栈/根候选是否为真实堆对象（老对象看注册表；nursery 看区间+magic）
    static bool isHeapPointer(AnyGC* obj);
    static int countNurseryObjects();
    static void destroyDeadNursery(uint8_t* fromBegin, uint8_t* fromEnd);

public:
    static constexpr int kVisitMark = 0;
    static constexpr int kVisitFixup = 1;
    static constexpr int kVisitDelta = 2;
    static constexpr int kVisitCopy = 3;   // Cheney：nursery 指针边拷贝并改写槽

    static int visitMode() { return _gcVisitMode; }
    /// 迭代 mark 工作队列（供 _gcMark / _gcMarkRaw 使用）
    static std::vector<AnyGC*>& markQueue() { return _markQueue; }
    static bool inCopyFromSpace(AnyGC* obj) {
        if (!obj || !_copyFromBegin) return false;
        auto* p = reinterpret_cast<uint8_t*>(obj);
        return p >= _copyFromBegin && p < _copyFromEnd;
    }
    /// Cheney 拷贝（供 _gcEdge kVisitCopy）；已转发则返回转发址
    static AnyGC* copyNursery(AnyGC* obj) { return evacuate(obj); }
    static AnyGC* mapForward(AnyGC* obj) {
        if (!obj) return nullptr;
        GcHeader* h = headerOf(obj);
        if (h->flags & GC_HDR_FORWARDED) {
            return h->forward ? h->forward : obj;
        }
        return obj;
    }
    /// kVisitDelta 模式下对半空间指针做平移
    static AnyGC* applyDelta(AnyGC* obj) {
        if (!obj || !_deltaActive) return obj;
        auto* p = reinterpret_cast<uint8_t*>(obj);
        if (p >= _deltaOldBase && p < _deltaOldBase + _deltaOldCap) {
            return reinterpret_cast<AnyGC*>(p + _delta);
        }
        return obj;
    }

    static size_t semiCapacity() { return _spaceCapacity; }
    static size_t nurseryUsed() {
        if (!_space[0] || !_bump) return 0;
        return static_cast<size_t>(_bump - _space[_fromSpace]);
    }
    static size_t largeThreshold() { return kLargeThreshold; }
    static bool inNursery(AnyGC* obj) {
        return isInSpace(obj, _fromSpace) || isInSpace(obj, 1 - _fromSpace);
    }
    /// 测试用：在空堆上设定半空间初始大小（先 GC::reset）；传 0 恢复默认
    static void setSemiSpaceSizeForTest(size_t bytes) {
        _configuredSemiSize = bytes == 0 ? 0 : alignUp(bytes < 4096 ? 4096 : bytes);
    }
    static size_t configuredSemiSize() {
        return _configuredSemiSize ? _configuredSemiSize : kDefaultSemiSize;
    }

    /// 分配局部对象（非 root）。
    /// nursery 小对象不进 unordered_set（分配快路径）；老/大对象仍注册。
    template<typename T>
    static T* allocateLocal(T* obj) {
        auto* base = static_cast<AnyGC*>(obj);
        GcHeader* h = headerOf(base);
        if (!(h->flags & GC_HDR_LARGE) && inNursery(base)) {
            ++_nurseryCount;
            // 半空间满已在 allocInNursery 里收集。正阈值仅供测试按次数再收。
            if (_autoCollectThreshold > 0) maybeAutoCollect();
            return obj;
        }
        if (_registered.insert(base).second) {
            _objects.push_back(base);
        }
        noteOldAlloc();
        return obj;
    }

    /// 分配全局对象（root），注册到 GC 并标记为 root。
    /// 半空间中的对象会提升到不可移动堆，避免空间翻转覆盖静态指针。
    template<typename T>
    static T* allocateGlobal(T* obj) {
        auto* old = static_cast<AnyGC*>(obj);
        auto* base = promoteToImmovable(old);
        if (old != base) {
            _registered.erase(old);
            for (size_t i = 0; i < _objects.size(); i++) {
                if (_objects[i] == old) _objects[i] = base;
            }
            for (size_t i = 0; i < _roots.size(); i++) {
                if (_roots[i] == old) _roots[i] = base;
            }
        }
        if (_registered.insert(base).second) {
            _objects.push_back(base);
        }
        bool found = false;
        for (size_t i = 0; i < _roots.size(); i++) {
            if (_roots[i] == base) { found = true; break; }
        }
        if (!found) {
            _roots.push_back(base);
        }
        noteOldAlloc();
        return static_cast<T*>(base);
    }

    /// bump / 大对象底层分配（供 AnyGC::operator new）
    static void* allocObject(size_t objSize) { return allocRaw(objSize, false); }
    /// 不可移动对象（含 std::function / std::vector 等，禁止 memcpy 整理）
    static void* allocImmovable(size_t objSize) { return allocRaw(objSize, true); }
    /// 若对象仍在半空间，提升到不可移动堆（供 allocateGlobal / 静态根）
    static AnyGC* promoteToImmovable(AnyGC* obj);
    static void freeObject(AnyGC* obj);

    /// Full GC：Nursery Cheney + 老堆标记清除
    static int collect();
    /// Minor GC：仅整理 nursery（老对象当作根扫描，本轮不回收老对象）
    static int collectMinor();

    static void maybeAutoCollect();
    /// 老对象/全局根的收集触发。阈值 >0 时走 maybeAutoCollect，否则按 kOldAllocsPerFull。
    static void noteOldAlloc();

    static void setAutoCollectThreshold(int n) { _autoCollectThreshold = n; }
    static int autoCollectThreshold() { return _autoCollectThreshold; }

    static void removeRoot(AnyGC* obj);

    static int reportAlive(const char* label);

    static int objectCount() {
        return static_cast<int>(_objects.size()) + _nurseryCount;
    }
    static int rootCount() { return static_cast<int>(_roots.size()); }

    /// 重置 GC 状态（测试用）；释放半空间。
    static void reset();

    static GlobalScheduler& scheduler();
};

inline int GC::_currentFlag = 0;
inline std::vector<AnyGC*> GC::_objects;
inline std::vector<AnyGC*> GC::_roots;
inline std::unordered_set<AnyGC*> GC::_registered;
inline int GC::_allocSinceCollect = 0;
inline int GC::_autoCollectThreshold = 0;
inline bool GC::_collecting = false;
inline GC::RootPin* GC::_preciseHead = nullptr;
inline std::vector<AnyGC*> GC::_markQueue;
inline int GC::_minorsSinceFull = 0;
inline int GC::_nurseryCount = 0;
inline uint8_t* GC::_space[2] = {nullptr, nullptr};
inline size_t GC::_spaceCapacity = 0;
inline int GC::_fromSpace = 0;
inline uint8_t* GC::_bump = nullptr;
inline uint8_t* GC::_scan = nullptr;
inline uint8_t* GC::_toBump = nullptr;
inline int GC::_gcVisitMode = GC::kVisitMark;
inline bool GC::_deltaActive = false;
inline uint8_t* GC::_deltaOldBase = nullptr;
inline size_t GC::_deltaOldCap = 0;
inline ptrdiff_t GC::_delta = 0;
inline size_t GC::_configuredSemiSize = 0;
inline uint8_t* GC::_copyFromBegin = nullptr;
inline uint8_t* GC::_copyFromEnd = nullptr;
inline int GC::_minorNurseryCopies = 0;

// 空间管理 / collect / 统计等冷路径实现见 dart2cpp_gc.cpp；
// collectMinorInternal / collectMinor / collect 定义在 dart2cpp_async.cpp
// （依赖 GlobalScheduler 完整类型）。

inline void* GC::allocInNursery(size_t objSize) {
    size_t total = alignUp(sizeof(GcHeader) + objSize);
    if (!_space[0]) ensureSpaces(configuredSemiSize());
    uint8_t* end = _space[_fromSpace] + _spaceCapacity;
        if (_bump + total > end) {
        if (!_collecting) {
            // 半空间满才收集。满 kFullEveryMinors 次 Minor 后这一轮改 Full，清老对象。
            if (_minorsSinceFull >= kFullEveryMinors) collect();
            else collectMinor();
            end = _space[_fromSpace] + _spaceCapacity;
        }
        if (_bump + total > end) {
            // minor 后仍不够：扩容半空间再试
            if (!_collecting) {
                size_t need = std::max(_spaceCapacity * 2, nurseryUsed() + total + 4096);
                growSemispaces(need);
                end = _space[_fromSpace] + _spaceCapacity;
            }
            if (_bump + total > end) {
                return nullptr; // 降级为大对象
            }
        }
    }
    auto* h = reinterpret_cast<GcHeader*>(_bump);
    _bump += total;
    h->size = static_cast<uint32_t>(objSize);
    h->flags = GC_HDR_MAGIC;
    h->forward = nullptr;
    return h + 1;
}

inline void* GC::allocRaw(size_t objSize, bool immovable) {
    size_t total = alignUp(sizeof(GcHeader) + objSize);
    if (!immovable && total < kLargeThreshold) {
        void* p = allocInNursery(objSize);
        if (p) return p;
    }
    auto* mem = static_cast<uint8_t*>(::operator new(total));
    auto* h = reinterpret_cast<GcHeader*>(mem);
    h->size = static_cast<uint32_t>(objSize);
    h->flags = GC_HDR_LARGE | GC_HDR_MAGIC;
    h->forward = nullptr;
    return h + 1;
}

inline void GC::freeObject(AnyGC* obj) {
    if (!obj) return;
    GcHeader* h = headerOf(obj);
    if (h->flags & GC_HDR_LARGE) {
        ::operator delete(h);
    }
    // 半空间对象：内存随空间翻转批量回收，此处不单独 free
}

inline void* AnyGC::operator new(size_t size) {
    return GC::allocObject(size);
}
inline void* AnyGC::operator new(size_t size, const std::nothrow_t&) noexcept {
    try { return GC::allocObject(size); } catch (...) { return nullptr; }
}
inline void AnyGC::operator delete(void* p) noexcept {
    if (p) GC::freeObject(static_cast<AnyGC*>(p));
}
inline void AnyGC::operator delete(void* p, const std::nothrow_t&) noexcept {
    if (p) GC::freeObject(static_cast<AnyGC*>(p));
}

/// _gcDestroy<T> — 析构对象体；半空间内存由 Cheney 翻转回收，大对象立即释放。
template<typename T>
inline void _gcDestroy(AnyGC* obj) {
    if (!obj) return;
    static_cast<T*>(obj)->~T();
    GC::freeObject(obj);
}

// ============================================================================
// 前向声明
// ============================================================================

struct TypeFunction;

// Forward declaration for DartException (defined later)
struct DartException;

// ============================================================================
// 3. 异常层级 — DartException / DartStateError / ...
// ============================================================================

struct DartException : std::exception {
    // 只复制内置异常的 kind/message，不跨异步回调保留 C++ 异常对象。
    enum class Kind {
        Exception, StateError, ArgumentError, RangeError,
        FormatException, UnsupportedError, UnimplementedError
    };
    string message;
    Kind kind;
    DartException(const string& msg, Kind k = Kind::Exception) : message(msg), kind(k) {}
    const char* what() const noexcept override { return message.c_str(); }
    const char* typeName() const {
        switch (kind) {
            case Kind::StateError: return "StateError";
            case Kind::ArgumentError: return "ArgumentError";
            case Kind::RangeError: return "RangeError";
            case Kind::FormatException: return "FormatException";
            case Kind::UnsupportedError: return "UnsupportedError";
            case Kind::UnimplementedError: return "UnimplementedError";
            case Kind::Exception: return "Exception";
        }
        return "Exception";
    }
    virtual string toString() const { return string(typeName()) + ": " + message; }
    [[noreturn]] void rethrow() const;
};

struct DartStateError : DartException {
    DartStateError(const string& msg) : DartException(msg, Kind::StateError) {}
};

struct DartArgumentError : DartException {
    DartArgumentError(const string& msg) : DartException(msg, Kind::ArgumentError) {}
};

struct DartRangeError : DartException {
    DartRangeError(const string& msg) : DartException(msg, Kind::RangeError) {}
};

struct DartFormatException : DartException {
    DartFormatException(const string& msg) : DartException(msg, Kind::FormatException) {}
};

// string_toInt / string_toDouble — 定义在 dart2cpp_string_ops.cpp（依赖 DartFormatException）
int64_t string_toInt(const string& s);
double string_toDouble(const string& s);

struct DartUnsupportedError : DartException {
    DartUnsupportedError(const string& msg) : DartException(msg, Kind::UnsupportedError) {}
};

struct DartUnimplementedError : DartException {
    DartUnimplementedError(const string& msg) : DartException(msg, Kind::UnimplementedError) {}
};

[[noreturn]] inline void DartException::rethrow() const {
    switch (kind) {
        case Kind::StateError: throw DartStateError(message);
        case Kind::ArgumentError: throw DartArgumentError(message);
        case Kind::RangeError: throw DartRangeError(message);
        case Kind::FormatException: throw DartFormatException(message);
        case Kind::UnsupportedError: throw DartUnsupportedError(message);
        case Kind::UnimplementedError: throw DartUnimplementedError(message);
        case Kind::Exception: throw DartException(message);
    }
    throw DartException(message);
}

struct ReachabilityError {
    string _msg;
    string toStringValue() const { return _msg; }
};

// ============================================================================
// 4. ClassInfo — 结构化虚表（替代 map-based vptr）
// ============================================================================

struct ClassInfo;

/// 类型链节点：自身 / 基类 / 接口适配 ClassInfo。
/// 子类链表 = [self, 直接接口...] → 父 ClassInfo::inherits，编译期复用父链。
struct InheritNode {
    const ClassInfo* info = nullptr;
    const InheritNode* next = nullptr;
};

struct ClassInfo {
    /// 全局唯一类型标识。跨模块（wasm MAIN_MODULE/SIDE_MODULE）场景下，
    /// 同一类型的 ClassInfo 在每个模块中各有一份副本，指针地址不同，
    /// 因此类型判定必须走 typeId，不能依赖 ClassInfo 指针地址。
    /// 0 保留为无效值，所有可实例化类型都必须分配非零 typeId。
    uint64_t typeId = 0;
    /// 类型名用 C 字符串，保证 ClassInfo 为字面量类型，可 constexpr 初始化。
    const char* typeName = nullptr;
    /// extends 父 ClassInfo（Value/布局链）；类型判定与接口派发走 inherits。
    const ClassInfo* _parent = nullptr;
    /// 按具体类型析构并释放对象（取代 virtual ~AnyGC）。每个可实例化的类都必须设置。
    void(*destroy)(AnyGC*) = nullptr;
    /// 类型链：当前类 + 直接引入的接口适配表在前，next 接到父 inherits 实现复用。
    /// 接口条目指「接口布局 + 本类函数指针」，其 _parent 为接口身份，供 is / 调用。
    const InheritNode* inherits = nullptr;
    void(*gcMark)(AnyGC*, int) = nullptr;
    AnyGC*(*toString)(AnyGC*) = nullptr;
    AnyGC*(*get_runtimeType)(AnyGC*) = nullptr;
    bool(*eq)(AnyGC*, AnyGC*) = nullptr;
    int64_t(*get_hashCode)(AnyGC*) = nullptr;
    int64_t(*compareTo)(AnyGC*, AnyGC*) = nullptr;
    int64_t(*get_length)(AnyGC*) = nullptr;
    bool(*get_isEmpty)(AnyGC*) = nullptr;
    bool(*get_isNotEmpty)(AnyGC*) = nullptr;
    AnyGC*(*get_iterator)(AnyGC*) = nullptr;
    AnyGC*(*toUpperCase)(AnyGC*) = nullptr;
    AnyGC*(*toLowerCase)(AnyGC*) = nullptr;
    bool(*contains)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*trim)(AnyGC*) = nullptr;
    AnyGC*(*trimLeft)(AnyGC*) = nullptr;
    AnyGC*(*trimRight)(AnyGC*) = nullptr;
    AnyGC*(*replaceFirst)(AnyGC*, AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*replaceRange)(AnyGC*, AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*padLeft)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*padRight)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    int64_t(*lastIndexOf)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    int64_t(*codeUnitAt)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*index)(AnyGC*, AnyGC*) = nullptr;
    void(*setIndex)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    bool(*containsKey)(AnyGC*, AnyGC*) = nullptr;
    // MapEntry 键/值访问（供 Map._vptr_map 等擦除路径派发，避免模板参数不匹配）
    AnyGC*(*get_key)(AnyGC*) = nullptr;
    AnyGC*(*get_value)(AnyGC*) = nullptr;
};

/// 编译期计算 typeId 种子的 64-bit FNV-1a hash。
/// 种子约定：
/// - 运行时内置类型：裸类型名（"int"/"Array"/"Promise"…）；
/// - restorer 生成的业务类型：「库 importUri::原始类名」（改名消歧前的名字），
///   同名类在不同文件中身份不同，同一 Dart 类型在独立编译的 wasm 模块中
///   （MAIN/SIDE_MODULE）身份相同；
/// - 合成类型（Closure）：裸名 "Closure"。
/// 同一套算法在编译期两侧（各模块）独立计算，结果一致，无需运行时注册。
constexpr uint64_t dart2cpp_type_id(const char* s) {
    uint64_t h = 14695981039346656037ULL;
    while (*s) {
        h ^= static_cast<uint64_t>(static_cast<uint8_t>(*s++));
        h *= 1099511628211ULL;
    }
    return h;
}

/// ClassInfo::typeName → C 字符串（空则 "<unknown>"）
inline const char* _ciTypeName(const ClassInfo* ci) {
    return (ci && ci->typeName && ci->typeName[0] != '\0') ? ci->typeName : "<unknown>";
}

/// 比较 ClassInfo::typeName 与字面量（const char*，不可用 ==）
inline bool _ciTypeNameIs(const ClassInfo* ci, const char* expected) {
    if (!ci || !ci->typeName || !expected) return false;
    return std::strcmp(ci->typeName, expected) == 0;
}

/// ClassInfo::typeName → string（供打印 / map key）
inline string _ciTypeNameStr(const ClassInfo* ci) {
    return string(_ciTypeName(ci));
}

/// inherits 条目是否匹配目标身份。
/// 优先按 typeId 比较（支持 wasm 动态链接下跨模块同一类型身份识别）；
/// 若任一方未分配 typeId，退化到指针地址比较（兼容过渡期或纯头内运行时）。
inline bool _inheritMatches(const ClassInfo* e, const ClassInfo* target) {
    if (!e || !target) return false;
    if (e->typeId != 0 && target->typeId != 0 && e->typeId == target->typeId) return true;
    return e == target || e->_parent == target;
}

/// 判断 obj 是否属于 target 类型（含自身 / 基类 / 接口适配，父链复用）。
/// 跨模块场景下同一类型的 ClassInfo 指针不同，因此走 typeId 比较。
inline bool _isInstanceOf(AnyGC* obj, const ClassInfo* target) {
    if (!obj || !obj->_classInfo || !target) return false;
    if (obj->_classInfo->typeId != 0 && target->typeId != 0 &&
        obj->_classInfo->typeId == target->typeId) return true;
    if (obj->_classInfo == target) return true;
    for (const InheritNode* n = obj->_classInfo->inherits; n; n = n->next) {
        if (_inheritMatches(n->info, target)) return true;
    }
    return false;
}

/// 按接口身份取 inherits 中的接口 ClassInfo（已填实现函数指针；先匹配先得）。
inline const ClassInfo* _ifaceAdapter(const AnyGC* obj, const ClassInfo* ifaceId) {
    if (!obj || !obj->_classInfo || !ifaceId) return nullptr;
    if (obj->_classInfo->typeId != 0 && ifaceId->typeId != 0 &&
        obj->_classInfo->typeId == ifaceId->typeId) return obj->_classInfo;
    if (obj->_classInfo == ifaceId) return obj->_classInfo;
    for (const InheritNode* n = obj->_classInfo->inherits; n; n = n->next) {
        if (_inheritMatches(n->info, ifaceId)) return n->info;
    }
    return nullptr;
}

/// _gcFree — 释放单个对象（取代 delete）。经 ClassInfo::destroy 派发到具体析构函数。
inline void _gcFree(AnyGC* obj) {
    if (!obj) return;
    if (obj->_classInfo && obj->_classInfo->destroy) {
        obj->_classInfo->destroy(obj);
        return;
    }
#ifndef NDEBUG
    fprintf(stderr, "[GC] missing ClassInfo::destroy for %s\n",
            obj->_classInfo ? _ciTypeName(obj->_classInfo) : "<no classinfo>");
#endif
    // 无 destroy：仅释放大对象壳；半空间依赖翻转
    GC::freeObject(obj);
}

/// _gcMarkRaw — cycle-safe 标记（不改写指针槽）
/// 仅置色并入队；字段遍历由 _gcMark 的工作队列循环完成（迭代，无 C 栈递归）
inline void _gcMarkRaw(AnyGC* obj, int flag) {
    if (!obj) return;
    if (obj->gcFlag == flag) return;
    obj->gcFlag = flag;
    GC::markQueue().push_back(obj);
}

/// _gcMark — 标记入口（root / 栈扫描）；fixup 阶段请用 _gcEdge。
/// 使用显式队列展开可达图，避免长链/深树递归 mark 导致栈溢出。
inline void _gcMark(AnyGC* obj, int flag) {
    _gcMarkRaw(obj, flag);
    auto& q = GC::markQueue();
    while (!q.empty()) {
        AnyGC* cur = q.back();
        q.pop_back();
        if (cur->_classInfo && cur->_classInfo->gcMark) {
            cur->_classInfo->gcMark(cur, flag);
        }
    }
}

/// _gcEdge — 字段边：mark / Cheney copy / fixup / delta
template<typename T>
inline void _gcEdge(T*& slot, int flag) {
    if (!slot) return;
    AnyGC* p = slot;
    if (GC::visitMode() == GC::kVisitFixup) {
        slot = static_cast<T*>(GC::mapForward(p));
        return;
    }
    if (GC::visitMode() == GC::kVisitDelta) {
        slot = static_cast<T*>(GC::applyDelta(p));
        return;
    }
    if (GC::visitMode() == GC::kVisitCopy) {
        // 仅拷贝 nursery（from-space）指针；老对象指针原样保留
        if (GC::inCopyFromSpace(p)) {
            slot = static_cast<T*>(GC::copyNursery(p));
        }
        return;
    }
    _gcMarkRaw(p, flag);
}

// ── GC::removeRoot / reportAlive / evacuate / precise roots ──
// removeRoot / isHeapPointer / countNurseryObjects / destroyDeadNursery
// 实现见 dart2cpp_gc.cpp；evacuate 为 Minor 热路径，保持头内 inline。




inline AnyGC* GC::evacuate(AnyGC* obj) {
    if (!obj) return nullptr;

    GcHeader* h = headerOf(obj);
    // 快路径：已转发则读 header.forward
    if (h->flags & GC_HDR_FORWARDED) {
        return h->forward ? h->forward : obj;
    }
    if (h->flags & GC_HDR_LARGE) {
        return obj;  // 老/大对象不进 nursery Cheney
    }

    // 第二次存活：晋升到不可移动老区，避免之后每次 Minor 都 memcpy。
    // 字段里的 nursery 指针由 cheneyDrain 扫 _markQueue 继续拷贝（不递归）。
    if (h->flags & GC_HDR_AGED) {
        size_t objSize = h->size;
        void* mem = allocRaw(objSize, true);
        std::memcpy(mem, obj, objSize);
        auto* dst = static_cast<AnyGC*>(mem);
        dst->gcFlag = obj->gcFlag;
        h->flags |= GC_HDR_FORWARDED;
        h->forward = dst;
        if (_registered.insert(dst).second) {
            _objects.push_back(dst);
        }
        if (_gcVisitMode == kVisitCopy) {
            _markQueue.push_back(dst);
        }
        return dst;
    }

    // 注：allocateGlobal 会 promote 出 nursery，故 from-space 对象不会是 root，
    // 这里不再线性扫 _roots（否则每对象 O(|roots|) 打爆 Minor）。

    size_t objSize = h->size;
    size_t total = alignUp(sizeof(GcHeader) + objSize);
    uint8_t* toSpace = _space[1 - _fromSpace];
    uint8_t* toEnd = toSpace + _spaceCapacity;
    if (_toBump + total > toEnd) {
        // to-space 不够：本对象本轮钉住，记录扩容需求
        size_t usedTo = static_cast<size_t>(_toBump - toSpace);
        size_t need = std::max(_spaceCapacity * 2, usedTo + total + nurseryUsed() + 4096);
        h->flags |= GC_HDR_FORWARDED;
        h->forward = obj;
        if (need > _configuredSemiSize) _configuredSemiSize = need;
        return obj;
    }
    auto* nh = reinterpret_cast<GcHeader*>(_toBump);
    _toBump += total;
    nh->size = h->size;
    nh->flags = GC_HDR_MAGIC | GC_HDR_AGED;  // 下一次收集再晋升
    nh->forward = nullptr;
    AnyGC* dst = reinterpret_cast<AnyGC*>(nh + 1);
    std::memcpy(dst, obj, objSize);
    h->flags |= GC_HDR_FORWARDED;
    h->forward = dst;
    dst->gcFlag = obj->gcFlag;
    if (_gcVisitMode == kVisitCopy) ++_minorNurseryCopies;
    return dst;
}


inline void GC::visitFields(AnyGC* obj, int flag) {
    if (obj && obj->_classInfo && obj->_classInfo->gcMark) {
        obj->_classInfo->gcMark(obj, flag);
    }
}

inline void GC::cheneyDrain(int flag) {
    size_t tenured = 0;
    while (_scan < _toBump || tenured < _markQueue.size()) {
        if (_scan < _toBump) {
            auto* h = reinterpret_cast<GcHeader*>(_scan);
            AnyGC* obj = reinterpret_cast<AnyGC*>(h + 1);
            size_t total = alignUp(sizeof(GcHeader) + h->size);
            _scan += total;
            visitFields(obj, flag);
        } else {
            visitFields(_markQueue[tenured++], flag);
        }
    }
    _markQueue.clear();
}


// collectMinorInternal / collectMinor / collect
// 定义在 dart2cpp_async.cpp（依赖 GlobalScheduler 完整类型）。

#endif  // DART2CPP_GC_H
