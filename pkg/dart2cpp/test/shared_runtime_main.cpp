// 宿主同时加载两个业务库。它自己不包含运行时头，避免再复制一份状态。
#include <cstdio>

extern "C" void* biz_a_pool();
extern "C" int biz_a_make();
extern "C" void* biz_b_pool();
extern "C" int biz_b_count();

int main() {
    void* poolA = biz_a_pool();
    void* poolB = biz_b_pool();
    if (poolA == nullptr || poolA != poolB) {
        std::fprintf(stderr, "string pool diverged: %p vs %p\n", poolA, poolB);
        return 1;
    }
    int made = biz_a_make();
    int seen = biz_b_count();
    if (made <= 0 || seen != made) {
        std::fprintf(stderr, "GC heap diverged: made=%d seen=%d\n", made, seen);
        return 2;
    }
    std::printf("shared runtime ok %d\n", seen);
    return 0;
}
