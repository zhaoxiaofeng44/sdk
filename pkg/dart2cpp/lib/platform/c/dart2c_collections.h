/* dart2c_collections.h — List / Set / Map / 闭包函数头。
 * 只由 dart2c.h 包含，顺序不能调。 */
typedef struct DArray DArray;
typedef struct List List;
typedef struct Set Set;
typedef struct Map Map;
typedef struct MapEntry MapEntry;

struct DArray {
    AnyGC base;
    DVal* items;
    int length;
    int capacity;
};

struct List {
    AnyGC base;
    DArray* data;
};

struct Set {
    AnyGC base;
    DArray* data;
};

struct MapEntry {
    AnyGC base;
    DVal key;
    DVal value;
};

struct Map {
    AnyGC base;
    DArray* keys;
    DArray* values;
    int* slots;
    int slotCap;
    int slotLive;
};

typedef struct ListClassInfo {
    D2C_CI_CORE;
    AnyGC* (*get_first)(AnyGC*);
    AnyGC* (*get_last)(AnyGC*);
    void (*add)(AnyGC*, AnyGC*);
    AnyGC* (*removeAt)(AnyGC*, AnyGC*);
    bool (*remove)(AnyGC*, AnyGC*);
    int64_t (*indexOf)(AnyGC*, AnyGC*, AnyGC*);
    void (*forEach)(AnyGC*, AnyGC*);
    AnyGC* (*where)(AnyGC*, AnyGC*);
    AnyGC* (*map)(AnyGC*, AnyGC*);
    AnyGC* (*reduce)(AnyGC*, AnyGC*);
    AnyGC* (*toList)(AnyGC*);
    AnyGC* (*toSet)(AnyGC*);
    AnyGC* (*plus)(AnyGC*, AnyGC*);
    void (*clear)(AnyGC*);
    AnyGC* (*elementAt)(AnyGC*, AnyGC*);
    AnyGC* (*join)(AnyGC*, AnyGC*);
    AnyGC* (*sublist)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*getRange)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*take)(AnyGC*, AnyGC*);
    AnyGC* (*skip)(AnyGC*, AnyGC*);
    bool (*any_)(AnyGC*, AnyGC*);
    bool (*every_)(AnyGC*, AnyGC*);
    void (*insert)(AnyGC*, AnyGC*, AnyGC*);
    void (*addAll)(AnyGC*, AnyGC*);
    void (*sort)(AnyGC*, AnyGC*);
    AnyGC* (*fold)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*expand)(AnyGC*, AnyGC*);
    AnyGC* (*cast_)(AnyGC*);
    AnyGC* (*whereType)(AnyGC*);
    AnyGC* (*followedBy)(AnyGC*, AnyGC*);
    AnyGC* (*asMap)(AnyGC*);
    AnyGC* (*get_reversed)(AnyGC*);
    AnyGC* (*get_single)(AnyGC*);
    AnyGC* (*removeLast)(AnyGC*);
    void (*removeWhere)(AnyGC*, AnyGC*);
    void (*retainWhere)(AnyGC*, AnyGC*);
    void (*removeRange)(AnyGC*, AnyGC*, AnyGC*);
    void (*fillRange)(AnyGC*, AnyGC*, AnyGC*, AnyGC*);
    int64_t (*indexWhere)(AnyGC*, AnyGC*, AnyGC*);
    int64_t (*lastIndexWhere)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*firstWhere)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*lastWhere)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*singleWhere)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*takeWhile)(AnyGC*, AnyGC*);
    AnyGC* (*skipWhile)(AnyGC*, AnyGC*);
} ListClassInfo;

typedef struct SetClassInfo {
    D2C_CI_CORE;
    AnyGC* (*get_first)(AnyGC*);
    AnyGC* (*get_last)(AnyGC*);
    AnyGC* (*get_single)(AnyGC*);
    bool (*add)(AnyGC*, AnyGC*);
    void (*addAll)(AnyGC*, AnyGC*);
    bool (*remove)(AnyGC*, AnyGC*);
    bool (*containsAll)(AnyGC*, AnyGC*);
    void (*clear)(AnyGC*);
    void (*forEach)(AnyGC*, AnyGC*);
    AnyGC* (*where)(AnyGC*, AnyGC*);
    AnyGC* (*unionSet)(AnyGC*, AnyGC*);
    AnyGC* (*intersection)(AnyGC*, AnyGC*);
    AnyGC* (*difference)(AnyGC*, AnyGC*);
    AnyGC* (*toList)(AnyGC*);
    AnyGC* (*lookup)(AnyGC*, AnyGC*);
    void (*removeWhere)(AnyGC*, AnyGC*);
    void (*retainWhere)(AnyGC*, AnyGC*);
    bool (*any_)(AnyGC*, AnyGC*);
    bool (*every_)(AnyGC*, AnyGC*);
} SetClassInfo;

typedef struct MapClassInfo {
    D2C_CI_CORE;
    bool (*containsKey)(AnyGC*, AnyGC*);
    bool (*containsValue)(AnyGC*, AnyGC*);
    AnyGC* (*remove)(AnyGC*, AnyGC*);
    void (*forEach)(AnyGC*, AnyGC*);
    AnyGC* (*get_keys)(AnyGC*);
    AnyGC* (*get_values)(AnyGC*);
    void (*clear)(AnyGC*);
    void (*addAll)(AnyGC*, AnyGC*);
    AnyGC* (*putIfAbsent)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*get_entries)(AnyGC*);
    AnyGC* (*map)(AnyGC*, AnyGC*);
} MapClassInfo;

/* 存储用的通用函数指针类型；调用前强转成实际签名。 */
typedef void (*D2CFnPtr)(void);
typedef struct DFn {
    AnyGC base;
    D2CFnPtr fnPtr;
} DFn;
typedef DFn TypeFunctionN;
typedef DFn TypeFunction0;
typedef DFn TypeFunction1;
typedef DFn TypeFunction2;
typedef DFn TypeFunction3;

String d2c_runtime_type(AnyGC* p);
String d2c_obj_to_string(void* p);

/* ── List ── */
List* list_new(void);
List* list_of(int n, const DVal* items);
List* list_filled(int64_t n, int64_t value);
List* list_generate(int64_t count, AnyGC* gen);
AnyGC* d2c_list_copy(AnyGC* iterable);
static inline int list_length(const List* xs) {
    return xs == NULL || xs->data == NULL ? 0 : xs->data->length;
}
void list_add_value(List* xs, DVal v);
void list_clear(List* xs);
bool list_contains(const List* xs, DVal v);
bool list_remove(List* xs, DVal v);
DVal list_at_value(const List* xs, int i);
int64_t list_at_int(const List* xs, int i);
double list_at_double(const List* xs, int i);
bool list_at_bool(const List* xs, int i);
String list_at_string(const List* xs, int i);
AnyGC* list_at_object(const List* xs, int i);
void list_set(List* xs, int64_t index, DVal value);
void list_set_int(List* xs, int64_t index, int64_t value);
void list_set_double(List* xs, int64_t index, double value);
void list_set_bool(List* xs, int64_t index, bool value);
void list_set_string(List* xs, int64_t index, String value);
void list_set_object(List* xs, int64_t index, AnyGC* value);

/* ── Set ── */
Set* set_new(void);
Set* set_of(int n, const DVal* items);
int set_length(const Set* s);
bool set_contains(const Set* s, DVal v);
bool set_add(Set* s, DVal v);
bool set_remove(Set* s, DVal v);
void set_clear(Set* s);

/* ── Map ── */
Map* map_new(void);
MapEntry* map_entry_new(DVal key, DVal value);
Map* map_of(int n, AnyGC** entries);
Map* map_of_pairs(int n, const DVal* kv);
Map* map_from_entries(AnyGC* entries);
int map_length(const Map* m);
void map_clear(Map* m);
DVal map_get(Map* map, DVal key);
int64_t map_get_int(Map* map, DVal key);
double map_get_double(Map* map, DVal key);
bool map_get_bool(Map* map, DVal key);
String map_get_string(Map* map, DVal key);
AnyGC* map_get_object(Map* map, DVal key);
bool map_missing_value(Map* map, DVal key);
void map_set_value(Map* map, DVal key, DVal value);

bool iterator_move_next(AnyGC* it);
AnyGC* iterator_current(AnyGC* it);
