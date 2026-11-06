// dart2cpp_gc.cpp — GC 冷路径实现。
// 分配/Cheney 拷贝/标记等热路径保持头内 inline（见 dart2cpp_gc.h）；
// 本文件只承载低频大函数：空间管理、扩容搬迁、根处理与统计。

#include "dart2cpp_lowered.h"

// 进程内唯一的 GC 堆。多个业务库链接 libdart2cpp_runtime 时共享这些对象。
int GC::_currentFlag = 0;
std::vector<AnyGC*> GC::_objects;
std::vector<AnyGC*> GC::_roots;
std::unordered_set<AnyGC*> GC::_registered;
int GC::_allocSinceCollect = 0;
int GC::_autoCollectThreshold = 0;
bool GC::_collecting = false;
GC::RootPin* GC::_preciseHead = nullptr;
std::vector<AnyGC*> GC::_markQueue;
int GC::_minorsSinceFull = 0;
int GC::_nurseryCount = 0;
uint8_t* GC::_space[2] = {nullptr, nullptr};
size_t GC::_spaceCapacity = 0;
int GC::_fromSpace = 0;
uint8_t* GC::_bump = nullptr;
uint8_t* GC::_scan = nullptr;
uint8_t* GC::_toBump = nullptr;
int GC::_gcVisitMode = GC::kVisitMark;
bool GC::_deltaActive = false;
uint8_t* GC::_deltaOldBase = nullptr;
size_t GC::_deltaOldCap = 0;
ptrdiff_t GC::_delta = 0;
size_t GC::_configuredSemiSize = 0;
uint8_t* GC::_copyFromBegin = nullptr;
uint8_t* GC::_copyFromEnd = nullptr;
int GC::_minorNurseryCopies = 0;

// ── 空间管理 ──

void GC::ensureSpaces(size_t minCapacity) {
    size_t base = configuredSemiSize();
    size_t need = minCapacity < base ? base : minCapacity;
    need = alignUp(need);
    if (_space[0] && _spaceCapacity >= need) return;
    // 仅允许在空堆时直接重建（无存活指针）
    if (_space[0] && !_objects.empty()) {
        return;
    }
    for (int i = 0; i < 2; i++) {
        if (_space[i]) ::operator delete(_space[i]);
        _space[i] = static_cast<uint8_t*>(::operator new(need));
    }
    _spaceCapacity = need;
    _fromSpace = 0;
    _bump = _space[0];
}

AnyGC* GC::promoteToImmovable(AnyGC* obj) {
    if (!obj) return nullptr;
    GcHeader* h = headerOf(obj);
    if (h->flags & GC_HDR_LARGE) return obj;
    size_t objSize = h->size;
    void* mem = allocRaw(objSize, true);
    std::memcpy(mem, obj, objSize);
    // 原半空间槽弃用（不跑析构：所有权已memcpy到不可移动副本）
    h->flags |= GC_HDR_FORWARDED;
    h->forward = static_cast<AnyGC*>(mem);
    // 可能未经 allocateLocal 计数（如 new 后直接 allocateGlobal）：按活对象重计
    _nurseryCount = countNurseryObjects();
    return static_cast<AnyGC*>(mem);
}

void GC::reset() {
    for (AnyGC* obj : _objects) {
        GcHeader* h = headerOf(obj);
        if (h->flags & GC_HDR_LARGE) ::operator delete(h);
    }
    _objects.clear();
    _roots.clear();
    _registered.clear();
    _markQueue.clear();
    _currentFlag = 0;
    _allocSinceCollect = 0;
    _minorsSinceFull = 0;
    _nurseryCount = 0;
    _copyFromBegin = nullptr;
    _copyFromEnd = nullptr;
    for (int i = 0; i < 2; i++) {
        if (_space[i]) { ::operator delete(_space[i]); _space[i] = nullptr; }
    }
    _spaceCapacity = 0;
    _bump = nullptr;
    _fromSpace = 0;
    // 保留 _configuredSemiSize，便于测试设定小半空间后 reset 重建
}

// ── 根与堆内查询 ──

void GC::removeRoot(AnyGC* obj) {
    _roots.erase(std::remove(_roots.begin(), _roots.end(), obj), _roots.end());
}

bool GC::isHeapPointer(AnyGC* obj) {
    if (!obj) return false;
    if (_registered.find(obj) != _registered.end()) return true;
    // nursery：落在当前 from-space 已分配区，且 header 带 magic
    if (!_space[0] || !_bump) return false;
    auto* body = reinterpret_cast<uint8_t*>(obj);
    uint8_t* space = _space[_fromSpace];
    uint8_t* end = _bump;
    // collect 拷贝期：也接受 copy-from 区间
    if (_copyFromBegin && _copyFromEnd) {
        space = _copyFromBegin;
        end = _copyFromEnd;
    }
    if (body < space + sizeof(GcHeader) || body >= end) return false;
    auto* raw = body - sizeof(GcHeader);
    if (reinterpret_cast<uintptr_t>(raw) & (kAlign - 1)) return false;
    if (raw < space) return false;
    GcHeader* h = reinterpret_cast<GcHeader*>(raw);
    if ((h->flags & GC_HDR_MAGIC_MASK) != GC_HDR_MAGIC) return false;
    if (h->flags & GC_HDR_LARGE) return false;
    if (h->size == 0 || h->size >= kLargeThreshold) return false;
    return true;
}

int GC::countNurseryObjects() {
    if (!_space[0] || !_bump) return 0;
    int n = 0;
    uint8_t* p = _space[_fromSpace];
    uint8_t* end = _bump;
    while (p + sizeof(GcHeader) <= end) {
        auto* h = reinterpret_cast<GcHeader*>(p);
        size_t total = alignUp(sizeof(GcHeader) + h->size);
        if (total == 0 || p + total > end) break;
        // 已提升/已拷贝留下的转发尸块不计入
        if (!(h->flags & GC_HDR_FORWARDED)) n++;
        p += total;
    }
    return n;
}

void GC::destroyDeadNursery(uint8_t* fromBegin, uint8_t* fromEnd) {
    for (uint8_t* p = fromBegin; p + sizeof(GcHeader) <= fromEnd; ) {
        auto* h = reinterpret_cast<GcHeader*>(p);
        size_t total = alignUp(sizeof(GcHeader) + h->size);
        if (total == 0 || p + total > fromEnd) break;
        if (!(h->flags & GC_HDR_FORWARDED)) {
            _gcFree(reinterpret_cast<AnyGC*>(h + 1));
        }
        p += total;
    }
}

// ── 双半空间扩容（字节整体搬迁 + 指针平移） ──

void GC::growSemispaces(size_t newCapacity) {
    newCapacity = alignUp(newCapacity);
    if (_spaceCapacity >= newCapacity && _space[0]) return;
    if (!_space[0]) {
        ensureSpaces(newCapacity);
        return;
    }
    size_t used = nurseryUsed();
    if (used > newCapacity) newCapacity = alignUp(used * 2);

    uint8_t* oldFrom = _space[_fromSpace];
    size_t oldCap = _spaceCapacity;
    uint8_t* nf = static_cast<uint8_t*>(::operator new(newCapacity));
    uint8_t* nt = static_cast<uint8_t*>(::operator new(newCapacity));
    if (used > 0) std::memcpy(nf, oldFrom, used);
    ptrdiff_t delta = nf - oldFrom;

    auto relocatePtr = [&](AnyGC*& p) {
        if (!p) return;
        auto* raw = reinterpret_cast<uint8_t*>(p);
        if (raw >= oldFrom && raw < oldFrom + oldCap) {
            p = reinterpret_cast<AnyGC*>(raw + delta);
        }
    };
    for (size_t i = 0; i < _objects.size(); i++) relocatePtr(_objects[i]);
    for (size_t i = 0; i < _roots.size(); i++) relocatePtr(_roots[i]);
    _registered.clear();
    for (AnyGC* o : _objects) _registered.insert(o);

    _deltaActive = true;
    _deltaOldBase = oldFrom;
    _deltaOldCap = oldCap;
    _delta = delta;
    _gcVisitMode = kVisitDelta;
    {
        std::unordered_set<AnyGC*> visited;
        for (size_t i = 0; i < _objects.size(); i++) {
            AnyGC* live = _objects[i];
            if (!live || !visited.insert(live).second) continue;
            if (live->_classInfo && live->_classInfo->gcMark) {
                live->_classInfo->gcMark(live, _currentFlag);
            }
        }
        // nursery 不在 _objects：必须线性扫新 from-space，修正对象内指针
        uint8_t* p = nf;
        uint8_t* end = nf + used;
        while (p + sizeof(GcHeader) <= end) {
            auto* h = reinterpret_cast<GcHeader*>(p);
            size_t total = alignUp(sizeof(GcHeader) + h->size);
            if (total == 0 || p + total > end) break;
            AnyGC* live = reinterpret_cast<AnyGC*>(h + 1);
            if (visited.insert(live).second && live->_classInfo && live->_classInfo->gcMark) {
                live->_classInfo->gcMark(live, _currentFlag);
            }
            p += total;
        }
    }
    _gcVisitMode = kVisitMark;
    _deltaActive = false;
    fixupPreciseRootsDelta(oldFrom, oldCap, delta);

    ::operator delete(_space[0]);
    ::operator delete(_space[1]);
    _space[0] = nf;
    _space[1] = nt;
    _fromSpace = 0;
    _spaceCapacity = newCapacity;
    _bump = nf + used;
    _toBump = nullptr;
    _configuredSemiSize = newCapacity;
}

// ── 精确根处理（collect / Minor 各阶段调用） ──

void GC::markPreciseRoots(int flag) {
    for (RootPin* pin = _preciseHead; pin; pin = pin->prev) {
        if (!pin->slot) continue;
        AnyGC* obj = *pin->slot;
        if (obj) _gcMark(obj, flag);
    }
}

void GC::copyScanPreciseRoots() {
    for (RootPin* pin = _preciseHead; pin; pin = pin->prev) {
        if (!pin->slot) continue;
        AnyGC* candidate = *pin->slot;
        // 精确根只持有真实 GC 指针；落在 from-space 就拷贝。
        if (!inCopyFromSpace(candidate)) continue;
        *pin->slot = evacuate(candidate);
    }
}

void GC::fixupPreciseRoots() {
    for (RootPin* pin = _preciseHead; pin; pin = pin->prev) {
        if (!pin->slot || !*pin->slot) continue;
        AnyGC* candidate = *pin->slot;
        AnyGC* live = mapForward(candidate);
        if (live != candidate) *pin->slot = live;
    }
}

void GC::fixupPreciseRootsDelta(uint8_t* oldBase, size_t oldCap, ptrdiff_t delta) {
    if (!oldBase || delta == 0) return;
    uint8_t* oldEnd = oldBase + oldCap;
    for (RootPin* pin = _preciseHead; pin; pin = pin->prev) {
        if (!pin->slot || !*pin->slot) continue;
        auto* raw = reinterpret_cast<uint8_t*>(*pin->slot);
        if (raw >= oldBase && raw < oldEnd) {
            *pin->slot = reinterpret_cast<AnyGC*>(raw + delta);
        }
    }
}

void GC::rebuildAfterMinor(uint8_t* fromBegin, uint8_t* fromEnd) {
    bool dropFrom = false;
    for (size_t i = 0; i < _objects.size(); i++) {
        AnyGC* obj = _objects[i];
        if (!obj) continue;
        auto* p = reinterpret_cast<uint8_t*>(obj);
        if (p >= fromBegin && p < fromEnd) { dropFrom = true; break; }
    }

    // 老对象都不在刚废弃的 from-space 时，跳过整表重建和哈希重插。
    if (dropFrom) {
        std::vector<AnyGC*> next;
        next.reserve(_objects.size());
        std::unordered_set<AnyGC*> seen;
        for (size_t i = 0; i < _objects.size(); i++) {
            AnyGC* obj = _objects[i];
            if (!obj) continue;
            auto* p = reinterpret_cast<uint8_t*>(obj);
            if (p >= fromBegin && p < fromEnd) continue;
            if (seen.insert(obj).second) next.push_back(obj);
        }
        _objects.swap(next);
        _registered.clear();
        for (AnyGC* o : _objects) _registered.insert(o);
    }

    _nurseryCount = _minorNurseryCopies;

    for (size_t i = 0; i < _roots.size(); i++) {
        _roots[i] = mapForward(_roots[i]);
    }
}

// ── 存活统计 ──

int GC::reportAlive(const char* label) {
    std::unordered_map<string, int> counts;
    for (auto* obj : _objects) {
        string name = _ciTypeNameStr(obj->_classInfo);
        counts[name]++;
    }
    std::vector<std::pair<int, string>> sorted;
    for (auto& kv : counts) sorted.emplace_back(kv.second, kv.first);
    std::sort(sorted.begin(), sorted.end(),
              [](const auto& a, const auto& b) { return a.first > b.first; });
    fprintf(stderr, "[GC:%s] alive=%zu roots=%zu", label, _objects.size(), _roots.size());
    for (auto& e : sorted) {
        fprintf(stderr, " %s=%d", e.second.c_str(), e.first);
    }
    fprintf(stderr, "\n");
    return static_cast<int>(_objects.size());
}
