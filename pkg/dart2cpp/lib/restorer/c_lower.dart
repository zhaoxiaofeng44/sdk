part of 'dart_restorer.dart';

/// 把现有发射器产出的 C++ 方言收成可编译的 C11（允许 gcc/clang 扩展）。
///
/// 发射器仍按原来的类、闭包、集合形状写代码；这一步只改写它实际
/// 会打出来的那一套写法：模板、转型、try/catch、继承结构体、`new`。
String _rewriteDynStringOps(String s) {
  const methods = {
    'toUpperCase': 'string_toUpper',
    'toLowerCase': 'string_toLower',
    'replaceFirst': 'string_replaceFirst',
    'replaceRange': 'string_replaceRange',
    'padLeft': 'string_padLeft',
    'padRight': 'string_padRight',
    'codeUnitAt': 'string_codeUnitAt',
    'lastIndexOf': 'string_lastIndexOf',
    'index': 'd2c_dyn_index',
    'setIndex': 'd2c_dyn_set_index',
  };
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    var hit = -1;
    String? method;
    String? replFn;
    for (final e in methods.entries) {
      final k = s.indexOf('->${e.key}(', i);
      if (k >= 0 && (hit < 0 || k < hit)) {
        hit = k;
        method = e.key;
        replFn = e.value;
      }
    }
    if (hit < 0 || method == null || replFn == null) {
      out.write(s.substring(i));
      break;
    }
    if (hit == 0 || s[hit - 1] != ')') {
      out.write(s.substring(i, hit + 1));
      i = hit + 1;
      continue;
    }
    final openRecv = _matchBack(s, hit - 1);
    final argOpen = hit + 2 + method.length;
    if (openRecv < 0 || argOpen >= s.length || s[argOpen] != '(') {
      out.write(s.substring(i, hit + 1));
      i = hit + 1;
      continue;
    }
    final close = _matchParen(s, argOpen);
    if (close < 0) {
      out.write(s.substring(i, hit + 1));
      i = hit + 1;
      continue;
    }
    final rawArgs = _splitArgs(s.substring(argOpen + 1, close));
    final keepBoxed = method == 'index' || method == 'setIndex';
    final args = (keepBoxed ? rawArgs : rawArgs.map(_unwrapBox)).toList();
    var recvStart = openRecv;
    var j = recvStart - 1;
    while (j >= 0 && (s[j] == ' ' || s[j] == '\t')) j--;
    if (j >= 0 && _isIdent(s.codeUnitAt(j))) {
      while (j > 0 && _isIdent(s.codeUnitAt(j - 1))) j--;
      recvStart = j;
    }
    final recv = s.substring(recvStart, hit);
    if ((method == 'index' || method == 'setIndex') && !recv.contains('(const ClassInfo*)')) {
      out.write(s.substring(i, close + 1));
      i = close + 1;
      continue;
    }
    final virtual = recv.contains('D2C_CI') || recv.contains('(const ClassInfo*)');
    var callArgs = args.join(', ');
    if (!virtual) {
      callArgs = callArgs.isEmpty ? recv : '$recv, $callArgs';
    }
    if (method == 'lastIndexOf' && _splitArgs(callArgs).length < 3) {
      callArgs = '$callArgs, -1';
    }
    var start = virtual ? openRecv : recvStart;
    var end = close + 1;
    const wrap = 'dstr_unbox(';
    if (start >= wrap.length &&
        s.substring(start - wrap.length, start) == wrap &&
        end < s.length &&
        s[end] == ')') {
      start -= wrap.length;
      end += 1;
    }
    var repl = '$replFn($callArgs)';
    final inDartStr = start >= 9 && s.substring(start - 9, start) == 'dart_str(';
    if ((method == 'lastIndexOf' || method == 'codeUnitAt') && !inDartStr && !repl.startsWith('dart_str(')) {
      repl = 'dart_str($repl)';
    }
    out.write(s.substring(i, start));
    out.write(repl);
    i = end;
  }
  return out.toString();
}

String _unwrapBox(String arg) {
  final t = arg.trim();
  for (final name in ['_box_any', '_box_str', '_box_i64', '_box_f64', '_box_bool', '_box']) {
    final head = '$name(';
    if (!t.startsWith(head) || !t.endsWith(')')) continue;
    if (_matchParen(t, head.length - 1) == t.length - 1) {
      return t.substring(head.length, t.length - 1).trim();
    }
  }
  return t;
}

int _matchBack(String s, int close) {
  var depth = 0;
  for (var i = close; i >= 0; i--) {
    final c = s[i];
    if (c == ')') {
      depth++;
    } else if (c == '(') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

List<String> _splitArgs(String args) {
  final out = <String>[];
  var start = 0;
  var paren = 0;
  var brace = 0;
  var bracket = 0;
  var inStr = false;
  for (var i = 0; i < args.length; i++) {
    final c = args[i];
    if (inStr) {
      if (c == '\\') {
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      continue;
    }
    if (c == '(') {
      paren++;
    } else if (c == ')') {
      paren--;
    } else if (c == '{') {
      brace++;
    } else if (c == '}') {
      brace--;
    } else if (c == '[') {
      bracket++;
    } else if (c == ']') {
      bracket--;
    } else if (c == ',' && paren == 0 && brace == 0 && bracket == 0) {
      out.add(args.substring(start, i).trim());
      start = i + 1;
    }
  }
  final last = args.substring(start).trim();
  if (last.isNotEmpty) out.add(last);
  return out;
}

bool _looksString(String e) {
  final t = e.trimLeft();
  return t.startsWith('dstr_') || t.startsWith('dart_str(') || t.startsWith('string_');
}

int _topLevelOp(String s, String op, int from) {
  var paren = 0;
  var brace = 0;
  var bracket = 0;
  var inStr = false;
  for (var i = from; i < s.length; i++) {
    final c = s[i];
    if (inStr) {
      if (c == '\\') {
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      continue;
    }
    if (c == '(') {
      paren++;
    } else if (c == ')') {
      if (paren == 0) return -1;
      paren--;
    } else if (c == '{') {
      brace++;
    } else if (c == '}') {
      brace--;
    } else if (c == '[') {
      bracket++;
    } else if (c == ']') {
      bracket--;
    } else if (c == op && paren == 0 && brace == 0 && bracket == 0) {
      return i;
    }
  }
  return -1;
}

String _balanceArg(String arg) {
  final t = arg.trim();
  var body = t;
  var wrapped = false;
  if (t.startsWith('(') && _matchParen(t, 0) == t.length - 1) {
    body = t.substring(1, t.length - 1);
    wrapped = true;
  }
  final q = _topLevelOp(body, '?', 0);
  if (q < 0) return arg;
  final colon = _topLevelOp(body, ':', q + 1);
  if (colon < 0) return arg;
  final a = body.substring(q + 1, colon).trim();
  final b = body.substring(colon + 1).trim();
  if (_looksString(a) == _looksString(b)) return arg;
  if (!_looksString(a) && !_looksString(b)) return arg;
  final cond = body.substring(0, q).trim();
  final neu = '$cond ? dstr_as($a) : dstr_as($b)';
  return wrapped ? '($neu)' : neu;
}

String _balanceStringTernary(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final k1 = s.indexOf('dstr_as(', i);
    final k2 = s.indexOf('dart_str(', i);
    var hit = -1;
    var nameLen = 0;
    if (k1 >= 0) {
      hit = k1;
      nameLen = 'dstr_as('.length;
    }
    if (k2 >= 0 && (hit < 0 || k2 < hit)) {
      hit = k2;
      nameLen = 'dart_str('.length;
    }
    if (hit < 0) {
      out.write(s.substring(i));
      break;
    }
    final open = hit + nameLen - 1;
    final close = _matchParen(s, open);
    if (close < 0) {
      out.write(s.substring(i, hit + 1));
      i = hit + 1;
      continue;
    }
    out.write(s.substring(i, open + 1));
    out.write(_balanceArg(s.substring(open + 1, close)));
    out.write(')');
    i = close + 1;
  }
  return out.toString();
}

bool _atConcat(String s, int k) {
  if (k > 0 && _isIdent(s.codeUnitAt(k - 1))) return false;
  return s.startsWith('dstr_concat2(', k) ||
      s.startsWith('dstr_concat3(', k) ||
      s.startsWith('dstr_concat_n(', k);
}

class _ConcatCall {
  _ConcatCall(this.parts, this.end);
  final List<String> parts;
  final int end;
}

_ConcatCall? _readConcat(String s, int k) {
  if (!_atConcat(s, k)) return null;
  final open = s.indexOf('(', k);
  if (open < 0) return null;
  final close = _matchParen(s, open);
  if (close < 0) return null;
  final args = s.substring(open + 1, close);
  if (s.startsWith('dstr_concat_n(', k)) {
    final brace = args.indexOf('{');
    final endb = args.lastIndexOf('}');
    if (brace < 0 || endb < brace) return null;
    return _ConcatCall(_splitArgs(args.substring(brace + 1, endb)), close + 1);
  }
  return _ConcatCall(_splitArgs(args), close + 1);
}

List<String> _flattenParts(List<String> parts) {
  final out = <String>[];
  for (final raw in parts) {
    final t = raw.trim();
    if (_atConcat(t, 0)) {
      final inner = _readConcat(t, 0);
      if (inner != null && inner.end == t.length) {
        out.addAll(_flattenParts(inner.parts));
        continue;
      }
    }
    out.add(t);
  }
  return out;
}

String _flattenConcat(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final k = s.indexOf('dstr_concat', i);
    if (k < 0) {
      out.write(s.substring(i));
      break;
    }
    if (!_atConcat(s, k)) {
      out.write(s.substring(i, k + 1));
      i = k + 1;
      continue;
    }
    final parsed = _readConcat(s, k);
    if (parsed == null) {
      out.write(s.substring(i, k + 1));
      i = k + 1;
      continue;
    }
    final flat = _flattenParts(parsed.parts);
    final nested = flat.length != parsed.parts.length;
    out.write(s.substring(i, k));
    if (!nested || flat.length < 2) {
      out.write(s.substring(k, parsed.end));
    } else if (flat.length == 2) {
      out.write('dstr_concat2(${flat[0]}, ${flat[1]})');
    } else if (flat.length == 3) {
      out.write('dstr_concat3(${flat[0]}, ${flat[1]}, ${flat[2]})');
    } else {
      out.write('dstr_concat_n(${flat.length}, (string[]){${flat.join(', ')}})');
    }
    i = parsed.end;
  }
  return out.toString();
}

String _lazyFnStatic(String s) {
  var once = 0;
  return s.replaceAllMapped(
    RegExp(r'\{\s*static\s+((?:const\s+)?[A-Za-z_]\w*(?:\s*\*+)?)\s+([A-Za-z_]\w*)\s*=\s*([^;]+);'),
    (m) {
      final init = m[3]!.trim();
      if (RegExp(r'^(?:NULL|nullptr|true|false|-?\d+(?:LL|ULL|UL|L|U)?)$').hasMatch(init)) {
        return m[0]!;
      }
      final id = once++;
      final type = m[1];
      final name = m[2];
      return '{ static int _d2c_once_$id; static $type $name; if (!_d2c_once_$id) { $name = $init; _d2c_once_$id = 1; }';
    },
  );
}

String _stripDataStatic(String s) {
  s = _lazyFnStatic(s);
  final out = StringBuffer();
  var i = 0;
  var depth = 0;
  var inStr = false;
  while (i < s.length) {
    final c = s[i];
    if (inStr) {
      out.write(c);
      if (c == '\\' && i + 1 < s.length) {
        out.write(s[i + 1]);
        i += 2;
        continue;
      }
      if (c == '"') inStr = false;
      i++;
      continue;
    }
    if (c == '"') {
      inStr = true;
      out.write(c);
      i++;
      continue;
    }
    if (c == '{') depth++;
    if (c == '}' && depth > 0) depth--;
    if (s.startsWith('static ', i) &&
        (i == 0 || !_isIdent(s.codeUnitAt(i - 1)))) {
      if (depth == 0) {
        final rest = s.substring(i + 'static '.length);
        final paren = rest.indexOf('(');
        final eq = rest.indexOf('=');
        final semi = rest.indexOf(';');
        final isFn = paren >= 0 && (eq < 0 || paren < eq) && (semi < 0 || paren < semi);
        if (isFn) out.write('static ');
      } else if (_staticInitIsConst(s, i)) {
        out.write('static ');
      }
      i += 'static '.length;
      continue;
    }
    out.write(c);
    i++;
  }
  return out.toString();
}

bool _staticInitIsConst(String s, int staticAt) {
  var paren = 0;
  var end = s.length;
  for (var i = staticAt; i < s.length; i++) {
    final c = s[i];
    if (c == '(') paren++;
    if (c == ')' && paren > 0) paren--;
    if (c == ';' && paren == 0) {
      end = i;
      break;
    }
  }
  final decl = s.substring(staticAt, end);
  final eq = decl.indexOf('=');
  if (eq < 0) return true;
  final init = decl.substring(eq + 1).trim();
  return RegExp(r'^(?:NULL|nullptr|true|false|-?\d+(?:LL|ULL|UL|L|U)?)$').hasMatch(init);
}

String _fixDvalCasts(String s) {
  return s.replaceAllMapped(
    RegExp(r'\(([A-Za-z_]\w*\s*\*)\)\(([A-Za-z_]\w*->(?:key|value))\)'),
    (m) => '(${m[1]})dval_as_obj(${m[2]})',
  );
}

String lowerGeneratedCppToC(String source) {
  var s = source;
  s = _foldTypeIds(s);
  s = _mapKnownGenerics(s);
  s = _rewriteCasts(s);
  s = _rewriteDynAs(s);
  s = _stripTemplateClauses(s);
  s = _stripGenericArgs(s);
  s = _rewriteBox(s);
  s = _rewriteSimple(s);
  s = _rewriteThrows(s);
  s = _rewriteTry(s);
  s = _rewriteLambdas(s);
  s = _rewriteInheritedStructs(s);
  s = _rewriteMakeFunctions(s);
  s = _rewriteNew(s);
  s = _rewriteAuto(s);
  s = _stripCppKeywords(s);
  s = _rewriteStorage(s);
  s = _rewriteTrace(s);
  s = _staticRefAccessors(s);
  s = _rewriteColons(s);
  s = _rewriteDefaultArgs(s);
  s = _rewriteBraceInit(s);
  s = _rewriteCollectionHelpers(s);
  s = _unboxReduce(s);
  s = _rewriteToString(s);
  s = _rewriteDynStringOps(s);
  s = _balanceStringTernary(s);
  s = _flattenConcat(s);
  s = _finishC(s);
  s = _rewriteLateSyntax(s);
  s = _adaptTypes(s);
  s = _fixDvalCasts(s);
  s = _balanceStringTernary(s);
  s = _hoistPrototypes(s);
  s = _dropErrorLines(s);
  s = _dropRuntimeShadows(s);
  s = _unwrapListObjAsDval(s);
  s = _cxxCompat(s);
  s = _lazyFnStatic(s);
  s = _nullMissingClassInfo(s);
  s = _guardRuntimeMacroNames(s);
  s = _zeroInitLocals(s);
  s = _keepLocalsAcrossSetjmp(s);
  s = _terminateNonVoid(s);
  s = _popFramesOnReturn(s);
  s = _castDvalResults(s);
  s = _deferAsync(s);
  s = _alignDartNames(s);
  return s;
}

/// async 先返回 Promise，函数体改到微任务里跑。async* 同样推迟到 main 之后。
String _deferAsync(String s) {
  for (;;) {
    final asyncAt = s.indexOf('/*D2C_ASYNC*/');
    final starAt = s.indexOf('/*D2C_ASYNC_STAR*/');
    if (asyncAt < 0 && starAt < 0) return s;
    final star = starAt >= 0 && (asyncAt < 0 || starAt < asyncAt);
    final at = star ? starAt : asyncAt;
    final brace = s.lastIndexOf('{', at);
    if (brace < 0) return s;
    final lineStart = s.lastIndexOf('\n', brace) + 1;
    final close = _matchBrace(s, brace);
    if (close < 0) return s;
    final sig = _parseCSig(s.substring(lineStart, brace).trim());
    if (sig == null) {
      final mark = star ? '/*D2C_ASYNC_STAR*/' : '/*D2C_ASYNC*/';
      s = s.replaceRange(at, at + mark.length, '/*D2C_ASYNC_SKIP*/');
      continue;
    }
    var body = s.substring(brace + 1, close);
    body = body.replaceAll(star ? '/*D2C_ASYNC_STAR*/' : '/*D2C_ASYNC*/', '');
    final rewritten = star ? _wrapAsyncStar(sig, body) : _wrapAsync(sig, body);
    s = s.replaceRange(lineStart, close + 1, rewritten);
    if (star) {
      s = s.replaceAll('${sig.ret} ${sig.name}(', 'Promise* ${sig.name}(');
    }
  }
}

({String lead, String ret, String name, String params, List<({String type, String name})> parts})?
    _parseCSig(String sig) {
  final open = sig.indexOf('(');
  final close = sig.lastIndexOf(')');
  if (open < 0 || close < open) return null;
  var head = sig.substring(0, open).trim();
  final params = sig.substring(open + 1, close).trim();
  var lead = '';
  if (head.startsWith('static ')) {
    lead = 'static ';
    head = head.substring('static '.length).trim();
  }
  final headMatch = RegExp(r'^(.*\S)\s+(\w+)$').firstMatch(head);
  if (headMatch == null) return null;
  final ret = headMatch.group(1)!.trim();
  final name = headMatch.group(2)!;
  final parts = <({String type, String name})>[];
  for (final raw in _splitCParams(params)) {
    final part = RegExp(r'^(.*\S)\s+(\w+)$').firstMatch(raw.trim());
    if (part == null) return null;
    parts.add((type: part.group(1)!.trim(), name: part.group(2)!));
  }
  return (lead: lead, ret: ret, name: name, params: params, parts: parts);
}

List<String> _splitCParams(String params) {
  final trimmed = params.trim();
  if (trimmed.isEmpty || trimmed == 'void') return [];
  final out = <String>[];
  var depth = 0;
  var start = 0;
  var inStr = false;
  for (var i = 0; i < params.length; i++) {
    final c = params[i];
    if (inStr) {
      if (c == r'\') {
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      continue;
    }
    if (c == '(' || c == '[') depth++;
    if (c == ')' || c == ']') depth--;
    if (c == ',' && depth == 0) {
      out.add(params.substring(start, i).trim());
      start = i + 1;
    }
  }
  final last = params.substring(start).trim();
  if (last.isNotEmpty) out.add(last);
  return out;
}

String _wrapAsync(
    ({String lead, String ret, String name, String params, List<({String type, String name})> parts}) sig,
    String body) {
  body = body.replaceFirst('_promise = promise_new()', '_promise = d2c_current_promise()');
  final impl = '${sig.name}__d2c_impl';
  final thunk = '${sig.name}__d2c_body';
  final cast = '(${sig.ret})';
  if (sig.parts.isEmpty) {
    return '''
static ${sig.ret} $impl(void* _d2c_vp) {
    (void)_d2c_vp;$body}
static void $thunk(void* _d2c_vp) { (void)$impl(_d2c_vp); }
${sig.lead}${sig.ret} ${sig.name}(${sig.params}) {
    return $cast d2c_async_start($thunk, NULL, 0);
}''';
  }
  final fields = sig.parts.map((p) => '${p.type} ${p.name};').join(' ');
  final loads = sig.parts.map((p) => '${p.type} ${p.name} = _d2c_a->${p.name};').join('\n    ');
  final stores = sig.parts.map((p) => '_d2c_a->${p.name} = ${p.name};').join('\n    ');
  return '''
static ${sig.ret} $impl(void* _d2c_vp) {
    typedef struct { $fields } _D2CArgs;
    _D2CArgs* _d2c_a = (_D2CArgs*)_d2c_vp;
    $loads$body}
static void $thunk(void* _d2c_vp) { (void)$impl(_d2c_vp); }
${sig.lead}${sig.ret} ${sig.name}(${sig.params}) {
    typedef struct { $fields } _D2CArgs;
    _D2CArgs* _d2c_a = (_D2CArgs*)d2c_alloc_args(sizeof(_D2CArgs));
    $stores
    return $cast d2c_async_start($thunk, _d2c_a, sizeof(_D2CArgs));
}''';
}

String _wrapAsyncStar(
    ({String lead, String ret, String name, String params, List<({String type, String name})> parts}) sig,
    String body) {
  body = body.replaceAll(
      RegExp(r'return\s+(?:\(\s*(?:DList|List)\s*\*\s*\)\s*)?\(?_result\)?\s*;'),
      'promise_complete(_d2c_star_p, (AnyGC*)(_result)); return;');
  final thunk = '${sig.name}__d2c_fill';
  final fields = [
    'Promise* _d2c_p;',
    ...sig.parts.map((p) => '${p.type} ${p.name};'),
  ].join(' ');
  final loads = sig.parts.map((p) => '${p.type} ${p.name} = _d2c_a->${p.name};').join('\n    ');
  final stores = sig.parts.map((p) => '_d2c_a->${p.name} = ${p.name};').join('\n    ');
  final loadBlock = loads.isEmpty ? '' : '$loads\n    ';
  final storeBlock = stores.isEmpty ? '' : '$stores\n    ';
  return '''
static void $thunk(void* _d2c_vp) {
    typedef struct { $fields } _D2CArgs;
    _D2CArgs* _d2c_a = (_D2CArgs*)_d2c_vp;
    ${loadBlock}Promise* _d2c_star_p = _d2c_a->_d2c_p;$body}
${sig.lead}Promise* ${sig.name}(${sig.params}) {
    typedef struct { $fields } _D2CArgs;
    _D2CArgs* _d2c_a = (_D2CArgs*)d2c_alloc_args(sizeof(_D2CArgs));
    _d2c_a->_d2c_p = promise_new();
    ${storeBlock}d2c_enqueue_micro($thunk, _d2c_a, sizeof(_D2CArgs));
    return _d2c_a->_d2c_p;
}''';
}


/// 生成代码里的运行库名字对齐 Dart，函数用小写加下划线：`list_add`、`string_to_upper_case`、`print`。
/// 字符串字面量和注释保持原样，避免改掉程序要打印的文本。
const Map<String, String> _dartApiNames = {
    'string_replaceFirst_impl': 'string_replace_first_impl',
    'string_replaceRange_impl': 'string_replace_range_impl',
    'string_lastIndexOf_impl': 'string_last_index_of_impl',
    'string_codeUnitAt_impl': 'string_code_unit_at_impl',
    'string_buffer_writeln': 'string_buffer_writeln',
    'string_replaceAll_str': 'string_replace_all_pattern',
    'string_trimRight_impl': 'string_trim_right_impl',
    'string_fromCharCodes': 'string_from_char_codes',
    'string_replaceAll_re': 'string_replace_all_regexp',
    'string_trimLeft_impl': 'string_trim_left_impl',
    'string_buffer_write': 'string_buffer_write',
    'string_fromCharCode': 'string_from_char_code',
    'string_replaceFirst': 'string_replace_first',
    'string_replaceRange': 'string_replace_range',
    'string_toLower_impl': 'string_to_lower_case_impl',
    'string_toUpper_impl': 'string_to_upper_case_impl',
    'dlist_contains_val': 'list_contains',
    'string_lastIndexOf': 'string_last_index_of',
    'dmap_put_i64_impl': 'map_set_int',
    'dmap_put_val_impl': 'map_set_string',
    'dset_contains_val': 'set_contains',
    'dstr_concat2_impl': 'string_plus_impl',
    'dstr_concat3_impl': 'string_plus3_impl',
    'map_put_if_absent': 'map_put_if_absent',
    'string_codeUnitAt': 'string_code_unit_at',
    'string_replaceAll': 'string_replace_all',
    'dlist_remove_val': 'list_remove',
    'string_split_str': 'string_split_pattern',
    'string_trimRight': 'string_trim_right',
    'dart_print_bool': 'print_bool',
    'dart_print_cstr': 'print_cstr',
    'dart_print_dval': 'print_value',
    'dmap_at_is_null': 'map_missing',
    'dmap_get_bool_v': 'map_get_bool',
    'dset_remove_val': 'set_remove',
    'dstr_unbox_impl': 'string_unbox_impl',
    'string_padRight': 'string_pad_right',
    'string_pad_impl': 'string_pad_impl',
    'string_split_re': 'string_split_regexp',
    'string_toDouble': 'double_parse',
    'string_trimLeft': 'string_trim_left',
    'dart_print_f64': 'print_double',
    'dart_print_i64': 'print_int',
    'dart_print_int': 'print_int32',
    'dart_print_ptr': 'print_object',
    'dart_print_str': 'print_string',
    'dlist_push_box': 'list_add',
    'dlist_push_val': 'list_add_value',
    'dlist_put_bool': 'list_set_bool',
    'dmap_get_f64_v': 'map_get_double',
    'dmap_get_i64_v': 'map_get_int',
    'dmap_get_obj_v': 'map_get_object',
    'dmap_get_str_v': 'map_get_string',
    'dmap_missing_v': 'map_missing_value',
    'dstr_from_bool': 'bool_to_string',
    'dstr_from_char': 'string_from_char',
    'dstr_from_cstr': 'string_from_c_str',
    'dstr_from_dval': 'object_to_string_value',
    'listCopiedFrom': 'list_from',
    'list_generated': 'list_generate',
    'map_at_is_null': 'map_missing_string',
    'string_padLeft': 'string_pad_left',
    'string_toLower': 'string_to_lower_case',
    'string_toUpper': 'string_to_upper_case',
    'dlist_at_bool': 'list_at_bool',
    'dlist_get_str': 'list_at_string',
    'dlist_put_f64': 'list_set_double',
    'dlist_put_obj': 'list_set_object',
    'dlist_put_str': 'list_set_string',
    'dlist_put_val': 'list_set',
    'dstr_concat_n': 'string_plus_n',
    'dstr_from_buf': 'string_from_bytes',
    'dstr_from_f64': 'double_to_string',
    'dstr_from_i64': 'int_to_string',
    'dstr_from_int': 'int_to_string32',
    'dstr_from_ptr': 'object_to_string_ptr',
    'dlist_at_f64': 'list_at_double',
    'dlist_at_i64': 'list_at_int',
    'dlist_at_obj': 'list_at_object',
    'dlist_at_val': 'list_at_value',
    'dlist_length': 'list_length',
    'dlist_of_str': 'list_of_strings',
    'dmap_put_i64': 'map_set',
    'dset_add_val': 'set_add',
    'dstr_concat2': 'string_plus',
    'dstr_concat3': 'string_plus3',
    'dstr_eq_impl': 'string_equals_impl',
    'dstr_is_null': 'string_is_null',
    'dstr_substr2': 'string_substring_len',
    'string_split': 'string_split',
    'string_toInt': 'int_parse',
    'dlist_clear': 'list_clear',
    'dmap_at_bool': 'map_at_bool',
    'dmap_at_f64': 'map_at_double',
    'dmap_at_i64': 'map_at_int',
    'dmap_at_obj': 'map_at_object',
    'dmap_at_str': 'map_at_string',
    'dmap_length': 'map_length',
    'dmap_of_kv': 'map_of_pairs',
    'dset_length': 'set_length',
    'dstr_substr': 'string_substring',
    'fromEntries': 'map_from_entries',
    'list_filled': 'list_filled',
    'string_npos': 'string_not_found',
    'string_trim': 'string_trim',
    'dart_print': 'print',
    'dmap_clear': 'map_clear',
    'dmap_entry': 'map_entry_new',
    'dmap_get_v': 'map_get',
    'dmap_set_v': 'map_set_value',
    'dset_clear': 'set_clear',
    'dstr_c_str': 'string_c_str',
    'dstr_chars': 'string_chars',
    'dstr_empty': 'string_is_empty',
    'dstr_unbox': 'string_unbox',
    'DMap_from': 'map_from',
    'dlist_new': 'list_new',
    'dstr_cstr': 'string_intern_c_str',
    'dstr_find': 'string_index_of',
    'dstr_null': 'string_null',
    'dart_str': 'dart_to_string',
    'dlist_of': 'list_of',
    'dmap_new': 'map_new',
    'dset_new': 'set_new',
    'dstr_len': 'string_length',
    'dstr_lit': 'string_lit',
    'list_put': 'list_set_int',
    'dmap_of': 'map_of',
    'dset_of': 'set_of',
    'dstr_as': 'string_from',
    'dstr_at': 'string_code_unit',
    'dstr_eq': 'string_equals',
    'dstr_id': 'string_id',
    'list_at': 'list_at',
    'map_put': 'map_set_int_for_string',
    'map_at': 'map_at',
    '_toStr': '_to_str',
    '_vptrRet': '_vptr_ret',
    'dart_isNull': 'dart_is_null',
    'double_toStringAsExponential': 'double_to_string_as_exponential',
    'double_toStringAsFixed': 'double_to_string_as_fixed',
    'double_toStringAsPrecision': 'double_to_string_as_precision',
    'int_toRadixString': 'int_to_radix_string',
    '_PromiseThen_call': '_promise_then_call',
    'GC_allocateGlobal': 'gc_allocate_global',
    'GlobalScheduler_instance': 'global_scheduler_instance',
    'List_add': 'list_add',
    'List_addValue': 'list_add_value',
    'List_at': 'list_at',
    'List_atBool': 'list_at_bool',
    'List_atDouble': 'list_at_double',
    'List_atInt': 'list_at_int',
    'List_atObject': 'list_at_object',
    'List_atString': 'list_at_string',
    'List_atValue': 'list_at_value',
    'List_clear': 'list_clear',
    'List_contains': 'list_contains',
    'List_filled': 'list_filled',
    'List_from': 'list_from',
    'List_generate': 'list_generate',
    'List_length': 'list_length',
    'List_new': 'list_new',
    'List_of': 'list_of',
    'List_ofStrings': 'list_of_strings',
    'List_remove': 'list_remove',
    'List_set': 'list_set',
    'List_setBool': 'list_set_bool',
    'List_setDouble': 'list_set_double',
    'List_setInt': 'list_set_int',
    'List_setObject': 'list_set_object',
    'List_setString': 'list_set_string',
    'MapEntry_new': 'map_entry_new',
    'Map_at': 'map_at',
    'Map_atBool': 'map_at_bool',
    'Map_atDouble': 'map_at_double',
    'Map_atInt': 'map_at_int',
    'Map_atObject': 'map_at_object',
    'Map_atString': 'map_at_string',
    'Map_clear': 'map_clear',
    'Map_from': 'map_from',
    'Map_fromEntries': 'map_from_entries',
    'Map_get': 'map_get',
    'Map_getBool': 'map_get_bool',
    'Map_getDouble': 'map_get_double',
    'Map_getInt': 'map_get_int',
    'Map_getObject': 'map_get_object',
    'Map_getString': 'map_get_string',
    'Map_length': 'map_length',
    'Map_missing': 'map_missing',
    'Map_missingString': 'map_missing_string',
    'Map_missingValue': 'map_missing_value',
    'Map_new': 'map_new',
    'Map_of': 'map_of',
    'Map_ofPairs': 'map_of_pairs',
    'Map_putIfAbsent': 'map_put_if_absent',
    'Map_set': 'map_set',
    'Map_setInt': 'map_set_int',
    'Map_setIntForString': 'map_set_int_for_string',
    'Map_setString': 'map_set_string',
    'Map_setValue': 'map_set_value',
    'Object_toStringPtr': 'object_to_string_ptr',
    'Object_toStringValue': 'object_to_string_value',
    'Set_add': 'set_add',
    'Set_clear': 'set_clear',
    'Set_contains': 'set_contains',
    'Set_length': 'set_length',
    'Set_new': 'set_new',
    'Set_of': 'set_of',
    'Set_remove': 'set_remove',
    'StringBox_init': 'string_box_init',
    'StringBuffer_init': 'string_buffer_init',
    'StringBuffer_write': 'string_buffer_write',
    'StringBuffer_writeln': 'string_buffer_writeln',
    'String_cStr': 'string_c_str',
    'String_chars': 'string_chars',
    'String_codeUnit': 'string_code_unit',
    'String_codeUnitAt': 'string_code_unit_at',
    'String_codeUnitAt_impl': 'string_code_unit_at_impl',
    'String_equals': 'string_equals',
    'String_equals_impl': 'string_equals_impl',
    'String_from': 'string_from',
    'String_fromBytes': 'string_from_bytes',
    'String_fromCStr': 'string_from_c_str',
    'String_fromChar': 'string_from_char',
    'String_fromCharCode': 'string_from_char_code',
    'String_fromCharCodes': 'string_from_char_codes',
    'String_id': 'string_id',
    'String_indexOf': 'string_index_of',
    'String_internCStr': 'string_intern_c_str',
    'String_isEmpty': 'string_is_empty',
    'String_isNull': 'string_is_null',
    'String_lastIndexOf': 'string_last_index_of',
    'String_lastIndexOf_impl': 'string_last_index_of_impl',
    'String_length': 'string_length',
    'String_lit': 'string_lit',
    'String_notFound': 'string_not_found',
    'String_null': 'string_null',
    'String_padLeft': 'string_pad_left',
    'String_padRight': 'string_pad_right',
    'String_pad_impl': 'string_pad_impl',
    'String_plus': 'string_plus',
    'String_plus3': 'string_plus3',
    'String_plus3_impl': 'string_plus3_impl',
    'String_plusN': 'string_plus_n',
    'String_plus_impl': 'string_plus_impl',
    'String_replaceAll': 'string_replace_all',
    'String_replaceAll_pattern': 'string_replace_all_pattern',
    'String_replaceAll_regexp': 'string_replace_all_regexp',
    'String_replaceFirst': 'string_replace_first',
    'String_replaceFirst_impl': 'string_replace_first_impl',
    'String_replaceRange': 'string_replace_range',
    'String_replaceRange_impl': 'string_replace_range_impl',
    'String_split': 'string_split',
    'String_split_pattern': 'string_split_pattern',
    'String_split_regexp': 'string_split_regexp',
    'String_substring': 'string_substring',
    'String_substringLen': 'string_substring_len',
    'String_toLowerCase': 'string_to_lower_case',
    'String_toLowerCase_impl': 'string_to_lower_case_impl',
    'String_toUpperCase': 'string_to_upper_case',
    'String_toUpperCase_impl': 'string_to_upper_case_impl',
    'String_trim': 'string_trim',
    'String_trimLeft': 'string_trim_left',
    'String_trimLeft_impl': 'string_trim_left_impl',
    'String_trimRight': 'string_trim_right',
    'String_trimRight_impl': 'string_trim_right_impl',
    'String_unbox': 'string_unbox',
    'String_unbox_impl': 'string_unbox_impl',
    '_anyToString': '_any_to_string',
    '_ifaceAdapter': '_iface_adapter',
    'bool_toString': 'bool_to_string',
    'dart2cppHostCall': 'dart2cpp_host_call',
    'dart2cppHostLoadLibrary': 'dart2cpp_host_load_library',
    'dart_compareTo': 'dart_compare_to',
    'dart_toString': 'dart_to_string',
    'double_toString': 'double_to_string',
    'int_toString': 'int_to_string',
    'int_toString32': 'int_to_string32',
    'iterator_moveNext': 'iterator_move_next',
    'print_Object': 'print_object',
    'print_String': 'print_string',
    'promise_addKeepAlive': 'promise_add_keep_alive',
    'promise_catchError': 'promise_catch_error',
    'promise_completeException': 'promise_complete_exception',
    'promise_completeTyped': 'promise_complete_typed',
    'promise_isCompleted': 'promise_is_completed',
    'promise_isError': 'promise_is_error',
    'promise_isPending': 'promise_is_pending',
    'promise_typedResult': 'promise_typed_result',
    'DateTime_now': 'date_time_now',
    'Duration_milliseconds': 'duration_milliseconds',
    'Promise_resolved': 'promise_resolved',
    'dart2cppHostLoadedCount': 'dart2cpp_host_loaded_count',
    'dart2cppHostLookup': 'dart2cpp_host_lookup',
    'DartException_Kind_StateError': 'dart_exception_kind_state_error',
};

String _alignDartNames(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c == 0x2f && i + 1 < s.length && s.codeUnitAt(i + 1) == 0x2f) {
      final j = s.indexOf('\n', i);
      final end = j < 0 ? s.length : j + 1;
      out.write(s.substring(i, end));
      i = end;
      continue;
    }
    if (c == 0x2f && i + 1 < s.length && s.codeUnitAt(i + 1) == 0x2a) {
      final j = s.indexOf('*/', i + 2);
      final end = j < 0 ? s.length : j + 2;
      out.write(s.substring(i, end));
      i = end;
      continue;
    }
    if (c == 0x22) {
      var j = i + 1;
      while (j < s.length) {
        if (s.codeUnitAt(j) == 0x5c) {
          j += 2;
          continue;
        }
        if (s.codeUnitAt(j) == 0x22) {
          j++;
          break;
        }
        j++;
      }
      out.write(s.substring(i, j));
      i = j;
      continue;
    }
    if (c == 0x27) {
      var j = i + 1;
      while (j < s.length) {
        if (s.codeUnitAt(j) == 0x5c) {
          j += 2;
          continue;
        }
        if (s.codeUnitAt(j) == 0x27) {
          j++;
          break;
        }
        j++;
      }
      out.write(s.substring(i, j));
      i = j;
      continue;
    }
    final isIdent = (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) || c == 0x5f;
    if (isIdent) {
      var j = i + 1;
      while (j < s.length) {
        final d = s.codeUnitAt(j);
        final ok = (d >= 0x41 && d <= 0x5a) || (d >= 0x61 && d <= 0x7a) ||
            (d >= 0x30 && d <= 0x39) || d == 0x5f;
        if (!ok) break;
        j++;
      }
      final ident = s.substring(i, j);
      final nxt = j < s.length ? s[j] : '';
      out.write(nxt == '.' && ident == 'string' ? ident : _renameDartIdent(ident));
      i = j;
      continue;
    }
    out.writeCharCode(c);
    i++;
  }
  return out.toString();
}

String _renameDartIdent(String ident) {
  final exact = _dartApiNames[ident];
  if (exact != null) return exact;
  const prefixes = <List<String>>[
    ['DMapEntry', 'MapEntry'],
    ['DIterable', 'Iterable'],
    ['DList', 'List'],
    ['DMap', 'Map'],
    ['DSet', 'Set'],
  ];
  for (final pair in prefixes) {
    final old = pair[0];
    final neu = pair[1];
    if (ident == old) return neu;
    final head = '${old}_';
    if (ident.startsWith(head)) return '${neu}_${ident.substring(head.length)}';
  }
  if (ident == 'string') return 'String';
  return ident;
}

/// Kernel 已经保证非 void 函数不会落到末尾（穷尽的 enum switch、finally 里的
/// 延迟 return），但 C 编译器看不出来。末尾补一个 `_Noreturn` 的
/// `D2C_UNREACHABLE()`，行为有定义，也让 -Werror=return-type 成立。
String _terminateNonVoid(String s) {
  final terminal = RegExp(r'^\s*(return\b|dart_throw_kind\s*\(|dart_rethrow\s*\(|D2C_UNREACHABLE\s*\()');
  return _mapFunctionBodies(s, (ret, body) {
    if (RegExp(r'(^|\s)void$').hasMatch(ret)) return body;
    final lines = body.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty);
    if (lines.isNotEmpty && terminal.hasMatch(lines.last)) return body;
    return '$body    D2C_UNREACHABLE();\n';
  });
}

/// C++ 的 `T x{}` 是值初始化，降成 C 时被剥成 `T x;`，局部变量就成了栈上垃圾。
/// Dart 里未初始化的局部是 null/零，这里在函数体内补 `= {0}`。
String _zeroInitLocals(String s) {
  const keywords = {'return', 'goto', 'break', 'continue', 'else', 'case', 'default', 'do', 'typedef', 'struct', 'union', 'enum', 'DExFrame'};
  final decl = RegExp(r'^([ \t]+)((?:const[ \t]+)?[A-Za-z_]\w*(?:[ \t]*\*+)?)[ \t]+(\**[A-Za-z_]\w*);[ \t]*$', multiLine: true);
  return _mapFunctionBodies(s, (ret, body) => body.replaceAllMapped(decl, (m) {
        final type = m[2]!.replaceAll('*', '').replaceAll('const', '').trim();
        if (keywords.contains(type)) return m[0]!;
        return '${m[1]}${m[2]} ${m[3]} = {0};';
      }));
}

/// try 体内的 return 直接离开函数时 g_ex_frame 仍指向已销毁的栈帧，
/// 之后任何 throw 都会 longjmp 进去。函数入口记下帧链，每个 return 先求值再恢复。
String _popFramesOnReturn(String s) {
  return _mapFunctionBodies(s, (ret, body) {
    if (!body.contains('setjmp(')) return body;
    final type = ret
        .replaceAll(RegExp(r'__attribute__\s*\(\(.*?\)\)'), '')
        .replaceAll(RegExp(r'\b(static|inline|extern|D2C_NORETURN)\b'), '')
        .trim();
    final out = StringBuffer('\n    DExFrame* _d2c_exf = g_ex_frame;');
    var i = 0;
    while (i < body.length) {
      final c = body[i];
      if (c == '"' || c == "'") {
        var k = i + 1;
        while (k < body.length && body[k] != c) {
          if (body[k] == r'\') k++;
          k++;
        }
        out.write(body.substring(i, k + 1));
        i = k + 1;
        continue;
      }
      final isReturn = body.startsWith('return', i) &&
          (i == 0 || !_isIdent(body.codeUnitAt(i - 1))) &&
          (i + 6 >= body.length || !_isIdent(body.codeUnitAt(i + 6)));
      if (!isReturn) {
        out.write(c);
        i++;
        continue;
      }
      final semi = _stmtEnd(body, i);
      if (semi < 0) {
        out.write(c);
        i++;
        continue;
      }
      final expr = body.substring(i + 6, semi).trim();
      if (expr.isEmpty || type == 'void') {
        final call = expr.isEmpty ? '' : '$expr; ';
        out.write('{ ${call}g_ex_frame = _d2c_exf; return; }');
      } else {
        out.write('{ $type _d2c_rv = $expr; g_ex_frame = _d2c_exf; return _d2c_rv; }');
      }
      i = semi + 1;
    }
    return out.toString();
  });
}

/// setjmp 之后被改写、longjmp 回来后再读的非 volatile 局部量值不确定（C11 7.13.2.1）。
/// 取址交给不透明的 d2c_keep 让它们留在内存里；volatile 在 C++ 下无法拷贝 string 结构，不可用。
String _keepLocalsAcrossSetjmp(String s) {
  const keywords = {'return', 'goto', 'break', 'continue', 'else', 'case', 'default', 'do', 'typedef', 'struct', 'union', 'enum', 'DExFrame'};
  final decl = RegExp(r'^([ \t]+)((?:const[ \t]+)?[A-Za-z_]\w*(?:[ \t]*\*+)?)[ \t]+(\**)([A-Za-z_]\w*)[ \t]*=(?!=)(.*);[ \t]*$', multiLine: true);
  return _mapFunctionBodies(s, (ret, body) {
    if (!body.contains('setjmp(')) return body;
    return body.replaceAllMapped(decl, (m) {
      final type = m[2]!.replaceAll('*', '').replaceAll('const', '').trim();
      if (keywords.contains(type) || m[2]!.startsWith('const')) return m[0]!;
      if (_parenDepth(m[5]!) != 0) return m[0]!;
      return '${m[0]} d2c_keep(&${m[4]});';
    });
  });
}

int _parenDepth(String s) {
  var d = 0;
  var inStr = false;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (inStr) {
      if (c == r'\') {
        i++;
      } else if (c == '"') {
        inStr = false;
      }
      continue;
    }
    if (c == '"') inStr = true;
    if (c == '(' || c == '{' || c == '[') d++;
    if (c == ')' || c == '}' || c == ']') d--;
  }
  return d;
}

/// 遍历顶层函数定义，把（返回类型, 函数体）交给 [f] 改写；函数体不含外层花括号。
String _mapFunctionBodies(String s, String Function(String ret, String body) f) {
  const skip = {'if', 'while', 'for', 'switch', 'return', 'sizeof', 'catch'};
  final out = StringBuffer();
  var last = 0;
  var i = 0;
  while (i < s.length) {
    if ((i != 0 && s[i - 1] != '\n') || s[i] == ' ' || s[i] == '\t' || s[i] == '#' || s[i] == '\n') {
      i++;
      continue;
    }
    final fn = _tryFuncDef(s, i);
    if (fn == null || skip.contains(fn.name)) {
      i++;
      continue;
    }
    final close = _matchBrace(s, fn.next);
    if (close < 0) break;
    final head = s.substring(i, s.indexOf('(', i));
    final ret = head.substring(0, head.lastIndexOf(fn.name)).trim();
    if (ret.isNotEmpty && !ret.startsWith('typedef') && !ret.contains('=')) {
      final body = s.substring(fn.next + 1, close);
      final mapped = f(ret, body);
      if (mapped != body) {
        out.write(s.substring(last, fn.next + 1));
        out.write(mapped);
        last = close;
      }
    }
    i = close + 1;
  }
  out.write(s.substring(last));
  return out.toString();
}

/// 运行库把这些名字定义成带转换的函数式宏；生成代码自己声明或定义同名函数时，
/// 名字加括号就不会被宏展开。
String _guardRuntimeMacroNames(String s) {
  return s.replaceAllMapped(
    RegExp(
      r'^([A-Za-z_][\w \t]*?\**[ \t]*)\b(sm_await|promise_delayed|_PromiseThen_call|list_generated|_ifaceAdapter|string_fromCharCodes|fromEntries)\(',
      multiLine: true,
    ),
    (m) {
      final head = m[1]!.trim();
      if (!_isProtoHead(head)) return m[0]!;
      return '${m[1]}(${m[2]})(';
    },
  );
}

String _nullMissingClassInfo(String s) {
  const runtime = {'StringBuffer_classInfo', 'StringBox_classInfo', 'DBoxStr_classInfo'};
  return s.replaceAllMapped(RegExp(r'&([A-Za-z_]\w*_classInfo)\b'), (m) {
    final name = m[1]!;
    if (runtime.contains(name)) return m[0]!;
    if (RegExp('\\b$name\\s*[=;]').hasMatch(s)) return m[0]!;
    return 'NULL';
  });
}

/// `d2c_as_dval(dlist_at_obj(xs, i))` 读的是联合体里的指针槽。
/// 元素若是 int/double，那个槽里是数值本身，后面再拆箱会把整数当地址。
/// 顶层 `trace` 会被降成 `d2c_trace_get()`，和运行时的轨迹缓冲重名。
/// 生成版每次调用都重新初始化，删掉后读写都走运行时。
String _dropRuntimeShadows(String s) {
  const sig = 'string d2c_trace_get()';
  var from = 0;
  while (true) {
    final at = s.indexOf(sig, from);
    if (at < 0) return s;
    var i = at + sig.length;
    while (i < s.length && (s[i] == ' ' || s[i] == '\n' || s[i] == '\t')) i++;
    if (i < s.length && s[i] == '{') {
      final end = _matchBrace(s, i);
      if (end < 0) return s;
      var next = end + 1;
      if (next < s.length && s[next] == '\n') next++;
      return s.substring(0, at) + s.substring(next);
    }
    from = at + sig.length;
  }
}

String _unwrapListObjAsDval(String s) {
  const prefix = 'd2c_as_dval(dlist_at_obj(';
  final out = StringBuffer();
  var i = 0;
  while (true) {
    final at = s.indexOf(prefix, i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    final open = at + prefix.length - 1;
    final close = _matchParen(s, open);
    if (close < 0 || close + 1 >= s.length || s[close + 1] != ')') {
      out.write(s.substring(i, at + prefix.length));
      i = at + prefix.length;
      continue;
    }
    out.write(s.substring(i, at));
    out.write('dlist_at_val(');
    out.write(s.substring(open + 1, close));
    out.write(')');
    i = close + 2;
  }
  return out.toString();
}

/// 同一份生成代码要能当 C++ 编译：补上 C 里只是警告的指针转换，
/// 并删掉没有函数体的 `*_init` 调用（C 里会变成隐式声明）。
String _cxxCompat(String s) {
  s = _castClassInfoAddrs(s);
  s = _castAnyArrays(s);
  s = _castPointerInits(s);
  s = _castVtableArgs(s);
  s = _castDeclaredReceivers(s);
  s = _castPointerReturns(s);
  s = _castVptrSlots(s);
  s = _rewriteNullBox(s);
  s = _rewriteNullCoerce(s);
  s = _dropMissingInits(s);
  return s;
}

String _rewriteNullBox(String s) {
  const token = '_box_any(({';
  final out = StringBuffer();
  var i = 0;
  while (true) {
    final at = s.indexOf(token, i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    final callOpen = at + '_box_any'.length;
    final close = _matchParen(s, callOpen);
    if (close < 0) {
      out.write(s.substring(i));
      break;
    }
    final body = s.substring(callOpen + 1, close).trimRight();
    if (body.endsWith('(NULL); })') || body.endsWith('(NULL);})')) {
      out.write(s.substring(i, at));
      out.write('NULL');
      i = close + 1;
      continue;
    }
    out.write(s.substring(i, close + 1));
    i = close + 1;
  }
  return out.toString();
}

String _castPointerReturns(String s) {
  final re = RegExp(
      r'(^|\n)([ \t]*(?:static[ \t]+)?)([A-Za-z_]\w*)\s*\*\s*[A-Za-z_]\w*\s*\([^;{}]*\)\s*\{');
  final out = StringBuffer();
  var i = 0;
  for (final m in re.allMatches(s)) {
    if (m.start < i) continue;
    final brace = m.end - 1;
    final end = _matchBrace(s, brace);
    if (end < 0) continue;
    final type = m[3]!;
    out.write(s.substring(i, brace + 1));
    out.write(_castReturnsIn(s.substring(brace + 1, end), type));
    i = end;
  }
  out.write(s.substring(i));
  return out.toString();
}

String _castReturnsIn(String body, String type) {
  final out = StringBuffer();
  var i = 0;
  var inStr = false;
  while (i < body.length) {
    if (inStr) {
      out.write(body[i]);
      if (body[i] == '\\' && i + 1 < body.length) {
        out.write(body[i + 1]);
        i += 2;
        continue;
      }
      if (body[i] == '"') inStr = false;
      i++;
      continue;
    }
    if (body[i] == '"') {
      inStr = true;
      out.write(body[i]);
      i++;
      continue;
    }
    if (body.startsWith('return', i) &&
        (i == 0 || !_isIdent(body.codeUnitAt(i - 1))) &&
        (i + 6 >= body.length || !_isIdent(body.codeUnitAt(i + 6)))) {
      var j = i + 6;
      while (j < body.length && (body[j] == ' ' || body[j] == '\t')) j++;
      if (j < body.length && body[j] != ';') {
        final semi = _stmtSemi(body, j);
        if (semi > 0) {
          final expr = body.substring(j, semi).trim();
          final cast = '($type*)';
          out.write('return ');
          if (expr.startsWith(cast)) {
            out.write(body.substring(j, semi));
          } else {
            out.write('$cast($expr)');
          }
          i = semi;
          continue;
        }
      }
    }
    out.write(body[i]);
    i++;
  }
  return out.toString();
}

String _castClassInfoAddrs(String s) {
  return s.replaceAllMapped(RegExp(r'&([A-Za-z_]\w*_classInfo)\b'), (m) {
    if (m.start > 0 && s[m.start - 1] == ')') return m[0]!;
    return '(const ClassInfo*)&${m[1]}';
  });
}

String _castAnyArrays(String s) {
  const token = '(AnyGC*[]){';
  final out = StringBuffer();
  var i = 0;
  while (true) {
    final at = s.indexOf(token, i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    final open = at + token.length - 1;
    final close = _matchBrace(s, open);
    if (close < 0) {
      out.write(s.substring(i));
      break;
    }
    out.write(s.substring(i, open + 1));
    final parts = _splitTop(_castAnyArrays(s.substring(open + 1, close)));
    out.write(parts.map((p) {
      final t = p.trim();
      if (t.isEmpty || t.startsWith('(AnyGC*)')) return p;
      return '(AnyGC*)($t)';
    }).join(','));
    i = close;
  }
  return out.toString();
}

int _stmtSemi(String s, int i) {
  var depth = 0;
  var inStr = false;
  for (var k = i; k < s.length; k++) {
    final c = s[k];
    if (inStr) {
      if (c == '\\') {
        k++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      continue;
    }
    if (c == '(' || c == '{' || c == '[') depth++;
    if ((c == ')' || c == '}' || c == ']') && depth == 0) return -1;
    if (c == ')' || c == '}' || c == ']') depth--;
    if (c == ';' && depth == 0) return k;
  }
  return -1;
}

String _castPointerInits(String s) {
  final re = RegExp(
      r'(^|[^\w])((?:const\s+)?)([A-Za-z_]\w*)\s*\*\s*[A-Za-z_]\w*\s*=\s*');
  final out = StringBuffer();
  var i = 0;
  for (final m in re.allMatches(s)) {
    if (m.end < i) continue;
    final semi = _stmtSemi(s, m.end);
    if (semi < 0) continue;
    final type = '${m[2] ?? ''}${m[3]}';
    final cast = '($type*)';
    final rhs = s.substring(m.end, semi).trim();
    out.write(s.substring(i, m.end));
    if (rhs.startsWith(cast)) {
      out.write(s.substring(m.end, semi));
    } else {
      out.write('$cast($rhs)');
    }
    i = semi;
  }
  out.write(s.substring(i));
  return out.toString();
}

bool _needsAnyCast(String arg) {
  final t = arg.trimLeft();
  if (t.isEmpty) return false;
  const skip = [
    '_box',
    '(AnyGC*)',
    'd2c_',
    'dstr_',
    'dval_',
    'dart_',
    'string_',
    'dlist_',
    'dmap_',
    'NULL',
    'true',
    'false',
    'nullptr',
  ];
  for (final p in skip) {
    if (t.startsWith(p)) return false;
  }
  final c = t.codeUnitAt(0);
  if (c == 0x22 || c == 0x27 || (c >= 0x30 && c <= 0x39) || c == 0x2d || c == 0x2b) {
    return false;
  }
  if (t.startsWith('(int') ||
      t.startsWith('(double') ||
      t.startsWith('(bool') ||
      t.startsWith('(size_t')) {
    return false;
  }
  return true;
}

String _castCallArgs(String args) {
  final parts = _splitTop(args);
  var changed = false;
  for (var n = 0; n < parts.length; n++) {
    if (!_needsAnyCast(parts[n])) continue;
    parts[n] = '(AnyGC*)(${parts[n].trim()})';
    changed = true;
  }
  return changed ? parts.join(',') : args;
}

String _castVtableArgs(String s) {
  s = _rewriteArrowCalls(s);
  s = _rewriteFnPtrCalls(s);
  return s;
}

String _rewriteArrowCalls(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final arrow = s.indexOf('->', i);
    final dot = s.indexOf('_classInfo.', i);
    var at = -1;
    var tokenLen = 0;
    if (arrow >= 0 && (dot < 0 || arrow < dot)) {
      at = arrow;
      tokenLen = 2;
    } else if (dot >= 0) {
      at = dot;
      tokenLen = '_classInfo.'.length;
    }
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    var j = at + tokenLen;
    if (j >= s.length || !_isIdentStart(s.codeUnitAt(j))) {
      out.write(s.substring(i, at + tokenLen));
      i = at + tokenLen;
      continue;
    }
    j = _identEnd(s, j);
    while (j < s.length && s[j] == ' ') j++;
    if (j >= s.length || s[j] != '(') {
      out.write(s.substring(i, j));
      i = j;
      continue;
    }
    final close = _matchParen(s, j);
    if (close < 0) {
      out.write(s.substring(i));
      break;
    }
    final args = _castCallArgs(_rewriteArrowCalls(s.substring(j + 1, close)));
    out.write(s.substring(i, j + 1));
    out.write(args);
    i = close;
  }
  return out.toString();
}

String _rewriteFnPtrCalls(String s) {
  const mark = '->fnPtr';
  final out = StringBuffer();
  var i = 0;
  while (true) {
    final at = s.indexOf(mark, i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    var k = at + mark.length;
    var open = -1;
    while (k < s.length) {
      final c = s[k];
      if (c == '"') {
        k = _skipString(s, k);
        continue;
      }
      if (c == ')' && k + 1 < s.length && s[k + 1] == '(') {
        open = k + 1;
        break;
      }
      if (c == ';' || c == '\n') break;
      k++;
    }
    if (open < 0) {
      out.write(s.substring(i, at + mark.length));
      i = at + mark.length;
      continue;
    }
    final close = _matchParen(s, open);
    if (close < 0) {
      out.write(s.substring(i));
      break;
    }
    var args = s.substring(open + 1, close);
    args = _rewriteFnPtrCalls(args);
    args = _rewriteArrowCalls(args);
    out.write(s.substring(i, open + 1));
    out.write(_castCallArgs(args));
    i = close;
  }
  return out.toString();
}

bool _isDeclContext(String s, int nameAt) {
  var j = nameAt - 1;
  while (j >= 0 && (s[j] == ' ' || s[j] == '\t' || s[j] == '\n')) j--;
  if (j < 0) return false;
  if (s[j] == '*') return true;
  if (!_isIdent(s.codeUnitAt(j))) return false;
  final end = j + 1;
  while (j >= 0 && _isIdent(s.codeUnitAt(j))) j--;
  const keywords = {
    'return',
    'if',
    'while',
    'for',
    'sizeof',
    'else',
    'do',
    'switch',
    'case',
    'assert',
  };
  return !keywords.contains(s.substring(j + 1, end));
}

String _rewriteNullCoerce(String s) {
  s = s.replaceAll('d2c_to_i64(NULL)', '0LL');
  s = s.replaceAll('d2c_to_f64(NULL)', '0.0');
  s = s.replaceAll('d2c_to_bool(NULL)', 'false');
  s = s.replaceAll('_box_any(NULL)', 'NULL');
  s = s.replaceAll('_box_i64(NULL)', 'NULL');
  s = s.replaceAll('_box_f64(NULL)', 'NULL');
  s = s.replaceAll('_box_bool(NULL)', 'NULL');
  s = s.replaceAll('_box_str(NULL)', 'NULL');
  // 取地址再拆箱会把指针变成整数。字段本身是指针时，留下地址。
  return s.replaceAllMapped(
      RegExp(r'd2c_to_(?:i64|f64|bool)\(\s*&([A-Za-z_]\w*)\s*\)'),
      (m) => '&${m[1]}');
}

Map<String, List<String?>> _pointerParams(String s) {
  final decls = <String, List<String?>>{};
  final declRe = RegExp(r'\b(\w+)\s*\(');
  for (final m in declRe.allMatches(s)) {
    final name = m[1]!;
    if (decls.containsKey(name)) continue;
    if (!_isDeclContext(s, m.start)) continue;
    final open = s.indexOf('(', m.start);
    final close = _matchParen(s, open);
    if (close < 0) continue;
    final params = _splitTop(s.substring(open + 1, close));
    final types = <String?>[];
    var any = false;
    for (final p in params) {
      final pm = RegExp(r'(?:const\s+)?(\w+)\s*\*\s*\w+').firstMatch(p.trim());
      if (pm == null) {
        types.add(null);
      } else {
        types.add(pm[1]);
        any = true;
      }
    }
    if (any) decls[name] = types;
  }
  return decls;
}

String _castDeclaredReceivers(String s) {
  final decls = _pointerParams(s);
  if (decls.isEmpty) return s;
  return _castReceivers(s, decls);
}

String _castReceivers(String s, Map<String, List<String?>> decls) {
  final out = StringBuffer();
  var i = 0;
  var inStr = false;
  while (i < s.length) {
    if (inStr) {
      out.write(s[i]);
      if (s[i] == '\\' && i + 1 < s.length) {
        out.write(s[i + 1]);
        i += 2;
        continue;
      }
      if (s[i] == '"') inStr = false;
      i++;
      continue;
    }
    if (s[i] == '"') {
      inStr = true;
      out.write(s[i]);
      i++;
      continue;
    }
    if (_isIdentStart(s.codeUnitAt(i)) &&
        (i == 0 || !_isIdent(s.codeUnitAt(i - 1)))) {
      final end = _identEnd(s, i);
      final name = s.substring(i, end);
      final types = decls[name];
      var j = end;
      while (j < s.length && s[j] == ' ') j++;
      if (types != null && j < s.length && s[j] == '(' && !_isDeclContext(s, i)) {
        final close = _matchParen(s, j);
        if (close > 0) {
          final inner = _castReceivers(s.substring(j + 1, close), decls);
          final parts = _splitTop(inner);
          var changed = false;
          for (var n = 0; n < parts.length && n < types.length; n++) {
            final ty = types[n];
            if (ty == null) continue;
            final cast = '($ty*)';
            if (parts[n].trimLeft().startsWith(cast)) continue;
            parts[n] = '$cast(${parts[n].trim()})';
            changed = true;
          }
          if (changed || inner != s.substring(j + 1, close)) {
            out.write(name);
            out.write('(');
            out.write(parts.join(','));
            i = close;
            continue;
          }
        }
      }
      out.write(s.substring(i, end));
      i = end;
      continue;
    }
    out.write(s[i]);
    i++;
  }
  return out.toString();
}

String _castVptrSlots(String s) {
  final fields = <String, List<String>>{};
  final structRe = RegExp(r'struct\s+(\w*ClassInfo)\s*\{');
  for (final m in structRe.allMatches(s)) {
    final open = s.indexOf('{', m.start);
    final close = _matchBrace(s, open);
    if (close < 0) continue;
    final types = <String>[];
    final fp = RegExp(
        r'([A-Za-z_][\w\s\*]*)\(\s*\*\s*\w+\s*\)\s*\(([^;]*)\)\s*;');
    for (final f in fp.allMatches(s.substring(open + 1, close))) {
      types.add('${f[1]!.trim()}(*)(${f[2]!.trim()})');
    }
    if (types.isNotEmpty) fields[m[1]!] = types;
  }
  if (fields.isEmpty) return s;
  final out = StringBuffer();
  var i = 0;
  final initRe = RegExp(r'const\s+(\w*ClassInfo)\s+\w+\s*=\s*\{');
  for (final m in initRe.allMatches(s)) {
    if (m.start < i) continue;
    final types = fields[m[1]];
    if (types == null || types.isEmpty) continue;
    final brace = m.end - 1;
    final close = _matchBrace(s, brace);
    if (close < 0) continue;
    final parts = _splitTop(s.substring(brace + 1, close));
    var base = 0;
    if (parts.isNotEmpty && parts.first.trimLeft().startsWith('{')) base = 1;
    for (var n = base; n < parts.length && (n - base) < types.length; n++) {
      final id = RegExp(r'_vptr_wrap_\w+').firstMatch(parts[n]);
      if (id == null) continue;
      parts[n] = '(${types[n - base]})&${id[0]}';
    }
    out.write(s.substring(i, brace + 1));
    out.write(parts.join(','));
    i = close;
  }
  out.write(s.substring(i));
  return out.toString();
}

String _dropMissingInits(String s) {
  final defined = <String>{'StringBuffer_init', 'StringBox_init'};
  for (final m in RegExp(r'\b(\w+_init)\s*\(').allMatches(s)) {
    final open = s.indexOf('(', m.start);
    final close = _matchParen(s, open);
    if (close < 0) continue;
    var k = close + 1;
    while (k < s.length && (s[k] == ' ' || s[k] == '\n' || s[k] == '\t')) k++;
    if (k < s.length && s[k] == '{') defined.add(m[1]!);
  }
  final missing = <String>{};
  for (final m in RegExp(r'\b(\w+_init)\s*\(').allMatches(s)) {
    if (!defined.contains(m[1])) missing.add(m[1]!);
  }
  for (final name in missing) {
    s = _renameCall(s, name, (args) => '(void)($args)');
  }
  return s;
}

final _typeIdRe = RegExp(r'dart2cpp_type_id\(\s*"((?:[^"\\]|\\.)*)"\s*\)');

String _foldTypeIds(String s) {
  return s.replaceAllMapped(_typeIdRe, (m) {
    return '0x${_fnv1a(m[1]!).toRadixString(16)}ULL';
  });
}

BigInt _fnv1a(String text) {
  var h = BigInt.parse('14695981039346656037');
  final prime = BigInt.parse('1099511628211');
  final mask = (BigInt.one << 64) - BigInt.one;
  for (final c in text.codeUnits) {
    h = (h ^ BigInt.from(c & 0xFF)) * prime & mask;
  }
  return h;
}

String _mapKnownGenerics(String s) {
  String rename(String name, String typeArgs) {
    final t = typeArgs.replaceAll(' ', '');
    switch (name) {
      case 'ListClassInfo':
      case 'SetClassInfo':
      case 'MapClassInfo':
        return name;
      case 'List':
        return 'DList';
      case 'Set':
        return 'DSet';
      case 'Map':
        return 'DMap';
      case 'MapEntry':
        return 'DMapEntry';
      case 'Promise':
        return 'Promise';
      case '_gcDestroy':
        return 'gc_destroy_free';
      case '_unboxElem':
        if (t == 'string') return 'dstr_unbox';
        if (t == 'double') return 'd2c_unbox_f64';
        if (t == 'bool') return 'd2c_unbox_bool';
        if (t == 'int64_t' || t == 'int') return 'd2c_unbox_i64';
        return 'd2c_dyn';
      case 'list_at':
        if (t == 'string') return 'dlist_get_str';
        if (t == 'double') return 'dlist_at_f64';
        if (t == 'bool') return 'dlist_at_bool';
        return 'dlist_at_i64';
      case 'map_at_is_null':
        return 'dmap_at_is_null';
      case 'map_at':
        final v = _splitTop(t).last;
        if (v == 'int64_t' || v == 'int') return 'dmap_at_i64';
        if (v == 'double') return 'dmap_at_f64';
        if (v == 'bool') return 'dmap_at_bool';
        if (v == 'string') return 'dmap_at_str';
        return 'dmap_at_obj';
      case 'map_put':
        return 'dmap_put_i64';
      default:
        if (name.startsWith('TypeFunction')) return 'DFn';
        return name;
    }
  }

  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    if (s[i] == '"') {
      final end = _skipString(s, i);
      out.write(s.substring(i, end));
      i = end;
      continue;
    }
    final name = _genericNameAt(s, i);
    if (name != null) {
      var j = i + name.length;
      while (j < s.length && s[j] == ' ') j++;
      if (j < s.length && s[j] == '<') {
        final ang = _matchAngle(s, j);
        if (ang > j) {
          out.write(rename(name, s.substring(j + 1, ang)));
          i = ang + 1;
          continue;
        }
      }
    }
    out.write(s[i]);
    i++;
  }
  return out.toString();
}

String? _genericNameAt(String s, int i) {
  const names = [
    'ListClassInfo',
    'SetClassInfo',
    'MapClassInfo',
    'MapEntry',
    'Promise',
    '_gcDestroy',
    '_unboxElem',
    'map_at_is_null',
    'list_at',
    'map_at',
    'map_put',
    'List',
    'Set',
    'Map',
  ];
  if (i > 0 && _isIdent(s.codeUnitAt(i - 1))) return null;
  for (final name in names) {
    if (s.startsWith(name, i) &&
        (i + name.length >= s.length || !_isIdent(s.codeUnitAt(i + name.length)))) {
      return name;
    }
  }
  if (s.startsWith('TypeFunction', i)) {
    var j = i + 'TypeFunction'.length;
    while (j < s.length && s.codeUnitAt(j) >= 48 && s.codeUnitAt(j) <= 57) j++;
    if (j > i + 'TypeFunction'.length &&
        (j >= s.length || !_isIdent(s.codeUnitAt(j)))) {
      return s.substring(i, j);
    }
  }
  return null;
}

String _stripTemplateClauses(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final start = s.indexOf('template', i);
    if (start < 0) {
      out.write(s.substring(i));
      break;
    }
    final boundary = start == 0 || !_isIdent(s.codeUnitAt(start - 1));
    final after = start + 'template'.length;
    if (!boundary || after >= s.length || s[after] != '<') {
      out.write(s.substring(i, start + 1));
      i = start + 1;
      continue;
    }
    final end = _matchAngle(s, after);
    if (end < 0) {
      out.write(s.substring(i));
      break;
    }
    out.write(s.substring(i, start));
    i = end + 1;
    if (i < s.length && (s[i] == '\n' || s[i] == ' ')) i++;
  }
  return out.toString();
}

/// 删掉标识符后面紧跟的 `<...>`。`i < n` 中间有空格，不会命中。
String _stripGenericArgs(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    if (s[i] == '"') {
      final end = _skipString(s, i);
      out.write(s.substring(i, end));
      i = end;
      continue;
    }
    if (s[i] == '<' && i > 0 && _isIdent(s.codeUnitAt(i - 1))) {
      final end = _matchAngle(s, i);
      if (end > i) {
        i = end + 1;
        continue;
      }
    }
    out.write(s[i]);
    i++;
  }
  return out.toString();
}

String _rewriteCasts(String s) {
  for (final name in ['static_cast', 'reinterpret_cast', 'const_cast']) {
    var guard = 0;
    while (s.contains(name) && guard++ < 4000) {
      final at = s.indexOf(name);
      var i = at + name.length;
      while (i < s.length && s[i] == ' ') i++;
      if (i >= s.length || s[i] != '<') break;
      final ang = _matchAngle(s, i);
      if (ang < 0) break;
      final type = s.substring(i + 1, ang).trim();
      var j = ang + 1;
      while (j < s.length && s[j] == ' ') j++;
      if (j >= s.length || s[j] != '(') break;
      final paren = _matchParen(s, j);
      if (paren < 0) break;
      final expr = s.substring(j + 1, paren);
      s = '${s.substring(0, at)}(($type)($expr))${s.substring(paren + 1)}';
    }
  }
  return s;
}

String _rewriteDynAs(String s) {
  var guard = 0;
  while (s.contains('dynAs') && guard++ < 4000) {
    final at = s.indexOf('dynAs');
    if (at > 0 && _isIdent(s.codeUnitAt(at - 1))) {
      s = '${s.substring(0, at)}d2c_unbox_i64${s.substring(at + 'dynAs'.length)}';
      continue;
    }
    var i = at + 'dynAs'.length;
    while (i < s.length && s[i] == ' ') i++;
    if (i >= s.length || s[i] != '<') {
      s = '${s.substring(0, at)}d2c_unbox_i64${s.substring(at + 5)}';
      continue;
    }
    final ang = _matchAngle(s, i);
    if (ang < 0) break;
    final type = s.substring(i + 1, ang).trim();
    var j = ang + 1;
    while (j < s.length && s[j] == ' ') j++;
    if (j >= s.length || s[j] != '(') break;
    final paren = _matchParen(s, j);
    if (paren < 0) break;
    final expr = s.substring(j + 1, paren);
    final fn = switch (type) {
      'string' => 'dstr_unbox',
      'int64_t' => 'd2c_unbox_i64',
      'double' => 'd2c_unbox_f64',
      'bool' => 'd2c_unbox_bool',
      _ => 'd2c_dyn',
    };
    s = '${s.substring(0, at)}$fn($expr)${s.substring(paren + 1)}';
  }
  return s;
}

String _rewriteBox(String s) {
  var guard = 0;
  while (true) {
    final at = _findCall(s, '_box');
    if (at < 0 || guard++ > 4000) break;
    final open = s.indexOf('(', at);
    final close = _matchParen(s, open);
    if (close < 0) break;
    final expr = s.substring(open + 1, close).trim();
    final flat = expr.replaceAll(' ', '');
    final fn = flat.contains('(int64_t)') || flat.endsWith('LL') || flat.endsWith('LL)')
        ? '_box_i64'
        : flat.contains('(double)')
            ? '_box_f64'
            : flat.contains('(bool)') || flat == 'true' || flat == 'false'
                ? '_box_bool'
                : flat.contains('dstr_') || flat.contains('(string)')
                    ? '_box_str'
                    : '_box_any';
    s = '${s.substring(0, at)}$fn($expr)${s.substring(close + 1)}';
  }
  return s;
}

String _rewriteSimple(String s) {
  s = s.replaceAll('std::move', '');
  s = s.replaceAllMapped(
      RegExp(r'std::exception_ptr\s+([A-Za-z_]\w*)\s*;'),
      (m) => 'int ${m[1]} = 0;');
  s = s.replaceAll('std::exception_ptr', 'int');
  s = s.replaceAll('std::current_exception()', 'g_ex_kind');
  s = s.replaceAllMapped(
      RegExp(r'std::rethrow_exception\s*\([^)]*\)'), (_) => 'dart_rethrow()');
  s = s.replaceAll('nullptr', 'NULL');
  s = s.replaceAll('GC::collect()', 'gc_collect()');
  s = s.replaceAllMapped(
      RegExp(r'GC::reportAlive\s*\('), (_) => 'gc_report_alive(');
  s = s.replaceAllMapped(
      RegExp(r'GC::RootPin\s+\w+\s*\(\s*(\w+)\s*\)\s*;'),
      (m) => 'D2C_PIN(${m[1]});');
  s = _unwrapAllocateLocal(s);
  s = s.replaceAllMapped(
      RegExp(r'\bint\s+(_exc\w*)\s*;'), (m) => 'int ${m[1]} = 0;');
  s = s.replaceAll('_gcEdge', 'd2c_mark_child');
  return s;
}

String _unwrapAllocateLocal(String s) {
  const name = 'GC::allocateLocal';
  var guard = 0;
  while (s.contains(name) && guard++ < 4000) {
    final at = s.indexOf(name);
    final open = s.indexOf('(', at);
    final close = _matchParen(s, open);
    if (close < 0) break;
    final inner = s.substring(open + 1, close);
    s = '${s.substring(0, at)}$inner${s.substring(close + 1)}';
  }
  return s;
}

String _rewriteThrows(String s) {
  // 有专用 kind 的异常只传原始 message，打印前缀由 d2c_ex_text() 按 kind 补。
  const kinds = {
    'DartStateError': 'DART_EX_STATE',
    'DartArgumentError': 'DART_EX_ARGUMENT',
    'ArgumentError': 'DART_EX_ARGUMENT',
    'DartRangeError': 'DART_EX_RANGE',
    'RangeError': 'DART_EX_RANGE',
    'DartFormatException': 'DART_EX_FORMAT',
    'FormatException': 'DART_EX_FORMAT',
  };
  const generic = {
    'DartUnsupportedError': 'UnsupportedError',
    'UnsupportedError': 'UnsupportedError',
    'DartUnimplementedError': 'UnimplementedError',
    'UnimplementedError': 'UnimplementedError',
  };
  for (final name in [...kinds.keys, ...generic.keys]) {
    var guard = 0;
    final key = RegExp('\\bthrow\\s+$name\\s*\\(');
    while (guard++ < 2000) {
      final m = key.firstMatch(s);
      if (m == null) break;
      final open = m.end - 1;
      final close = _matchParen(s, open);
      if (close < 0) break;
      final raw = s.substring(open + 1, close);
      final call = kinds.containsKey(name)
          ? 'dart_throw_kind(${kinds[name]}, $raw)'
          : 'dart_throw_kind(DART_EX_GENERIC, ${_exceptionMessage(generic[name]!, raw)})';
      s = '${s.substring(0, m.start)}$call${s.substring(close + 1)}';
    }
  }
  s = s.replaceAllMapped(RegExp(r'\bthrow\s+\w+\s*;'), (_) => 'dart_rethrow();');
  return _rewriteBareThrows(s);
}

String _exceptionMessage(String typeName, String raw) {
  const prefixes = {
    'DartException': 'Exception: ',
    'Exception': 'Exception: ',
    'StateError': 'Bad state: ',
    'DartStateError': 'Bad state: ',
    'ArgumentError': 'Invalid argument(s): ',
    'RangeError': 'RangeError: ',
    'FormatException': 'FormatException: ',
    'UnsupportedError': 'Unsupported operation: ',
    'UnimplementedError': 'UnimplementedError: ',
  };
  final prefix = prefixes[typeName];
  if (prefix == null) return raw;
  final lit = RegExp(r'^dstr_lit\("((?:\\.|[^"\\])*)"\)$').firstMatch(raw.trim());
  if (lit != null) return 'dstr_lit("$prefix${lit[1]}")';
  return 'dstr_concat2(dstr_lit("$prefix"), dstr_as($raw))';
}

String _rewriteBareThrows(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    if (s.startsWith('throw ', i) && (i == 0 || !_isIdent(s.codeUnitAt(i - 1)))) {
      var j = i + 'throw '.length;
      while (j < s.length && s[j] == ' ') j++;
      final nameEnd = _identEnd(s, j);
      var k = nameEnd;
      while (k < s.length && s[k] == ' ') k++;
      if (k < s.length && s[k] == '(') {
        final close = _matchParen(s, k);
        if (close > k) {
          final name = s.substring(j, nameEnd);
          final raw = s.substring(k + 1, close);
          out.write('dart_throw_kind(DART_EX_GENERIC, ${_exceptionMessage(name, raw)})');
          i = close + 1;
          continue;
        }
      }
    }
    out.write(s[i]);
    i++;
  }
  return out.toString();
}

/// 从最内层 try 开始，改成 setjmp 帧。finally 里的 goto 原样保留。
String _rewriteTry(String s) {
  var guard = 0;
  while (s.contains(RegExp(r'\btry\b')) && guard++ < 2000) {
    final at = _lastTry(s);
    if (at < 0) break;
    var i = at + 3;
    while (i < s.length && s[i] != '{') i++;
    if (i >= s.length) break;
    final bodyEnd = _matchBrace(s, i);
    if (bodyEnd < 0) break;
    final id = guard;
    var body = s.substring(i + 1, bodyEnd);
    body = body.replaceAllMapped(
        RegExp(r'\bgoto\s+(_finally_\d+_cleanup)\s*;'),
        (m) => body.contains('${m[1]}:')
            ? m[0]!
            : '{ g_ex_frame = _fr$id.prev; ${m[0]} }');
    var j = bodyEnd + 1;
    final catches = <_Catch>[];
    while (true) {
      while (j < s.length && ' \n\r\t'.contains(s[j])) j++;
      if (!s.startsWith('catch', j)) break;
      j += 5;
      while (j < s.length && s[j] != '(') j++;
      final specEnd = _matchParen(s, j);
      if (specEnd < 0) break;
      final spec = s.substring(j + 1, specEnd).trim();
      j = specEnd + 1;
      while (j < s.length && s[j] != '{') j++;
      final cEnd = _matchBrace(s, j);
      if (cEnd < 0) break;
      catches.add(_Catch(spec, s.substring(j + 1, cEnd)));
      j = cEnd + 1;
    }
    final buf = StringBuffer()
      ..writeln('{')
      ..writeln('  DExFrame _fr$id;')
      ..writeln('  _fr$id.prev = g_ex_frame;')
      ..writeln('  _fr$id.pins = d2c_pin_depth();')
      ..writeln('  g_ex_frame = &_fr$id;')
      ..writeln('  if (setjmp(_fr$id.buf) == 0) {')
      ..write(body)
      ..writeln('    g_ex_frame = _fr$id.prev;')
      ..writeln('  } else {')
      ..writeln('    g_ex_frame = _fr$id.prev;')
      ..write(_catchChain(catches))
      ..writeln('  }')
      ..writeln('}');
    s = s.substring(0, at) + buf.toString() + s.substring(j);
  }
  return s;
}

var _catchSaveCounter = 0;

String _catchChain(List<_Catch> catches) {
  if (catches.isEmpty) return '    dart_rethrow();\n';
  final buf = StringBuffer();
  var first = true;
  for (final c in catches) {
    final kind = _catchKind(c.spec);
    final name = _catchName(c.spec);
    var body = c.body;
    final rethrowStmt = RegExp(r'\bthrow\s*;');
    final usesMessage = name != null && RegExp('\\b$name\\.message\\b').hasMatch(body);
    if (rethrowStmt.hasMatch(body) || usesMessage) {
      final id = _catchSaveCounter++;
      body = body.replaceAll(rethrowStmt, 'd2c_rethrow_saved(_d2c_exk$id, _d2c_exm$id, _d2c_exo$id);');
      if (name != null) body = body.replaceAll(RegExp('\\b$name\\.message\\b'), '_d2c_exm$id');
      body = 'int _d2c_exk$id = g_ex_kind; string _d2c_exm$id = g_ex_msg; '
          'AnyGC* _d2c_exo$id = d2c_ex_object(); D2C_PIN(_d2c_exo$id);\n$body';
    }
    if (name != null) {
      final objRef = 'd2c_ex_object_of($name)';
      if (body.contains(objRef)) {
        body = 'AnyGC* _d2c_exo_$name = d2c_ex_object();\n${body.replaceAll(objRef, '_d2c_exo_$name')}';
      }
      body = 'string $name = d2c_ex_text();\n$body';
    }
    if (kind == null) {
      buf.writeln(first ? '    {' : '    else {');
      buf.write(body);
      buf.writeln('    }');
      first = false;
      continue;
    }
    buf.writeln(first
        ? '    if (g_ex_kind == $kind) {'
        : '    else if (g_ex_kind == $kind) {');
    buf.write(body);
    buf.writeln('    }');
    first = false;
  }
  if (!catches.any((c) => _catchKind(c.spec) == null)) {
    buf.writeln('    else dart_rethrow();');
  }
  return buf.toString();
}

String? _catchKind(String spec) {
  const kinds = {
    'DartStateError': 'DART_EX_STATE',
    'ArgumentError': 'DART_EX_ARGUMENT',
    'RangeError': 'DART_EX_RANGE',
    'FormatException': 'DART_EX_FORMAT',
  };
  for (final e in kinds.entries) {
    if (spec.contains(e.key)) return e.value;
  }
  if (spec.contains('...')) return null;
  return null;
}

String? _catchName(String spec) {
  final m = RegExp(r'(\w+)\s*$').firstMatch(spec.replaceAll('&', ' '));
  if (m == null || m[1] == '...') return null;
  const types = {
    'DartStateError',
    'ArgumentError',
    'RangeError',
    'FormatException',
    'const',
  };
  if (types.contains(m[1])) return null;
  return m[1];
}

int _lastTry(String s) {
  var at = -1;
  var i = 0;
  while (i < s.length) {
    if (s[i] == '"') {
      i = _skipString(s, i);
      continue;
    }
    if (s.startsWith('try', i) &&
        (i == 0 || !_isIdent(s.codeUnitAt(i - 1))) &&
        (i + 3 >= s.length || !_isIdent(s.codeUnitAt(i + 3)))) {
      at = i;
    }
    i++;
  }
  return at;
}

/// `([&](params) { body })()` 和 `[cap](params) -> T { body }` 收成语句表达式。
String _rewriteLambdas(String s) {
  var guard = 0;
  while (guard++ < 4000) {
    final at = _findLambdaStart(s);
    if (at < 0) break;
    final next = _takeLambda(s, at);
    if (next == null) break;
    s = next;
  }
  return s;
}

/// 返回最后一个 lambda 头：它的体内不会再含 lambda，所以 return 一定属于它自己。
int _findLambdaStart(String s) {
  var last = -1;
  var inStr = false;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (inStr) {
      if (c == '\\') {
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      continue;
    }
    if (c == '[' &&
        (i == 0 || !_isIdent(s.codeUnitAt(i - 1))) &&
        _lambdaHead(s, i)) {
      last = i;
    }
  }
  return last;
}

var _lambdaExitCounter = 0;

/// 体内只有尾部一个 return 时直接取值；否则用结果变量 + 局部 goto，
/// 并恢复进入时的异常帧（体内 try 帧已被展开成 setjmp）。
String _lambdaBodyToStmtExpr(String body, String? retType) {
  final returns = RegExp(r'\breturn\b').allMatches(body).toList();
  final trimmed = body.trimRight();
  final tailOnly = returns.length == 1 &&
      RegExp(r'\breturn\s+[^;]*;$').hasMatch(trimmed) &&
      !trimmed.substring(returns.first.start).contains('}');
  if (returns.isEmpty || tailOnly || (retType == null && returns.length == 1)) {
    body = body.replaceAllMapped(RegExp(r'\breturn\s+([^;]*);'), (m) => '(${m[1]});');
    return body.replaceAll(RegExp(r'\breturn\s*;'), '');
  }
  final id = _lambdaExitCounter++;
  final isVoid = retType == null || retType == 'void';
  final exit = '_d2c_lx$id';
  body = body.replaceAll(RegExp(r'\breturn\s*;'), '{ g_ex_frame = _d2c_lf$id; goto $exit; }');
  body = body.replaceAllMapped(RegExp(r'\breturn\s+([^;]*);'),
      (m) => '{ _d2c_lr$id = (${m[1]}); g_ex_frame = _d2c_lf$id; goto $exit; }');
  final decl = isVoid ? '' : '$retType _d2c_lr$id; ';
  return ' DExFrame* _d2c_lf$id = g_ex_frame; $decl{ $body } $exit:; ${isVoid ? '' : '_d2c_lr$id; '}';
}

bool _lambdaHead(String s, int bracket) {
  final closeBr = _match(s, bracket, '[', ']');
  if (closeBr < 0) return false;
  var i = closeBr + 1;
  while (i < s.length && (s[i] == ' ' || s[i] == '\n')) i++;
  if (i < s.length && s[i] == '{') return true;
  if (i >= s.length || s[i] != '(') return false;
  final closeParen = _matchParen(s, i);
  if (closeParen < 0) return false;
  i = closeParen + 1;
  while (i < s.length && (s[i] == ' ' || s[i] == '\n')) i++;
  if (s.startsWith('mutable', i)) {
    i += 'mutable'.length;
    while (i < s.length && (s[i] == ' ' || s[i] == '\n')) i++;
  }
  if (i + 1 < s.length && s[i] == '-' && s[i + 1] == '>') {
    while (i < s.length && s[i] != '{') i++;
  }
  return i < s.length && s[i] == '{';
}

String? _takeLambda(String s, int bracket) {
  if (!_lambdaHead(s, bracket)) return null;
  final closeBr = _match(s, bracket, '[', ']');
  var i = closeBr + 1;
  while (i < s.length && (s[i] == ' ' || s[i] == '\n')) i++;
  var params = '';
  if (i < s.length && s[i] == '(') {
    final closeParen = _matchParen(s, i);
    params = s.substring(i + 1, closeParen);
    i = closeParen + 1;
  }
  while (i < s.length && (s[i] == ' ' || s[i] == '\n')) i++;
  if (s.startsWith('mutable', i)) {
    i += 'mutable'.length;
    while (i < s.length && (s[i] == ' ' || s[i] == '\n')) i++;
  }
  String? retType;
  if (i + 1 < s.length && s[i] == '-' && s[i + 1] == '>') {
    final typeStart = i + 2;
    while (i < s.length && s[i] != '{') i++;
    retType = s.substring(typeStart, i).trim();
    if (retType.isEmpty) retType = null;
  }
  final closeBrace = _matchBrace(s, i);
  if (closeBrace < 0) return null;
  var body = _lambdaBodyToStmtExpr(s.substring(i + 1, closeBrace), retType);
  var start = bracket;
  var end = closeBrace + 1;
  var args = '';
  var k = end;
  while (k < s.length && (s[k] == ' ' || s[k] == '\n')) k++;
  if (start > 0 && s[start - 1] == '(' && k < s.length && s[k] == ')') {
    start -= 1;
    k++;
    while (k < s.length && (s[k] == ' ' || s[k] == '\n')) k++;
  }
  if (k < s.length && s[k] == '(') {
    final call = _matchParen(s, k);
    if (call > 0) {
      args = s.substring(k + 1, call);
      end = call + 1;
    }
  }
  body = _bindLambdaParams(params, args) + body;
  var pre = start;
  while (pre > 0 && (s[pre - 1] == ' ' || s[pre - 1] == '\n')) pre--;
  const wrap = 'std_function';
  if (pre >= wrap.length && s.substring(pre - wrap.length, pre) == wrap) {
    var q = pre;
    while (q < start && (s[q] == ' ' || s[q] == '\n')) q++;
    if (q < start && s[q] == '(') {
      start = pre - wrap.length;
      var r = end;
      while (r < s.length && (s[r] == ' ' || s[r] == '\n')) r++;
      if (r < s.length && s[r] == ')') end = r + 1;
    }
  }
  return '${s.substring(0, start)}({$body})${s.substring(end)}';
}

String _rewriteInheritedStructs(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final at = s.indexOf('struct ', i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    out.write(s.substring(i, at));
    final nameStart = at + 'struct '.length;
    final nameEnd = _identEnd(s, nameStart);
    if (nameEnd == nameStart) {
      out.write('struct ');
      i = nameStart;
      continue;
    }
    final name = s.substring(nameStart, nameEnd);
    var j = nameEnd;
    while (j < s.length && s[j] == ' ') j++;
    if (j >= s.length || s[j] != ':') {
      out.write(s.substring(at, nameEnd));
      i = nameEnd;
      continue;
    }
    j++;
    final brace = s.indexOf('{', j);
    if (brace < 0) {
      out.write(s.substring(at));
      break;
    }
    final bases = s.substring(j, brace).trim();
    final close = _matchBrace(s, brace);
    if (close < 0) {
      out.write(s.substring(at));
      break;
    }
    final body = s.substring(brace + 1, close);
    out.write(_lowerStruct(name, bases, body));
    i = close + 1;
    if (i < s.length && s[i] == ';') i++;
  }
  return out.toString();
}

String _lowerStruct(String name, String bases, String body) {
  final flatClassInfo = bases.contains('ClassInfo');
  final anygcName = body.contains(RegExp(r'\bbase\s*[{;]')) ? 'anygc' : 'base';
  final baseField = flatClassInfo
      ? 'D2C_CI_CORE;'
      : bases.contains('TypeFunction') || bases.contains('DFn') || bases == 'AnyGC'
          ? 'AnyGC $anygcName;\n    D2CFnPtr fnPtr;'
          : '${bases.split(',').first.trim()} base;';
  if (body.trim().isEmpty && flatClassInfo) {
    return 'typedef ClassInfo $name;\n';
  }
  if (body.trim().isEmpty) {
    return 'typedef struct $name { $baseField } $name;\n';
  }
  final fields = StringBuffer();
  final funcs = StringBuffer();
  final inits = StringBuffer();
  final methodNames = <String>[];
  final members = _splitMembers(body);
  for (final raw in members) {
    final m = raw.trim();
    if (m.isEmpty) continue;
    if (m.startsWith('static ') && !m.contains('{')) continue;
    if (flatClassInfo &&
        !m.contains('{') &&
        RegExp(r'\b(toString|get_length|get_isEmpty|get_isNotEmpty|contains|get_iterator)\b')
            .hasMatch(m)) {
      continue;
    }
    final ctor = _takeFunction(m, name);
    if (ctor != null) {
      inits.writeln(ctor);
      continue;
    }
    if (m.contains('{') && m.contains('(')) {
      final fn = _methodToFunction(name, m);
      funcs.writeln(fn);
      final mm = RegExp(r'\s(\w+)\s*\(').firstMatch(fn);
      if (mm != null) methodNames.add(mm[1]!.replaceFirst('${name}_', ''));
    } else {
      fields.writeln('    ${m.endsWith(';') ? m : '$m;'}');
    }
  }
  var funcText = funcs.toString();
  var initText = inits.toString();
  for (final method in methodNames) {
    final re = RegExp('\\b$method\\b');
    funcText = funcText.replaceAll(re, '${name}_$method');
    initText = initText.replaceAll(re, '${name}_$method');
  }
  if (anygcName != 'base') {
    funcText = funcText.replaceAll('->base.', '->anygc.');
    initText = initText.replaceAll('->base.', '->anygc.');
  }
  // extern：C 里只是声明，C++ 里才不会把无初始化的 const 当成一次定义。
  final prelude = initText.contains('_classInfo')
      ? 'extern const ${name}ClassInfo ${name}_classInfo;\n'
      : '';
  return '''
typedef struct $name $name;
struct $name {
    $baseField
$fields};
$funcText
$prelude$initText
''';
}

String? _takeFunction(String m, String name) {
  final head = RegExp('^$name\\s*\\(');
  if (!head.hasMatch(m)) return null;
  final open = m.indexOf('(');
  final close = _matchParen(m, open);
  if (close < 0) return null;
  final params = m.substring(open + 1, close);
  var rest = m.substring(close + 1).trim();
  final inits = <String>[];
  if (rest.startsWith(':')) {
    final brace = rest.indexOf('{');
    final list = rest.substring(1, brace < 0 ? rest.length : brace);
    inits.addAll(list.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty));
    rest = brace < 0 ? '' : rest.substring(brace);
  }
  final body = rest.startsWith('{') ? rest.substring(1, rest.length - 1) : rest;
  final assigns = StringBuffer();
  for (final init in inits) {
    final p = init.indexOf('(');
    if (p < 0) continue;
    final field = init.substring(0, p).trim();
    final argEnd = _matchParen(init, p);
    final arg = init.substring(p + 1, argEnd);
    assigns.writeln('    self->$field = $arg;');
  }
  var rewritten = body
      .replaceAll('this->fnPtr', 'self->fnPtr')
      .replaceAll('AnyGC::_classInfo', 'self->base.classInfo')
      .replaceAll('&_trampoline', '(D2CFnPtr)&${name}__trampoline')
      .replaceAll('&_classInfo', '&${name}_classInfo');
  return '''
void ${name}_init($name* self${params.trim().isEmpty ? '' : ', $params'}) {
$assigns    $rewritten
}
''';
}

String _methodToFunction(String struct, String m) {
  var text = m.trim();
  final isStatic = text.startsWith('static ');
  if (isStatic) text = text.substring('static '.length).trim();
  final open = text.indexOf('(');
  if (open < 0) return '/* $text */';
  final retAndName = text.substring(0, open).trim();
  final sp = retAndName.lastIndexOf(' ');
  final ret = sp < 0 ? 'void' : retAndName.substring(0, sp).trim();
  var method = sp < 0 ? retAndName : retAndName.substring(sp + 1).trim();
  if (method.startsWith('*')) method = method.substring(1);
  final close = _matchParen(text, open);
  if (close < 0) return '/* $text */';
  final params = text.substring(open + 1, close).trim();
  var rest = text.substring(close + 1).trim();
  rest = rest.replaceFirst(RegExp(r'^const\s*'), '');
  if (!rest.startsWith('{')) return '/* $text */';
  var body = rest.substring(1, rest.length - 1);
  var sig = params;
  if (sig.trim().isEmpty && (body.contains('_name') || body.contains('_index'))) {
    sig = '$struct* self';
    body = body.replaceAll('_name', 'self->_name').replaceAll('_index', 'self->_index');
  }
  body = body.replaceAllMapped(
      RegExp(r'"((?:[^"\\]|\\.)*)"\s*\+\s*([A-Za-z_][\w>\-]*)'),
      (m) => 'dstr_concat2(dstr_lit("${m[1]}"), ${m[2]})');
  final fn = '${struct}_$method';
  return '''
$ret $fn($sig) {
$body
}
''';
}

List<String> _splitMembers(String body) {
  final members = <String>[];
  final buf = StringBuffer();
  var depthParen = 0;
  var depthBrace = 0;
  var inStr = false;
  for (var i = 0; i < body.length; i++) {
    final c = body[i];
    if (inStr) {
      buf.write(c);
      if (c == '\\' && i + 1 < body.length) {
        buf.write(body[i + 1]);
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      buf.write(c);
      continue;
    }
    if (c == '(') depthParen++;
    if (c == ')') depthParen--;
    if (c == '{') depthBrace++;
    if (c == '}') depthBrace--;
    if (c == ';' && depthParen == 0 && depthBrace == 0) {
      buf.write(c);
      members.add(buf.toString());
      buf.clear();
      continue;
    }
    if (c == '}' && depthBrace == 0 && depthParen == 0) {
      buf.write(c);
      members.add(buf.toString());
      buf.clear();
      continue;
    }
    buf.write(c);
  }
  if (buf.toString().trim().isNotEmpty) members.add(buf.toString());
  return members;
}

/// `make_X() { X ci = {0}; ci.f = v; return ci; }` 收成文件作用域常量。
String _rewriteMakeFunctions(String s) {
  final made = <String, String>{};
  final re = RegExp(
      r'(?:inline\s+)?(?:constexpr\s+)?(\w+)\s+make_(\w+)\s*\(\s*\)\s*\{([\s\S]*?)\n\}');
  s = s.replaceAllMapped(re, (m) {
    final fields = <String>[];
    for (final line in m[3]!.split('\n')) {
      final a = RegExp(r'ci\.(\w+)\s*=\s*(.+);').firstMatch(line.trim());
      if (a != null) {
      const core = {
        'typeId',
        'typeName',
        '_parent',
        'parent',
        'destroy',
        'inherits',
        'gcMark',
        'get_length',
        'get_isEmpty',
        'get_isNotEmpty',
        'toString',
        'contains',
        'get_iterator',
      };
      final type = m[1]!;
      final nested = RegExp('struct $type \\{\\s*ClassInfo base;').hasMatch(s);
      var field = a[1]!;
      if (field == '_parent') field = 'parent';
      final slot = nested && core.contains(field) ? '.base.$field' : '.$field';
      fields.add('$slot = ${a[2]}');
    }
    }
    if (fields.isEmpty) return m[0]!;
    made[m[2]!] = fields.join(', ');
    return '';
  });
  s = s.replaceAllMapped(
      RegExp(
          r'(?:inline\s+)?(?:constexpr\s+)?(?:static\s+)?(?:const\s+)?(\w+)\s+(\w+)::_classInfo\s*=\s*make_(\w+)\s*\(\s*\)\s*;'),
      (m) {
    final fields = made[m[3]!];
    if (fields == null) return m[0]!;
    return 'extern const ${m[1]} ${m[2]}_classInfo = { $fields };';
  });
  s = s.replaceAllMapped(RegExp(r'\bmake_(\w+)\s*\(\s*\)'), (m) {
    final fields = made[m[1]!];
    if (fields == null) return m[0]!;
    return '{ $fields }';
  });
  s = s.replaceAllMapped(
      RegExp(r'\(\(decltype\(ci\.\w+\)\)\(([^()]*)\)\)'), (m) => m[1]!);
  s = s.replaceAll('decltype', '__typeof__');
  return s;
}

String _rewriteNew(String s) {
  var guard = 0;
  while (s.contains(RegExp(r'\bnew\s+')) && guard++ < 4000) {
    final m = RegExp(r'\bnew\s+').firstMatch(s);
    if (m == null) break;
    var i = m.end;
    final nameEnd = _identEnd(s, i);
    final name = s.substring(i, nameEnd);
    i = nameEnd;
    while (i < s.length && s[i] == ' ') i++;
    if (i >= s.length || s[i] != '(') {
      s = '${s.substring(0, m.start)}$name${s.substring(i)}';
      continue;
    }
    final close = _matchParen(s, i);
    if (close < 0) break;
    final args = s.substring(i + 1, close).trim();
    String repl;
    switch (name) {
      case 'List':
      case 'DList':
        final init = args.startsWith('{') && args.endsWith('}') ? args.substring(1, args.length - 1).trim() : '';
        if (init.isEmpty) {
          repl = 'dlist_new()';
        } else {
          final elems = _splitTop(init).map((e) => 'd2c_as_dval(${e.trim()})').toList();
          repl = 'dlist_of(${elems.length}, (DVal[]){${elems.join(', ')}})';
        }
      case 'Set':
      case 'DSet':
        repl = 'dset_new()';
      case 'Map':
      case 'DMap':
        repl = 'dmap_new()';
      case 'IntBox':
        repl = 'int_box_new($args)';
      case 'DoubleBox':
        repl = 'double_box_new($args)';
      case 'BoolBox':
        repl = 'bool_box_new($args)';
      case 'Promise':
        repl = 'promise_new()';
      case 'StringBuffer':
        repl = 'StringBuffer_init((StringBuffer*)gc_alloc(sizeof(StringBuffer), &StringBuffer_classInfo))';
      case 'RegExp':
        repl = 'dregexp_new($args)';
      case 'MapEntry':
      case 'DMapEntry':
        final parts = _splitTop(args);
        final key = parts.isNotEmpty ? _asDval(parts[0]) : 'dval_null()';
        final value = parts.length > 1 ? _asDval(parts[1]) : 'dval_null()';
        repl = 'dmap_entry($key, $value)';
      default:
        final call = args.isEmpty ? 'self' : 'self, $args';
        repl = '({ $name* self = ($name*)gc_alloc(sizeof($name), (const ClassInfo*)&${name}_classInfo); ${name}_init($call); self; })';
    }
    s = s.substring(0, m.start) + repl + s.substring(close + 1);
  }
  return s;
}

String _rewriteAuto(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    if (s.startsWith('auto', i) && (i == 0 || !_isIdent(s.codeUnitAt(i - 1)))) {
      var j = i + 4;
      while (j < s.length && ' \n*&'.contains(s[j])) j++;
      final nameAt = j;
      final nameEnd = _identEnd(s, nameAt);
      if (nameEnd > nameAt) {
        var k = nameEnd;
        while (k < s.length && s[k] == ' ') k++;
        if (k < s.length && s[k] == '=') {
          k++;
          while (k < s.length && s[k] == ' ') k++;
          final semi = _stmtEnd(s, k);
          if (semi > k) {
            final expr = s.substring(k, semi).trim();
            out.write('__typeof__($expr) ${s.substring(nameAt, nameEnd)} = $expr');
            i = semi;
            continue;
          }
        }
      }
    }
    out.write(s[i]);
    i++;
  }
  return out.toString();
}

String _stripCppKeywords(String s) {
  s = s.replaceAll(RegExp(r'\bif\s+constexpr\b'), 'if');
  s = s.replaceAll(RegExp(r'\bconstexpr\b'), '');
  s = s.replaceAll(RegExp(r'\binline\b'), '');
  s = s.replaceAll(RegExp(r'\bexplicit\b'), '');
  s = s.replaceAll(RegExp(r'\btypename\b'), '');
  s = s.replaceAll(RegExp(r'\bnoexcept\b'), '');
  s = s.replaceAll(RegExp(r'\bvirtual\b'), '');
  s = s.replaceAll(RegExp(r'\boverride\b'), '');
  return s;
}

String _rewriteToString(String s) {
  const key = '.toString()';
  var guard = 0;
  while (s.contains(key) && guard++ < 4000) {
    final at = s.indexOf(key);
    final recv = _scanReceiver(s, at);
    final expr = s.substring(recv, at);
    s = '${s.substring(0, recv)}d2c_to_string($expr)${s.substring(at + key.length)}';
  }
  return s;
}

String _rewriteStorage(String s) {
  s = _replaceCallSuffix(s, '->_data->_storage.size()', 'dcoll_length');
  s = _replaceCallSuffix(s, '->_keys->_storage.size()', 'dcoll_length');
  s = _replaceCallSuffix(s, '->_storage.size()', 'dcoll_length');
  s = s.replaceAll('->_data->_storage.empty()', ' == NULL');
  s = s.replaceAll('->_storage.empty()', ' == NULL');
  s = s.replaceAll('->_data->_storage.data()', '');
  s = s.replaceAll('->_storage.data()', '');
  s = _replaceMethod(s, '->_data->_storage.push_back', 'dlist_push_box');
  s = _replaceMethod(s, '->_storage.push_back', 'dlist_push_box');
  s = _replaceMethod(s, '->_data->_storage.clear', 'dlist_clear');
  s = _replaceMethod(s, '->_storage.clear', 'dlist_clear');
  return s;
}

String _replaceCallSuffix(String s, String suffix, String fn) {
  var guard = 0;
  while (s.contains(suffix) && guard++ < 4000) {
    final at = s.indexOf(suffix);
    final recv = _scanReceiver(s, at);
    s = '${s.substring(0, recv)}\$fn((AnyGC*)(${s.substring(recv, at)}))${s.substring(at + suffix.length)}'
        .replaceFirst(r'$fn', fn);
  }
  return s;
}

String _replaceMethod(String s, String method, String fn) {
  var guard = 0;
  while (s.contains(method) && guard++ < 4000) {
    final at = s.indexOf(method);
    final open = s.indexOf('(', at);
    final close = _matchParen(s, open);
    if (close < 0) break;
    final recv = _scanReceiver(s, at);
    final args = s.substring(open + 1, close);
    s = '${s.substring(0, recv)}$fn((DList*)(${s.substring(recv, at)})${args.trim().isEmpty ? '' : ', $args'})${s.substring(close + 1)}';
  }
  return s;
}

int _scanReceiver(String s, int at) {
  var i = at - 1;
  var depth = 0;
  while (i >= 0) {
    final c = s[i];
    if (c == ')') depth++;
    if (c == '(') {
      if (depth == 0) return i + 1;
      depth--;
    }
    if (depth == 0 && (c == ',' || c == ';' || c == '=' || c == '\n' || c == '{' || c == '}' || c == ' ' || c == '\t')) {
      return i + 1;
    }
    if (depth == 0 && (c == '<' || c == '+' || c == '*' || c == '/' || c == '%' || c == '&' || c == '|' || c == '?' || c == ':' || c == '!')) {
      return i + 1;
    }
    if (depth == 0 && c == '>' && !(i > 0 && s[i - 1] == '-')) return i + 1;
    if (depth == 0 && c == '-' && !(i + 1 < s.length && s[i + 1] == '>')) return i + 1;
    i--;
  }
  return 0;
}

/// C++ 的静态字段访问器返回 `T&`，`counter()++` 能改到存储本身；
/// C 没有引用，改成返回 `T*`，每个使用点解引用。
String _staticRefAccessors(String s) {
  const mark = '__d2c_static_decl_';
  s = s.replaceAllMapped(
      RegExp(r'\b([A-Za-z_]\w*(?:\s*\*+)?)\s*&\s*dart2cpp_static_(\w+)\s*\(\s*\)'),
      (m) => '${m[1]}* $mark${m[2]}()');
  final def = RegExp('$mark\\w+\\(\\)\\s*\\{');
  var from = 0;
  while (true) {
    final m = def.firstMatch(s.substring(from));
    if (m == null) break;
    final open = from + m.end - 1;
    final close = _matchBrace(s, open);
    if (close < 0) break;
    final body = s.substring(open, close).replaceAll(RegExp(r'\breturn\s+value\s*;'), 'return &value;');
    s = s.substring(0, open) + body + s.substring(close);
    from = open + body.length;
  }
  s = s.replaceAllMapped(
      RegExp(r'\bdart2cpp_static_(\w+)\s*\(\s*\)'),
      (m) => '(*dart2cpp_static_${m[1]}())');
  return s.replaceAll(mark, 'dart2cpp_static_');
}

String _rewriteTrace(String s) {
  final out = StringBuffer();
  const assign = 'dart2cpp_static_trace()';
  var i = 0;
  while (i < s.length) {
    if (s.startsWith(assign, i)) {
      var j = i + assign.length;
      while (j < s.length && s[j] == ' ') j++;
      if (j < s.length && s[j] == '=') {
        j++;
        while (j < s.length && s[j] == ' ') j++;
        final semi = _stmtEnd(s, j);
        if (semi > j) {
          final arg = s.substring(j, semi).replaceAll(
              'dart2cpp_static_trace()', 'd2c_trace_get()');
          out.write('d2c_trace_set($arg)');
          i = semi;
          continue;
        }
      }
      out.write('d2c_trace_get()');
      i += assign.length;
      continue;
    }
    out.write(s[i]);
    i++;
  }
  return out.toString();
}

/// 只在字符串 / 字符字面量之外做替换。
String _replaceInCode(String s, RegExp re, String replacement) {
  final out = StringBuffer();
  var code = 0;
  var i = 0;
  while (i < s.length) {
    final c = s[i];
    if (c != '"' && c != "'") {
      i++;
      continue;
    }
    out.write(s.substring(code, i).replaceAll(re, replacement));
    final start = i++;
    while (i < s.length && s[i] != c) {
      if (s[i] == '\\') i++;
      i++;
    }
    i = i < s.length ? i + 1 : s.length;
    out.write(s.substring(start, i));
    code = i;
  }
  out.write(s.substring(code).replaceAll(re, replacement));
  return out.toString();
}

String _rewriteColons(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final c = s[i];
    if (c == '"' || c == "'") {
      final start = i++;
      while (i < s.length && s[i] != c) {
        if (s[i] == '\\') i++;
        i++;
      }
      i++;
      out.write(s.substring(start, i > s.length ? s.length : i));
      continue;
    }
    if (s.startsWith('::_classInfo', i)) {
      out.write('_classInfo');
      i += '::_classInfo'.length;
      continue;
    }
    if (s.startsWith('::', i)) {
      out.write('_');
      i += 2;
      continue;
    }
    out.write(c);
    i++;
  }
  return out.toString();
}

String _rewriteDefaultArgs(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    if (s[i] == '"' ) {
      final end = _skipString(s, i);
      out.write(s.substring(i, end));
      i = end;
      continue;
    }
    if (s[i] == '(' && _isParamList(s, i)) {
      final close = _matchParen(s, i);
      if (close > i) {
        out.write('(${_stripDefaults(s.substring(i + 1, close))})');
        i = close + 1;
        continue;
      }
    }
    out.write(s[i]);
    i++;
  }
  return out.toString();
}

bool _isParamList(String s, int open) {
  var i = open - 1;
  while (i >= 0 && s[i] == ' ') i--;
  if (i < 0 || !_isIdent(s.codeUnitAt(i))) return false;
  final end = i + 1;
  while (i >= 0 && _isIdent(s.codeUnitAt(i))) i--;
  final name = s.substring(i + 1, end);
  const skip = {'if', 'while', 'for', 'switch', 'return', 'sizeof', 'catch'};
  return !skip.contains(name);
}

String _stripDefaults(String params) {
  final out = StringBuffer();
  var depth = 0;
  var inStr = false;
  for (var i = 0; i < params.length; i++) {
    final c = params[i];
    if (inStr) {
      out.write(c);
      if (c == '\\' && i + 1 < params.length) {
        out.write(params[i + 1]);
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      out.write(c);
      continue;
    }
    if (c == '(' || c == '{') depth++;
    if ((c == ')' || c == '}') && depth > 0) depth--;
    final prev = i == 0 ? '' : params[i - 1];
    final next = i + 1 < params.length ? params[i + 1] : '';
    if (c == '=' &&
        depth == 0 &&
        prev != '=' &&
        prev != '!' &&
        prev != '<' &&
        prev != '>' &&
        next != '=') {
      i++;
      var nested = 0;
      while (i < params.length) {
        final d = params[i];
        if (d == '"' ) {
          i = _skipString(params, i);
          continue;
        }
        if (d == '(' || d == '{') nested++;
        if ((d == ')' || d == '}') && nested > 0) nested--;
        if (nested == 0 && (d == ',' || d == ')')) break;
        i++;
      }
      if (i < params.length && params[i] == ',') out.write(',');
      continue;
    }
    out.write(c);
  }
  return out.toString();
}

String _rewriteBraceInit(String s) {
  s = s.replaceAllMapped(
      RegExp(r'(return|=(?!=)|\(|,)\s*([A-Za-z_]\w*)\s*\{\s*\}'),
      (m) => '${m[1]} (${m[2]}){0}');
  s = s.replaceAllMapped(RegExp(r'\b([A-Za-z_]\w*)\s*\{\s*\}'), (m) => '${m[1]}');
  s = s.replaceAllMapped(
      RegExp(r'\b([A-Za-z_]\w*)\s*\{\s*(?:false|true|0|NULL)\s*\}'), (m) => '${m[1]}');
  return s;
}

String _rewriteCollectionHelpers(String s) {
  s = s.replaceAll('->AnyGC_classInfo', '->classInfo');
  s = _renameCall(s, '_boxElem', (args) => '(AnyGC*)($args)');
  s = _renameCall(s, 'DList_from', (args) => '((DList*)d2c_list_copy((AnyGC*)($args)))');
  s = _renameCall(s, 'DMap_empty', (_) => 'dmap_new()');
  s = _renameCall(s, 'mapOf', (args) {
    final inner = args.trim();
    if (inner.startsWith('{') && inner.endsWith('}')) {
      final body = inner.substring(1, inner.length - 1).trim();
      if (body.isEmpty) return 'dmap_new()';
      final n = _topLevelCommas(body) + 1;
      return 'dmap_of($n, (AnyGC*[]){$body})';
    }
    return 'dmap_of(1, (AnyGC*[]){$inner})';
  });
  return s;
}

int _topLevelCommas(String s) {
  var n = 0;
  var depth = 0;
  var inStr = false;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (inStr) {
      if (c == '\\') {
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      continue;
    }
    if (c == '(' || c == '{' || c == '[') depth++;
    if (c == ')' || c == '}' || c == ']') depth--;
    if (c == ',' && depth == 0) n++;
  }
  return n;
}

String _renameCall(String s, String name, String Function(String args) build) {
  var guard = 0;
  while (guard++ < 4000) {
    final at = _findCall(s, name);
    if (at < 0) break;
    final open = s.indexOf('(', at);
    final close = _matchParen(s, open);
    if (close < 0) break;
    s = s.substring(0, at) + build(s.substring(open + 1, close)) + s.substring(close + 1);
  }
  return s;
}

/// C++ 里 reduce 按元素类型返回，C 虚表统一返回 AnyGC*。
List<String> _splitTop(String s) {
  final parts = <String>[];
  final buf = StringBuffer();
  var depth = 0;
  var inStr = false;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (inStr) {
      buf.write(c);
      if (c == '\\' && i + 1 < s.length) {
        buf.write(s[i + 1]);
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      buf.write(c);
      continue;
    }
    if (c == '(' || c == '{' || c == '[') depth++;
    if (c == ')' || c == '}' || c == ']') depth--;
    if (c == ',' && depth == 0) {
      parts.add(buf.toString().trim());
      buf.clear();
      continue;
    }
    buf.write(c);
  }
  if (buf.toString().trim().isNotEmpty) parts.add(buf.toString().trim());
  return parts;
}

String _asDval(String expr) {
  if (expr.trim().startsWith('dval_')) return expr;
  return 'd2c_as_dval($expr)';
}

String _unboxReduce(String s) {
  final out = StringBuffer();
  var i = 0;
  var inStr = false;
  while (i < s.length) {
    final boundary = i == 0 || !_isIdent(s.codeUnitAt(i - 1));
    if (!inStr && boundary && s.startsWith('int64_t ', i)) {
      final semi = _stmtEnd(s, i);
      if (semi > i) {
        var stmt = s.substring(i, semi);
        final singleStmt = !stmt.contains('{') && !stmt.contains('}');
        if (singleStmt && stmt.contains('->reduce(') && !stmt.contains('d2c_unbox_i64')) {
          final eq = stmt.indexOf('=');
          if (eq > 0) {
            final lhs = stmt.substring(0, eq + 1);
            final rhs = stmt.substring(eq + 1);
            stmt = '$lhs d2c_unbox_i64($rhs)';
          }
        }
        out.write(stmt);
        i = semi;
        continue;
      }
    }
    final c = s[i];
    if (inStr) {
      out.write(c);
      if (c == '\\' && i + 1 < s.length) {
        out.write(s[i + 1]);
        i += 2;
        continue;
      }
      if (c == '"') inStr = false;
      i++;
      continue;
    }
    if (c == '"') inStr = true;
    out.write(c);
    i++;
  }
  return out.toString();
}

int _stmtEnd(String s, int from) {
  var depth = 0;
  var inStr = false;
  for (var i = from; i < s.length; i++) {
    final c = s[i];
    if (inStr) {
      if (c == '\\') {
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      continue;
    }
    if (c == '(' || c == '{') depth++;
    if (c == ')' || c == '}') depth--;
    if (c == ';' && depth == 0) return i;
  }
  return -1;
}

String _finishC(String s) {
  s = _hoistTypedefs(s);
  s = s.replaceAll('string("', 'dstr_lit("');
  s = s.replaceAllMapped(
      RegExp(r'dart_str\("((?:[^"\\]|\\.)*)"\)'), (m) => 'dstr_lit("${m[1]}")');
  s = s.replaceAll(RegExp(r'\bTypeFunction\b'), 'DFn');
  s = s.replaceAll(RegExp(r'(?<![=)])\{(?:0|NULL|"")\}(?=\s*;)'), '');
  s = s.replaceAll('GC_allocateGlobal', 'gc_allocate_global');
  s = s.replaceAll('GC_allocateLocal', '');
  s = _dropFileScopeStmtExpr(s);
  s = s.replaceAll(RegExp(r'\)\s*=\s*NULL'), ')');
  s = _stripDataStatic(s);
  s = s.replaceAll(RegExp(r'typedef PromiseValue Promise;\n'), '');
  s = s.replaceAll(RegExp(r'^[ \t]*DVal sm_await\([^;\n]*\);\r?\n', multiLine: true), '');
  s = s.replaceAllMapped(RegExp(r'\b([A-Za-z_]\w*)\s*\*\s*&'), (m) => '${m[1]}*');
  s = s.replaceAllMapped(
      RegExp(
          r'(^|[(,;\n])(\s*(?:const\s+)?)([A-Za-z_]\w*)\s*&\s*(?=[A-Za-z_(])',
          multiLine: true),
      (m) => m[3] == 'return' ? m[0]! : '${m[1]}${m[2]}${m[3]} ');
  s = _renameSetters(s);
  return s;
}

/// C 没有重载。同名的 void 版本是 setter，改成 Name_set。
bool _isProtoHead(String head) {
  final h = head.trim();
  if (h.isEmpty) return false;
  final m = RegExp(
    r'^(?:(?:static|inline|extern|const|unsigned|signed|struct|enum|volatile)\s+)*([A-Za-z_]\w*)(?:\s*\*)*\s*$',
  ).firstMatch(h);
  if (m == null) return false;
  const words = {
    'return', 'if', 'while', 'for', 'switch', 'else', 'do', 'case', 'sizeof',
    'break', 'continue', 'goto', 'throw', 'new', 'delete',
  };
  return !words.contains(m[1]);
}

int _braceDepthAt(String s, int end) {
  var depth = 0;
  var inStr = false;
  for (var i = 0; i < end && i < s.length; i++) {
    final c = s[i];
    if (inStr) {
      if (c == '\\') {
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      continue;
    }
    if (c == '{') depth++;
    if (c == '}' && depth > 0) depth--;
  }
  return depth;
}

/// 文件作用域不能调用 `gc_alloc`。改成第一次读取时再创建，调用点仍写原来的名字。
/// 函数里的同一写法展开成语句，保留函数内 static。
String _dropFileScopeStmtExpr(String s) {
  const key = 'gc_allocate_global(';
  final out = StringBuffer();
  final tail = StringBuffer();
  var i = 0;
  var n = 0;
  while (i < s.length) {
    final at = s.indexOf(key, i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    final open = at + key.length - 1;
    final close = _matchParen(s, open);
    if (close < 0) {
      out.write(s.substring(i));
      break;
    }
    final inner = s.substring(open + 1, close);
    var declStart = at;
    while (declStart > 0) {
      final c = s[declStart - 1];
      if (c == ';' || c == '{' || c == '}' || c == '\n') break;
      declStart--;
    }
    final eq = s.lastIndexOf('=', at);
    final decl = (eq > declStart ? s.substring(declStart, eq) : '').trim();
    final nameMatch = RegExp(
      r'^(?:(?:inline|static|extern|const)\s+)*([A-Za-z_]\w*(?:\s*[*&])*)\s+([A-Za-z_]\w*)$',
    ).firstMatch(decl);
    final stmt = inner.contains('({');
    if (nameMatch == null || (!stmt && _braceDepthAt(s, declStart) == 0)) {
      out.write(s.substring(i, close + 1));
      i = close + 1;
      continue;
    }
    final type = nameMatch[1]!.replaceAll('&', '').replaceAll(RegExp(r'\s+'), '');
    final name = nameMatch[2]!;
    String value;
    String setup = '';
    if (stmt) {
      final brace = inner.indexOf('({');
      final bodyClose = _matchBrace(inner, brace + 1);
      final raw = bodyClose < 0 ? inner : inner.substring(brace + 2, bodyClose);
      final parts = _splitSemi(raw);
      value = parts.isEmpty ? 'NULL' : parts.removeLast().trim();
      setup = parts.map((p) => p.trim()).where((p) => p.isNotEmpty).join(';\n        ');
    } else {
      value = inner.trim();
    }
    final inFn = _braceDepthAt(s, declStart) > 0;
    out.write(s.substring(i, declStart));
    if (inFn) {
      out.write('''
static $type $name = NULL;
    if ($name == NULL) {
        ${setup.isEmpty ? '' : '$setup;'}
        $name = ($type)gc_allocate_global($value);
    }
''');
    } else {
      final id = n++;
      tail.write('''
static $type _d2c_lazy_$id(void) {
    static int ready;
    static $type slot;
    if (!ready) {
        ${setup.isEmpty ? '' : '$setup;'}
        slot = ($type)gc_allocate_global($value);
        ready = 1;
    }
    return slot;
}
''');
      out.write('#define $name _d2c_lazy_$id()\n');
    }
    i = close + 1;
    while (i < s.length && (s[i] == ')' || s[i] == ' ')) i++;
    if (i < s.length && s[i] == ';') i++;
  }
  return '${out.toString()}\n${tail.toString()}';
}

List<String> _splitSemi(String s) {
  final parts = <String>[];
  var start = 0;
  var depth = 0;
  var inStr = false;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (inStr) {
      if (c == '\\') {
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      continue;
    }
    if (c == '(' || c == '{' || c == '[') depth++;
    if ((c == ')' || c == '}' || c == ']') && depth > 0) depth--;
    if (c == ';' && depth == 0) {
      parts.add(s.substring(start, i));
      start = i + 1;
    }
  }
  final tail = s.substring(start);
  if (tail.trim().isNotEmpty) parts.add(tail);
  return parts;
}

String _hoistTypedefs(String s) {
  final names = <String>{};
  for (final m in RegExp(r'\bstruct\s+([A-Za-z_]\w*)\b').allMatches(s)) {
    names.add(m[1]!);
  }
  s = s.replaceAllMapped(RegExp(r'typedef struct ([A-Za-z_]\w*) \1;\n'), (m) {
    return names.contains(m[1]) ? '' : m[0]!;
  });
  final buf = StringBuffer();
  for (final name in names) {
    buf.writeln('typedef struct $name $name;');
  }
  for (final m in RegExp(r'typedef struct ([A-Za-z_]\w+)Value \1Value;').allMatches('$buf$s')) {
    final base = m[1]!;
    const reserved = {'Promise', 'Duration', 'StringBuffer', 'Object'};
    if (!names.contains(base) && !reserved.contains(base) && s.contains('$base*')) {
      buf.writeln('typedef $base${'Value'} $base;');
    }
  }
  final inc = s.indexOf('#include');
  if (inc < 0) return '$buf$s';
  final nl = s.indexOf('\n', inc);
  return '${s.substring(0, nl + 1)}$buf${s.substring(nl + 1)}';
}

String _renameSetters(String s) {
  final names = <String>{};
  for (final m in RegExp(r'\bint64_t\s+(\w+)\s*\([^;]*\)\s*;').allMatches(s)) {
    names.add(m[1]!);
  }
  for (final name in names) {
    if (!s.contains('void $name(')) continue;
    s = s.replaceAll('void $name(', 'void ${name}_set(');
    s = _renameCallsWithComma(s, name, '${name}_set');
  }
  return s;
}

String _renameCallsWithComma(String s, String name, String repl) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    if (s.startsWith(name, i) &&
        (i == 0 || !_isIdent(s.codeUnitAt(i - 1))) &&
        (i + name.length >= s.length || s[i + name.length] == '(')) {
      final open = i + name.length;
      if (open < s.length && s[open] == '(') {
        final close = _matchParen(s, open);
        if (close > open && s.substring(open, close).contains(',')) {
          out.write(repl);
          i += name.length;
          continue;
        }
      }
    }
    out.write(s[i]);
    i++;
  }
  return out.toString();
}

String _rewriteLateSyntax(String s) {
  s = _rewriteInstanceDots(s);
  s = _rewriteDotCall(s, '->addKeepAlive', 'promise_add_keep_alive');
  s = _rewriteDotCall(s, '->compareTo', 'd2c_compare_to', keepVtable: true);
  s = _rewriteDotCall(s, '.c_str', 'dstr_c_str');
  s = _rewriteDotCall(s, '->inMilliseconds', 'duration_ms');
  s = _rewriteAnyGcStringCast(s);
  s = s.replaceAll(RegExp(r'\bthrow\s*;'), 'dart_rethrow();');
  s = s.replaceAll('->_classInfo', '->classInfo');
  s = s.replaceAll('std_memset', 'memset');
  s = s.replaceAll(' : ""', ' : dstr_lit("")');
  s = s.replaceAll(': ""', ': dstr_lit("")');
  s = s.replaceAll(RegExp(r'(?<!=)= ""'), '= dstr_lit("")');
  s = s.replaceAll(RegExp(r'\(std_hash\)\{0\}\([^)]*\)'), '0');
  s = s.replaceAllMapped(
      RegExp(r'__typeof__\([^;]*_storage\)\s*([A-Za-z_]\w*)\s*=\s*[^;]*_storage\s*;'),
      (m) => 'std_vector ${m[1]} = {0};');
  s = _rewriteDotCall(s, '.assign', 'std_vector_assign', address: true);
  s = _rewriteDotCall(s, '.resize', 'std_vector_resize', address: true);
  s = _rewriteDotCall(s, '.size', 'std_vector_size', address: true);
  s = _rewriteDotCall(s, '.data', 'std_vector_data', address: true);
  s = _rewriteEmpty(s);
  s = _rewriteDotCall(s, '.length', 'dstr_len');
  s = _rewriteDotCall(s, '.find', 'dstr_find');
  s = _rewriteSubstr(s);
  s = _rewriteRangeFor(s);
  s = _rewriteVectorIndex(s);
  s = _rewriteStringIndex(s);
  s = _rewriteStringCalls(s);
  s = s.replaceAll('return "";', 'return dstr_lit("");');
  s = _replaceInCode(s, RegExp(r'\b[A-Za-z_]\w*\(\)\s*=(?!=)\s*'), '');
  s = _stripBoxCast(s);
  s = _unboxDvalOps(s);
  s = _castFnPtr(s);
  s = _rewriteStrEq(s);
  s = _boxUnboxIntoDval(s);
  s = _coerceSmAwait(s);
  s = _coerceSmAwait(s, 'promise_typedResult');
  s = _dropFileScopeLambda(s);
  return s;
}

String _rewriteInstanceDots(String s) {
  final out = StringBuffer();
  var i = 0;
  final re = RegExp(r'\b([A-Za-z_]\w*)_instance\(\)\.([A-Za-z_]\w*)');
  for (final m in re.allMatches(s)) {
    out.write(s.substring(i, m.start));
    final type = m[1]!;
    final member = m[2]!;
    var k = m.end;
    while (k < s.length && s[k] == ' ') k++;
    if (k < s.length && s[k] == '(') {
      final close = _matchParen(s, k);
      final args = close < 0 ? '' : s.substring(k + 1, close).trim();
      final call = args.isEmpty
          ? '${type}_$member(${type}_instance())'
          : '${type}_$member(${type}_instance(), $args)';
      out.write(call);
      i = close < 0 ? m.end : close + 1;
    } else {
      out.write('${type}_instance()->$member');
      i = m.end;
    }
  }
  out.write(s.substring(i));
  return out.toString();
}

String _rewriteDotCall(String s, String method, String fn,
    {bool address = false, bool keepVtable = false}) {
  final key = '$method(';
  var guard = 0;
  var from = 0;
  while (guard++ < 8000) {
    final at = s.indexOf(key, from);
    if (at < 0) break;
    final open = at + method.length;
    final close = _matchParen(s, open);
    if (close < 0) break;
    final recv = _scanReceiver(s, at);
    final args = s.substring(open + 1, close).trim();
    final r = s.substring(recv, at).trim();
    if (keepVtable && r.contains('ClassInfo*)')) {
      from = open;
      continue;
    }
    final recvExpr = address ? '&($r)' : r;
    final call = args.isEmpty ? '$fn($recvExpr)' : '$fn($recvExpr, $args)';
    s = '${s.substring(0, recv)}$call${s.substring(close + 1)}';
  }
  return s;
}

String _rewriteSubstr(String s) {
  const key = '.substr(';
  var guard = 0;
  while (s.contains(key) && guard++ < 4000) {
    final at = s.indexOf(key);
    final open = at + '.substr'.length;
    final close = _matchParen(s, open);
    if (close < 0) break;
    final recv = _scanReceiver(s, at);
    final args = s.substring(open + 1, close).trim();
    final r = s.substring(recv, at).trim();
    final fn = _topLevelCommas(args) >= 1 ? 'dstr_substr2' : 'dstr_substr';
    s = '${s.substring(0, recv)}$fn($r, $args)${s.substring(close + 1)}';
  }
  return s;
}

String _rewriteEmpty(String s) {
  const key = '.empty(';
  var guard = 0;
  while (s.contains(key) && guard++ < 8000) {
    final at = s.indexOf(key);
    final open = at + '.empty'.length;
    final close = _matchParen(s, open);
    if (close < 0) break;
    final recv = _scanReceiver(s, at);
    final r = s.substring(recv, at).trim();
    final vec = r.contains('_d2c') || r.contains('_storage');
    final call = vec ? 'std_vector_empty(&($r))' : 'dstr_empty($r)';
    s = '${s.substring(0, recv)}$call${s.substring(close + 1)}';
  }
  return s;
}

String _rewriteRangeFor(String s) {
  return s.replaceAllMapped(
      RegExp(
          r'for\s*\(\s*((?:unsigned\s+)?[A-Za-z_]\w*\s*\*?)\s+([A-Za-z_]\w*)\s*:\s*([A-Za-z_]\w*)\s*\)\s*\{'),
      (m) =>
          'for (int ${m[2]}_i = 0; ${m[2]}_i < std_vector_size(&${m[3]}); ++${m[2]}_i) { ${m[1]} ${m[2]} = (${m[1]})std_vector_at(&${m[3]}, ${m[2]}_i);');
}

String _rewriteVectorIndex(String s) {
  final names = <String>{};
  for (final m in RegExp(r'\bstd_vector\s+([A-Za-z_]\w*)').allMatches(s)) {
    names.add(m[1]!);
  }
  for (final name in names) {
    s = _replaceIndex(s, name, (inner) => 'std_vector_at(&$name, $inner)');
  }
  return s;
}

String _rewriteStringIndex(String s) {
  final names = <String>{};
  for (final m in RegExp(r'\bstring\s+([A-Za-z_]\w*)').allMatches(s)) {
    final end = m.end;
    if (end < s.length && s[end] == '(') continue;
    names.add(m[1]!);
  }
  for (final name in names) {
    s = _replaceIndex(s, name, (inner) => 'dstr_at($name, $inner)');
  }
  return s;
}

String _replaceIndex(String s, String name, String Function(String inner) repl) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    if (s[i] == '"') {
      final end = _skipString(s, i);
      out.write(s.substring(i, end));
      i = end;
      continue;
    }
    final hit = s.startsWith(name, i) &&
        (i == 0 || !_isIdent(s.codeUnitAt(i - 1))) &&
        i + name.length < s.length &&
        s[i + name.length] == '[';
    if (!hit) {
      out.write(s[i]);
      i++;
      continue;
    }
    final open = i + name.length;
    final close = _match(s, open, '[', ']');
    if (close < 0) {
      out.write(s[i]);
      i++;
      continue;
    }
    out.write(repl(s.substring(open + 1, close)));
    i = close + 1;
  }
  return out.toString();
}

String _rewriteStringCalls(String s) {
  var guard = 0;
  while (guard++ < 4000) {
    final at = _findCall(s, 'string');
    if (at < 0) break;
    final open = s.indexOf('(', at);
    final close = _matchParen(s, open);
    if (close < 0) break;
    final args = s.substring(open + 1, close).trim();
    final String repl;
    if (args.isEmpty) {
      repl = 'dstr_lit("")';
    } else if (RegExp(r'^1\s*,').hasMatch(args)) {
      repl = 'dstr_from_char(${args.replaceFirst(RegExp(r'^1\s*,\s*'), '')})';
    } else if (args.contains(',')) {
      repl = 'dstr_from_buf($args)';
    } else {
      repl = 'dstr_as($args)';
    }
    s = '${s.substring(0, at)}$repl${s.substring(close + 1)}';
  }
  return s;
}

String _stripBoxCast(String s) {
  const key = '_box_any((AnyGC*)(';
  var guard = 0;
  while (s.contains(key) && guard++ < 4000) {
    final at = s.indexOf(key);
    final innerOpen = at + '_box_any((AnyGC*)'.length;
    final innerClose = _matchParen(s, innerOpen);
    if (innerClose < 0) break;
    final expr = s.substring(innerOpen + 1, innerClose);
    var end = innerClose + 1;
    if (end < s.length && s[end] == ')') end++;
    s = '${s.substring(0, at)}_box_any($expr)${s.substring(end)}';
  }
  return s;
}

String _bindLambdaParams(String params, String args) {
  if (params.trim().isEmpty || args.trim().isEmpty) return '';
  final ps = _splitTop(params);
  final as = _splitTop(args);
  if (ps.length != as.length) return '';
  final buf = StringBuffer();
  for (var i = 0; i < ps.length; i++) {
    final name = RegExp(r'([A-Za-z_]\w*)\s*$').firstMatch(ps[i].trim())?.group(1);
    if (name == null) continue;
    buf.writeln('__typeof__(${as[i].trim()}) $name = ${as[i].trim()};');
  }
  return buf.toString();
}

String _unboxDvalOps(String s) {
  final names = <String>{};
  final others = <String>{};
  for (final m in RegExp(r'\b([A-Za-z_]\w*(?:\s*\*+)?)\s+([A-Za-z_]\w*)').allMatches(s)) {
    final type = m[1]!.replaceAll(' ', '');
    final name = m[2]!;
    if (m.end < s.length && s[m.end] == '(') continue;
    if (type == 'DVal') {
      names.add(name);
    } else {
      others.add(name);
    }
  }
  names.removeAll(others);
  for (final name in names) {
    s = s.replaceAllMapped(RegExp('([A-Za-z_\\w\\)\\]]+)->$name\\b'), (m) {
      if (_arithNear(s, m.start, m.end)) return 'dval_as_i64(${m[0]})';
      return m[0]!;
    });
    s = s.replaceAllMapped(RegExp('\\b$name\\b'), (m) {
      if (m.start > 0 && (s[m.start - 1] == '>' || s[m.start - 1] == '.')) return m[0]!;
      if (_arithNear(s, m.start, m.end)) return 'dval_as_i64(${m[0]})';
      return m[0]!;
    });
  }
  return s;
}

bool _arithNear(String s, int start, int end) {
  var k = end;
  while (k < s.length && s[k] == ' ') k++;
  if (k < s.length && _isArith(s, k)) return true;
  var p = start - 1;
  while (p >= 0 && s[p] == ' ') p--;
  return p >= 0 && _isArithBefore(s, p);
}

bool _isArith(String s, int i) {
  final c = s[i];
  if ('+-*/%'.contains(c)) return true;
  if ((c == '=' || c == '!') && i + 1 < s.length && s[i + 1] == '=') return true;
  if (c == '<' || c == '>') {
    if (c == '>' && i > 0 && s[i - 1] == '-') return false;
    if (c == '<' && i > 0 && s[i - 1] == '<') return false;
    return true;
  }
  return false;
}

bool _isArithBefore(String s, int i) {
  if (s[i] == '*') return false;
  return _isArith(s, i);
}

String _rewriteStrEq(String s) {
  for (final op in ['==', '!=']) {
    final key = ' $op ';
    var guard = 0;
    while (s.contains(key) && guard++ < 4000) {
      final at = s.indexOf(key);
      final right = s.substring(at + key.length);
      if (!right.startsWith('dstr_') && !right.startsWith('dart_str(')) {
        s = '${s.substring(0, at)}@@EQ@@${s.substring(at + key.length)}';
        continue;
      }
      final leftEnd = at;
      final leftStart = _exprStart(s, leftEnd);
      final left = s.substring(leftStart, leftEnd).trim();
      final open = at + key.length;
      final end = right.startsWith('dstr_lit(') || right.startsWith('dart_str(') || right.startsWith('dstr_substr')
          ? _matchParen(s, s.indexOf('(', open))
          : -1;
      if (end < 0 || left.isEmpty) {
        s = '${s.substring(0, at)}@@EQ@@${s.substring(at + key.length)}';
        continue;
      }
      final rhs = s.substring(open, end + 1);
      final call = op == '==' ? 'dstr_eq($left, $rhs)' : '!dstr_eq($left, $rhs)';
      s = '${s.substring(0, leftStart)}$call${s.substring(end + 1)}';
    }
    s = s.replaceAll('@@EQ@@', key);
  }
  return s;
}

int _exprStart(String s, int end) {
  var i = end - 1;
  while (i >= 0 && s[i] == ' ') i--;
  if (i >= 0 && s[i] == ')') {
    var depth = 0;
    for (var j = i; j >= 0; j--) {
      if (s[j] == ')') depth++;
      if (s[j] == '(') {
        depth--;
        if (depth == 0) {
          var k = j - 1;
          while (k >= 0 && (s[k] == ' ' || _isIdent(s.codeUnitAt(k)))) {
            if (s[k] == ' ') break;
            k--;
          }
          return k + 1;
        }
      }
    }
  }
  return end;
}

String _boxUnboxIntoDval(String s) {
  const key = 'd2c_unbox_i64(';
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final at = s.indexOf(key, i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    final close = _matchParen(s, at + 'd2c_unbox_i64'.length);
    if (close < 0) {
      out.write(s.substring(i));
      break;
    }
    final before = s.substring(0, at).trimRight();
    final want = RegExp(r'\bDVal\s+[A-Za-z_]\w*\s*=$').hasMatch(before);
    out.write(s.substring(i, at));
    final expr = s.substring(at, close + 1);
    out.write(want ? 'dval_i64($expr)' : expr);
    i = close + 1;
  }
  return out.toString();
}

String _rewriteAnyGcStringCast(String s) {
  const key = '(AnyGC*)(dstr_';
  var guard = 0;
  while (s.contains(key) && guard++ < 4000) {
    final at = s.indexOf(key);
    final open = s.indexOf('(', at + '(AnyGC*)'.length);
    final close = _matchParen(s, open);
    if (close < 0) break;
    s = '${s.substring(0, at)}_box_str(${s.substring(open + 1, close)})${s.substring(close + 1)}';
  }
  return s;
}

String _castFnPtr(String s) {
  const key = '->fnPtr(';
  var guard = 0;
  while (s.contains(key) && guard++ < 8000) {
    final at = s.indexOf(key);
    final open = at + '->fnPtr'.length;
    final close = _matchParen(s, open);
    if (close < 0) break;
    final recv = _scanReceiver(s, at);
    final args = s.substring(open + 1, close);
    final n = args.trim().isEmpty ? 0 : _topLevelCommas(args) + 1;
    final params = List.filled(n, 'AnyGC*').join(', ');
    final r = s.substring(recv, at);
    final call = '((AnyGC*(*)($params))($r->fnPtr))($args)';
    s = '${s.substring(0, recv)}$call${s.substring(close + 1)}';
  }
  return s;
}

String _wrapCallResult(String s, String name, String conv) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final at = s.indexOf('$name(', i);
    if (at < 0 || (at > 0 && _isIdent(s.codeUnitAt(at - 1)))) {
      if (at < 0) {
        out.write(s.substring(i));
        break;
      }
      out.write(s.substring(i, at + 1));
      i = at + 1;
      continue;
    }
    final open = at + name.length;
    final close = _matchParen(s, open);
    if (close < 0) {
      out.write(s.substring(i));
      break;
    }
    out.write(s.substring(i, at));
    out.write('$conv(${s.substring(at, close + 1)})');
    i = close + 1;
  }
  return out.toString();
}

String _dropFileScopeLambda(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final at = s.indexOf('= ({', i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    final line = s.lastIndexOf('\n', at);
    final indent = s.substring(line + 1, at);
    if (indent.startsWith(' ') || indent.startsWith('\t')) {
      out.write(s.substring(i, at + 4));
      i = at + 4;
      continue;
    }
    final brace = s.indexOf('({', at);
    final close = _matchBrace(s, brace + 1);
    if (close < 0) {
      out.write(s.substring(i));
      break;
    }
    var end = close + 1;
    if (end < s.length && s[end] == ')') end++;
    out.write(s.substring(i, at));
    out.write('= 0');
    i = end;
  }
  return out.toString();
}

String _wrapAs(String call, String type) {
  return switch (type) {
    'DVal' => call,
    'string' => 'dval_as_str($call)',
    'double' => 'dval_as_f64($call)',
    'bool' => 'dval_as_bool($call)',
    'DList*' || 'DMap*' || 'DSet*' || 'AnyGC*' => '($type)dval_as_obj($call)',
    _ => 'dval_as_i64($call)',
  };
}

String _coerceSmAwait(String s, [String fn = 'sm_await']) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final at = s.indexOf('$fn(', i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    if (at > 0 && _isIdent(s.codeUnitAt(at - 1))) {
      out.write(s.substring(i, at + 1));
      i = at + 1;
      continue;
    }
    final open = at + fn.length;
    final close = _matchParen(s, open);
    if (close < 0) {
      out.write(s.substring(i));
      break;
    }
    final call = s.substring(at, close + 1);
    var k = close + 1;
    while (k < s.length && s[k] == ' ') k++;
    var wrapped = call;
    if (k < s.length && _isArith(s, k)) {
      wrapped = 'dval_as_i64($call)';
    } else {
      final before = s.substring(0, at);
      final m = RegExp(
              r'(DVal|int64_t|int|double|bool|string|DList\*|DMap\*|DSet\*|AnyGC\*)\s+[A-Za-z_]\w*\s*=\s*$')
          .firstMatch(before);
      if (m != null && m[1] != 'DVal') {
        final t = m[1]!;
        wrapped = switch (t) {
          'int64_t' || 'int' => 'dval_as_i64($call)',
          'double' => 'dval_as_f64($call)',
          'bool' => 'dval_as_bool($call)',
          'string' => 'dval_as_str($call)',
          _ => '($t)dval_as_obj($call)',
        };
      } else if (m == null) {
        final tail = before.trimRight();
        if (tail.endsWith('return')) {
          final ret = RegExp(r'\n(DVal|string|int64_t|double|bool|int)\s+[A-Za-z_]\w*\s*\([^;]*\)\s*\{')
              .allMatches(before);
          final rt = ret.isEmpty ? 'int64_t' : ret.last[1];
          wrapped = _wrapAs(call, rt!);
        } else if (tail.endsWith('=')) {
          final field = RegExp(r'->([A-Za-z_]\w*)\s*=$').firstMatch(tail);
          if (field != null) {
            final decl = RegExp('\\b(DVal|string|int64_t|double|bool|int)\\s+${field[1]!}\\b').firstMatch(before);
            if (decl != null && decl[1] != 'DVal') wrapped = _wrapAs(call, decl[1]!);
          }
        }
      }
    }
    out.write(s.substring(i, at));
    out.write(wrapped);
    i = close + 1;
  }
  return out.toString();
}

class _Sig {
  _Sig(this.ret, this.params);
  final String ret;
  final List<String> params;
}

String _adaptTypes(String s) {
  s = s.replaceAll('typedef GlobalSchedulerValue GlobalScheduler;\n', '');
  s = s.replaceAll('.str()', '');
  s = _rewriteErrorLits(s);
  s = _rewriteRuntimeType(s);
  s = _rewriteAnyGcCast(s);
  s = _stripStructCasts(s);
  s = _fixStdFunction(s);
  s = _fixVoidStmtExpr(s);
  final structs = _collectStructs(s);
  final sigs = _collectSigs(s);
  s = _adaptCalls(s, sigs);
  s = _adaptFunctions(s, structs);
  return s;
}

/// 擦除后返回 DVal 的泛型函数，结果被强转成对象指针时先取出对象：`(X*)(f(..))` → `(X*)dval_as_obj(f(..))`。
String _castDvalResults(String s) {
  final names = {
    for (final m in RegExp(r'^DVal\s+([A-Za-z_]\w*)\s*\(', multiLine: true).allMatches(s)) m[1]!
  };
  for (final name in names) {
    s = s.replaceAllMapped(
        RegExp(r'\(([A-Za-z_]\w*\s*\*)\)\s*\(\s*(' + RegExp.escape(name) + r'\s*\()'),
        (m) => '(${m[1]})dval_as_obj(${m[2]}');
  }
  return s;
}

String _rewriteAnyGcCast(String s) {
  const key = '(AnyGC*)(';
  final out = StringBuffer();
  var i = 0;
  final typeOnly = RegExp(r'^(?:const\s+)?(?:struct\s+)?[A-Za-z_]\w*\s*\*+$');
  while (true) {
    final at = s.indexOf(key, i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    final open = at + '(AnyGC*)'.length;
    final close = _matchParen(s, open);
    if (close < 0) {
      out.write(s.substring(i, at + 1));
      i = at + 1;
      continue;
    }
    final inner = s.substring(open + 1, close);
    if (typeOnly.hasMatch(inner.trim())) {
      out.write(s.substring(i, close + 1));
      i = close + 1;
      continue;
    }
    out.write(s.substring(i, at));
    out.write('_box_any(');
    out.write(inner);
    out.write(')');
    i = close + 1;
  }
  return out.toString();
}

String _fixStdFunction(String s) {
  const key = 'std_function ';
  final out = StringBuffer();
  var i = 0;
  while (true) {
    final at = s.indexOf(key, i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    final eq = s.indexOf('= ({', at);
    if (eq < 0 || eq - at > 80) {
      out.write(s.substring(i, at + key.length));
      i = at + key.length;
      continue;
    }
    final brace = s.indexOf('{', eq);
    final end = _matchBrace(s, brace);
    if (end < 0) {
      out.write(s.substring(i, at + key.length));
      i = at + key.length;
      continue;
    }
    out.write(s.substring(i, end));
    out.write('(void*)0;');
    i = end;
  }
  return out.toString();
}

String _stripStructCasts(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final isDval = s.startsWith('(DVal)', i);
    final isStr = s.startsWith('(string)', i);
    if (!isDval && !isStr) {
      if (s[i] == '"') {
        final n = _skipString(s, i);
        out.write(s.substring(i, n));
        i = n;
        continue;
      }
      out.write(s[i]);
      i++;
      continue;
    }
    final conv = isDval ? 'd2c_as_dval' : 'dstr_as';
    var j = i + (isDval ? 6 : 8);
    while (j < s.length && s[j] == ' ') j++;
    if (j < s.length && s[j] == '(') {
      final close = _matchParen(s, j);
      if (close > j) {
        out.write('$conv(${s.substring(j + 1, close)})');
        i = close + 1;
        continue;
      }
    }
    if (j < s.length && _isIdentStart(s.codeUnitAt(j))) {
      final endName = _identEnd(s, j);
      var close = endName;
      if (endName < s.length && s[endName] == '(') {
        final m = _matchParen(s, endName);
        if (m > endName) close = m + 1;
      }
      out.write('$conv(${s.substring(j, close)})');
      i = close;
      continue;
    }
    out.write(s.substring(i, j));
    i = j;
  }
  return out.toString();
}

String _fixVoidStmtExpr(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    if (s[i] == '"') {
      final n = _skipString(s, i);
      out.write(s.substring(i, n));
      i = n;
      continue;
    }
    if (s.startsWith('({', i)) {
      final end = _matchBrace(s, i + 1);
      if (end < 0) {
        out.write(s[i]);
        i++;
        continue;
      }
      final inner = _fixVoidStmtExpr(s.substring(i + 2, end));
      var p = inner.length - 1;
      while (p >= 0 && ' \n\t\r'.contains(inner[p])) p--;
      out.write('({');
      out.write(inner);
      if (p >= 0 && inner[p] == '}') out.write('0;');
      out.write('}');
      i = end + 1;
      continue;
    }
    out.write(s[i]);
    i++;
  }
  return out.toString();
}

String _fixClassInfo(String body, Map<String, String> locals,
    Map<String, Map<String, String>> structs) {
  final re = RegExp(r'\b([A-Za-z_]\w*)->classInfo\b');
  final out = StringBuffer();
  var i = 0;
  while (i < body.length) {
    if (body[i] == '"') {
      final n = _skipString(body, i);
      out.write(body.substring(i, n));
      i = n;
      continue;
    }
    final m = re.matchAsPrefix(body, i);
    if (m == null || (i > 0 && _isIdent(body.codeUnitAt(i - 1)))) {
      out.write(body[i]);
      i++;
      continue;
    }
    final type = locals[m[1]!];
    final struct = type == null ? null : structs[type.replaceAll('*', '')];
    final String? gc;
    if (type == 'AnyGC*') {
      gc = null;
    } else if (struct != null && struct.containsKey('anygc')) {
      gc = 'anygc';
    } else if (struct != null && struct.containsKey('base')) {
      gc = 'base';
    } else if (type == null || type.endsWith('Value*')) {
      gc = 'base';
    } else {
      gc = null;
    }
    if (gc == null) {
      out.write(m[0]!);
    } else {
      out.write('${m[1]}->$gc.classInfo');
    }
    i = m.end;
  }
  return out.toString();
}

String _adaptLocalAssign(String body, Map<String, String> locals) {
  final out = StringBuffer();
  var i = 0;
  while (i < body.length) {
    if (body[i] == '"') {
      final n = _skipString(body, i);
      out.write(body.substring(i, n));
      i = n;
      continue;
    }
    if (!_isIdentStart(body.codeUnitAt(i)) ||
        (i > 0 && _isIdent(body.codeUnitAt(i - 1)))) {
      out.write(body[i]);
      i++;
      continue;
    }
    final end = _identEnd(body, i);
    final name = body.substring(i, end);
    final conv = _convFor(locals[name] ?? '');
    var n = end;
    while (n < body.length && (body[n] == ' ' || body[n] == '\t')) n++;
    if (conv != null &&
        n < body.length &&
        body[n] == '=' &&
        !body.startsWith('==', n)) {
      final semi = _exprEnd(body, n + 1);
      if (semi >= 0) {
        out.write(body.substring(i, n + 1));
        out.write(_applyConv(conv, body.substring(n + 1, semi)));
        i = semi;
        continue;
      }
    }
    out.write(name);
    i = end;
  }
  return out.toString();
}

String _rewriteErrorLits(String s) {
  final re = RegExp(r'\b[A-Za-z_]\w*\{\s*\._msg\s*=\s*');
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final m = re.matchAsPrefix(s, i);
    if (m == null) {
      if (s[i] == '"') {
        final n = _skipString(s, i);
        out.write(s.substring(i, n));
        i = n;
        continue;
      }
      out.write(s[i]);
      i++;
      continue;
    }
    var depth = 1;
    var j = m.end;
    while (j < s.length && depth > 0) {
      if (s[j] == '"') {
        j = _skipString(s, j);
        continue;
      }
      if (s[j] == '{') depth++;
      if (s[j] == '}') depth--;
      if (depth > 0) j++;
    }
    out.write(s.substring(m.end, j));
    i = j + 1;
  }
  return out.toString();
}

String _rewriteRuntimeType(String s) {
  const key = '->get_runtimeType(';
  final out = StringBuffer();
  var i = 0;
  while (true) {
    final at = s.indexOf(key, i);
    if (at < 0) {
      out.write(s.substring(i));
      break;
    }
    final open = at + key.length - 1;
    final close = _matchParen(s, open);
    if (close < 0) {
      out.write(s.substring(i, at + 1));
      i = at + 1;
      continue;
    }
    final recv = _scanReceiver(s, at);
    out.write(s.substring(i, recv));
    out.write('d2c_runtime_type(${s.substring(open + 1, close)})');
    i = close + 1;
  }
  return out.toString();
}

String _unboxDvalNames(String body, Map<String, String> locals) {
  if (!locals.containsValue('DVal')) return body;
  final out = StringBuffer();
  var i = 0;
  while (i < body.length) {
    if (body[i] == '"') {
      final n = _skipString(body, i);
      out.write(body.substring(i, n));
      i = n;
      continue;
    }
    if (!_isIdentStart(body.codeUnitAt(i)) ||
        (i > 0 && _isIdent(body.codeUnitAt(i - 1)))) {
      out.write(body[i]);
      i++;
      continue;
    }
    final end = _identEnd(body, i);
    final name = body.substring(i, end);
    var next = end;
    while (next < body.length && body[next] == ' ') next++;
    var prev = i - 1;
    while (prev >= 0 && body[prev] == ' ') prev--;
    final use = locals[name] == 'DVal' &&
        !_alreadyUnboxed(body, i) &&
        (_binOpAfter(body, next) || _binOpBefore(body, prev));
    if (use) {
      out.write('dval_as_i64($name)');
    } else {
      out.write(name);
    }
    i = end;
  }
  return out.toString();
}

bool _binOpAfter(String s, int i) {
  if (i < 0 || i >= s.length) return false;
  if (s.startsWith('->', i) || s.startsWith('++', i) || s.startsWith('--', i)) {
    return false;
  }
  if (s.startsWith('==', i) ||
      s.startsWith('!=', i) ||
      s.startsWith('<=', i) ||
      s.startsWith('>=', i)) {
    return true;
  }
  return '+-*/%<>'.contains(s[i]);
}

bool _binOpBefore(String s, int prev) {
  if (prev < 0) return false;
  final c = s[prev];
  if (c == '>' && prev > 0 && s[prev - 1] == '-') return false;
  if ((c == '+' || c == '-') && prev > 0 && s[prev - 1] == c) return false;
  if ('+-*/%<>'.contains(c)) return true;
  return c == '=' && prev > 0 && '=<>!'.contains(s[prev - 1]);
}

Map<String, Map<String, String>> _collectStructs(String s) {
  final map = <String, Map<String, String>>{
    'DMapEntry': {'key': 'DVal', 'value': 'DVal'},
  };
  var i = 0;
  while (i < s.length) {
    final at = s.indexOf('struct ', i);
    if (at < 0) break;
    if (at > 0 && _isIdent(s.codeUnitAt(at - 1))) {
      i = at + 7;
      continue;
    }
    var j = at + 7;
    while (j < s.length && s[j] == ' ') j++;
    final endName = _identEnd(s, j);
    if (endName == j) {
      i = at + 7;
      continue;
    }
    final name = s.substring(j, endName);
    var k = endName;
    while (k < s.length && (s[k] == ' ' || s[k] == '\n' || s[k] == '\r')) k++;
    if (k >= s.length || s[k] != '{') {
      i = endName;
      continue;
    }
    final end = _matchBrace(s, k);
    if (end < 0) break;
    final fields = <String, String>{};
    for (final line in s.substring(k + 1, end).split('\n')) {
      final t = line.trim();
      if (t.isEmpty || t.contains('(') || t.contains('}')) continue;
      final m = RegExp(r'^(?:const\s+)?(.+?)\s+([A-Za-z_]\w*)\s*;').firstMatch(t);
      if (m == null) continue;
      final type = m[1]!
          .replaceAll(RegExp(r'\bconst\b'), '')
          .replaceAll(RegExp(r'\s+'), '');
      fields[m[2]!] = type;
    }
    map[name] = fields;
    i = end + 1;
  }
  for (final m in RegExp(r'^typedef\s+(?:struct\s+)?([A-Za-z_]\w+)\s+([A-Za-z_]\w+)\s*;',
          multiLine: true)
      .allMatches(s)) {
    final from = m[1]!;
    final to = m[2]!;
    final fields = map[from];
    if (fields != null && !map.containsKey(to)) map[to] = fields;
  }
  return map;
}

Map<String, _Sig> _collectSigs(String s) {
  final sigs = <String, _Sig>{
    'promise_complete': _Sig('void', ['Promise*', 'AnyGC*']),
    'promise_completeException': _Sig('void', ['Promise*', 'AnyGC*']),
    'promise_addKeepAlive': _Sig('void', ['Promise*', 'AnyGC*']),
    'dmap_at_i64': _Sig('int64_t', ['DMap*', 'DVal']),
    'dval_i64': _Sig('DVal', ['int64_t']),
    'dval_f64': _Sig('DVal', ['double']),
    'dval_bool': _Sig('DVal', ['bool']),
  };
  var i = 0;
  while (i < s.length) {
    if (i != 0 && s[i - 1] != '\n') {
      final nl = s.indexOf('\n', i);
      i = nl < 0 ? s.length : nl + 1;
      continue;
    }
    while (i < s.length && (s[i] == ' ' || s[i] == '\t')) i++;
    if (i >= s.length) break;
    if (s[i] == '#' || s[i] == '\n' || s[i] == '/') {
      final nl = s.indexOf('\n', i);
      i = nl < 0 ? s.length : nl + 1;
      continue;
    }
    final open = s.indexOf('(', i);
    if (open < 0) break;
    if (open - i > 200) {
      i++;
      continue;
    }
    final between = s.substring(i, open);
    if (between.contains(';') ||
        between.contains('{') ||
        between.contains('\n') ||
        between.contains('(') ||
        !between.contains(' ')) {
      i++;
      continue;
    }
    final nameMatch = RegExp(r'([A-Za-z_]\w*)\s*$').firstMatch(between);
    if (nameMatch == null) {
      i++;
      continue;
    }
    final name = nameMatch[1]!;
    final close = _matchParen(s, open);
    if (close < 0) {
      i++;
      continue;
    }
    var k = close + 1;
    while (k < s.length &&
        (s[k] == ' ' || s[k] == '\n' || s[k] == '\r' || s[k] == '\t')) {
      k++;
    }
    if (k >= s.length || (s[k] != '{' && s[k] != ';')) {
      i++;
      continue;
    }
    final params = _paramTypes(s.substring(open + 1, close));
    if (params == null) {
      i = close + 1;
      continue;
    }
    final ret = between
        .substring(0, between.length - name.length)
        .trim()
        .replaceAll(RegExp(r'\s+'), ' ');
    sigs[name] = _Sig(ret, params);
    i = close + 1;
  }
  return sigs;
}

List<String>? _paramTypes(String raw) {
  final t = raw.trim();
  if (t.isEmpty || t == 'void') return [];
  if (t.contains('(')) return null;
  final parts = _splitTop(t);
  final types = <String>[];
  for (final part in parts) {
    var decl = part.trim();
    final eq = decl.indexOf('=');
    if (eq >= 0) decl = decl.substring(0, eq).trim();
    final m = RegExp(r'^(.*\S)\s+([A-Za-z_]\w*)\s*$').firstMatch(decl);
    if (m == null) return null;
    types.add(m[1]!
        .replaceAll(RegExp(r'\bconst\b'), '')
        .replaceAll(RegExp(r'\s+'), ''));
  }
  return types;
}

String? _convFor(String type) {
  var t = type.replaceAll(RegExp(r'\bconst\b'), '');
  t = t.replaceAll(RegExp(r'\s+'), '');
  switch (t) {
    case 'DVal':
      return 'd2c_as_dval';
    case 'string':
      return 'dstr_as';
    case 'int64_t':
    case 'int':
      return 'd2c_to_i64';
    case 'double':
      return 'd2c_to_f64';
    case 'bool':
      return 'd2c_to_bool';
    case 'AnyGC*':
      return '_box_any';
    default:
      return null;
  }
}

String _applyConv(String conv, String expr) {
  final e = expr.trim();
  if (e.isEmpty || e.startsWith('{')) return expr;
  if (e.startsWith('$conv(')) return e;
  if (conv == 'd2c_as_dval' && (e == 'NULL' || e == 'nullptr')) return 'dval_null()';
  if (conv == 'dstr_as' && (e == 'NULL' || e == 'nullptr')) return 'dstr_null()';
  if (conv == '_box_any' && (e == 'NULL' || e == 'nullptr')) return 'NULL';
  final inner = _splitTop(e).length > 1 ? '($e)' : e;
  return '$conv($inner)';
}

String _adaptCalls(String s, Map<String, _Sig> sigs) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    if (s.startsWith('//', i)) {
      final n = s.indexOf('\n', i);
      final end = n < 0 ? s.length : n;
      out.write(s.substring(i, end));
      i = end;
      continue;
    }
    if (s[i] == '"') {
      final n = _skipString(s, i);
      out.write(s.substring(i, n));
      i = n;
      continue;
    }
    if (!_isIdentStart(s.codeUnitAt(i)) ||
        (i > 0 && _isIdent(s.codeUnitAt(i - 1)))) {
      out.write(s[i]);
      i++;
      continue;
    }
    final endName = _identEnd(s, i);
    final name = s.substring(i, endName);
    var p = endName;
    while (p < s.length && s[p] == ' ') p++;
    final prev = i == 0 ? 0 : s.codeUnitAt(i - 1);
    final call = p < s.length &&
        s[p] == '(' &&
        !_isIdent(prev) &&
        prev != 46 &&
        prev != 62;
    if (!call) {
      out.write(s[i]);
      i++;
      continue;
    }
    final close = _matchParen(s, p);
    if (close < 0) {
      out.write(s[i]);
      i++;
      continue;
    }
    final args = _adaptCalls(s.substring(p + 1, close), sigs);
    var k = close + 1;
    while (k < s.length && (s[k] == ' ' || s[k] == '\n' || s[k] == '\r' || s[k] == '\t')) {
      k++;
    }
    final declarator = k < s.length &&
        (s[k] == '{' || (s[k] == ';' && _precededByType(s, i)));
    final sig = sigs[name];
    final unboxRet = !declarator &&
        sig != null &&
        sig.ret.replaceAll(RegExp(r'\s+'), '') == 'DVal' &&
        _binOpAfter(s, k);
    if (unboxRet) out.write('dval_as_i64(');
    out.write(name);
    out.write('(');
    if (!declarator && sig != null) {
      out.write(_wrapArgs(args, sig.params));
    } else {
      out.write(args);
    }
    out.write(')');
    if (unboxRet) out.write(')');
    i = close + 1;
  }
  return out.toString();
}

String _wrapArgs(String args, List<String> types) {
  if (args.trim().isEmpty && types.isEmpty) return args;
  final parts = _splitTop(args);
  while (parts.length < types.length && types[parts.length].endsWith('*')) {
    parts.add('NULL');
  }
  if (parts.length != types.length) return args;
  final out = <String>[];
  for (var n = 0; n < parts.length; n++) {
    final conv = _convFor(types[n]);
    out.add(conv == null ? parts[n] : _applyConv(conv, parts[n]));
  }
  return out.join(', ');
}

String _adaptFunctions(String s, Map<String, Map<String, String>> structs) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final atLine = i == 0 || s[i - 1] == '\n';
    if (atLine) {
      var j = i;
      while (j < s.length && (s[j] == ' ' || s[j] == '\t')) j++;
      const notFn = {'if', 'while', 'for', 'switch', 'return', 'sizeof', 'else', 'do'};
      final fn = (j < s.length && s[j] != '#' && s[j] != '\n' && s[j] != '/')
          ? _tryFuncDef(s, j)
          : null;
      if (fn != null && !notFn.contains(fn.name)) {
        final end = _matchBrace(s, fn.next);
        if (end > fn.next) {
          final body = s.substring(fn.next + 1, end);
          final open = s.indexOf('(', j);
          final close = _matchParen(s, open);
          final params = s.substring(open + 1, close);
          final ret = fn.proto
              .substring(0, fn.proto.indexOf(fn.name))
              .trim();
          final locals = _localsIn('$params\n$body');
          var nb = _adaptDecls(body);
          nb = _adaptFields(nb, locals, structs);
          nb = _adaptLocalAssign(nb, locals);
          nb = _fixClassInfo(nb, locals, structs);
          nb = _unboxDvalNames(nb, locals);
          nb = _adaptReturns(nb, ret);
          out.write(s.substring(i, fn.next + 1));
          out.write(nb);
          out.write('}');
          i = end + 1;
          continue;
        }
      }
    }
    out.write(s[i]);
    i++;
  }
  return out.toString();
}

Map<String, String> _localsIn(String text) {
  final locals = <String, String>{};
  const skip = {
    'if',
    'while',
    'for',
    'switch',
    'return',
    'sizeof',
    'else',
    'do',
    'struct',
    'case',
    'const',
  };
  final re = RegExp(
      r'(?:^|[(;{},])\s*(?:const\s+)?([A-Za-z_]\w*(?:\s*\*+)?)\s+([A-Za-z_]\w*)\b');
  for (final m in re.allMatches(text)) {
    final type = m[1]!.replaceAll(RegExp(r'\s+'), '');
    final name = m[2]!;
    if (skip.contains(type) || skip.contains(name)) continue;
    locals[name] = type;
  }
  return locals;
}

String _adaptDecls(String body) {
  final re = RegExp(
      r'\b(DVal|string|int64_t|int|double|bool|AnyGC\s*\*)\s+([A-Za-z_]\w*)\s*=\s*');
  final out = StringBuffer();
  var i = 0;
  while (i < body.length) {
    if (body[i] == '"') {
      final n = _skipString(body, i);
      out.write(body.substring(i, n));
      i = n;
      continue;
    }
    final m = re.matchAsPrefix(body, i);
    if (m == null || (i > 0 && _isIdent(body.codeUnitAt(i - 1)))) {
      out.write(body[i]);
      i++;
      continue;
    }
    final semi = _exprEnd(body, m.end);
    if (semi < 0) {
      out.write(body[i]);
      i++;
      continue;
    }
    final conv = _convFor(m[1]!.replaceAll(RegExp(r'\s+'), ''));
    final expr = body.substring(m.end, semi);
    out.write(body.substring(i, m.end));
    out.write(conv == null ? expr : _applyConv(conv, expr));
    i = semi;
  }
  return out.toString();
}

String? _soleFieldType(Map<String, Map<String, String>> structs, String field) {
  String? found;
  for (final st in structs.values) {
    final t = st[field];
    if (t == null) continue;
    if (found != null && found != t) return null;
    found = t;
  }
  return found;
}

String _adaptFields(
    String body, Map<String, String> locals, Map<String, Map<String, String>> structs) {
  final re = RegExp(r'\b([A-Za-z_]\w*)\s*->\s*([A-Za-z_]\w*)');
  final out = StringBuffer();
  var i = 0;
  while (i < body.length) {
    if (body[i] == '"') {
      final n = _skipString(body, i);
      out.write(body.substring(i, n));
      i = n;
      continue;
    }
    final m = re.matchAsPrefix(body, i);
    if (m == null || (i > 0 && _isIdent(body.codeUnitAt(i - 1)))) {
      out.write(body[i]);
      i++;
      continue;
    }
    final recv = locals[m[1]!];
    final struct = recv == null ? null : recv.replaceAll('*', '');
    final ft = struct == null
        ? (m[2] == 'value' ? null : _soleFieldType(structs, m[2]!))
        : structs[struct]?[m[2]!];
    final end = m.end;
    var next = end;
    while (next < body.length && (body[next] == ' ' || body[next] == '\n' || body[next] == '\t')) {
      next++;
    }
    if (ft != null &&
        next < body.length &&
        body[next] == '=' &&
        !body.startsWith('==', next)) {
      final conv = _convFor(ft);
      final semi = _exprEnd(body, next + 1);
      if (conv != null && semi >= 0) {
        out.write(body.substring(i, next + 1));
        out.write(_applyConv(conv, body.substring(next + 1, semi)));
        i = semi;
        continue;
      }
    }
    if (ft == 'DVal' && _nextIsArith(body, next) && !_alreadyUnboxed(body, i)) {
      out.write('dval_as_i64(');
      out.write(m[0]);
      out.write(')');
      i = end;
      continue;
    }
    out.write(m[0]!);
    i = end;
  }
  return out.toString();
}

bool _nextIsArith(String s, int i) {
  if (i >= s.length) return false;
  if (s.startsWith('->', i) || s.startsWith('++', i) || s.startsWith('--', i)) {
    return false;
  }
  const two = ['==', '!=', '<=', '>=', '&&', '||'];
  for (final op in two) {
    if (s.startsWith(op, i)) return true;
  }
  return '<>+-*/%'.contains(s[i]);
}

bool _alreadyUnboxed(String s, int i) {
  final from = i > 48 ? i - 48 : 0;
  final head = s.substring(from, i).trimRight();
  return head.endsWith('dval_as_i64(') ||
      head.endsWith('dval_as_f64(') ||
      head.endsWith('dval_as_bool(') ||
      head.endsWith('d2c_to_i64(') ||
      head.endsWith('d2c_as_dval(');
}

String _adaptReturns(String body, String ret) {
  final conv = _convFor(ret);
  if (conv == null) return body;
  final out = StringBuffer();
  var i = 0;
  while (i < body.length) {
    if (body[i] == '"') {
      final n = _skipString(body, i);
      out.write(body.substring(i, n));
      i = n;
      continue;
    }
    if (body.startsWith('return', i) &&
        (i == 0 || !_isIdent(body.codeUnitAt(i - 1))) &&
        (i + 6 >= body.length || !_isIdent(body.codeUnitAt(i + 6)))) {
      var j = i + 6;
      while (j < body.length && (body[j] == ' ' || body[j] == '\n' || body[j] == '\t')) {
        j++;
      }
      if (j < body.length && body[j] == ';') {
        out.write(body.substring(i, j + 1));
        i = j + 1;
        continue;
      }
      final semi = _exprEnd(body, j);
      if (semi < 0) {
        out.write(body[i]);
        i++;
        continue;
      }
      out.write('return ');
      out.write(_applyConv(conv, body.substring(j, semi)));
      out.write(';');
      i = semi + 1;
      continue;
    }
    out.write(body[i]);
    i++;
  }
  return out.toString();
}

bool _isIdentStart(int cu) =>
    (cu >= 65 && cu <= 90) || (cu >= 97 && cu <= 122) || cu == 95;

bool _precededByType(String s, int nameAt) {
  var j = nameAt - 1;
  while (j >= 0 && (s[j] == ' ' || s[j] == '\t' || s[j] == '\r')) j--;
  if (j < 0 || s[j] == '\n') return false;
  if (s[j] == '*') return true;
  if (!_isIdent(s.codeUnitAt(j))) return false;
  final end = j + 1;
  while (j >= 0 && _isIdent(s.codeUnitAt(j))) j--;
  const words = {
    'return',
    'if',
    'while',
    'for',
    'switch',
    'else',
    'do',
    'case',
    'sizeof',
    'break',
    'continue',
    'goto',
  };
  if (words.contains(s.substring(j + 1, end))) return false;
  var k = j;
  while (k >= 0 && (s[k] == ' ' || s[k] == '\t')) k--;
  return k < 0 || s[k] == '\n' || s[k] == ';' || s[k] == '{' || s[k] == '}';
}

int _exprEnd(String s, int from) {
  var paren = 0;
  var brace = 0;
  var bracket = 0;
  var inStr = false;
  for (var i = from; i < s.length; i++) {
    final c = s[i];
    if (inStr) {
      if (c == '\\') {
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      continue;
    }
    if (c == '(') {
      paren++;
    } else if (c == '{') {
      brace++;
    } else if (c == '[') {
      bracket++;
    } else if (c == ')') {
      if (paren == 0 && brace == 0 && bracket == 0) return i;
      paren--;
    } else if (c == '}') {
      if (brace == 0 && paren == 0 && bracket == 0) return i;
      brace--;
    } else if (c == ']') {
      if (bracket == 0 && paren == 0 && brace == 0) return i;
      bracket--;
    } else if ((c == ';' || c == ',') && paren == 0 && brace == 0 && bracket == 0) {
      return i;
    }
  }
  return -1;
}

class _FnProto {
  _FnProto(this.name, this.proto, this.next);
  final String name;
  final String proto;
  final int next;
}

String _hoistPrototypes(String s) {
  final protos = <String>[];
  final names = <String>{};
  const skip = {'if', 'while', 'for', 'switch', 'return', 'sizeof', 'catch'};
  var i = 0;
  while (i < s.length) {
    if (i != 0 && s[i - 1] != '\n') {
      i++;
      continue;
    }
    if (s[i] == ' ' || s[i] == '\t' || s[i] == '#' || s[i] == '\n') {
      i++;
      continue;
    }
    final fn = _tryFuncDef(s, i);
    if (fn == null || skip.contains(fn.name)) {
      i++;
      continue;
    }
    names.add(fn.name);
    protos.add(fn.proto);
    i = fn.next;
  }
  if (names.isEmpty) return s;
  final lines = s.split('\n');
  final kept = <String>[];
  for (final line in lines) {
    final t = line.trimLeft();
    var drop = false;
    if (t.endsWith(';') && !t.contains('{') && !t.startsWith('#')) {
      for (final name in names) {
        final idx = t.indexOf('$name(');
        if (idx <= 0) continue;
        if (_isIdent(t.codeUnitAt(idx - 1))) continue;
        final head = t.substring(0, idx);
        // 原型的名字前面只有类型。调用出现在别的括号或赋值右边，不能删。
        if (head.contains('(') || head.contains('=')) continue;
        // 原型行的名字前面只有类型。`return Name(...)` 是调用，不能删。
        if (!_isProtoHead(head)) continue;
        drop = true;
        break;
      }
    }
    if (!drop) kept.add(line);
  }
  s = kept.join('\n');
  final inc = s.indexOf('#include');
  if (inc < 0) return '${protos.join('\n')}\n$s';
  var at = s.indexOf('\n', inc);
  if (at < 0) return s;
  at += 1;
  while (at < s.length) {
    final nl = s.indexOf('\n', at);
    final line = s.substring(at, nl < 0 ? s.length : nl);
    if (line.startsWith('typedef ') || line.trim().isEmpty) {
      if (nl < 0) break;
      at = nl + 1;
      continue;
    }
    break;
  }
  if (s.contains('GlobalScheduler_instance(') && !names.contains('GlobalScheduler_instance')) {
    protos.add('GlobalScheduler* GlobalScheduler_instance(void);');
  }
  return '${s.substring(0, at)}${protos.join('\n')}\n${s.substring(at)}';
}

_FnProto? _tryFuncDef(String s, int i) {
  final open = s.indexOf('(', i);
  if (open < 0 || open - i > 180) return null;
  final between = s.substring(i, open);
  if (between.contains(';') || between.contains('{') || between.contains('\n')) return null;
  final nameMatch = RegExp(r'([A-Za-z_]\w*)\s*$').firstMatch(between);
  if (nameMatch == null) return null;
  final name = nameMatch[1]!;
  if (between.trim().endsWith('* $name') || between.contains(name)) {
    // 返回类型至少要有一个空格，排除宏和裸调用。
    if (!between.contains(' ')) return null;
  }
  final close = _matchParen(s, open);
  if (close < 0) return null;
  var k = close + 1;
  while (k < s.length && (s[k] == ' ' || s[k] == '\n' || s[k] == '\r')) k++;
  if (k >= s.length || s[k] != '{') return null;
  final proto = '${s.substring(i, close + 1)};';
  return _FnProto(name, proto, k);
}

String _dropErrorLines(String s) {
  return s.replaceAll(RegExp(r'^\s*#error[^\n]*\n', multiLine: true), '');
}

int _findCall(String s, String name) {
  var i = 0;
  while (i < s.length) {
    if (s[i] == '"') {
      i = _skipString(s, i);
      continue;
    }
    if (s.startsWith(name, i)) {
      final before = i == 0 || !_isIdent(s.codeUnitAt(i - 1));
      var j = i + name.length;
      if (before && (j >= s.length || !_isIdent(s.codeUnitAt(j)))) {
        while (j < s.length && s[j] == ' ') j++;
        if (j < s.length && s[j] == '(') return i;
      }
    }
    i++;
  }
  return -1;
}

int _identEnd(String s, int i) {
  var j = i;
  while (j < s.length && _isIdent(s.codeUnitAt(j))) j++;
  return j;
}

bool _isIdent(int cu) =>
    (cu >= 48 && cu <= 57) || (cu >= 65 && cu <= 90) || (cu >= 97 && cu <= 122) || cu == 95;

int _skipString(String s, int i) {
  var j = i + 1;
  while (j < s.length) {
    if (s[j] == '\\') {
      j += 2;
      continue;
    }
    if (s[j] == '"') return j + 1;
    j++;
  }
  return s.length;
}

int _matchParen(String s, int open) => _match(s, open, '(', ')');
int _matchBrace(String s, int open) => _match(s, open, '{', '}');
int _matchAngle(String s, int open) => _match(s, open, '<', '>');

int _match(String s, int open, String a, String b) {
  var depth = 0;
  var inStr = false;
  for (var i = open; i < s.length; i++) {
    final c = s[i];
    if (inStr) {
      if (c == '\\') {
        i++;
        continue;
      }
      if (c == '"') inStr = false;
      continue;
    }
    if (c == '"') {
      inStr = true;
      continue;
    }
    if (c == a) depth++;
    if (c == b) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

class _Catch {
  _Catch(this.spec, this.body);
  final String spec;
  final String body;
}
