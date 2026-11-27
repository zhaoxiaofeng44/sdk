/* dart2c_string.h — 字符串操作、StringBuffer、RegExp、数字格式化/解析、print。
 * 只由 dart2c.h 包含，顺序不能调。 */
typedef struct StringBuffer {
    AnyGC base;
    char* data;
    int length;
} StringBuffer;
extern const ClassInfo StringBuffer_classInfo;
StringBuffer* string_buffer_init(StringBuffer* self);
void string_buffer_write(StringBuffer* b, String s);
void string_buffer_writeln(StringBuffer* sb, String value);

typedef struct RegExp {
    AnyGC base;
    String pattern;
    bool multiLine;
    bool caseSensitive;
    bool unicode;
    bool dotAll;
} RegExp;
RegExp* dregexp_new(String pattern, bool multiLine, bool caseSensitive, bool unicode, bool dotAll);

String double_to_string_as_fixed(double value, int64_t fracDigits);
String double_to_string_as_precision(double value, int64_t precision);
String double_to_string_as_exponential(double value, int64_t fracDigits);
String int_to_radix_string(int64_t value, int64_t radix);
String string_from_char_code(int64_t code);
int64_t int_parse(String s);
double double_parse(String s);

bool string_equals_impl(String a, String b);
bool string_is_empty(String s);
int64_t string_length(String s);
int64_t string_index_of(String s, String sub);
String string_substring(String s, int64_t start);
String string_substring_len(String s, int64_t start, int64_t len);
int string_code_unit(String s, int64_t i);
String string_from_char(int c);
String string_from_bytes(const char* p, size_t n);
String string_from_char_codes(AnyGC* list);
String string_trim(String s);

String int_to_string(int64_t v);
String int_to_string32(int v);
String double_to_string(double v);
String bool_to_string(bool v);
String string_from_c_str(const char* s);
String object_to_string_ptr(void* p);
String object_to_string_value(DVal v);

String string_to_upper_case_impl(String s);
String string_to_lower_case_impl(String s);
String string_replace_first_impl(String s, String from, String to, int64_t start);
String string_replace_range_impl(String s, int64_t start, int64_t end, String repl);
String string_pad_impl(String s, int64_t width, String pad, int left);
String string_trim_left_impl(String s);
String string_trim_right_impl(String s);
int64_t string_last_index_of_impl(String s, String pat, int64_t from);
int64_t string_code_unit_at_impl(String s, int64_t index);
String string_replace_all_pattern(String s, String from, String to);
String string_replace_all_regexp(String s, RegExp* re, String to);
List* string_split_pattern(String s, String sep);
List* string_split_regexp(String s, RegExp* re);

void print_string(String s);
