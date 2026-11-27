/* dart2c_native.c — 宿主原生符号表。
 * 由 dart2c.c 包含，不是独立翻译单元。 */
/* ── 宿主原生符号注册表 ──
   句柄 = 已打开库名下标 + 1；函数 id = (表下标 << 16 | 表内下标) + 1。 */

#ifndef D2C_HOST_TABLES
#define D2C_HOST_TABLES 8
#endif
#ifndef D2C_HOST_LIBS
#define D2C_HOST_LIBS 16
#endif

static const dart2cpp_host_symbol* g_host_tab[D2C_HOST_TABLES];
static int g_host_len[D2C_HOST_TABLES];
static int g_host_tabs;
static const char* g_host_lib[D2C_HOST_LIBS];
static int g_host_lib_n;
static bool g_host_ready;

__attribute__((weak)) void dart2cpp_host_init(void) {}

void dart2cpp_register_host_symbols(const dart2cpp_host_symbol* table, int count) {
    if (table == NULL || count <= 0) return;
    if (g_host_tabs >= D2C_HOST_TABLES || count > 0xFFFF)
        d2c_fatal("dart2c: host symbol table limit exceeded", NULL);
    g_host_tab[g_host_tabs] = table;
    g_host_len[g_host_tabs] = count;
    g_host_tabs++;
}

int64_t dart2cpp_host_load_library(String name) {
    if (!g_host_ready) {
        g_host_ready = true;
        dart2cpp_host_init();
    }
    const char* p = string_chars(name);
    if (p == NULL) return 0;
    for (int t = 0; t < g_host_tabs; t++) {
        for (int i = 0; i < g_host_len[t]; i++) {
            const char* lib = g_host_tab[t][i].library;
            if (lib == NULL || strstr(p, lib) == NULL) continue;
            for (int h = 0; h < g_host_lib_n; h++)
                if (strcmp(g_host_lib[h], lib) == 0) return h + 1;
            if (g_host_lib_n >= D2C_HOST_LIBS) d2c_fatal("dart2c: too many native libraries", NULL);
            g_host_lib[g_host_lib_n++] = lib;
            return g_host_lib_n;
        }
    }
    return 0;
}

int64_t dart2cpp_host_loaded_count(void) { return g_host_lib_n; }

int64_t dart2cpp_host_lookup(int64_t handle, String symbol) {
    const char* p = string_chars(symbol);
    if (p == NULL || handle <= 0 || handle > g_host_lib_n) return 0;
    const char* lib = g_host_lib[handle - 1];
    for (int t = 0; t < g_host_tabs; t++) {
        for (int i = 0; i < g_host_len[t]; i++) {
            const dart2cpp_host_symbol* e = &g_host_tab[t][i];
            if (e->library != NULL && e->name != NULL && strcmp(e->library, lib) == 0 && strcmp(e->name, p) == 0)
                return ((int64_t)t << 16 | i) + 1;
        }
    }
    return 0;
}

void dart2cpp_host_call(int64_t fn, const dart2cpp_slot* args, int64_t argc, dart2cpp_slot* out) {
    if (out == NULL) return;
    memset(out, 0, sizeof *out);
    if (fn <= 0) return;
    int t = (int)((fn - 1) >> 16);
    int i = (int)((fn - 1) & 0xFFFF);
    if (t >= g_host_tabs || i >= g_host_len[t] || g_host_tab[t][i].fn == NULL) return;
    g_host_tab[t][i].fn(args, argc, out);
}
