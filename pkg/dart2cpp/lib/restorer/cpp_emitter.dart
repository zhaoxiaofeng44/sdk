part of 'dart_restorer.dart';

// ============================================================================
// Dart Kernel AST → C++ 代码生成器
// ============================================================================
// CppEmitter 复用 _ClassInfoCollector 的类信息收集、VTable 构建、泛型特化分析，
// 使用独立的 C++ 代码发射逻辑，输出依赖 dart2cpp_lowered.h 运行时。
// ============================================================================

/// 将 Dart Kernel Component 转换为 C++ 源码字符串（单文件模式，向后兼容）
///
/// 多文件模式请使用 [emitCppFilesFromComponent]：每个用户库（本地文件 /
/// package: 库）生成一个独立 `.cpp`，并附带共享声明头文件与构建脚本。
String emitCppFromComponent(Component component, {bool c = true}) {
  return CppEmitter(emitC: c).emit(component);
}

/// 将 Dart Kernel Component 转换为 C 源码字符串（单文件）。
///
/// 生成代码只依赖 `lib/platform/c/dart2c.h`，用 C11 编译：
/// `clang -std=c11 -I lib/platform/c hello.c lib/platform/c/dart2c.c -o hello`
///
/// 类、闭包、集合、异常都降成 C。async 只有 Promise 声明，调度器还没移植。
String emitCFromComponent(Component component) {
  return CppEmitter(emitC: true).emit(component);
}

/// 多文件输出结果清单
class CppEmissionResult {
  /// 共享声明头文件路径（所有 .cpp 共同 include）
  final String headerPath;

  /// 各用户库生成的 .cpp 路径（按库顺序）
  final List<String> cppPaths;

  /// 包含 `main` 的入口 .cpp 路径
  final String entryCppPath;

  /// 生成的构建脚本路径（build.sh）
  final String? buildScriptPath;

  CppEmissionResult({
    required this.headerPath,
    required this.cppPaths,
    required this.entryCppPath,
    this.buildScriptPath,
  });
}

/// 多文件输出：将 Component 中每个用户库（非 `dart:`，含 `package:`）
/// 转换为独立 `.cpp`，并生成共享声明头文件与构建脚本。
///
/// - [outDir]：输出目录（不存在则创建）。
/// - [runtimeIncludeDir]：运行库目录（含 `dart2cpp_lowered.h` 与
///   `build_runtime.sh`）。业务 build.sh 用它做 `-I`，并在该目录下
///   增量构建所有业务共用的 `libdart2cpp_runtime`。相对路径按生成时的
///   工作目录解析。
/// - [programName]：程序名（头文件/可执行文件名），缺省取入口库文件名。
CppEmissionResult emitCppFilesFromComponent(
  Component component,
  String outDir, {
  String? runtimeIncludeDir,
  String? programName,
  bool c = true,
}) {
  return CppEmitter(emitC: c)
      .emitFiles(component, outDir,
          runtimeIncludeDir: runtimeIncludeDir, programName: programName);
}

/// 单个用户库的发射单元：该库的实现代码（函数体/全局定义）与糖函数
/// 各自累积到独立缓冲区，多文件模式下分别落盘为 `<fileBase>.cpp`。
class _LibEmission {
  final Library library;

  /// 生成的 .cpp 文件基名（全程序唯一，同时作为跨库改名前缀）
  final String fileBase;

  /// 该库的语法糖函数（static inline）
  final StringBuffer sugarBuf = StringBuffer();

  /// 该库的函数实现 / 全局变量定义
  final StringBuffer implBuf = StringBuffer();

  _LibEmission(this.library, this.fileBase);

  bool get hasImplementation => sugarBuf.isNotEmpty || implBuf.isNotEmpty;
}

/// A Kernel break exits its target label (including lowered loop continues).
class _CppJumpTarget {
  final String label;
  final int finallyDepth;

  _CppJumpTarget(this.label, this.finallyDepth);
}

class _CppCompletion {
  final String? value;
  final _CppJumpTarget? target;

  _CppCompletion(this.value, this.target);
}

class _CppFinallyContext {
  final String name;
  final List<_CppCompletion> completions = [];

  _CppFinallyContext(this.name);
}

/// C++ / C 代码生成器。
///
/// [emitC] 为 true 时，结构体、虚表、分配和字符串按 C11 发射，
/// 运行时是 [dart2c.h]，不再使用模板、构造函数和 RAII。
class CppEmitter {
  /// 为 true 时发射 C 而不是 C++。
  final bool emitC;

  CppEmitter({this.emitC = true});

  /// 前向声明缓冲区
  final StringBuffer _fwdBuf = StringBuffer();

  /// 结构体/类定义缓冲区
  StringBuffer _structBuf = StringBuffer();

  /// 函数实现缓冲区（多文件模式下指向当前发射单元的缓冲区）
  StringBuffer _implBuf = StringBuffer();

  /// main 函数缓冲区
  final StringBuffer _mainBuf = StringBuffer();

  /// 缩进级别
  int _indent = 0;

  /// 变量计数器
  int _varCounter = 0;

  /// 已声明的变量集合（用于避免变量名冲突）
  final Set<String> _declaredVariables = {};

  /// catch 块中的异常变量名（这些变量是 DartException&，不是 AnyGC*）
  final Set<String> _catchExceptionVars = {};

  /// 变量名映射（用于处理变量名冲突）
  final Map<String, String> _variableNameMappings = {};

  /// 当前作用域中的闭包参数名称（用于解决 # 后缀变量名问题）
  final Set<String> _currentClosureParamNames = {};

  /// 变量类型映射（用于判断变量是否是 AnyGC* 类型）
  final Map<String, String> _variableTypeMap = {};

  /// 枚举常量索引映射：'EnumName.constantName' → index
  final Map<String, int> _enumConstantIndices = {};

  /// 函数返回类型映射：'funcName' → C++ return type
  final Map<String, String> _functionReturnTypes = {};

  /// 闭包计数器
  int _closureCounter = 0;

  /// C 局部函数：名字 → 文件级调用函数。递归时第一参是 `_env`。
  final Map<String, String> _cLocalInvoke = {};
  final List<String> _cLocalFnStack = [];

  /// 当前局部函数里按指针捕获、需要 `(*name)` 访问的变量。
  final Set<VariableDeclaration> _cPtrCaptures = {};

  /// 已发出的前向声明
  final Set<String> _emittedForwardDecls = {};

  /// 已解析的函数返回类型（函数名 → 返回类型）
  final Map<String, String> _resolvedFuncReturnTypes = {};

  /// 已发出的结构体定义
  final Set<String> _emittedStructs = {};

  /// 当前函数返回类型
  String _currentReturnType = 'void';

  /// 需要 Box 化的变量（被闭包捕获的可变基础类型变量）
  final Set<VariableDeclaration> _boxedVars = {};

  /// 当前闭包 env 中新装箱的值类型捕获变量（需要在创建时用 new BoxType(var) 包装）
  final Set<VariableDeclaration> _envBoxedVars = {};

  /// 当前作用域中所有已装箱的变量（_boxedVars + _envBoxedVars + 外层继承，用于 ->value 访问）
  final Set<VariableDeclaration> _scopeBoxedVars = {};

  /// 当前函数是否为 async 函数
  bool _isAsyncFunction = false;

  /// 当前是否在闭包 trampoline 中生成代码（trampoline 返回 AnyGC*，需要装箱返回值）
  bool _inClosureTrampoline = false;

  List<_CppFinallyContext> _finallyStack = [];
  Map<TreeNode, _CppJumpTarget> _jumpTargets = {};

  /// async 函数内部返回类型（Promise<T> 中的 T）
  String _asyncInnerType = 'AnyGC*';

  /// 当前生成器函数的元素类型（sync*/async* 中 List<T> 的 T）
  String? _currentGeneratorInnerType;

  /// 泛型构造函数中期望的集合元素类型（用于将 List<AnyGC*> 替换为正确的类型）
  String? _expectedCollectionElementType;

  /// 泛型构造函数中期望的 Map 键值类型
  String? _expectedMapKeyType;
  String? _expectedMapValueType;

  /// 当前类名
  String _currentClassName = '';
  bool _cHasThis = false;

  /// 当前作用域内的模板类型参数名称（用于判断 static_cast 是否可用）
  Set<String> _inScopeTypeParams = {};

  /// 类型提升映射：变量名 -> 提升后的类型（用于 is 检查后的 ClassInfo 派发）
  final Map<String, DartType> _typePromotions = {};

  /// 已清理的名称缓存
  final Map<String, String> _cleanedNames = {};

  /// 所有用户自定义类名集合
  final Set<String> _userClasses = {};

  /// 所有 mixin 名称集合
  final Set<String> _mixinNames = {};

  /// 所有 enum 名称集合
  final Set<String> _enumNames = {};

  /// 类继承关系
  final Map<String, String> _classHierarchy = {};

  /// 类 → 其所有虚方法名列表
  final Map<String, List<_VTableEntry>> _classVTableEntries = {};

  // ── selector 扁平表 ──
  // 可覆盖方法在全局被分配一个稳定整数 id，每个类生成一张定长函数指针表
  // （父表复制 + 覆盖打补丁）。派发按 slots[SEL_x] 取，不依赖 ClassInfo
  // 结构体的继承布局，因此 implements 多接口天然成立，且可直译为 C。
  /// selector 字段名 → 全局 id
  final Map<String, int> _selectorIds = {};

  /// selector 字段名 → 规范签名（返回类型, 形参个数，不含 this）
  final Map<String, _SelectorSig> _selectorSigs = {};

  /// 签名在所有声明类间一致、且不含模板参数的 selector。
  /// 只有这些走 slots 表；其余保留原 ClassInfo 结构体字段路径。
  final Set<String> _selectorTableReady = {};

  /// 出现在 implements / 纯抽象接口角色中的类名（短名 = 接口视图）
  final Set<String> _interfaceClasses = {};

  /// 既被 extends 又被 implements：需生成 Xxx_extends_* 继承层
  final Set<String> _extendsSplitClasses = {};

  /// 类 → 其 Class AST 节点
  final Map<String, Class> _classNodes = {};
  final Map<String, Class> _coreCollectionClasses = {};

  /// 合成名称集合
  final Set<String> _syntheticLoweredNames = {};

  /// 方法级泛型特化
  final Map<String, Map<String, Set<MethodSpecEntry>>> _methodTypeSpecializations = {};

  /// 检查类（含祖先）是否有对应的 struct 字段（非静态）
  bool _classHasStructField(String className, String fieldName) {
    final cls = _classNodes[className];
    if (cls == null) return false;
    for (final f in cls.fields) {
      if (!f.isStatic && f.name.text == fieldName) return true;
    }
    // 检查祖先类（包括 mixin application 类）
    var ancestor = cls.superclass;
    while (ancestor != null) {
      for (final f in ancestor.fields) {
        if (!f.isStatic && f.name.text == fieldName) return true;
      }
      ancestor = ancestor.superclass;
    }
    return false;
  }

  /// 已生成的方法实现函数名集合（防止重复生成）
  final Set<String> _emittedImplementations = {};

  /// null 命名变量的映射（VariableDeclaration → 生成的名称）
  final Map<VariableDeclaration, String> _nullNamedVarMap = {};

  /// 变量重命名映射（VariableDeclaration → 实际 C++ 名称），用于处理变量名冲突
  final Map<VariableDeclaration, String> _varDeclNameMap = {};

  String get _pad => '    ' * _indent;

  /// Let 提升缓冲：语句级上下文中非 null。
  /// Let 表达式的变量声明被写入该缓冲（前置到语句之前），
  /// 表达式本身只留下函数体，从而消除 IIFE lambda。
  /// 仅沿 let 链主干保持激活；进入任何子表达式前必须置空，
  /// 以保证实参/操作数的求值顺序不变。
  StringBuffer? _letHoistBuf;

  /// 语法糖展开缓冲：BlockExpression 等语法糖展开为文件级
  /// static inline _sugar_<ClassName>_<N>(<关联变量>...) 函数，
  /// 原位置替换为函数调用。语义等价：函数不被调用即不执行，
  /// 短路/条件位置天然保留。
  /// 多文件模式下指向当前发射单元的缓冲区。
  StringBuffer _sugarBuf = StringBuffer();
  int _sugarCounter = 0;

  /// 各用户库的发射单元（多文件模式的输出单位）
  final List<_LibEmission> _libEmissions = [];

  /// 模板（泛型）类的实现必须放进共享头文件：模板在任意翻译单元被实例化，
  /// 其方法/vptr wrapper/gcMark 定义若只落在所属库 .cpp，跨库实例化会链接失败。
  /// 这两个缓冲收集模板类实现，装配时追加到头文件（位于全部结构体定义之后）。
  final StringBuffer _headerSugarBuf = StringBuffer();
  final StringBuffer _headerImplBuf = StringBuffer();

  /// Library → 其发射单元
  final Map<Library, _LibEmission> _emissionByLib = {};

  /// Class → 所属发射单元（类定义/方法实现落盘到所属库的 .cpp）
  final Map<Class, _LibEmission> _classOwner = {};

  /// Class → typeId 种子（库 importUri + 跨库改名消歧前的原始类名）。
  /// 改名前捕获，保证同一 Dart 类型在独立编译的 wasm 模块（MAIN/SIDE_MODULE）
  /// 中生成相同 typeId —— 改名前缀依赖当次编译的库集合，跨模块不稳定。
  final Map<Class, String> _typeIdSeeds = {};

  /// 语句级上下文发射表达式（ExpressionStatement/Return/VariableDeclaration 初始化器）。
  /// 当表达式是 Let 时激活提升：let 变量声明前置到语句之前，消除 IIFE。
  /// 提升后声明与主体保持原求值顺序（声明先执行），表达式中可能出现的
  /// throw 等关键字在语句位置同样合法。
  String _emitExprWithLetHoisting(Expression expr, StringBuffer buf) {
    if (expr is! Let) return _emitCppExpr(expr);
    final savedHoist = _letHoistBuf;
    final hb = StringBuffer();
    _letHoistBuf = hb;
    final value = _emitCppExpr(expr);
    _letHoistBuf = savedHoist;
    for (final line in hb.toString().trimRight().split('\n')) {
      if (line.isNotEmpty) buf.writeln('$_pad$line');
    }
    return value;
  }

  /// let 链主干的子表达式发射：子表达式是 Let 时保持提升激活（链延续）；
  /// 否则临时停用提升——防止深层子表达式中的 Let 被错误前置，
  /// 保证实参/操作数的求值顺序不变。
  String _emitLetChainExpr(Expression e) {
    if (e is Let) return _emitCppExpr(e);
    final saved = _letHoistBuf;
    _letHoistBuf = null;
    final r = _emitCppExpr(e);
    _letHoistBuf = saved;
    return r;
  }

  // ==========================================================================
  // 主入口
  // ==========================================================================

  /// 生成 C++ 代码（单文件模式：所有用户库合并为一个源码字符串）
  String emit(Component component) {
    _runPipeline(component);
    return _assembleSingleFile();
  }

  /// 生成 C++ 代码（多文件模式：每个用户库一个 .cpp + 共享声明头文件）
  CppEmissionResult emitFiles(
    Component component,
    String outDir, {
    String? runtimeIncludeDir,
    String? programName,
  }) {
    final runtimeDir = Directory(
            runtimeIncludeDir ?? (emitC ? 'lib/platform/c' : 'lib/platform/cpp'))
        .absolute
        .path;
    final runtimeHeader = emitC ? 'dart2c.h' : 'dart2cpp_lowered.h';
    if (!File('$runtimeDir/$runtimeHeader').existsSync()) {
      throw ArgumentError.value(runtimeIncludeDir, 'runtimeIncludeDir',
          '$runtimeHeader not found under $runtimeDir');
    }
    _runPipeline(component);

    final dir = Directory(outDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);

    // 入口库：main 所在库；缺省取第一个用户库
    final entry = _entryEmission(component);
    final requestedProgramName = programName ?? entry.fileBase;
    final sanitizedProgramName = _sanitizeCppIdent(requestedProgramName);
    final progName =
        sanitizedProgramName.isEmpty ? 'program' : sanitizedProgramName;
    final headerName = '$progName.h';

    // ── 共享声明头文件 ──
    final header = StringBuffer();
    header.writeln('// Generated by dart2cpp — 共享声明（所有用户库的类/函数声明）');
    header.writeln('// 程序入口: ${entry.library.importUri}');
    header.writeln('#pragma once');
    if (emitC) {
      header.writeln('#include "dart2c.h"');
    } else {
      header.writeln('#include "dart2cpp_lowered.h"');
      header.writeln('#include <exception>');
    }
    header.writeln();
    final selEnum = _emitSelectorEnum();
    if (selEnum.isNotEmpty) {
      header.write(selEnum);
      header.writeln();
    }
    if (_fwdBuf.isNotEmpty) {
      header.write(_fwdBuf);
      header.writeln();
    }
    if (_structBuf.isNotEmpty) {
      header.write(_structBuf);
    }
    // 模板类实现追加到头文件（结构体定义之后；糖先于实现）
    if (_headerSugarBuf.isNotEmpty) {
      header.writeln();
      header.write(_headerSugarBuf);
    }
    if (_headerImplBuf.isNotEmpty) {
      header.writeln();
      header.write(_headerImplBuf);
    }
    void writeIfChanged(String path, String content) {
      final file = File(path);
      if (!file.existsSync() || file.readAsStringSync() != content) {
        file.writeAsStringSync(content);
      }
    }

    final headerPath = '${dir.path}/$headerName';
    final headerText = emitC ? lowerGeneratedCppToC(header.toString()) : header.toString();
    writeIfChanged(headerPath, headerText);

    // ── 每个有实现的库一个 .cpp ──
    final cppPaths = <String>[];
    for (final e in _libEmissions) {
      if (!e.hasImplementation) continue; // 纯声明库（如纯接口库）无需 .cpp
      final cpp = StringBuffer();
      cpp.writeln('// Generated by dart2cpp from ${e.library.importUri}');
      cpp.writeln('#include "$headerName"');
      cpp.writeln();
      if (e.sugarBuf.isNotEmpty) {
        cpp.write(e.sugarBuf);
      }
      if (e.implBuf.isNotEmpty) {
        cpp.write(e.implBuf);
      }
      final ext = emitC ? 'c' : 'cpp';
      final cppPath = '${dir.path}/${e.fileBase}.$ext';
      final body = emitC ? lowerGeneratedCppToC(cpp.toString()) : cpp.toString();
      writeIfChanged(cppPath, body);
      cppPaths.add(cppPath);
    }

    // ── 构建脚本 ──
    final buildScript = StringBuffer();
    buildScript.writeln('#!/usr/bin/env bash');
    buildScript.writeln('# Generated by dart2cpp — 编译业务库并链接共享运行库');
    buildScript.writeln('set -e');
    buildScript.writeln('cd "\$(dirname "\$0")"');
    buildScript.writeln('runtime_dir=${_shellQuote(runtimeDir)}');
    buildScript.writeln('program=${_shellQuote(progName)}');
    buildScript.writeln('header=${_shellQuote(headerName)}');
    if (emitC) {
      buildScript.writeln('user_sources=(');
      for (final p in cppPaths) {
        buildScript.writeln('  ${_shellQuote('./${File(p).uri.pathSegments.last}')}');
      }
      buildScript.writeln(')');
      buildScript.writeln('clang -std=c11 -I "\$runtime_dir" -I . "\${user_sources[@]}" "\$runtime_dir/dart2c.c" -o "\$program"');
      final buildScriptPath = '${dir.path}/build.sh';
      writeIfChanged(buildScriptPath, buildScript.toString());
      try {
        Process.runSync('chmod', ['+x', buildScriptPath]);
      } catch (_) {}
      return CppEmissionResult(
        headerPath: headerPath,
        cppPaths: cppPaths,
        entryCppPath: '${dir.path}/${entry.fileBase}.c',
        buildScriptPath: buildScriptPath,
      );
    }
    buildScript.writeln('user_sources=(');
    for (final p in cppPaths) {
      buildScript.writeln('  ${_shellQuote('./${File(p).uri.pathSegments.last}')}');
    }
    buildScript.writeln(')');
    buildScript.write(r'''
shopt -s nullglob
compiler="$(command -v "${CXX:-clang++}")"
version="$("$compiler" --version)"
build_dir=.dart2cpp
mkdir -p "$build_dir"
runtime_lib_dir="$runtime_dir/.dart2cpp_runtime"
case "$(uname -s)" in
    Darwin) runtime_shared="$runtime_lib_dir/libdart2cpp_runtime.dylib" ;;
    *) runtime_shared="$runtime_lib_dir/libdart2cpp_runtime.so" ;;
esac
business_lib="lib${program}.a"
tmp="$build_dir/tmp.$$"
trap 'rm -f -- "$tmp"' EXIT
runtime_meta="$runtime_lib_dir/library.stamp"
lib_sig_before=""
meta_sig_before=""
if [[ -f "$runtime_shared" ]]; then
    lib_sig_before="$(cksum "$runtime_shared")"
fi
if [[ -f "$runtime_meta" ]]; then
    meta_sig_before="$(cksum "$runtime_meta")"
fi
# 运行库在 runtime 目录下只构建一份；多个业务的 build.sh 指向同一 runtime_dir 即共享它。
if ! CXX="$compiler" OUT_DIR="$runtime_lib_dir" bash "$runtime_dir/build_runtime.sh"; then
    rm -f -- "$build_dir/link.stamp"
    exit 1
fi
lib_sig_after="$(cksum "$runtime_shared")"
meta_sig_after="$(cksum "$runtime_meta")"
stamp="$build_dir/compiler.stamp"
printf '%s\n' "$compiler" "$version" > "$tmp"
force=0
if [[ ! -f "$stamp" || "$compiler" -nt "$stamp" ]] || ! cmp -s "$tmp" "$stamp"; then
    mv -f -- "$tmp" "$stamp"
    force=1
fi
# bash -nt 只有秒级精度：同一秒内"先编译、后改依赖"会漏判重编。
# 逐对象失效判断改用内容指纹（cksum），而非 mtime 比较。
runtime_headers=("$runtime_dir"/*.h)
base_sig() {
    cksum "${0##*/}"
    local h
    for h in "${runtime_headers[@]}"; do
        cksum "$h"
    done
}
user_common="$( { base_sig; cksum "$header"; } | cksum )"
objects=()
rebuild_business=0
for source in "${user_sources[@]}"; do
    object="$build_dir/user.${source##*/}.o"
    sig="$build_dir/user.${source##*/}.o.sig"
    objects+=("$object")
    rebuild=$force
    if (( ! rebuild )) && [[ -f "$object" ]]; then
        printf '%s\n' "$user_common" > "$tmp"
        cksum "$source" >> "$tmp"
        if ! cmp -s "$tmp" "$sig"; then
            rebuild=1
        fi
    fi
    if [[ ! -f "$object" ]]; then
        rebuild=1
    fi
    if (( rebuild )); then
        printf 'Compiling %s\n' "$source"
        if ! "$compiler" -std=c++17 -fPIC -I "$runtime_dir" -I . -c "$source" -o "$tmp"; then
            rm -f -- "$tmp"
            exit 1
        fi
        mv -f -- "$tmp" "$object"
        printf '%s\n' "$user_common" > "$tmp"
        cksum "$source" >> "$tmp"
        mv -f -- "$tmp" "$sig"
        rebuild_business=1
    fi
done
business_stamp="$build_dir/business.stamp"
printf '%s\0' "${user_sources[@]}" > "$tmp"
if [[ ! -f "$business_lib" || ! -f "$business_stamp" ]] || ! cmp -s "$tmp" "$business_stamp" || (( rebuild_business )); then
    rm -f -- "$business_lib"
    ar rcs "$business_lib" "${objects[@]}"
    mv -f -- "$tmp" "$business_stamp"
    rebuild_business=1
fi
link_stamp="$build_dir/link.stamp"
{
    printf '%s\0' "${user_sources[@]}"
    cksum "$runtime_shared"
    cksum "$runtime_meta"
    cksum "$business_lib"
} > "$tmp"
relink=0
if (( rebuild_business )); then
    relink=1
fi
# 注释级修改可能不改变 .dylib 字节，但 library.stamp 记录了源文件指纹。
if [[ "$lib_sig_before" != "$lib_sig_after" || "$meta_sig_before" != "$meta_sig_after" ]]; then
    relink=1
fi
if [[ ! -f "$program" || ! -f "$link_stamp" ]] || ! cmp -s "$tmp" "$link_stamp"; then
    relink=1
fi
if (( relink )); then
    printf 'Linking %s\n' "$program"
    rm -f -- "$link_stamp"
    # 业务库整包链入，避免静态库按需抽取丢掉某个翻译单元的动态初始化。
    if [[ "$(uname -s)" == Darwin ]]; then
        "$compiler" -std=c++17 -o "$program" -Wl,-force_load,"$business_lib" "$runtime_shared"
    else
        "$compiler" -std=c++17 -o "$program" \
            -Wl,--whole-archive "$business_lib" -Wl,--no-whole-archive \
            "$runtime_shared" -Wl,-rpath,"$runtime_lib_dir"
    fi
    mv -f -- "$tmp" "$link_stamp"
fi
''');
    final buildScriptPath = '${dir.path}/build.sh';
    writeIfChanged(buildScriptPath, buildScript.toString());
    try {
      Process.runSync('chmod', ['+x', buildScriptPath]);
    } catch (_) {
      // 忽略权限设置失败（不影响产物）
    }

    return CppEmissionResult(
      headerPath: headerPath,
      cppPaths: cppPaths,
      entryCppPath: '${dir.path}/${entry.fileBase}.cpp',
      buildScriptPath: buildScriptPath,
    );
  }

  /// 入口库发射单元：component.mainMethod 所在库；缺省第一个用户库
  _LibEmission _entryEmission(Component component) {
    final mainProc = component.mainMethod;
    if (mainProc != null) {
      final lib = mainProc.enclosingLibrary;
      final e = _emissionByLib[lib];
      if (e != null) return e;
    }
    return _libEmissions.first;
  }

  /// 判断是否是用户库（需要转换的库）。
  /// `dart:` 库由运行时头文件提供；`package:` 库（多 package 支持）与
  /// 本地文件库一并参与转换。
  /// `native_host.dart` 是底层扩展的 Dart 实现，转 C++ 时不发射，
  /// 调用点落到运行时同名函数。
  static bool _isUserLibrary(Library lib) {
    final uri = lib.importUri.toString();
    if (uri.startsWith('dart:')) return false;
    if (_isNativeHostLibrary(lib)) return false;
    return true;
  }

  /// 底层扩展库：导出 dart2cppHostLoadLibrary，函数体只在 Dart VM 上执行。
  static bool _isNativeHostLibrary(Library lib) {
    final uri = lib.importUri.toString();
    if (!uri.endsWith('/native_host.dart')) return false;
    for (final proc in lib.procedures) {
      if (proc.name.text == 'dart2cppHostLoadLibrary') return true;
    }
    return false;
  }

  /// Quote one argument for the generated POSIX shell script.
  static String _shellQuote(String value) =>
      "'${value.replaceAll("'", "'\"'\"'")}'";

  /// 完整转换流水线：改名消歧 → 收集分析 → 三阶段发射。
  /// 完成后各缓冲区就绪，由 [emit] / [emitFiles] 装配输出。
  void _runPipeline(Component component) {
    _coreCollectionClasses.clear();
    for (final lib in component.libraries) {
      if (lib.importUri.toString() != 'dart:core') continue;
      for (final cls in lib.classes) {
        if (cls.name == 'List' || cls.name == 'Set' || cls.name == 'Map') {
          _coreCollectionClasses[cls.name] = cls;
        }
      }
    }
    // ── 重置所有状态 ──
    _fwdBuf.clear();
    _structBuf = StringBuffer();
    _implBuf = StringBuffer();
    _mainBuf.clear();
    _sugarBuf = StringBuffer();
    _sugarCounter = 0;
    _headerSugarBuf.clear();
    _headerImplBuf.clear();
    _emittedForwardDecls.clear();
    _resolvedFuncReturnTypes.clear();
    _emittedStructs.clear();
    _emittedImplementations.clear();
    _userClasses.clear();
    _mixinNames.clear();
    _enumNames.clear();
    _classHierarchy.clear();
    _classVTableEntries.clear();
    _selectorIds.clear();
    _selectorSigs.clear();
    _selectorTableReady.clear();
    _classNodes.clear();
    _syntheticLoweredNames.clear();
    _methodTypeSpecializations.clear();
    _declaredVariables.clear();
    _variableNameMappings.clear();
    _interfaceClasses.clear();
    _extendsSplitClasses.clear();
    _libEmissions.clear();
    _emissionByLib.clear();
    _classOwner.clear();
    _typeIdSeeds.clear();
    _cleanedNames.clear();

    final userLibs = component.libraries.where(_isUserLibrary).toList();

    // ── 为每个用户库计算唯一文件基名（同时作为跨库改名前缀） ──
    final takenBases = <String>{};
    for (final lib in userLibs) {
      final emission = _LibEmission(lib, _computeFileBase(lib, takenBases));
      _libEmissions.add(emission);
      _emissionByLib[lib] = emission;
    }

    // ── typeId 种子：库 URI + 原始类名（必须在改名消歧改写 cls.name 之前） ──
    for (final lib in userLibs) {
      final libUri = lib.importUri.toString();
      for (final cls in lib.classes) {
        _typeIdSeeds[cls] = '$libUri::${cls.name}';
      }
    }

    // ── 跨库同名符号改名消歧（必须在收集之前，保证全部索引 key 一致） ──
    _disambiguateCrossLibrarySymbols(userLibs, component);

    // 用户类与运行时类同名时，按名映射会让运行时实现顶替用户代码；改名后按普通用户类生成。
    for (final lib in userLibs) {
      for (final cls in lib.classes) {
        if (!cls.isEnum && _runtimeClassNames.contains(cls.name)) {
          cls.name = 'User${cls.name}';
        }
      }
      for (final proc in lib.procedures) {
        if (_runtimeFunctionNames.contains(proc.name.text) ||
            (emitC && proc.name.text == 'print')) {
          proc.name = Name('user_${proc.name.text}', proc.name.library ?? lib);
        }
      }
    }

    // ── 第一遍：收集类信息（复用 _ClassInfoCollector 的分析逻辑） ──
    final collector = _ClassInfoCollector();
    for (final lib in userLibs) {
      collector._collectClassInfo(lib);
    }

    // 复制分析结果
    _userClasses.addAll(collector._userClasses);
    _mixinNames.addAll(collector._mixinNames);
    _enumNames.addAll(collector._enumNames);
    _classHierarchy.addAll(collector._classHierarchy);
    _classVTableEntries.addAll(collector._classVTableEntries);
    _classNodes.addAll(collector._classNodes);
    _syntheticLoweredNames.addAll(collector._syntheticLoweredNames);

    // ── 第二遍：预扫描泛型特化 ──
    for (final lib in userLibs) {
      collector._collectMethodTypeSpecializations(lib);
    }
    _methodTypeSpecializations.addAll(collector._methodTypeSpecializations);

    // 全局 selector 分配：必须在生成代码之前完成，
    // 因为 ClassInfo 表和派发点都要引用同一套 id。
    _buildSelectorRegistry();
    _buildInterfaceRoles();

    // ── 记录 Class → 所属库 ──
    for (final e in _libEmissions) {
      for (final cls in e.library.classes) {
        _classOwner[cls] = e;
      }
    }

    // ── 阶段 1a：全部库的结构体/枚举/mixin 前向声明（顺序无关） ──
    for (final e in _libEmissions) {
      _emitLibraryForwardDecls(e.library);
    }

    // ── 阶段 1b：各库的声明级产物（枚举/mixin 整体、方法与函数前向声明） ──
    for (final e in _libEmissions) {
      _switchEmission(e);
      _emitLibraryDeclarations(e.library);
    }

    // ── 阶段 2：类定义按跨库全局拓扑序发射（父类/接口先于子类/实现类） ──
    final allClasses = <Class>[];
    for (final e in _libEmissions) {
      allClasses.addAll(e.library.classes.where(_isEmittableClass));
    }
    for (final cls in _topologicalSortClassesGlobal(allClasses)) {
      final owner = _classOwner[cls];
      if (owner != null) _switchEmission(owner);
      // 模板类的实现（方法/构造/vptr wrapper/gcMark）改写入共享头缓冲，
      // 保证任意翻译单元实例化时可见（跨库泛型依赖）
      final isTemplate = cls.typeParameters.isNotEmpty;
      final savedImpl = _implBuf;
      final savedSugar = _sugarBuf;
      if (isTemplate) {
        _implBuf = _headerImplBuf;
        _sugarBuf = _headerSugarBuf;
      }
      _emitCppClass(cls);
      _implBuf = savedImpl;
      _sugarBuf = savedSugar;
    }

    // ── 阶段 3：各库的实现级产物（顶层函数/字段、缺失 lowered 方法） ──
    for (final e in _libEmissions) {
      _switchEmission(e);
      _emitLibraryImplementations(e.library);
    }
  }

  /// 切换当前发射单元：_implBuf/_sugarBuf 指向该库的缓冲区
  void _switchEmission(_LibEmission e) {
    _implBuf = e.implBuf;
    _sugarBuf = e.sugarBuf;
  }

  /// 类是否参与「类定义」发射（排除 mixin 声明/枚举/合成类/运行时类）
  bool _isEmittableClass(Class cls) {
    return !cls.isMixinDeclaration &&
        !_isEnumClass(cls) &&
        !cls.name.contains('&') &&
        !cls.isMixinApplication &&
        !_isRuntimeClass(cls);
  }

  /// 单文件模式装配：保持旧版布局（声明 → 糖 → 实现）
  String _assembleSingleFile() {
    final result = StringBuffer();
    if (emitC) {
      result.writeln('/* Generated by dart2cpp — C11 */');
      result.writeln('#include "dart2c.h"');
    } else {
      result.writeln('#include "dart2cpp_lowered.h"');
      result.writeln('#include <exception>');
    }
    result.writeln();

    final selEnum = _emitSelectorEnum();
    if (selEnum.isNotEmpty) {
      result.write(selEnum);
      result.writeln();
    }

    if (_fwdBuf.isNotEmpty) {
      result.write(_fwdBuf);
      result.writeln();
    }

    if (_structBuf.isNotEmpty) {
      result.write(_structBuf);
      result.writeln();
    }

    // 模板类实现（位于全部结构体定义之后，糖先于实现）
    if (_headerSugarBuf.isNotEmpty) result.write(_headerSugarBuf);
    if (_headerImplBuf.isNotEmpty) {
      result.write(_headerImplBuf);
      result.writeln();
    }

    // 糖函数先于所有实现（与旧版单缓冲布局一致）
    for (final e in _libEmissions) {
      if (e.sugarBuf.isNotEmpty) result.write(e.sugarBuf);
    }
    for (final e in _libEmissions) {
      if (e.implBuf.isNotEmpty) result.write(e.implBuf);
    }

    final text = result.toString();
    final dump = Platform.environment['D2C_DUMP_PRELOWER'];
    if (emitC && dump != null) File(dump).writeAsStringSync(text);
    return emitC ? lowerGeneratedCppToC(text) : text;
  }

  // ==========================================================================
  // 多库支持：文件基名 / 跨库改名消歧
  // ==========================================================================

  /// 清洗为合法 C++ 标识符片段
  String _sanitizeCppIdent(String s) {
    var r = s.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
    if (r.isNotEmpty && RegExp(r'^[0-9]').hasMatch(r)) r = '_$r';
    return r;
  }

  /// 为用户库计算唯一的 .cpp 文件基名（同时作为跨库改名前缀）。
  /// file: URI 取 basename；package: URI 取 `包名_路径`；冲突时依次
  /// 尝试父目录名与数字后缀。
  String _computeFileBase(Library lib, Set<String> taken) {
    final uri = lib.importUri;
    String base;
    List<String> hints; // 冲突时的消歧素材（父目录等）
    if (uri.scheme == 'package') {
      // package:pkg/path/to/file.dart → pkg_path_to_file
      final path = uri.path.endsWith('.dart')
          ? uri.path.substring(0, uri.path.length - 5)
          : uri.path;
      base = _sanitizeCppIdent(path.replaceAll('/', '_'));
      hints = const [];
    } else {
      final segments = uri.pathSegments;
      final fileName = segments.isNotEmpty ? segments.last : 'lib';
      base = _sanitizeCppIdent(
          fileName.endsWith('.dart') ? fileName.substring(0, fileName.length - 5) : fileName);
      hints = segments.length >= 2
          ? [_sanitizeCppIdent(segments[segments.length - 2])]
          : const [];
    }
    if (base.isEmpty) base = 'lib';

    if (taken.add(base)) return base;
    for (final hint in hints) {
      if (hint.isEmpty || hint == base) continue;
      final candidate = '${hint}_$base';
      if (taken.add(candidate)) return candidate;
    }
    var i = 2;
    var candidate = '${base}_$i';
    while (!taken.add(candidate)) {
      i++;
      candidate = '${base}_$i';
    }
    return candidate;
  }

  /// 类的 typeId 种子字面量（库 URI + 原始类名，转义后嵌入 C 字符串）
  String _typeIdSeedLiteral(Class cls) => _cEscaped(_typeIdSeeds[cls]!);

  /// 接口名 → 接口自身 ClassInfo 的 typeId 种子字面量。
  /// 适配表的 typeId 必须与接口自身 _classInfo 的 typeId 一致，
  /// _inheritMatches 才能跨模块按 typeId 匹配到适配表。
  String _ifaceTypeIdSeedLiteral(String ifaceName) {
    final node = _classNodes[ifaceName];
    final seed = node != null ? _typeIdSeeds[node] : null;
    return _cEscaped(seed ?? ifaceName);
  }

  /// 在原始名前插入库前缀（保留私有名的前导下划线）：
  /// `Dog` → `liba_Dog`；`_Dog&Animal&M` → `_liba_Dog&Animal&M`
  static String _prefixRawName(String raw, String prefix) {
    if (raw.startsWith('_')) {
      return '_${prefix}_${raw.substring(1)}';
    }
    return '${prefix}_$raw';
  }

  /// 跨库同名顶层符号改名消歧。
  ///
  /// 当多个用户库定义了同名类/枚举/mixin/顶层函数/顶层字段时，旧实现会把
  /// 它们平铺到同一 C++ 全局作用域并静默合并（产出错误代码）。这里在收集
  /// 之前直接改写 Kernel AST 节点名称（Class.name / Procedure.name /
  /// Field.name），为每个冲突符号插入所属库前缀——所有下游引用（类型、
  /// 调用、继承、vtable、泛型特化 key）都经由节点取名的，因此自动一致。
  ///
  /// 入口 `main`（component.mainMethod）永不改名，保持全局 `int main()`。
  void _disambiguateCrossLibrarySymbols(
      List<Library> userLibs, Component component) {
    final mainProc = component.mainMethod;
    final emissionOf = <TreeNode, _LibEmission>{};
    for (final e in _libEmissions) {
      emissionOf[e.library] = e;
    }

    // 循环处理：改名后的新名称理论上仍可能撞上既有名称，直到稳定。
    for (var round = 0; round < 4; round++) {
      var renamedAny = false;

      // ── 类（含枚举/mixin/合成 mixin 中间类） ──
      final classDefs = <String, List<Class>>{};
      for (final lib in userLibs) {
        for (final cls in lib.classes) {
          final display = cls.name.contains('&')
              ? _sanitizeSyntheticName(cls.name)
              : cls.name;
          classDefs.putIfAbsent(display, () => []).add(cls);
        }
      }
      for (final entry in classDefs.entries) {
        final classes = entry.value;
        if (classes.length < 2) continue;
        final libs = classes.map((c) => c.parent).toSet();
        if (libs.length < 2) continue; // 同库内重名不属于跨库问题
        for (final cls in classes) {
          final owner = _emissionByLib[cls.parent as Library];
          if (owner == null) continue;
          cls.name = _prefixRawName(cls.name, owner.fileBase);
          renamedAny = true;
        }
      }

      // ── 顶层函数 ──
      final procDefs = <String, List<Procedure>>{};
      for (final lib in userLibs) {
        for (final proc in lib.procedures) {
          procDefs.putIfAbsent(proc.name.text, () => []).add(proc);
        }
      }
      for (final entry in procDefs.entries) {
        final procs = entry.value;
        if (procs.length < 2) continue;
        final libs = procs.map((p) => p.parent).toSet();
        if (libs.length < 2) continue;
        for (final proc in procs) {
          if (identical(proc, mainProc)) continue; // 入口 main 保持原名
          final owner = _emissionByLib[proc.parent as Library];
          if (owner == null) continue;
          final newText = _prefixRawName(proc.name.text, owner.fileBase);
          proc.name = Name(newText, proc.name.library ?? owner.library);
          renamedAny = true;
        }
      }

      // ── 顶层字段 ──
      final fieldDefs = <String, List<Field>>{};
      for (final lib in userLibs) {
        for (final field in lib.fields) {
          fieldDefs.putIfAbsent(field.name.text, () => []).add(field);
        }
      }
      for (final entry in fieldDefs.entries) {
        final fields = entry.value;
        if (fields.length < 2) continue;
        final libs = fields.map((f) => f.parent).toSet();
        if (libs.length < 2) continue;
        for (final field in fields) {
          final owner = _emissionByLib[field.parent as Library];
          if (owner == null) continue;
          final newText = _prefixRawName(field.name.text, owner.fileBase);
          field.name = Name(newText, field.name.library ?? owner.library);
          renamedAny = true;
        }
      }

      if (!renamedAny) break;
      // 改名后名称缓存失效
      _cleanedNames.clear();
    }
  }

  // ==========================================================================
  // Library 处理（三阶段）
  // ==========================================================================

  /// 阶段 1a：库内所有结构体/枚举/mixin 的前向声明。
  /// 必须先于任何签名引用（跨库方法签名可能引用其他库的类型指针）。
  void _emitLibraryForwardDecls(Library lib) {
    for (final cls in lib.classes) {
      if (cls.isMixinDeclaration) {
        final cleanMixin = _cleanName(cls.name);
        final mixinTypeParams = cls.typeParameters;
        if (mixinTypeParams.isNotEmpty) {
          final mixinTemplateDecl = 'template<${mixinTypeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>';
          _addForwardDecl('$mixinTemplateDecl struct ${cleanMixin}Mixin');
        } else {
          _addForwardDecl('${cleanMixin}Mixin');
        }
        continue;
      }
      if (_isEnumClass(cls)) {
        // 枚举前向声明提前到全局阶段，保证跨库签名可见
        _addForwardDecl(cls.name);
        continue;
      }
      final name = _cleanName(cls.name);
      if (_syntheticLoweredNames.contains(cls.name)) continue;
      if (cls.name.contains('&')) continue;
      if (_userClasses.contains(cls.name)) {
        final typeParams = cls.typeParameters;
        if (typeParams.isNotEmpty) {
          final templateDecl = 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>';
          _addForwardDecl('$templateDecl struct ${name}Value');
        } else {
          _addForwardDecl('struct ${name}Value');
        }
      }
    }
  }

  /// 阶段 1b：库内声明级产物——枚举/mixin 整体发射、类方法与顶层函数
  /// 的前向声明。枚举/mixin 的实现部分写入其所属库缓冲区。
  void _emitLibraryDeclarations(Library lib) {
    // 处理枚举
    for (final cls in lib.classes) {
      if (_isEnumClass(cls)) {
        _emitCppEnum(cls);
      }
    }

    // 处理 Mixin
    for (final cls in lib.classes) {
      if (cls.isMixinDeclaration) {
        final savedImpl = _implBuf;
        final savedSugar = _sugarBuf;
        if (cls.typeParameters.isNotEmpty) {
          _implBuf = _headerImplBuf;
          _sugarBuf = _headerSugarBuf;
        }
        _emitCppMixin(cls);
        _implBuf = savedImpl;
        _sugarBuf = savedSugar;
      }
    }

    // 为所有类的方法生成前向声明（在类定义之前）
    for (final cls in lib.classes) {
      if (cls.isMixinDeclaration) continue;
      if (_isEnumClass(cls)) continue;
      if (cls.name.contains('&') || cls.isMixinApplication) continue;
      _emitCppMethodForwardDecls(cls);
    }

    // 为缺失的 lowered 方法生成前向声明（确保 wrapper 可以查找签名）
    // 先生成顶层函数的前向声明（这些包含 lowered 方法的实际签名）
    for (final proc in lib.procedures) {
      final funcName = _cleanName(proc.name.text);
      if (_emittedForwardDecls.contains(funcName) ||
          _emittedForwardDecls.any((decl) => decl.contains('$funcName('))) {
        continue;
      }
      _emitCppProcedureForwardDecl(proc);
    }
    for (final cls in lib.classes) {
      if (cls.isMixinDeclaration) continue;
      if (_isEnumClass(cls)) continue;
      if (cls.name.contains('&') || cls.isMixinApplication) continue;
      _emitMissingMethodForwardDecls(cls);
    }
  }

  /// 阶段 3：库内实现级产物——顶层函数、顶层字段、缺失 lowered 方法。
  void _emitLibraryImplementations(Library lib) {
    // 处理顶层函数
    for (final proc in lib.procedures) {
      final savedImpl = _implBuf;
      final savedSugar = _sugarBuf;
      // C++ 模板定义必须对调用方翻译单元可见。
      if (proc.function.typeParameters.isNotEmpty) {
        _implBuf = _headerImplBuf;
        _sugarBuf = _headerSugarBuf;
      }
      _emitCppProcedure(proc);
      _implBuf = savedImpl;
      _sugarBuf = savedSugar;
    }

    // 处理顶层字段
    for (final field in lib.fields) {
      if (field.isStatic) {
        _emitCppTopLevelField(field);
      }
    }

    // 为所有类生成缺失的 lowered 方法（这些方法在 lowered Dart 中是顶层函数）
    for (final cls in lib.classes) {
      if (cls.isMixinDeclaration) continue;
      if (_isEnumClass(cls)) continue;
      if (cls.name.contains('&') || cls.isMixinApplication) continue;
      final name = cls.name;
      if (_syntheticLoweredNames.contains(name)) continue;
      _emitMissingLoweredMethods(cls);
    }
  }

  /// 跨库全局拓扑排序：父类先于子类、接口先于实现类。
  /// 接口必须先行，因为实现类的适配表需要取接口 `_classInfo` 的地址
  /// （要求接口 Value 结构体已是完整类型）。循环 implements 容忍跳过。
  List<Class> _topologicalSortClassesGlobal(List<Class> classes) {
    final nameToClass = <String, Class>{};
    for (final cls in classes) {
      nameToClass[cls.name] = cls;
    }

    final result = <Class>[];
    final visited = <String>{};
    final inStack = <String>{};

    void visit(Class cls) {
      if (visited.contains(cls.name)) return;
      if (inStack.contains(cls.name)) return; // 循环依赖，跳过
      inStack.add(cls.name);

      // 先访问父类
      final superClass = cls.superclass;
      if (superClass != null && nameToClass.containsKey(superClass.name)) {
        visit(nameToClass[superClass.name]!);
      }
      // 再访问实现的接口（适配表依赖接口完整定义）
      for (final impl in cls.implementedTypes) {
        final ifaceName = impl.classNode.name;
        if (nameToClass.containsKey(ifaceName)) {
          visit(nameToClass[ifaceName]!);
        }
      }
      // 闭包环境随类内联生成，体内访问别的类成员时要求该类已是完整类型。
      final refs = _ClosureMemberRefs();
      cls.accept(refs);
      for (final dep in refs.classes) {
        final target = nameToClass[dep.name];
        if (target != null && !identical(target, cls)) visit(target);
      }

      inStack.remove(cls.name);
      visited.add(cls.name);
      result.add(cls);
    }

    for (final cls in classes) {
      visit(cls);
    }
    return result;
  }

  /// 检查方法体是否包含 SuperMethodInvocation
  bool _bodyContainsSuperCall(Statement body) {
    bool found = false;
    void check(TreeNode node) {
      if (found) return;
      if (node is SuperMethodInvocation) {
        found = true;
        return;
      }
      if (node is Block) {
        for (final s in node.statements) check(s);
      } else if (node is ExpressionStatement) {
        check(node.expression);
      } else if (node is ReturnStatement && node.expression != null) {
        check(node.expression!);
      } else if (node is IfStatement) {
        check(node.condition);
        check(node.then);
        if (node.otherwise != null) check(node.otherwise!);
      } else if (node is ForStatement) {
        for (final v in node.variables) check(v);
        if (node.condition != null) check(node.condition!);
        for (final u in node.updates) check(u);
        check(node.body);
      } else if (node is WhileStatement) {
        check(node.condition);
        check(node.body);
      } else if (node is VariableDeclaration && node.initializer != null) {
        check(node.initializer!);
      } else if (node is TryCatch) {
        check(node.body);
        for (final c in node.catches) check(c.body);
      } else if (node is TryFinally) {
        check(node.body);
        check(node.finalizer);
      } else if (node is LabeledStatement) {
        check(node.body);
      } else if (node is YieldStatement && node.expression != null) {
        check(node.expression!);
      } else if (node is InstanceInvocation) {
        check(node.receiver);
        for (final a in node.arguments.positional) check(a);
      } else if (node is StaticInvocation) {
        for (final a in node.arguments.positional) check(a);
      } else if (node is InstanceGet) {
        check(node.receiver);
      } else if (node is InstanceSet) {
        check(node.receiver);
        check(node.value);
      } else if (node is VariableSet) {
        check(node.value);
      } else if (node is ConditionalExpression) {
        check(node.condition);
        check(node.then);
        check(node.otherwise);
      } else if (node is LogicalExpression) {
        check(node.left);
        check(node.right);
      } else if (node is Not) {
        check(node.operand);
      } else if (node is StringConcatenation) {
        for (final e in node.expressions) check(e);
      } else if (node is AsExpression) {
        check(node.operand);
      } else if (node is IsExpression) {
        check(node.operand);
      } else if (node is NullCheck) {
        check(node.operand);
      } else if (node is AwaitExpression) {
        check(node.operand);
      } else if (node is ListLiteral) {
        for (final e in node.expressions) check(e);
      } else if (node is MapLiteral) {
        for (final entry in node.entries) {
          check(entry.key);
          check(entry.value);
        }
      } else if (node is Throw) {
        check(node.expression);
      } else if (node is FunctionInvocation) {
        check(node.receiver);
        for (final a in node.arguments.positional) check(a);
      } else if (node is BlockExpression) {
        check(node.body);
        check(node.value);
      }
    }
    check(body);
    return found;
  }

  /// 将 AnyGC* 转换为 C++ 类型的表达式
  String _anyPtrToCppExpr(String expr, String cppType) {
    switch (cppType) {
      case 'int64_t':
        return 'dynAs<int64_t>($expr)';
      case 'double':
        return 'dynAs<double>($expr)';
      case 'bool':
        return 'dynAs<bool>($expr)';
      case 'string':
        return emitC ? 'dstr_unbox($expr)' : 'dynAs<string>($expr)';
      default:
        if (cppType.endsWith('*')) {
          return 'reinterpret_cast<$cppType>($expr)';
        }
        return expr;
    }
  }

  /// 为类生成缺失的 lowered 方法
  /// 这些方法在 lowered Dart 中是顶层函数，但可能不在 lib.procedures 中
  void _emitMissingLoweredMethods(Class cls) {
    final className = _cleanName(cls.name);

    // 获取类的所有虚方法
    final vtableEntries = _classVTableEntries[className] ?? [];

    for (final entry in vtableEntries) {
      final methodName = _cleanMethodName(entry.name);
      // 根据方法类型构建函数名
      String funcName;
      if (entry.kind == 'getter') {
        funcName = '${className}_get_$methodName';
      } else if (entry.kind == 'setter') {
        funcName = '${className}_set_$methodName';
      } else {
        funcName = '${className}_$methodName';
      }

      // 跳过已经生成实现的方法
      if (_emittedImplementations.contains(funcName)) {
        continue;
      }

      // 如果方法在 cls.procedures 中，_emitCppMethod 会在后续阶段生成实现
      // 这里只处理不在 cls.procedures 中的 "缺失" 方法（如从 mixin 继承的方法）
      final hasMatchingProc = cls.procedures.any((p) {
        final pn = _cleanMethodName(p.name.text);
        if (pn != methodName) return false;
        if (entry.kind == 'getter') return p.isGetter;
        if (entry.kind == 'setter') return p.isSetter;
        return !p.isGetter && !p.isSetter;
      });
      if (hasMatchingProc) {
        continue; // 实现将在 _emitCppMethod 中生成
      }

      // 检查是否是 getter 或 setter
      final isGetter = entry.kind == 'getter';
      final isSetter = entry.kind == 'setter';

      // 确定返回类型
      String returnType;
      if (isGetter) {
        // 尝试从字段获取类型
        Field? field;
        try {
          field = cls.fields.firstWhere(
            (f) => f.name.text == entry.name || f.name.text == '_${entry.name}',
          );
        } catch (_) {
          field = null;
        }

        if (field != null) {
          returnType = _cppType(field.type);
        } else {
          returnType = 'AnyGC*'; // 默认返回类型
        }
      } else if (isSetter) {
        returnType = 'void';
      } else {
        if (entry.proc != null &&
            _cppType(entry.proc!.function.returnType) == 'void') {
          returnType = 'void';
        } else {
          returnType = 'AnyGC*';
        }
      }

      // 收集参数 - 使用具体结构体类型而非 AnyPtr
      final clsTypeParams = cls.typeParameters;
      // 运行时类使用类名本身（如 Promise），用户类使用 ClassNameValue
      final structName = _isRuntimeClassName(className) ? className : '${className}Value';
      final structTemplateArgs = clsTypeParams.isNotEmpty
          ? '<${clsTypeParams.map((tp) => tp.name ?? 'T').join(', ')}>'
          : '';
      final params = <String>['$structName$structTemplateArgs* this_'];
      if (isSetter) {
        params.add('AnyGC* value');
      }

      // 对于普通方法，从 entry.proc 获取额外参数
      final classParamNames = clsTypeParams.map((tp) => tp.name ?? 'T').toSet();
      final extraParams = <String>[];
      final methodTypeParamNames = <String>[];
      if (!isGetter && !isSetter && entry.proc != null) {
        final funcNode = entry.proc!.function;

        // 收集方法级类型参数
        for (final tp in funcNode.typeParameters) {
          final tpName = tp.name ?? 'T';
          if (!classParamNames.contains(tpName)) {
            methodTypeParamNames.add(tpName);
          }
        }

        // 构建类型参数替换映射（将父类的模板参数替换为具体类型）
        final typeSubstitutions = <String, String>{};
        final superClass = cls.superclass;
        if (superClass != null && superClass.typeParameters.isNotEmpty) {
          final clsNode = _classNodes[cls.name];
          if (clsNode != null && clsNode.supertype != null && clsNode.supertype!.typeArguments.isNotEmpty) {
            for (int i = 0; i < superClass.typeParameters.length && i < clsNode.supertype!.typeArguments.length; i++) {
              final paramName = superClass.typeParameters[i].name ?? 'T';
              final concreteType = _cppType(clsNode.supertype!.typeArguments[i]);
              typeSubstitutions[paramName] = concreteType;
            }
          }
        }
        // classParamNames 已在外部声明，这里直接使用

        for (final p in funcNode.positionalParameters) {
          var paramType = _cppType(p.type);
          // 替换已知的类型参数
          for (final entry in typeSubstitutions.entries) {
            paramType = paramType.replaceAll(RegExp('\\b${entry.key}\\b'), entry.value);
          }
          // 对于未解析的模板类型参数（非当前类的，也非方法级的），使用 AnyPtr
          if (!classParamNames.contains(paramType) &&
              !methodTypeParamNames.contains(paramType) &&
              _isTemplateTypeParam(paramType)) {
            paramType = 'AnyGC*';
          }
          // 替换复合类型中未解析的类型参数（如 TypeFunction1<R, T>* 中的 R → AnyPtr）
          paramType = _replaceUnresolvedTypeParamsInComposite(paramType, classParamNames, methodTypeParamNames.toSet());
          final paramName = _cleanName(p.name ?? 'p${params.length}');
          params.add('$paramType $paramName');
          extraParams.add(paramName);
        }

        // 收集命名参数
        for (final p in funcNode.namedParameters) {
          var paramType = _cppType(p.type);
          // 替换已知的类型参数
          for (final entry in typeSubstitutions.entries) {
            paramType = paramType.replaceAll(RegExp('\\b${entry.key}\\b'), entry.value);
          }
          if (!classParamNames.contains(paramType) &&
              !methodTypeParamNames.contains(paramType) &&
              _isTemplateTypeParam(paramType)) {
            paramType = 'AnyGC*';
          }
          // 替换复合类型中未解析的类型参数
          paramType = _replaceUnresolvedTypeParamsInComposite(paramType, classParamNames, methodTypeParamNames.toSet());
          final paramName = _cleanName(p.name ?? 'p${params.length}');
          params.add('$paramType $paramName');
          extraParams.add(paramName);
        }
      }

      // 检查返回类型是否使用了类的模板参数
      // 合并类级和方法级类型参数
      final allTypeParams = <String>[
        ...clsTypeParams.map((tp) => 'typename ${tp.name ?? 'T'}'),
        ...methodTypeParamNames.map((name) => 'typename $name'),
      ];
      final templateDecl = allTypeParams.isNotEmpty
          ? 'template<${allTypeParams.join(', ')}>'
          : '';

      // 生成前向声明
      final fwdStr = templateDecl.isNotEmpty
          ? '$templateDecl $returnType $funcName(${params.join(', ')})'
          : '$returnType $funcName(${params.join(', ')})';
      _addForwardDecl(fwdStr);

      // 生成函数实现
      final implTemplateDecl = templateDecl.isNotEmpty ? '$templateDecl\n' : '';
      _implBuf.writeln('$implTemplateDecl$returnType $funcName(${params.join(', ')}) {');
      _indent = 1;
      _implBuf.writeln('${_pad}GC::RootPin _gc_pin_this_(this_);');

      // 检查是否有父类方法可以调用
      final superClass = cls.superclass;
      // 解析父类名称 — 合成名（含 &）需要通过 _classHierarchy 解析到真实父类
      String superName = superClass?.name ?? '';
      if (superName.contains('&')) {
        final sanitized = _sanitizeSyntheticName(superName);
        var resolved = _classHierarchy[sanitized] ?? '';
        while (resolved.isNotEmpty && _syntheticLoweredNames.contains(resolved)) {
          final next = _classHierarchy[resolved];
          if (next == null || next == 'Object') { resolved = ''; break; }
          resolved = next;
        }
        superName = resolved;
      }
      // 检查方法是否来自父类（而非 mixin）
      final declaringClass = entry.declaringClassName ?? '';
      final methodFromSuperClass = declaringClass.isEmpty ||
          _cleanName(declaringClass) == superName;
      if (superClass != null && superName.isNotEmpty && _userClasses.contains(superName) && !_syntheticLoweredNames.contains(superName) && methodFromSuperClass) {
        // 为 getter/setter 添加 get_/set_ 前缀
        String prefixedMethodName;
        if (isGetter) {
          prefixedMethodName = 'get_$methodName';
        } else if (isSetter) {
          prefixedMethodName = 'set_$methodName';
        } else {
          prefixedMethodName = methodName;
        }
        final superMethodName = '${superName}_$prefixedMethodName';
        // 如果父类也是模板类，需要传递模板参数
        final superTypeParams = superClass.typeParameters;
        String superTemplateArgs = '';
        if (superTypeParams.isNotEmpty) {
          // 优先使用 supertype 的实际类型参数（正确处理 ChainedTransformer<A,B,C> extends DataTransformer<A,C> 的情况）
          final clsNode = _classNodes[cls.name];
          if (clsNode != null && clsNode.supertype != null && clsNode.supertype!.typeArguments.isNotEmpty) {
            final args = clsNode.supertype!.typeArguments.map((t) => _cppType(t)).join(', ');
            superTemplateArgs = '<$args>';
          } else if (clsTypeParams.isNotEmpty) {
            // 回退：使用当前类的模板参数（截取与父类参数数量相同的个数）
            superTemplateArgs = '<${clsTypeParams.take(superTypeParams.length).map((tp) => tp.name ?? 'T').join(', ')}>';
          } else {
            // 回退：使用 AnyPtr
            superTemplateArgs = '<${superTypeParams.map((_) => 'AnyGC*').join(', ')}>';
          }
        }
        // Compute method type params separately — needed because method type params
        // are no longer deducible after making closures return AnyGC*
        String methodTemplateArgs = '';
        if (!isGetter && !isSetter && entry.proc != null) {
          final methodTypeParams = entry.proc!.function.typeParameters.map((tp) => tp.name ?? 'T').toList();
          if (methodTypeParams.isNotEmpty) {
            methodTemplateArgs = methodTypeParams.join(', ');
          }
        }
        // Build function call template args (class + method params)
        String funcTemplateArgs = superTemplateArgs;
        if (methodTemplateArgs.isNotEmpty) {
          if (funcTemplateArgs.isNotEmpty) {
            funcTemplateArgs = '${funcTemplateArgs.substring(0, funcTemplateArgs.length - 1)}, $methodTemplateArgs>';
          } else {
            funcTemplateArgs = '<$methodTemplateArgs>';
          }
        }
        final superCall = '$superMethodName$funcTemplateArgs';
        // static_cast only uses class template args (struct has class params only, not method params)
        final superStructName = _isRuntimeClassName(superName)
            ? superName
            : '${superName}Value';
        String thisArg;
        if (superTemplateArgs.isNotEmpty && clsTypeParams.isEmpty) {
          thisArg = 'static_cast<$superStructName$superTemplateArgs*>(this_)';
        } else if (superTemplateArgs.isNotEmpty) {
          thisArg = 'static_cast<$superStructName$superTemplateArgs*>(this_)';
        } else {
          thisArg = 'this_';
        }
        final extraArgsStr = extraParams.isNotEmpty ? ', ${extraParams.join(', ')}' : '';
        if (isGetter) {
          if (returnType == 'AnyGC*') {
            _implBuf.writeln('${_pad}return _box($superCall($thisArg));');
          } else {
            _implBuf.writeln('${_pad}return $superCall($thisArg);');
          }
        } else if (isSetter) {
          _implBuf.writeln('${_pad}$superCall($thisArg, value);');
        } else {
          // 检查父类方法是否返回 void
          final superProc = superClass.procedures.where((p) => p.name.text == entry.name && !p.isGetter && !p.isSetter).toList();
          final superReturnsVoid = superProc.isNotEmpty && _cppType(superProc.first.function.returnType) == 'void';
          if (superReturnsVoid) {
            _implBuf.writeln('${_pad}$superCall($thisArg$extraArgsStr);');
            if (returnType != 'void') {
              _implBuf.writeln('${_pad}return nullptr;');
            }
          } else {
            // 如果当前函数返回 AnyGC* 但父类方法返回具体类型，需要包装
            if (returnType == 'AnyGC*') {
              _implBuf.writeln('${_pad}return _box($superCall($thisArg$extraArgsStr));');
            } else {
              _implBuf.writeln('${_pad}return $superCall($thisArg$extraArgsStr);');
            }
          }
        }
      } else if (entry.proc != null && entry.proc!.function.body != null &&
                 !_bodyContainsSuperCall(entry.proc!.function.body!)) {
        // 从 proc 直接生成方法体（如 mixin 继承的方法）
        final savedVarNameMappings = Map<String, String>.from(_variableNameMappings);
        final savedVariableTypeMap = Map<String, String>.from(_variableTypeMap);
        final savedDeclaredVariables = Set<String>.from(_declaredVariables);
        final savedClassName = _currentClassName;
        final savedReturnType = _currentReturnType;
        final savedAsync = _isAsyncFunction;
        final savedAsyncInnerType = _asyncInnerType;
        final savedInScopeTypeParams = _inScopeTypeParams;
        final savedIndent = _indent;
        _variableNameMappings.clear();
        _declaredVariables.clear();
        _variableTypeMap.clear();

        // 设置参数变量名映射
        final funcNode = entry.proc!.function;

        // 检测 async 方法
        final isAsync = funcNode.asyncMarker == AsyncMarker.Async;
        _isAsyncFunction = isAsync;
        if (isAsync) {
          _asyncInnerType = _extractPromiseInnerType(funcNode.returnType);
        }
        _currentClassName = className;
        _cHasThis = true;
        _currentReturnType = returnType;
        _inScopeTypeParams = clsTypeParams.map((tp) => tp.name ?? 'T').toSet();

        final allParams = <VariableDeclaration>[
          ...funcNode.positionalParameters,
          ...funcNode.namedParameters,
        ];
        for (int i = 0; i < extraParams.length && i < allParams.length; i++) {
          final dartName = _cleanName(allParams[i].name ?? 'p$i');
          _variableNameMappings[dartName] = extraParams[i];
          _variableTypeMap[extraParams[i]] = _cppType(allParams[i].type);
        }
        _emitGcRootPinsForParams(_implBuf);

        // setter 参数需要从 AnyGC* 转换为字段类型
        if (isSetter && funcNode.positionalParameters.isNotEmpty) {
          final setterParam = funcNode.positionalParameters.first;
          final fieldType = _cppType(setterParam.type);
          final dartParamName = _cleanName(setterParam.name ?? 'value');
          final convertedExpr = _anyPtrToCppExpr('value', fieldType);
          _implBuf.writeln('${_pad}auto _setter_value = $convertedExpr;');
          _variableNameMappings[dartParamName] = '_setter_value';
        }

        if (isAsync) _emitCppAsyncStart(_implBuf);

        // 生成方法体
        final bodyBuf = StringBuffer();
        _emitCppStmtToBuffer(funcNode.body!, bodyBuf);
        _implBuf.write(bodyBuf);

        if (isAsync) _emitCppAsyncEnd(_implBuf);

        // 恢复上下文
        _variableNameMappings
          ..clear()
          ..addAll(savedVarNameMappings);
        _variableTypeMap
          ..clear()
          ..addAll(savedVariableTypeMap);
        _declaredVariables
          ..clear()
          ..addAll(savedDeclaredVariables);
        _currentClassName = savedClassName;
        _cHasThis = false;
        _currentReturnType = savedReturnType;
        _isAsyncFunction = savedAsync;
        _asyncInnerType = savedAsyncInnerType;
        _inScopeTypeParams = savedInScopeTypeParams;
        _indent = savedIndent;
      } else {
        // 没有父类方法且无方法体，返回默认值
        if (returnType != 'void') {
          final defaultReturn = _cppDefaultValue(returnType);
          if (defaultReturn.isEmpty && isGetter) {
            // 模板类型参数的 getter — 生成 return this_->fieldName;
            _implBuf.writeln('${_pad}return this_->$methodName;');
          } else {
            _implBuf.writeln('${_pad}return $defaultReturn;');
          }
        }
      }

      _implBuf.writeln('}\n');
      _indent = 0;
    }
  }

  /// 为缺失的 lowered 方法生成前向声明（仅声明，不实现）
  /// 确保 _emitVptrWrappers 可以查找实际函数的参数类型
  void _emitMissingMethodForwardDecls(Class cls) {
    final className = _cleanName(cls.name);
    final vtableEntries = _classVTableEntries[className] ?? [];
    final clsTypeParams = cls.typeParameters;
    final structName = _isRuntimeClassName(className) ? className : '${className}Value';
    final structTemplateArgs = clsTypeParams.isNotEmpty
        ? '<${clsTypeParams.map((tp) => tp.name ?? 'T').join(', ')}>'
        : '';
    final templateDecl = clsTypeParams.isNotEmpty
        ? 'template<${clsTypeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
        : '';

    for (final entry in vtableEntries) {
      final methodName = _cleanMethodName(entry.name);
      String funcName;
      if (entry.kind == 'getter') {
        // 从 staticFuncName 提取类名
        final parts = entry.staticFuncName.split('_get_');
        if (parts.length == 2) {
          funcName = '${_cleanName(parts[0])}_get_$methodName';
        } else {
          funcName = '${className}_get_$methodName';
        }
      } else if (entry.kind == 'setter') {
        final parts = entry.staticFuncName.split('_set_');
        if (parts.length == 2) {
          funcName = '${_cleanName(parts[0])}_set_$methodName';
        } else {
          funcName = '${className}_set_$methodName';
        }
      } else {
        // 从 staticFuncName 提取类名
        final suffix = '_$methodName';
        if (entry.staticFuncName.endsWith(suffix)) {
          final classPart = entry.staticFuncName.substring(0, entry.staticFuncName.length - suffix.length);
          funcName = '${_cleanName(classPart)}_$methodName';
        } else {
          funcName = '${className}_$methodName';
        }
      }

      // 跳过已有的前向声明或实现
      if (_emittedForwardDecls.contains(funcName) ||
          _emittedForwardDecls.any((decl) => decl.contains('$funcName(')) ||
          _emittedImplementations.contains(funcName)) {
        continue;
      }

      // 使用 _emitMissingLoweredMethods 中相同的逻辑确定返回类型和参数
      final isGetter = entry.kind == 'getter';
      final isSetter = entry.kind == 'setter';

      String returnType;
      if (isGetter) {
        Field? field;
        try {
          field = cls.fields.firstWhere(
            (f) => f.name.text == entry.name || f.name.text == '_${entry.name}',
          );
        } catch (_) { field = null; }
        returnType = field != null ? _cppType(field.type) : 'AnyGC*';
      } else if (isSetter) {
        returnType = 'void';
      } else {
        if (entry.proc != null &&
            _cppType(entry.proc!.function.returnType) == 'void') {
          returnType = 'void';
        } else {
          returnType = 'AnyGC*';
        }
      }

      final params = <String>['$structName$structTemplateArgs* this_'];
      if (isSetter) {
        params.add('AnyGC* value');
      } else if (!isGetter && entry.proc != null) {
        final funcNode = entry.proc!.function;
        for (final p in funcNode.positionalParameters) {
          params.add('${_cppType(p.type)} ${_cleanName(p.name ?? 'p${params.length}')}');
        }
      }

      // 跳过包含未解析类型参数的前向声明（由 _emitCppProcedureForwardDecl 处理）
      final classTypeParamNames = clsTypeParams.map((tp) => tp.name ?? 'T').toSet();
      bool hasUnresolved = _isCppTypeParameter(returnType) && !classTypeParamNames.contains(returnType);
      if (!hasUnresolved) {
        for (final p in params) {
          final lastSpace = p.lastIndexOf(' ');
          final type = lastSpace > 0 ? p.substring(0, lastSpace).trim() : p;
          if (_isCppTypeParameter(type) && !classTypeParamNames.contains(type)) {
            hasUnresolved = true;
            break;
          }
          if (_containsUnresolvedTypeParam(type, classTypeParamNames)) {
            hasUnresolved = true;
            break;
          }
        }
      }
      // 对于包含未解析类型参数（方法级）的前向声明，使用组合的类型参数列表
      if (hasUnresolved && entry.proc != null) {
        final methodTypeParams = entry.proc!.function.typeParameters;
        final allTypeParams = _deduplicateTypeParams([...clsTypeParams, ...methodTypeParams]);
        // 如果类不是泛型的且方法也没有类型参数，跳过（使用 AnyGC* 作为后备）
        if (allTypeParams.isEmpty) {
          continue;
        }
        final combinedTemplateDecl = allTypeParams.isNotEmpty
            ? 'template<${allTypeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
            : '';
        // 应用类型替换（从父类/接口的类型参数映射）
        final typeSubstitution = _buildTypeSubstitutionMap(cls);
        final substitutedParams = params.map((p) {
          final lastSpace = p.lastIndexOf(' ');
          if (lastSpace <= 0) return p;
          final type = p.substring(0, lastSpace).trim();
          final name = p.substring(lastSpace + 1);
          final substitutedType = _applyTypeSubstitution(type, typeSubstitution);
          return '$substitutedType $name';
        }).toList();
        final substitutedReturnType = _applyTypeSubstitution(returnType, typeSubstitution);
        final fwdDecl = combinedTemplateDecl.isNotEmpty
            ? '$combinedTemplateDecl $substitutedReturnType $funcName(${substitutedParams.join(', ')})'
            : '$substitutedReturnType $funcName(${substitutedParams.join(', ')})';
        _addForwardDecl(fwdDecl);
        continue;
      }
      if (hasUnresolved) continue;

      final fwdDecl = templateDecl.isNotEmpty
          ? '$templateDecl $returnType $funcName(${params.join(', ')})'
          : '$returnType $funcName(${params.join(', ')})';
      _addForwardDecl(fwdDecl);
    }
  }

  /// 为类的所有方法生成前向声明
  void _emitCppMethodForwardDecls(Class cls) {
    final className = _cleanName(cls.name);
    // 运行时类使用类名本身（如 Promise），用户类使用 ClassNameValue
    final structName = _isRuntimeClassName(className) ? className : '${className}Value';

    // 检查是否是模板类
    final typeParams = cls.typeParameters;
    final hasTemplate = typeParams.isNotEmpty;
    final templateDecl = hasTemplate
        ? 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
        : '';
    final templateArgs = hasTemplate
        ? '<${typeParams.map((tp) => tp.name ?? 'T').join(', ')}>'
        : '';

    // 构造函数前向声明
    for (final ctor in cls.constructors) {
      final ctorName = ctor.name.text.isEmpty ? 'new' : 'new_${_cleanName(ctor.name.text)}';
      final funcName = '${className}_$ctorName';
      final func = ctor.function;

      final params = <String>['$structName$templateArgs* this_'];
      final requiredCount = func.requiredParameterCount;
      for (var i = 0; i < func.positionalParameters.length; i++) {
        final param = func.positionalParameters[i];
        final paramType = _cppType(param.type);
        final paramName = _cleanName(param.name ?? 'p${params.length}');
        if (i >= requiredCount && param.initializer != null) {
          final defaultValue = _convertNullToType(_emitCppExpr(param.initializer!), paramType);
          params.add('$paramType $paramName = $defaultValue');
        } else {
          params.add('$paramType $paramName');
        }
      }

      // 收集命名参数
      for (final param in func.namedParameters) {
        final paramType = _cppType(param.type);
        final paramName = _cleanName(param.name ?? 'p${params.length}');
        // 如果有默认值，添加默认值
        if (param.initializer != null) {
          final defaultValue = _convertNullToType(_emitCppExpr(param.initializer!), paramType);
          params.add('$paramType $paramName = $defaultValue');
        } else {
          params.add('$paramType $paramName');
        }
      }
      _cAddTypeNameParams(params, cls);

      final fwdDecl = templateDecl.isNotEmpty
          ? '$templateDecl $structName$templateArgs* $funcName(${params.join(', ')})'
          : '$structName* $funcName(${params.join(', ')})';
      _addForwardDecl(fwdDecl);
    }

    // 方法前向声明
    for (final proc in cls.procedures) {
      // 工厂构造函数特殊处理
      if (proc.isFactory) {
        final factoryName = proc.name.text;
        final funcName = factoryName.isEmpty
            ? '${className}_new'
            : '${className}_new_${_cleanName(factoryName)}';
        final func = proc.function;

        // 返回类型为类实例指针
        String returnType = '$structName$templateArgs*';

        final params = <String>[];
        final factoryRequiredCount = func.requiredParameterCount;
        for (var i = 0; i < func.positionalParameters.length; i++) {
          final param = func.positionalParameters[i];
          final paramType = _cppType(param.type);
          final paramName = _cleanName(param.name ?? 'p${params.length}');
          if (i >= factoryRequiredCount && param.initializer != null) {
            final defaultValue = _convertNullToType(_emitCppExpr(param.initializer!), paramType);
            params.add('$paramType $paramName = $defaultValue');
          } else {
            params.add('$paramType $paramName');
          }
        }
        // 收集命名参数
        for (final param in func.namedParameters) {
          final paramType = _cppType(param.type);
          final paramName = _cleanName(param.name ?? 'p${params.length}');
          if (param.initializer != null) {
            final defaultValue = _convertNullToType(_emitCppExpr(param.initializer!), paramType);
            params.add('$paramType $paramName = $defaultValue');
          } else {
            params.add('$paramType $paramName');
          }
        }

        final fwdDecl = templateDecl.isNotEmpty
            ? '$templateDecl $returnType $funcName(${params.join(', ')})'
            : '$returnType $funcName(${params.join(', ')})';
        _addForwardDecl(fwdDecl);
        continue;
      }

      final methodName = _cleanMethodName(proc.name.text);
      // 根据方法类型确定函数名
      String funcName;
      if (proc.isGetter) {
        funcName = '${className}_get_$methodName';
      } else if (proc.isSetter) {
        funcName = '${className}_set_$methodName';
      } else {
        funcName = '${className}_$methodName';
      }
      final func = proc.function;

      String returnType;
      if (proc.isGetter) {
        returnType = _cppType(func.returnType);
      } else if (proc.isSetter) {
        returnType = 'void';
      } else {
        returnType = _cppType(func.returnType);
      }

      // 如果返回类型是模板类本身，需要添加模板参数
      if (hasTemplate && returnType == '$structName*') {
        returnType = '$structName$templateArgs*';
      }

      final params = <String>[];
      if (!proc.isStatic) {
        params.add('$structName$templateArgs* this_');
      }

      for (final param in func.positionalParameters) {
        final paramType = _cppType(param.type);
        final paramName = _cleanName(param.name ?? 'p${params.length}');
        params.add('$paramType $paramName');
      }

      // 收集命名参数
      for (final param in func.namedParameters) {
        final paramType = _cppType(param.type);
        final paramName = _cleanName(param.name ?? 'p${params.length}');
        params.add('$paramType $paramName');
      }

      // 合并类和方法的类型参数（按 name 去重）
      final methodTypeParams = func.typeParameters;
      final allTypeParams = _deduplicateTypeParams([...typeParams, ...methodTypeParams]);
      final combinedTemplateDecl = allTypeParams.isNotEmpty
          ? 'template<${allTypeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
          : '';

      // 跳过包含未解析类型参数的前向声明（由 _emitCppProcedureForwardDecl 提供正确版本）
      final allTypeParamNames = allTypeParams.map((tp) => tp.name ?? 'T').toSet();
      bool hasUnresolved = false;
      if (_isCppTypeParameter(returnType) && !allTypeParamNames.contains(returnType)) {
        hasUnresolved = true;
      }
      if (!hasUnresolved) {
        for (final p in params) {
          // 提取完整类型（去掉参数名，保留模板参数部分）
          final lastSpace = p.lastIndexOf(' ');
          final type = lastSpace > 0 ? p.substring(0, lastSpace).trim() : p;
          // 检查裸类型参数
          if (_isCppTypeParameter(type) && !allTypeParamNames.contains(type)) {
            hasUnresolved = true;
            break;
          }
          // 检查复合类型中的类型参数（如 TypeFunction1<R, T>*）
          if (_containsUnresolvedTypeParam(type, allTypeParamNames)) {
            hasUnresolved = true;
            break;
          }
        }
      }
      if (hasUnresolved) continue;

      _resolvedFuncReturnTypes[funcName] = returnType;

      final fwdDecl = combinedTemplateDecl.isNotEmpty
          ? '$combinedTemplateDecl $returnType $funcName(${params.join(', ')})'
          : '$returnType $funcName(${params.join(', ')})';
      _addForwardDecl(fwdDecl);
    }
  }

  // ==========================================================================
  // 类处理
  // ==========================================================================

  String _dvalElem(String expr, String type) {
    if (expr == 'nullptr' || expr == 'NULL') return 'dval_null()';
    if (type == 'double' && expr.endsWith('LL')) return 'dval_f64($expr)';
    return 'd2c_as_dval($expr)';
  }

  String _dlistLoad(String varType, String xs, String index) {
    switch (varType) {
      case 'string':
        return 'dlist_get_str($xs, $index)';
      case 'int64_t':
        return 'dlist_at_i64($xs, $index)';
      case 'double':
        return 'dlist_at_f64($xs, $index)';
      case 'bool':
        return 'dlist_at_bool($xs, $index)';
      default:
        return '($varType)dlist_at_obj($xs, $index)';
    }
  }

  /// 把值装箱成虚表用的 AnyGC*。C 后端按具体类型选函数，C++ 仍用 `_box`。
  String _boxReturned(String expr, String type) {
    if (!emitC) return '_box($expr)';
    if (type == 'string') return '_box_str($expr)';
    if (type == 'int64_t' || type == 'int') return '_box_i64($expr)';
    if (type == 'double') return '_box_f64($expr)';
    if (type == 'bool') return '_box_bool($expr)';
    if (type == 'DVal') return 'dval_box($expr)';
    if (type == 'void') return 'NULL';
    return '_box_any($expr)';
  }

  /// FNV-1a，与运行时 `dart2cpp_type_id` 同一组常数，结果直接写成 C 整数。
  String _cTypeIdExpr(String seed) {
    var h = BigInt.parse('14695981039346656037');
    final prime = BigInt.parse('1099511628211');
    final mask = (BigInt.one << 64) - BigInt.one;
    for (final unit in seed.codeUnits) {
      h = (h ^ BigInt.from(unit & 0xFF)) & mask;
      h = (h * prime) & mask;
    }
    return '0x${h.toRadixString(16)}ULL';
  }

  /// 类的 C 布局：AnyGC 前缀 + 扁平字段，ClassInfo 是编译期常量。
  void _emitCClassLayout({
    required String structName,
    required String classInfoName,
    required String cleanName,
    required String className,
    required Class cls,
    required bool hasTemplate,
    required bool isAsyncSM,
    required int adapterCount,
    required String superName,
    required List<Field> fields,
  }) {
    final layout = _cSlotLayout(className, cls);
    final chain = layout.chain;
    final slotNames = layout.names;
    final slotRet = layout.ret;
    final slotArgs = layout.args;
    final slotImpl = layout.impl;

    _structBuf.writeln('typedef struct $classInfoName $classInfoName;');
    _structBuf.writeln('struct $classInfoName {');
    _structBuf.writeln('    ClassInfo base;');
    for (var i = 0; i < slotNames.length; i++) {
      final args = <String>['AnyGC*', ...List.filled(slotArgs[i], 'AnyGC*')];
      _structBuf.writeln(
          '    ${slotRet[i]} (*${slotNames[i]})(${args.join(', ')});');
    }
    _structBuf.writeln('};');
    _structBuf.writeln();

    final emittedFields = <String>{};
    final layoutFields = <Field>[];
    void takeFields(String name) {
      final node = _classNodes[name];
      if (node == null) return;
      for (final field in node.fields) {
        if (field.isStatic) continue;
        if (emittedFields.add(field.name.text)) layoutFields.add(field);
      }
    }

    for (final name in chain.reversed) {
      if (name == className) continue;
      takeFields(name);
    }
    for (final field in fields) {
      if (emittedFields.add(field.name.text)) layoutFields.add(field);
    }

    final gcField = layoutFields.any((field) => _cleanName(field.name.text) == 'base')
        ? 'anygc'
        : 'base';
    _structBuf.writeln('typedef struct $structName $structName;');
    _structBuf.writeln('struct $structName {');
    _structBuf.writeln('    AnyGC $gcField;');
    for (final field in layoutFields) {
      final fieldType = _cppType(field.type);
      final fieldName = _cleanName(field.name.text);
      _structBuf.writeln('    $fieldType $fieldName;');
    }
    _structBuf.writeln('};');
    _structBuf.writeln();

    final inh = '_inh_${cleanName}_0';
    final ci = '${structName}_classInfo';
    final seed = _typeIdSeeds[cls] ?? className;

    final toString = _cToStringThunk(cls, cleanName);
    final parentSym = chain.length > 1 ? _cClassInfoSymbol(_classNodes[chain[1]] ?? cls) : null;
    final parentExpr = parentSym == null ? 'NULL' : '(const ClassInfo*)&$parentSym';

    void writeBase(String typeId, String typeName, String parent) {
      _structBuf.writeln('    {');
      _structBuf.writeln('        $typeId,');
      _structBuf.writeln('        "$typeName",');
      _structBuf.writeln('        $parent,');
      _structBuf.writeln('        gc_destroy_free,');
      _structBuf.writeln('        &$inh,');
      _structBuf.writeln('        &_gcMark_$cleanName,');
      _structBuf.writeln('        NULL, NULL, NULL,');
      _structBuf.writeln('        $toString,');
      _structBuf.writeln('    },');
    }

    _structBuf.writeln('extern const InheritNode $inh;');
    _structBuf.writeln('extern const $classInfoName $ci;');
    _structBuf.writeln('const $classInfoName $ci = {');
    writeBase(_cTypeIdExpr(seed), className, parentExpr);
    for (var i = 0; i < slotNames.length; i++) {
      _structBuf.writeln('    ${slotImpl[i]},');
    }
    _structBuf.writeln('};');

    // 视图链：自身，再是每个传递接口的适配器（接口布局 + 本类实现）和混入。
    final views = <String>['(const ClassInfo*)&$ci'];
    final superChain = chain.toSet();
    for (final sup in _cTransitiveSupertypes(cls)) {
      if (superChain.contains(sup.name)) continue;
      final symbol = _cClassInfoSymbol(sup);
      if (symbol == null) continue;
      if (_mixinNames.contains(sup.name) || _enumNames.contains(sup.name)) {
        views.add('(const ClassInfo*)&$symbol');
        continue;
      }
      final ifaceLayout = _cSlotLayout(sup.name, sup);
      final adapter = '_ad_${cleanName}_${_cleanName(sup.name)}';
      final ifaceCi = '${_cleanName(sup.name)}ClassInfo';
      _structBuf.writeln('const $ifaceCi $adapter = {');
      writeBase(_cTypeIdExpr(_typeIdSeeds[sup] ?? sup.name), sup.name, '(const ClassInfo*)&$symbol');
      for (final name in ifaceLayout.names) {
        final at = slotNames.indexOf(name);
        _structBuf.writeln('    ${at >= 0 ? slotImpl[at] : 'NULL'},');
      }
      _structBuf.writeln('};');
      views.add('(const ClassInfo*)&$adapter');
    }
    for (var i = views.length - 1; i >= 0; i--) {
      final next = i == views.length - 1 ? 'NULL' : '&_inh_${cleanName}_${i + 1}';
      _structBuf.writeln('const InheritNode _inh_${cleanName}_$i = { ${views[i]}, $next };');
    }
    _structBuf.writeln();
  }

  ({List<String> chain, List<String> names, List<String> ret, List<int> args, List<String> impl})
      _cSlotLayout(String className, Class cls) {
    final names = <String>[];
    final ret = <String>[];
    final args = <int>[];
    final impl = <String>[];
    final chain = <String>[];
    var cursor = className;
    final seen = <String>{};
    while (cursor.isNotEmpty && seen.add(cursor)) {
      chain.add(cursor);
      final next = _classHierarchy[cursor];
      if (next == null || next == cursor || next == 'Object') break;
      cursor = next;
    }
    for (final name in chain.reversed) {
      for (final entry in _classVTableEntries[name] ?? const <dynamic>[]) {
        final fieldName = _classInfoFieldName(entry);
        if (_onBaseClassInfo(fieldName)) continue;
        final wrap = '&_vptr_wrap_${_cleanName(name)}_$fieldName';
        final idx = names.indexOf(fieldName);
        if (idx >= 0) {
          impl[idx] = wrap;
          continue;
        }
        names.add(fieldName);
        ret.add(_vptrWrapReturnType(entry, cls));
        args.add(_vtableEntryArgCount(entry));
        impl.add(wrap);
      }
    }
    return (chain: chain, names: names, ret: ret, args: args, impl: impl);
  }

  /// 所有传递超类型（超类、混入、接口），不含自身和 Object，按发现顺序。
  List<Class> _cTransitiveSupertypes(Class cls) {
    final out = <Class>[];
    final seen = <Class>{cls};
    void visit(Class k) {
      final supers = <Supertype?>[k.supertype, k.mixedInType, ...k.implementedTypes];
      for (final st in supers) {
        final c = st?.classNode;
        if (c == null || c.name == 'Object' || !seen.add(c)) continue;
        if (!c.name.contains('&')) out.add(c);
        visit(c);
      }
    }
    visit(cls);
    return out;
  }

  /// 最派生的用户 toString 实现，包成 ClassInfo.toString 需要的 `string (*)(AnyGC*)`。
  String _cToStringThunk(Class cls, String cleanName) {
    for (Class? k = cls; k != null && k.name != 'Object'; k = k.superclass) {
      final owners = <Class>[k, if (k.mixedInClass != null) k.mixedInClass!];
      for (final owner in owners) {
        final hit = owner.procedures.any((p) =>
            p.name.text == 'toString' && !p.isStatic && !p.isAbstract && p.function.body != null);
        if (!hit || owner.name.contains('&')) continue;
        final ownerClean = _cleanName(owner.name);
        final ownerStruct = _mixinNames.contains(owner.name) ? '${ownerClean}Mixin' : '${ownerClean}Value';
        final thunk = '_d2c_toString_$cleanName';
        _implBuf.writeln('string $thunk(AnyGC* o) { return ${ownerClean}_toString(($ownerStruct*)o); }');
        _implBuf.writeln();
        return '&$thunk';
      }
    }
    return 'NULL';
  }

  void _emitCppClass(Class cls) {
    final className = cls.name.contains('&')
        ? _sanitizeSyntheticName(cls.name)
        : cls.name;
    final cleanClassName = _cleanName(className);
    final structName = _isRuntimeClassName(className) ? cleanClassName : '${cleanClassName}Value';

    if (!_emittedStructs.add(structName)) return;

    // 收集类型参数
    final typeParams = cls.typeParameters;
    final hasTemplate = typeParams.isNotEmpty;
    final templatePrefix = hasTemplate
        ? 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>\n'
        : '';

    // 收集字段（包括以下划线开头的字段）
    final fields = <Field>[];
    final fieldNames = <String>{};
    for (final field in cls.fields) {
      if (!field.isStatic) {
        fields.add(field);
        fieldNames.add(field.name.text);
      }
    }

    // Also collect fields from mixin application classes in the hierarchy
    // (these are synthetic intermediate classes that hold mixin fields)
    if (cls.superclass != null) {
      var ancestor = cls.superclass;
      while (ancestor != null) {
        final ancestorName = ancestor.name;
        if (_syntheticLoweredNames.contains(ancestorName) || ancestorName.contains('&')) {
          // This is a mixin application class — collect its fields
          for (final field in ancestor.fields) {
            if (!field.isStatic && !fieldNames.contains(field.name.text)) {
              fields.add(field);
              fieldNames.add(field.name.text);
            }
          }
        }
        ancestor = ancestor.superclass;
      }
    }

    // 收集方法
    final methods = <Procedure>[];
    for (final proc in cls.procedures) {
      methods.add(proc);
    }

    // 收集构造函数
    final constructors = <Constructor>[];
    for (final ctor in cls.constructors) {
      constructors.add(ctor);
    }

    // 确定父类
    final superClass = cls.superclass;
    String superName;
    if (superClass != null) {
      // 合成 mixin 中间类的名称需要 sanitize（将 & 替换为 _）
      final superClassName = superClass.name.contains('&')
          ? _sanitizeSyntheticName(superClass.name)
          : superClass.name;

      // 对于合成 mixin 中间类，找到真正的基类（非合成类）
      String? realBaseClassName = superClassName;
      while (realBaseClassName != null && _syntheticLoweredNames.contains(realBaseClassName)) {
        // 查找这个合成类的父类
        final parentOfSynthetic = _classHierarchy[realBaseClassName];
        if (parentOfSynthetic == null || parentOfSynthetic == realBaseClassName) {
          // 合成类的父类是 Object 或不存在，使用 AnyGC
          realBaseClassName = null;
          break;
        }
        realBaseClassName = parentOfSynthetic;
      }

      // 检查父类是否为运行时类（如 AsyncStateMachine）
      if (_isRuntimeClass(superClass)) {
        // 运行时类直接使用其 C++ 类型
        final clsNode = _classNodes[cls.name];
        if (clsNode != null && clsNode.supertype != null && clsNode.supertype!.typeArguments.isNotEmpty) {
          final args = clsNode.supertype!.typeArguments.map((t) => _cppType(t)).join(', ');
          superName = '${superClass.name}<$args>';
        } else {
          superName = superClass.name;
        }
      } else if (realBaseClassName != null && _userClasses.contains(realBaseClassName) && !_syntheticLoweredNames.contains(realBaseClassName)) {
        // 使用真正的基类（非合成类）
        final superClean = _cleanName(realBaseClassName);
        final realBaseClass = _classNodes[realBaseClassName];
        final superTypeParams = realBaseClass?.typeParameters ?? [];
        if (superTypeParams.isNotEmpty) {
          // 模板父类需要指定模板参数
          final clsNode = _classNodes[cls.name];
          if (clsNode != null && clsNode.supertype != null && clsNode.supertype!.typeArguments.isNotEmpty) {
            final args = clsNode.supertype!.typeArguments.map((t) => _cppType(t)).join(', ');
            superName = '${superClean}Value<$args>';
          } else {
            if (hasTemplate) {
              final args = typeParams.map((tp) => tp.name ?? 'T').join(', ');
              superName = '${superClean}Value<$args>';
            } else {
              final args = superTypeParams.map((_) => 'AnyGC*').join(', ');
              superName = '${superClean}Value<$args>';
            }
          }
        } else {
          superName = '${superClean}Value';
        }
      } else if (realBaseClassName == null && _syntheticLoweredNames.contains(superClassName)) {
        // 合成 mixin 中间类的基类是 Object，使用 AnyGC
        superName = 'AnyGC';
      } else if (_userClasses.contains(superClassName)) {
        final superClean = _cleanName(superClassName);
        final superTypeParams = superClass.typeParameters;
        if (superTypeParams.isNotEmpty) {
          final clsNode = _classNodes[cls.name];
          if (clsNode != null && clsNode.supertype != null && clsNode.supertype!.typeArguments.isNotEmpty) {
            final args = clsNode.supertype!.typeArguments.map((t) => _cppType(t)).join(', ');
            superName = '${superClean}Value<$args>';
          } else {
            if (hasTemplate) {
              final args = typeParams.map((tp) => tp.name ?? 'T').join(', ');
              superName = '${superClean}Value<$args>';
            } else {
              final args = superTypeParams.map((_) => 'AnyGC*').join(', ');
              superName = '${superClean}Value<$args>';
            }
          }
        } else {
          superName = '${superClean}Value';
        }
      } else {
        superName = 'AnyGC';
      }
    } else {
      superName = 'AnyGC';
    }

    // implements 不再靠 C++ 结构体继承接口 Value 来对齐 ClassInfo 布局。
    // 虚调用走 ClassInfo::slots[SEL_x]；接口走 inherits[]（本类一份，编译期合并覆盖）。

    // 生成 ClassInfo 结构体定义（继承自父类的 ClassInfo）
    final cleanName = _cleanName(className);
    final classInfoName = '${cleanName}ClassInfo';
    final inheritsVPtr = superClass == null || !_isRuntimeClass(superClass);
    final isAsyncSM = superClass != null && superClass.name == 'AsyncStateMachine';
    // 确定父类 ClassInfo 名称（保留模板参数）
    String parentClassInfoName;
    if (superName == 'AnyGC') {
      parentClassInfoName = 'ClassInfo';
    } else if (isAsyncSM) {
      // AsyncStateMachine 子类继承 AsyncStateMachineClassInfo
      final clsNode = _classNodes[cls.name];
      if (clsNode != null && clsNode.supertype != null && clsNode.supertype!.typeArguments.isNotEmpty) {
        final args = clsNode.supertype!.typeArguments.map((t) => _cppType(t)).join(', ');
        parentClassInfoName = 'AsyncStateMachineClassInfo<$args>';
      } else {
        parentClassInfoName = 'AsyncStateMachineClassInfo<AnyGC*>';
      }
    } else {
      final match = RegExp(r'^(.+?)Value(<.*>)?$').firstMatch(superName);
      if (match != null) {
        final templateArgs = match.group(2) ?? '';
        parentClassInfoName = '${match.group(1)!}ClassInfo$templateArgs';
      } else {
        parentClassInfoName = 'ClassInfo';
      }
    }
    // 确定父类 ClassInfo 静态实例（用于 _parent 链）
    String? parentCiInstance;
    if (parentClassInfoName != 'ClassInfo') {
      if (isAsyncSM) {
        parentCiInstance = '${superName}::_baseClassInfo';
      } else {
        parentCiInstance = '${superName}::_classInfo';
      }
    }
    // ── 静态初始化顺序无关化（多文件/多 TU 安全的关键）──
    // 子类 ClassInfo 不再「读取」父类 _classInfo 静态实例的值，而是：
    //   1) 值拷贝改调用父类 make_*ClassInfo()（纯函数，构造期不依赖任何静态状态）；
    //   2) inherits 链尾改引用父类链头 &_inh_<Parent>_0 的地址（非值读取）。
    // 由此任何类的静态初始化都不再等待其它类先初始化，跨库/跨 TU 顺序无关。
    // AsyncStateMachine 父类来自运行时（inline constexpr，常量初始化），保持原样。
    String? parentMakeCall;
    String? parentInhHead;
    if (parentCiInstance != null && !isAsyncSM) {
      final pm = RegExp(r'^(.+?)ClassInfo(<.*>)?$').firstMatch(parentClassInfoName);
      if (pm != null) {
        final parentClean = pm.group(1)!;
        final parentTplArgs = pm.group(2) ?? '';
        parentMakeCall = 'make_${parentClean}ClassInfo$parentTplArgs()';
        parentInhHead = '&_inh_${parentClean}_0$parentTplArgs';
      }
    }
    // 收集本类新增的 vtable 方法名（不含继承的）
    final vtableEntries = _classVTableEntries[className] ?? [];
    // 只排除实际 ClassInfo 父类中已有的字段
    final parentEntryNames = <String>{..._baseClassInfoFields};
    if (parentClassInfoName != 'ClassInfo') {
      // 用户类父类：从 parentClassInfoName 提取父类名，沿 _classHierarchy 收集所有祖先的 vtable 条目
      // parentClassInfoName 格式: "AnimalClassInfo" 或 "AnimalClassInfo<T>"
      final parentMatch = RegExp(r'^(.+?)ClassInfo(<.*>)?$').firstMatch(parentClassInfoName);
      if (parentMatch != null) {
        var ancestorName = parentMatch.group(1)!;
        final visited = <String>{};
        while (ancestorName.isNotEmpty && !visited.contains(ancestorName)) {
          visited.add(ancestorName);
          // 收集该祖先类的 vtable entries
          final ancestorEntries = _classVTableEntries[ancestorName] ?? [];
          for (final e in ancestorEntries) {
            parentEntryNames.add(_classInfoFieldName(e));
          }
          // 继续向上查找
          final nextAncestor = _classHierarchy[ancestorName];
          if (nextAncestor == null || nextAncestor == ancestorName || nextAncestor == 'Object') break;
          // 跳过合成类
          var resolved = nextAncestor;
          while (resolved.isNotEmpty && _syntheticLoweredNames.contains(resolved)) {
            final next = _classHierarchy[resolved];
            if (next == null || next == resolved || next == 'Object') { resolved = ''; break; }
            resolved = next;
          }
          ancestorName = resolved;
        }
      }
    }
    // AsyncStateMachine 子类：排除 AsyncStateMachineClassInfo 中已有的字段
    if (isAsyncSM) {
      parentEntryNames.addAll(['step', 'start', 'completeWith', 'completeWithError']);
    }
    // 生成 wrapper/gcMark 前向声明 + ClassInfo 结构体（含构造函数自初始化）
    final tplArgs = hasTemplate ? '<${typeParams.map((tp) => tp.name ?? 'T').join(', ')}>' : '';
    // 前向声明 gcMark 和 wrapper 函数（供 ClassInfo 构造函数 / slots 表引用）
    if (inheritsVPtr || vtableEntries.isNotEmpty || isAsyncSM) {
      if (inheritsVPtr || isAsyncSM) {
        _structBuf.writeln('${templatePrefix}void _gcMark_$cleanName(AnyGC*, int);');
      }
      for (final entry in vtableEntries) {
        final fieldName = _classInfoFieldName(entry);
        final argCount = _vtableEntryArgCount(entry);
        final argList = ['AnyGC*'] + List.filled(argCount, 'AnyGC*');
        final retType = _vptrWrapReturnType(entry, cls);
        _structBuf.writeln('${templatePrefix}$retType _vptr_wrap_${cleanName}_$fieldName(${argList.join(', ')});');
      }
      if (isAsyncSM) {
        _structBuf.writeln('${templatePrefix}AnyGC* _vptr_wrap_${cleanName}_start(AnyGC*);');
        _structBuf.writeln('${templatePrefix}void _vptr_wrap_${cleanName}_completeWith(AnyGC*, AnyGC*);');
        _structBuf.writeln('${templatePrefix}void _vptr_wrap_${cleanName}_completeWithError(AnyGC*, AnyGC*);');
      }
    }

    // ── inherits 链表： [self, 直接接口/覆盖适配...] → 父 inherits ──
    // 仅为本类直接 implements、双角色祖先、以及本类重写了方法的祖先接口生成适配表；
    // 其余走父链复用。
    final inheritAdapters = <String>[]; // adapter symbol (no &)
    final inheritIfaceKeys = <String>[];
    void upsertInherit(String ifaceRef, String adapterRef) {
      final idx = inheritIfaceKeys.indexOf(ifaceRef);
      if (idx >= 0) {
        inheritAdapters[idx] = adapterRef;
      } else {
        inheritIfaceKeys.add(ifaceRef);
        inheritAdapters.add(adapterRef);
      }
    }

    bool isDirectImpl(String name) =>
        cls.implementedTypes.any((i) => i.classNode.name == name);

    bool isExtendsSplitAncestor(String name) {
      if (!_extendsSplitClasses.contains(name)) return false;
      var a = superClass;
      while (a != null) {
        if (a.name == name) return true;
        a = a.superclass;
      }
      return false;
    }

    bool classOverridesIface(String ifaceName) {
      final ifaceEntries = _classVTableEntries[ifaceName] ?? const [];
      for (final entry in ifaceEntries) {
        if (_shouldOverrideClassInfoField(entry, cls, parentEntryNames)) {
          return true;
        }
      }
      return false;
    }

    final ifaceTargets = <String, List<DartType>>{};
    void considerIface(String name, List<DartType> typeArgs) {
      if (!_userClasses.contains(name) && !_mixinNames.contains(name)) return;
      if (_syntheticLoweredNames.contains(name)) return;
      if (isDirectImpl(name) ||
          isExtendsSplitAncestor(name) ||
          classOverridesIface(name)) {
        ifaceTargets[name] = typeArgs;
      }
    }

    void walkAncestors(Class? c) {
      if (c == null || !_userClasses.contains(c.name)) return;
      if (c.superclass != null) walkAncestors(c.superclass);
      for (final impl in c.implementedTypes) {
        considerIface(impl.classNode.name, impl.typeArguments);
      }
      if (_extendsSplitClasses.contains(c.name)) {
        final tArgs = cls.superclass == c
            ? (cls.supertype?.typeArguments ?? const <DartType>[])
            : const <DartType>[];
        considerIface(c.name, List<DartType>.from(tArgs));
      }
    }
    walkAncestors(superClass);
    for (final impl in cls.implementedTypes) {
      considerIface(impl.classNode.name, impl.typeArguments);
    }

    for (final ifaceName in ifaceTargets.keys) {
      final typeArgs = ifaceTargets[ifaceName]!;
      final ifaceClean = _cleanName(ifaceName);
      final ifaceRef = _ifaceIdentityRef(ifaceName, typeArgs);
      final adapterName = '${cleanName}_as_$ifaceClean';
      final ifaceCiType = _ifaceClassInfoType(ifaceName, typeArgs);

      final ifaceEntriesForAdapter = _classVTableEntries[ifaceName] ?? const [];
      if (templatePrefix.isNotEmpty) {
        _structBuf.writeln(templatePrefix);
      }
      // 非模板类：inline 保证多 .cpp（多 TU）包含共享头文件时 ODR 安全
      final adapterInline = hasTemplate ? '' : 'inline ';
      _structBuf.writeln('$adapterInline$ifaceCiType make_$adapterName$tplArgs() {');
      _structBuf.writeln('    $ifaceCiType ci{};');
      _structBuf.writeln(
          '    ci.typeId = dart2cpp_type_id("${_ifaceTypeIdSeedLiteral(ifaceName)}");');
      _structBuf.writeln('    ci.typeName = "$ifaceName";');
      _structBuf.writeln('    ci._parent = &$ifaceRef;');
      for (final entry in ifaceEntriesForAdapter) {
        final fieldName = _classInfoFieldName(entry);
        if (_onBaseClassInfo(fieldName)) continue;
        final hasImpl = vtableEntries.any((e) =>
            _classInfoFieldName(e) == fieldName);
        if (!hasImpl) continue;
        final wrapRef = '&_vptr_wrap_${cleanName}_$fieldName$tplArgs';
        _structBuf.writeln(
            '    ci.$fieldName = reinterpret_cast<decltype(ci.$fieldName)>($wrapRef);');
      }
      _structBuf.writeln('    return ci;');
      _structBuf.writeln('}');
      if (hasTemplate) {
        final templateDecl =
            'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>';
        _structBuf.writeln(
            '$templateDecl inline const $ifaceCiType $adapterName$tplArgs = make_$adapterName$tplArgs();');
      } else {
        _structBuf.writeln(
            'inline const $ifaceCiType $adapterName = make_$adapterName();');
      }
      upsertInherit(ifaceRef, adapterName);
    }

    var mixinAncestor = cls.superclass;
    final seenMixinAncestors = <String>{};
    while (mixinAncestor != null && seenMixinAncestors.add(mixinAncestor.name)) {
      if (mixinAncestor.isMixinApplication) {
        final mixedIn = mixinAncestor.mixedInType?.classNode;
        if (mixedIn != null && _mixinNames.contains(mixedIn.name)) {
          final mClean = _cleanName(mixedIn.name);
          final ifaceRef = '${mClean}Mixin::_classInfo';
          upsertInherit(ifaceRef, ifaceRef);
        }
      }
      mixinAncestor = mixinAncestor.superclass;
    }

    // 链表节点：self + adapters，末节点 next → 父 inherits
    // 优先直接引用父类链头地址（避免读取父类 _classInfo 的值，顺序无关）
    final String parentInheritsExpr;
    if (parentInhHead != null) {
      parentInheritsExpr = parentInhHead;
    } else if (parentCiInstance != null) {
      parentInheritsExpr = '$parentCiInstance.inherits';
    } else {
      parentInheritsExpr = 'nullptr';
    }
    final selfInfoExpr = '&$structName$tplArgs::_classInfo';
    final chainInfos = <String>[
      selfInfoExpr,
      ...inheritAdapters.map((a) => '&$a$tplArgs'),
    ];
    final inhPrefix = '_inh_$cleanName';
    // InheritNode 在 Value::_classInfo 声明之后再发射（见下）

    if (emitC) {
      _emitCClassLayout(
        structName: structName,
        classInfoName: classInfoName,
        cleanName: cleanName,
        className: className,
        cls: cls,
        hasTemplate: hasTemplate,
        isAsyncSM: isAsyncSM,
        adapterCount: inheritAdapters.length,
        superName: superName,
        fields: fields,
      );
    } else {
    // ClassInfo 结构体：纯聚合（无构造/方法），初始化走 make_*（见 wrappers 之后）
    _structBuf.write(templatePrefix);
    _structBuf.writeln('struct $classInfoName : $parentClassInfoName {');
    for (final entry in vtableEntries) {
      final fieldName = _classInfoFieldName(entry);
      // 全部保留命名字段（已去掉 slots）；接口角色同样依赖字段布局
      if (!parentEntryNames.contains(fieldName)) {
        final argCount = _vtableEntryArgCount(entry);
        final retType = _vptrWrapReturnType(entry, cls);
        _structBuf.writeln(
            '    ${_classInfoFieldDecl(fieldName, argCount, retType: retType)};');
      }
    }
    _structBuf.writeln('};');
    _structBuf.writeln();

    // 生成结构体定义
    _structBuf.write(templatePrefix);
    _structBuf.writeln('struct $structName : $superName {');

    // 字段
    for (final field in fields) {
      final fieldType = _cppType(field.type);
      final fieldName = _cleanName(field.name.text);
      final defaultVal = _cppDefaultValue(fieldType);
      _structBuf.writeln('    $fieldType $fieldName\{$defaultVal\};');
    }

    // ClassInfo 静态实例声明（定义在 wrappers/gcMark 之后，保证可取址）
    _structBuf.writeln();
    const baseQualifier = 'AnyGC';
    if (hasTemplate) {
      _structBuf.writeln('    static const $classInfoName$tplArgs _classInfo;');
      _structBuf.writeln('    $structName() { $baseQualifier::_classInfo = &_classInfo; }');
    } else {
      _structBuf.writeln('    static const $classInfoName _classInfo;');
      _structBuf.writeln('    $structName() { $baseQualifier::_classInfo = &_classInfo; }');
    }

    _structBuf.writeln();

    _structBuf.writeln('};');
    _structBuf.writeln();

    // inherits 链表节点（需在 Value::_classInfo 声明之后）
    // 变量模板定义写作 `_inh_Foo_0`，引用写作 `_inh_Foo_0<T>`
    // 一律 inline：既保证多 TU 包含共享头文件时 ODR 安全，又让节点初始化
    // 读取基类 _classInfo 时触发其守卫式初始化（初始化顺序安全）
    const inhInline = 'inline ';
    for (var i = chainInfos.length - 1; i >= 0; i--) {
      if (templatePrefix.isNotEmpty) {
        _structBuf.writeln(templatePrefix);
      }
      final nextExpr = (i == chainInfos.length - 1)
          ? parentInheritsExpr
          : '&${inhPrefix}_${i + 1}$tplArgs';
      _structBuf.writeln(
          '$inhInline' 'const InheritNode ${inhPrefix}_$i = { ${chainInfos[i]}, $nextExpr };');
    }
    final inheritsHeadRef = '&${inhPrefix}_0$tplArgs';

    // ── ClassInfo：聚合初始化拷贝父表基类子对象，再赋值覆盖 ──
    // C++17：Derived ci{Parent::_classInfo} 初始化基类子对象，无需构造函数。
    final makeName = 'make_${cleanName}ClassInfo';
    if (hasTemplate) {
      final templateDecl =
          'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>';
      _structBuf.writeln('$templateDecl');
    }
    // 非模板类：inline 函数，多 TU 安全
    _structBuf.writeln('$inhInline$classInfoName$tplArgs $makeName() {');
    if (parentMakeCall != null) {
      // 调用父类 make_*（纯函数）构造基类子对象 —— 不读取父类静态实例，
      // 与父类 _classInfo 的初始化时机完全解耦（跨库/跨 TU 安全）
      _structBuf.writeln('    $classInfoName$tplArgs ci{$parentMakeCall};');
    } else if (parentCiInstance != null && parentClassInfoName != 'ClassInfo') {
      // AsyncStateMachine 父类：运行时常量（inline constexpr），可直接拷贝
      _structBuf.writeln('    $classInfoName$tplArgs ci{$parentCiInstance};');
    } else {
      _structBuf.writeln('    $classInfoName$tplArgs ci{};');
    }
    _structBuf.writeln(
        '    ci.typeId = dart2cpp_type_id("${_typeIdSeedLiteral(cls)}");');
    _structBuf.writeln('    ci.typeName = "$className";');
    _structBuf.writeln('    ci.destroy = &_gcDestroy<$structName$tplArgs>;');
    for (final entry in vtableEntries) {
      final fieldName = _classInfoFieldName(entry);
      if (!_shouldOverrideClassInfoField(entry, cls, parentEntryNames)) continue;
      _structBuf.writeln(
          '    ci.$fieldName = &_vptr_wrap_${cleanName}_$fieldName$tplArgs;');
    }
    if (isAsyncSM) {
      _structBuf.writeln('    ci.start = &_vptr_wrap_${cleanName}_start$tplArgs;');
      _structBuf.writeln(
          '    ci.completeWith = &_vptr_wrap_${cleanName}_completeWith$tplArgs;');
      _structBuf.writeln(
          '    ci.completeWithError = &_vptr_wrap_${cleanName}_completeWithError$tplArgs;');
    }
    if (inheritsVPtr || isAsyncSM) {
      _structBuf.writeln('    ci.gcMark = &_gcMark_$cleanName$tplArgs;');
    }
    if (parentCiInstance != null) {
      _structBuf.writeln('    ci._parent = &$parentCiInstance;');
    }
    _structBuf.writeln('    ci.inherits = $inheritsHeadRef;');
    _structBuf.writeln('    return ci;');
    _structBuf.writeln('}');
    if (hasTemplate) {
      final templateDecl =
          'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>';
      // inline：模板静态成员同样获得守卫式初始化，派生类 make_ 读取基类
      // _classInfo 时其初始化被强制先行（跨 TU/跨库继承的初始化顺序安全）
      _structBuf.writeln(
          '$templateDecl inline const $classInfoName$tplArgs $structName$tplArgs::_classInfo = $makeName$tplArgs();');
    } else {
      _structBuf.writeln(
          'inline const $classInfoName $structName::_classInfo = $makeName();');
    }
    _structBuf.writeln();
    } // !emitC

    // 生成 vptr wrapper / gcMark（make_ClassInfo 只需前向声明即可取址）
    _emitVptrWrappers(className, structName, cls, typeParams);

    // gcMark 静态函数 — 通过 ClassInfo dispatch 派发，不依赖 C++ virtual override
    if (inheritsVPtr) {
      final cleanName = _cleanName(className);
      final gcMarkFuncName = '_gcMark_$cleanName';

      // 计算父类 gcMark 调用
      String? parentGcMarkCall;
      if (superName != 'AnyGC') {
        final match = RegExp(r'^(.+)Value(<.*>)?$').firstMatch(superName);
        if (match != null) {
          final baseName = match.group(1)!;
          final templateArgs = match.group(2) ?? '';
          parentGcMarkCall = '_gcMark_$baseName$templateArgs(obj__, flag)';
        }
      }

      final hasGcPointerFields = fields.any(
          (f) => _isGcPointerType(_cppType(f.type)) || _cFieldIsDval(f.type));

      if (hasTemplate) {
        final tplDecl = 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>';
        final tplArgs = '<${typeParams.map((tp) => tp.name ?? 'T').join(', ')}>';
        _implBuf.writeln('$tplDecl void $gcMarkFuncName(AnyGC* obj__, int flag) {');
        if (hasGcPointerFields) {
          if (emitC) {
            _implBuf.writeln('    $structName* self__ = ($structName*)obj__;');
          } else {
            _implBuf.writeln('    auto* self__ = static_cast<$structName$tplArgs*>(obj__);');
          }
        }
      } else {
        _implBuf.writeln('void $gcMarkFuncName(AnyGC* obj__, int flag) {');
        if (hasGcPointerFields) {
          if (emitC) {
            _implBuf.writeln('    $structName* self__ = ($structName*)obj__;');
          } else {
            _implBuf.writeln('    auto* self__ = static_cast<$structName*>(obj__);');
          }
        } else if (emitC) {
          _implBuf.writeln('    (void)obj__;');
          _implBuf.writeln('    (void)flag;');
        }
      }

      if (parentGcMarkCall != null) {
        _implBuf.writeln('    $parentGcMarkCall;');
      }

      for (final field in fields) {
        final fieldType = _cppType(field.type);
        if (_cFieldIsDval(field.type)) {
          _implBuf.writeln(
              '    d2c_mark_dval(self__->${_cleanName(field.name.text)}, flag);');
        } else if (_isGcPointerType(fieldType)) {
          final fieldName = _cleanName(field.name.text);
          if (emitC) {
            _implBuf.writeln(
                '    if (self__->$fieldName) d2c_mark_child((AnyGC*)self__->$fieldName, flag);');
          } else {
            _implBuf.writeln('    if (self__->$fieldName) _gcEdge(self__->$fieldName, flag);');
          }
        }
      }

      _implBuf.writeln('}');
      _implBuf.writeln();
    }

    // AsyncStateMachine 子类：生成 _gcMark 静态函数（标记子类字段，由 AsyncStateMachine::gcMark 通过 ClassInfo dispatch 调用）
    if (isAsyncSM) {
      final cleanName = _cleanName(className);
      _implBuf.writeln('void _gcMark_$cleanName(AnyGC* obj__, int flag) {');
      // 调用 AsyncStateMachine<T>::_gcMark_impl 标记 promise 字段
      final asyncSmMatch = RegExp(r'^AsyncStateMachine<(.+)>$').firstMatch(superName);
      if (asyncSmMatch != null) {
        final tplArg = asyncSmMatch.group(1)!;
        _implBuf.writeln('    AsyncStateMachine<$tplArg>::_gcMark_impl(obj__, flag);');
      }
      final hasGcPointerFields = fields.any((f) => _isGcPointerType(_cppType(f.type)));
      if (hasGcPointerFields) {
        _implBuf.writeln('    auto* self__ = static_cast<$structName*>(obj__);');
      }
      for (final field in fields) {
        final fieldType = _cppType(field.type);
        if (_isGcPointerType(fieldType)) {
          final fieldName = _cleanName(field.name.text);
          _implBuf.writeln('    if (self__->$fieldName) _gcEdge(self__->$fieldName, flag);');
        }
      }
      _implBuf.writeln('}');
      _implBuf.writeln();
    }

    // 非模板类：通过静态初始化器提前注册 ClassInfo dispatch，确保即使通过 new X() 直接创建对象也能正确派发
    final vtableEntriesForReg = _classVTableEntries[className] ?? [];

    // AsyncStateMachine 子类：生成继承方法的 wrapper（直接调用基类方法）
    // 跳过已在 vtable entries 中的方法（避免重复生成）
    if (superClass != null && superClass.name == 'AsyncStateMachine') {
      final cleanName = _cleanName(cls.name);
      final existingNames = vtableEntriesForReg.map((e) => e.name).toSet();
      // 获取 AsyncStateMachine<T> 的实际类型参数
      String smInnerType = 'AnyGC*';
      final clsNode = _classNodes[cls.name];
      if (clsNode != null && clsNode.supertype != null && clsNode.supertype!.typeArguments.isNotEmpty) {
        smInnerType = _cppType(clsNode.supertype!.typeArguments.first);
      }
      // start() → Promise<T>* (dispatch through AsyncStateMachine<T> base vptr)
      if (!existingNames.contains('start')) {
        _implBuf.writeln('AnyGC* _vptr_wrap_${cleanName}_start(AnyGC* obj__) {');
        _implBuf.writeln('    return AsyncStateMachine<$smInnerType>::_vptr_start(obj__);');
        _implBuf.writeln('}');
      }
      // completeWith(value) (dispatch through AsyncStateMachine<T> base vptr)
      if (!existingNames.contains('completeWith')) {
        _implBuf.writeln('void _vptr_wrap_${cleanName}_completeWith(AnyGC* obj__, AnyGC* arg0) {');
        _implBuf.writeln('    AsyncStateMachine<$smInnerType>::_vptr_completeWith(obj__, arg0);');
        _implBuf.writeln('}');
      }
      // completeWithError(error) (dispatch through AsyncStateMachine<T> base vptr)
      if (!existingNames.contains('completeWithError')) {
        _implBuf.writeln('void _vptr_wrap_${cleanName}_completeWithError(AnyGC* obj__, AnyGC* arg0) {');
        _implBuf.writeln('    AsyncStateMachine<$smInnerType>::_vptr_completeWithError(obj__, arg0);');
        _implBuf.writeln('}');
      }
    }

    // 类静态字段使用函数内静态存储：类名参与符号生成，且首次访问时初始化。
    for (final field in cls.fields) {
      if (field.isStatic && !field.isConst) {
        final accessorName = _staticFieldAccessorName(field);
        final fieldType = _cppType(field.type);
        final defaultVal = _cppDefaultValue(fieldType);
        _addForwardDecl('$fieldType& $accessorName()');
        final inlinePrefix = hasTemplate ? 'inline ' : '';
        if (field.initializer != null) {
          String? savedMapKeyType, savedMapValueType, savedCollElemType;
          final dartType = field.type;
          if (dartType is InterfaceType) {
            final clsName = dartType.classNode.name;
            if (clsName == 'Map' && dartType.typeArguments.length >= 2) {
              savedMapKeyType = _expectedMapKeyType;
              savedMapValueType = _expectedMapValueType;
              _expectedMapKeyType = _cppType(dartType.typeArguments[0]);
              _expectedMapValueType = _cppType(dartType.typeArguments[1]);
            } else if ((clsName == 'List' || clsName == 'Set') &&
                dartType.typeArguments.isNotEmpty) {
              savedCollElemType = _expectedCollectionElementType;
              _expectedCollectionElementType = _cppType(dartType.typeArguments[0]);
            }
          }
          final initVal = _emitCppExpr(field.initializer!);
          if (savedMapKeyType != null || savedMapValueType != null) {
            _expectedMapKeyType = savedMapKeyType;
            _expectedMapValueType = savedMapValueType;
          }
          if (savedCollElemType != null) {
            _expectedCollectionElementType = savedCollElemType;
          }
          var storageInit = initVal;
          if (fieldType.endsWith('*') && initVal != 'nullptr') {
            storageInit = 'GC::allocateGlobal($initVal)';
          }
          _implBuf.writeln(
              '${inlinePrefix}$fieldType& $accessorName() { static $fieldType value = $storageInit; return value; }');
        } else {
          _implBuf.writeln(
              '${inlinePrefix}$fieldType& $accessorName() { static $fieldType value\{$defaultVal\}; return value; }');
        }
      }
    }

    // 生成静态函数前向声明和实现
    // 构造函数
    for (final ctor in constructors) {
      _emitCppConstructor(className, structName, ctor, classNode: cls);
    }

    // 方法
    for (final method in methods) {
      _emitCppMethod(className, structName, method, classNode: cls);
    }
  }

  // ==========================================================================
  // VPtr Wrapper 函数生成
  // ==========================================================================

  /// 从类的继承层次构建类型参数替换映射
  /// 例如：StringToIntTransformer extends DataTransformer<String, int>
  /// 产生映射：TInput → string, TOutput → int64_t
  Map<String, String> _buildTypeSubstitutionMap(Class cls) {
    final map = <String, String>{};
    final clsNode = _classNodes[cls.name];
    if (clsNode == null) return map;

    // 从父类（supertype）构建映射
    final superClass = cls.superclass;
    if (superClass != null && superClass.typeParameters.isNotEmpty) {
      if (clsNode.supertype != null && clsNode.supertype!.typeArguments.isNotEmpty) {
        for (int i = 0; i < superClass.typeParameters.length && i < clsNode.supertype!.typeArguments.length; i++) {
          final paramName = superClass.typeParameters[i].name ?? 'T';
          final concreteType = _cppType(clsNode.supertype!.typeArguments[i]);
          map[paramName] = concreteType;
        }
      }
      // 递归处理祖父类（通过父类的 supertype）
      final superNode = _classNodes[superClass.name];
      if (superNode != null && superNode.supertype != null &&
          superNode.supertype!.typeArguments.isNotEmpty &&
          superClass.superclass != null && superClass.superclass!.typeParameters.isNotEmpty) {
        final grandParent = superClass.superclass!;
        for (int i = 0; i < grandParent.typeParameters.length && i < superNode.supertype!.typeArguments.length; i++) {
          final paramName = grandParent.typeParameters[i].name ?? 'T';
          if (!map.containsKey(paramName)) {
            var concreteType = _cppType(superNode.supertype!.typeArguments[i]);
            // 如果祖父类的类型参数是父类的类型参数，需要递归替换
            if (map.containsKey(concreteType)) {
              concreteType = map[concreteType]!;
            }
            map[paramName] = concreteType;
          }
        }
      }
    }

    // 从实现的接口构建映射
    for (final impl in cls.implementedTypes) {
      final ifaceClass = impl.classNode;
      if (ifaceClass.typeParameters.isNotEmpty && impl.typeArguments.isNotEmpty) {
        for (int i = 0; i < ifaceClass.typeParameters.length && i < impl.typeArguments.length; i++) {
          final paramName = ifaceClass.typeParameters[i].name ?? 'T';
          if (!map.containsKey(paramName)) {
            var concreteType = _cppType(impl.typeArguments[i]);
            // 如果接口的类型参数映射到父类的类型参数，需要递归替换
            if (map.containsKey(concreteType)) {
              concreteType = map[concreteType]!;
            }
            map[paramName] = concreteType;
          }
        }
      }
    }

    // 添加类自身的类型参数（identity mapping，用于在作用域内检查）
    for (final tp in cls.typeParameters) {
      final name = tp.name ?? 'T';
      map.putIfAbsent(name, () => name);
    }

    return map;
  }

  /// 使用类型替换映射替换类型字符串中的类型参数
  String _applyTypeSubstitution(String type, Map<String, String> substitution) {
    if (substitution.isEmpty) return type;
    var result = type;
    for (final entry in substitution.entries) {
      if (entry.key != entry.value) {
        result = result.replaceAll(RegExp('\\b${entry.key}\\b'), entry.value);
      }
    }
    return result;
  }

  /// 为每个 vptr 入口生成 wrapper 函数
  /// wrapper 使用 void* 作为额外参数类型，AnyGC* 作为返回类型
  /// 避免 vptr dispatch 时的函数签名不匹配问题
  void _emitVptrWrappers(String className, String structName, Class cls, List<TypeParameter> typeParams) {
    final vtableEntries = _classVTableEntries[className] ?? [];
    if (vtableEntries.isEmpty) return;

    final cleanClassName = _cleanName(className);
    final hasTemplate = typeParams.isNotEmpty;
    final templateDecl = hasTemplate
        ? 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
        : '';
    final templateArgs = hasTemplate
        ? '<${typeParams.map((tp) => tp.name ?? 'T').join(', ')}>'
        : '';

    // 构建类型参数替换映射（从类的继承层次解析接口/父类的类型参数）
    final typeSubstitution = _buildTypeSubstitutionMap(cls);

    for (final entry in vtableEntries) {
      final methodName = _cleanMethodName(entry.name);
      final proc = entry.proc;

      // 确定目标函数名 — 始终使用当前类名（lowered 函数使用基类名，不使用 mixin 链名）
      String targetFuncName;
      if (entry.kind == 'getter') {
        targetFuncName = '${cleanClassName}_get_$methodName';
      } else if (entry.kind == 'setter') {
        targetFuncName = '${cleanClassName}_set_$methodName';
      } else {
        targetFuncName = '${cleanClassName}_$methodName';
      }

      // 如果 proc 为 null（如字段 getter），尝试从前向声明推断签名
      if (proc == null) {
        // 对于 getter，从前向声明获取返回类型
        if (entry.kind == 'getter') {
          final resolvedReturn = _resolveReturnTypeFromForwardDecl(targetFuncName);
          final returnType = resolvedReturn ?? 'AnyGC*';
          final wrapperName = '_vptr_wrap_${cleanClassName}_get_$methodName';
          final wrapRetType = _vptrWrapReturnType(entry, cls);
          if (hasTemplate) {
            _implBuf.writeln(templateDecl);
          }
          _implBuf.writeln('$wrapRetType $wrapperName(AnyGC* obj__) {');
          if (wrapRetType == 'bool' || wrapRetType == 'int64_t') {
            final callExpr = '$targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__))';
            _implBuf.writeln('    return _vptrRet<$wrapRetType>($callExpr);');
          } else if (wrapRetType != 'AnyGC*') {
            // Type parameter, double, string, or pointer type
            // _vptrRet handles both boxed (AnyGC*) and unboxed returns
            final callExpr = '$targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__))';
            _implBuf.writeln('    return _vptrRet<$wrapRetType>($callExpr);');
          } else if (returnType == 'int64_t' || returnType == 'double' ||
              returnType == 'bool' || returnType == 'string') {
            _implBuf.writeln('    return _box($targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__)));');
          } else if (returnType.endsWith('*')) {
            _implBuf.writeln('    return _box($targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__)));');
          } else if (returnType == 'AnyGC*') {
            _implBuf.writeln('    return $targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__));');
          } else {
            _implBuf.writeln('    return _box($targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__)));');
          }
          _implBuf.writeln('}\n');
        } else if (entry.kind == 'setter') {
          // 对于 setter，从前向声明获取参数类型
          final resolvedParams = _resolveParamsFromForwardDecl(targetFuncName, 1);
          final paramType = (resolvedParams != null && resolvedParams.isNotEmpty) ? resolvedParams[0] : 'AnyGC*';
          final wrapperName = '_vptr_wrap_${cleanClassName}_set_$methodName';
          if (hasTemplate) {
            _implBuf.writeln(templateDecl);
          }
          _implBuf.writeln('void $wrapperName(AnyGC* obj__, AnyGC* arg0) {');
          if (paramType == 'int64_t') {
            _implBuf.writeln('    $targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__), dynAs<int64_t>(arg0));');
          } else if (paramType == 'double') {
            _implBuf.writeln('    $targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__), dynAs<double>(arg0));');
          } else if (paramType == 'bool') {
            _implBuf.writeln('    $targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__), dynAs<bool>(arg0));');
          } else if (paramType == 'string') {
            _implBuf.writeln('    $targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__), dynAs<string>(arg0));');
          } else if (paramType.endsWith('*')) {
            if (paramType == 'AnyGC*') {
              _implBuf.writeln('    $targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__), arg0);');
            } else {
              _implBuf.writeln('    $targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__), static_cast<$paramType>(arg0));');
            }
          } else {
            _implBuf.writeln('    $targetFuncName$templateArgs(static_cast<$structName$templateArgs*>(obj__), dynAs<$paramType>(arg0));');
          }
          _implBuf.writeln('}\n');
        }
        continue;
      }

      // 方法可能有额外的模板参数（如 Pair<A,B>.mapFirst<C>）
      // wrapper 只使用类级模板参数（方法级参数如 R 无法从 AnyGC* 推导，用 AnyGC* 占位）
      final methodTypeParams = proc.function.typeParameters;
      final wrapperHasTemplate = typeParams.isNotEmpty;
      final wrapperTemplateDecl = wrapperHasTemplate
          ? 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
          : '';
      final wrapperTemplateArgs = wrapperHasTemplate
          ? '<${typeParams.map((tp) => tp.name ?? 'T').join(', ')}>'
          : '';

      // 构建函数引用（方法自身的模板参数用 AnyGC* 占位）
      String funcRef;

      if (methodTypeParams.isNotEmpty) {
        final classParamNames = typeParams.map((tp) => tp.name ?? 'T').toSet();
        final extraParams = methodTypeParams.where((tp) => !classParamNames.contains(tp.name ?? 'T')).toList();
        if (extraParams.isNotEmpty && hasTemplate) {
          final classArgsList = typeParams.map((tp) => tp.name ?? 'T').toList();
          final allArgs = [
            ...classArgsList,
            ...extraParams.map((_) => 'AnyGC*'),
          ];
          funcRef = '$targetFuncName<${allArgs.join(', ')}>';
        } else {
          funcRef = '$targetFuncName$templateArgs';
        }
      } else {
        funcRef = '$targetFuncName$templateArgs';
      }

      // 获取参数类型 — 优先从类的实际方法中获取（解析后的类型），
      // 避免使用接口方法的未解析类型参数（如 T）
      final func = proc.function;
      FunctionNode? resolvedFunc;
      // 从类中查找同名方法的实际实现
      final matchingProcs = cls.procedures.where((p) =>
        p.name.text == entry.name &&
        ((entry.kind == 'getter' && p.isGetter) ||
         (entry.kind == 'setter' && p.isSetter) ||
         (entry.kind == 'method' && !p.isGetter && !p.isSetter))
      ).toList();
      if (matchingProcs.length == 1) {
        resolvedFunc = matchingProcs.first.function;
      }
      final paramFunc = resolvedFunc ?? func;
      final params = <String>[];
      for (final p in paramFunc.positionalParameters) {
        params.add(_cppType(p.type));
      }
      // 命名参数也需要收集（如 fold<R>({onSuccess, onFailure})）
      for (final p in paramFunc.namedParameters) {
        params.add(_cppType(p.type));
      }

      // setter 函数的参数类型可能使用 AnyGC*（内部自行拆箱）或具体类型。
      // 以前向声明中的实际参数类型为准，避免 wrapper 拆箱/不拆箱不匹配。
      // 如果前向声明未找到（可能由 _emitMissingLoweredMethods 后续生成，使用 AnyGC*），
      // 默认使用 AnyGC* 以匹配 _emitMissingLoweredMethods 的签名。
      if (entry.kind == 'setter') {
        final resolvedSetterParams = _resolveParamsFromForwardDecl(targetFuncName, params.length);
        if (resolvedSetterParams != null) {
          for (var i = 0; i < params.length && i < resolvedSetterParams.length; i++) {
            params[i] = resolvedSetterParams[i];
          }
        } else {
          for (var i = 0; i < params.length; i++) {
            params[i] = 'AnyGC*';
          }
        }
      }

      // 使用类型替换映射解析继承自接口/父类的类型参数
      // 例如：TInput → string (from DataTransformer<String, int>)
      for (var i = 0; i < params.length; i++) {
        if (_isCppTypeParameter(params[i]) || _containsTypeParameter(params[i])) {
          params[i] = _applyTypeSubstitution(params[i], typeSubstitution);
        }
      }

      // 如果参数类型中仍有未解析的类型参数（不在 wrapper 模板作用域内），
      // 尝试从已解析的签名或前向声明中查找实际函数的参数类型
      // wrapper 只模板化类级参数，方法级参数（如 R, R2）不在作用域内
      final classTypeParamNames = typeParams.map((tp) => tp.name ?? 'T').toSet();
      final methodTypeParamNames = methodTypeParams.map((tp) => tp.name ?? 'R').toSet();
      // 未解析 = 方法级类型参数名（不在类级参数中）
      final unresolvedNames = methodTypeParamNames.difference(classTypeParamNames);
      bool hasUnresolvedTypeParam = unresolvedNames.isNotEmpty && params.any((p) {
        for (final name in unresolvedNames) {
          if (p == name || p.contains('<') && RegExp('\\b$name\\b').hasMatch(p)) return true;
        }
        return false;
      });
      // 对于仍然未解析的类型参数（方法级类型参数如 R），用 AnyGC* 替换
      if (hasUnresolvedTypeParam) {
        for (var i = 0; i < params.length; i++) {
          // 替换复合类型中未解析的类型参数为 AnyPtr
          if (params[i].contains('<')) {
            final templateMatch = RegExp(r'<(.+)>').firstMatch(params[i]);
            if (templateMatch != null) {
              var templateArgs = templateMatch.group(1)!;
              final args = templateArgs.split(',');
              final newArgs = args.map((arg) {
                final trimmed = arg.trim();
                if (unresolvedNames.contains(trimmed)) {
                  return ' AnyGC*';
                }
                return arg;
              }).toList();
              params[i] = params[i].replaceFirst(RegExp(r'<.+>'), '<${newArgs.join(',')}>');
            }
          }
          // 裸类型参数
          if (unresolvedNames.contains(params[i])) {
            params[i] = 'AnyGC*';
          }
        }
      }

      // 获取返回类型
      String returnType;
      if (entry.kind == 'setter') {
        returnType = 'void';
      } else {
        returnType = _cppType(paramFunc.returnType);
        // 使用类型替换映射解析返回类型中的类型参数
        if (_isCppTypeParameter(returnType) || _containsTypeParameter(returnType)) {
          returnType = _applyTypeSubstitution(returnType, typeSubstitution);
        }
        // 如果返回类型仍然是未解析的类型参数，尝试从已解析签名或前向声明中获取
        if (_isCppTypeParameter(returnType) && !classTypeParamNames.contains(returnType)) {
          final resolved = _resolvedFuncReturnTypes[targetFuncName]
              ?? _resolveReturnTypeFromForwardDecl(targetFuncName);
          if (resolved != null) {
            returnType = resolved;
          } else {
            returnType = 'AnyGC*'; // 方法级类型参数默认为 AnyPtr
          }
        }
      }

      // 生成 wrapper 函数名
      final wrapperName = '_vptr_wrap_${cleanClassName}_${entry.kind == 'getter' ? 'get_' : entry.kind == 'setter' ? 'set_' : ''}$methodName';

      // 生成 wrapper 参数列表（AnyGC* 用于额外参数，统一签名避免 UB）
      final wrapperParams = <String>['AnyGC* obj__'];
      for (var i = 0; i < params.length; i++) {
        wrapperParams.add('AnyGC* arg$i');
      }

      // 生成参数转换
      final castArgs = <String>[];
      for (var i = 0; i < params.length; i++) {
        final paramType = params[i];
        // 检查参数类型是否包含不在 wrapper 作用域内的类型参数
        final hasUnresolved = _typeHasUnresolvedParam(paramType, classTypeParamNames);
        if (paramType.endsWith('*')) {
          if (hasUnresolved) {
            // 包含未解析类型参数的指针：arg$i 已经是 AnyGC*
            castArgs.add('arg$i');
          } else if (paramType == 'AnyGC*') {
            castArgs.add('arg$i');
          } else {
            castArgs.add('static_cast<$paramType>(arg$i)');
          }
        } else if (paramType == 'int64_t') {
          castArgs.add('dynAs<int64_t>(arg$i)');
        } else if (paramType == 'double') {
          castArgs.add('dynAs<double>(arg$i)');
        } else if (paramType == 'bool') {
          castArgs.add('dynAs<bool>(arg$i)');
        } else if (paramType == 'string') {
          castArgs.add('dynAs<string>(arg$i)');
        } else if (_isCppTypeParameter(paramType) && !classTypeParamNames.contains(paramType)) {
          // 不在作用域内的类型参数：直接传递 AnyGC*
          castArgs.add('arg$i');
        } else if (_isCppTypeParameter(paramType)) {
          // 在作用域内的模板类型参数：使用 dynAs<T>() 解包
          castArgs.add('dynAs<$paramType>(arg$i)');
        } else {
          castArgs.add('dynAs<$paramType>(arg$i)');
        }
      }

      // 生成调用表达式
      final objCast = emitC
          ? '($structName$templateArgs*)obj__'
          : 'static_cast<$structName$templateArgs*>(obj__)';
      final callExpr = '$funcRef($objCast${castArgs.isNotEmpty ? ", ${castArgs.join(', ')}" : ""})';

      // 生成返回值包装
      final wrapRetType = _vptrWrapReturnType(entry, cls);
      String returnStmt;
      if (wrapRetType == 'void') {
        returnStmt = '    $callExpr;';
      } else if (wrapRetType == 'bool' || wrapRetType == 'int64_t') {
        returnStmt = '    return _vptrRet<$wrapRetType>($callExpr);';
      } else if (wrapRetType != 'AnyGC*') {
        // Type parameter (TOutput), double, string, or pointer type
        // _vptrRet handles both boxed (AnyGC*) and unboxed returns
        returnStmt = '    return _vptrRet<$wrapRetType>($callExpr);';
      } else if (returnType == 'void') {
        returnStmt = '    $callExpr;';
      } else if (returnType == 'int64_t' || returnType == 'double' ||
                 returnType == 'bool' || returnType == 'string') {
        returnStmt = '    return ${_boxReturned(callExpr, returnType)};';
      } else if (returnType.endsWith('*')) {
        returnStmt = '    return _box($callExpr);';
      } else if (returnType == 'AnyGC*') {
        returnStmt = '    return $callExpr;';
      } else {
        returnStmt = '    return _box($callExpr);';
      }

      // 输出 wrapper 函数（定义时不在函数名后加模板参数，避免 partial specialization 错误）
      if (wrapperTemplateDecl.isNotEmpty) {
        _implBuf.writeln(wrapperTemplateDecl);
      }
      _implBuf.writeln('$wrapRetType $wrapperName(${wrapperParams.join(', ')}) {');
      _implBuf.writeln(returnStmt);
      _implBuf.writeln('}\n');
    }
  }

  // ==========================================================================
  // 构造函数
  // ==========================================================================

  void _emitCppConstructor(String className, String structName, Constructor ctor, {Class? classNode}) {
    // 保存并清除外部作用域的变量名映射
    final savedVarNameMappings = Map<String, String>.from(_variableNameMappings);
    final savedVariableTypeMap = Map<String, String>.from(_variableTypeMap);
    final savedDeclaredVariables = Set<String>.from(_declaredVariables);
    _variableNameMappings.clear();
    _declaredVariables.clear();

    final cleanClassName = _cleanName(className);
    final ctorName = ctor.name.text.isEmpty ? 'new' : 'new_${_cleanName(ctor.name.text)}';
    final funcName = '${cleanClassName}_$ctorName';

    // 检查是否已经生成了该构造函数的实现（防止重复生成）
    if (_emittedImplementations.contains(funcName)) {
      // 恢复作用域
      _variableNameMappings
        ..clear()
        ..addAll(savedVarNameMappings);
      _variableTypeMap
        ..clear()
        ..addAll(savedVariableTypeMap);
      _declaredVariables
        ..clear()
        ..addAll(savedDeclaredVariables);
      return;
    }
    _emittedImplementations.add(funcName);

    final func = ctor.function;

    // 设置当前类名（供 _emitCppInitializer 使用）
    final savedClassName = _currentClassName;
    _currentClassName = className;
    _cHasThis = true;

    // 检查是否是模板类
    final typeParams = classNode?.typeParameters ?? [];
    final hasTemplate = typeParams.isNotEmpty;
    final savedInScopeTypeParams = _inScopeTypeParams;
    _inScopeTypeParams = typeParams.map((tp) => tp.name ?? 'T').toSet();
    final templatePrefix = hasTemplate
        ? 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
        : '';
    final templateArgs = hasTemplate
        ? '<${typeParams.map((tp) => tp.name ?? 'T').join(', ')}>'
        : '';

    // 收集参数（实现中不添加默认值）
    final params = <String>['$structName$templateArgs* this_'];
    for (final param in func.positionalParameters) {
      final paramType = _cppType(param.type);
      final paramName = _cleanName(param.name ?? 'p${params.length}');
      params.add('$paramType $paramName');
    }

    // 收集命名参数（实现中不添加默认值）
    for (final param in func.namedParameters) {
      final paramType = _cppType(param.type);
      final paramName = _cleanName(param.name ?? 'p${params.length}');
      params.add('$paramType $paramName');  // 不添加默认值
    }
    _cAddTypeNameParams(params, classNode);

    // 返回类型
    final returnType = '$structName$templateArgs*';

    // 函数实现（带模板前缀）
    if (templatePrefix.isNotEmpty) {
      _implBuf.writeln('$templatePrefix');
    }
    _implBuf.writeln('$returnType $funcName(${params.join(', ')}) {');
    _indent = 1;

    if (emitC && typeParams.isNotEmpty) {
      final names = [for (var i = 0; i < typeParams.length; i++) '_d2c_tn$i'];
      _implBuf.writeln('${_pad}d2c_set_type_names((AnyGC*)this_, ${typeParams.length}, (const char*[]){${names.join(', ')}});');
    }

    // 处理初始化器（含 super 构造函数调用）
    if (ctor.initializers.isNotEmpty) {
      for (final init in ctor.initializers) {
        _emitCppInitializer(init, structName);
      }
    }

    // 处理 Dart 字段初始化器（如 `final _listeners = []`）
    // 这些存储在 Field 节点上，不在构造函数的 initializers 中
    if (classNode != null) {
      // 收集已由 ctor.initializers 处理的字段名
      final initializedFields = <String>{};
      for (final init in ctor.initializers) {
        if (init is FieldInitializer) {
          initializedFields.add(init.field.name.text);
        }
      }
      // 收集已由构造函数参数赋值的字段名
      for (final p in func.positionalParameters) {
        initializedFields.add(p.name ?? '');
      }
      // 收集所有需要初始化的字段：类自身字段 + mixin 应用类层次中的字段。
      // 必须与结构体字段收集逻辑一致（见上方 struct 生成处），否则 mixin 字段
      // （如 Loggable._logs、Observable._observers）会被遗漏，导致构造后为 nullptr。
      final ctorFields = <Field>[];
      final ctorSeenNames = <String>{};
      for (final field in classNode.fields) {
        ctorFields.add(field);
        ctorSeenNames.add(field.name.text);
      }
      if (classNode.superclass != null) {
        var ancestor = classNode.superclass;
        while (ancestor != null) {
          final ancestorName = ancestor.name;
          if (_syntheticLoweredNames.contains(ancestorName) || ancestorName.contains('&')) {
            for (final field in ancestor.fields) {
              if (!field.isStatic && !ctorSeenNames.contains(field.name.text)) {
                ctorFields.add(field);
                ctorSeenNames.add(field.name.text);
              }
            }
          }
          ancestor = ancestor.superclass;
        }
      }
      for (final field in ctorFields) {
        if (field.isStatic || field.isConst) continue;
        if (field.name.text.startsWith('_name') || field.name.text.startsWith('_index')) continue;
        if (initializedFields.contains(field.name.text)) continue;
        if (field.initializer != null) {
          // 可空字段的隐式 null 初始化器（如 `DateTime? _cachedAt;`）跳过赋值：
          // C++ 结构体的默认成员初始化器（{nullptr}/{0}/{false}/{...}）已提供正确默认值。
          if (field.initializer is NullLiteral) continue;
          final fieldName = _cleanName(field.name.text);
          final fieldCppType = _cppType(field.type);
          // 设置集合/Map 类型上下文
          String? savedMapKeyType, savedMapValueType, savedCollElemType;
          final dartType = field.type;
          if (dartType is InterfaceType) {
            final clsName = dartType.classNode.name;
            if ((clsName == 'Map') && dartType.typeArguments.length >= 2) {
              savedMapKeyType = _expectedMapKeyType;
              savedMapValueType = _expectedMapValueType;
              _expectedMapKeyType = _cppType(dartType.typeArguments[0]);
              _expectedMapValueType = _cppType(dartType.typeArguments[1]);
            } else if ((clsName == 'List' || clsName == 'Set') && dartType.typeArguments.isNotEmpty) {
              savedCollElemType = _expectedCollectionElementType;
              _expectedCollectionElementType = _cppType(dartType.typeArguments[0]);
            }
          }
          final initVal = _emitCppExpr(field.initializer!);
          // 恢复类型上下文
          if (savedMapKeyType != null || savedMapValueType != null) {
            _expectedMapKeyType = savedMapKeyType;
            _expectedMapValueType = savedMapValueType;
          }
          if (savedCollElemType != null) {
            _expectedCollectionElementType = savedCollElemType;
          }
          final wrappedInit = _wrapToType(initVal, fieldCppType, field.initializer!);
          _implBuf.writeln('${_pad}this_->$fieldName = $wrappedInit;');
        }
      }
    }

    // 函数体
    if (func.body != null) {
      _emitCppStmt(func.body!, _implBuf);
    }

    _implBuf.writeln('${_pad}return this_;');
    _implBuf.writeln('}\n');
    _indent = 0;
    _currentClassName = savedClassName;
    _cHasThis = false;
    _inScopeTypeParams = savedInScopeTypeParams;

    // 恢复外部作用域的变量名映射和类型映射
    _variableNameMappings
      ..clear()
      ..addAll(savedVarNameMappings);
    _variableTypeMap
      ..clear()
      ..addAll(savedVariableTypeMap);
    _declaredVariables
      ..clear()
      ..addAll(savedDeclaredVariables);
  }

  List<String> _cCtorArgs(FunctionNode target, Arguments arguments) {
    final out = <String>[];
    for (var i = 0; i < target.positionalParameters.length; i++) {
      final p = target.positionalParameters[i];
      final ty = _cppType(p.type);
      if (i < arguments.positional.length) {
        out.add(_emitCppExpr(arguments.positional[i]));
      } else {
        out.add(p.initializer != null
            ? _convertNullToType(_emitCppExpr(p.initializer!), ty)
            : _cppDefaultValue(ty));
      }
    }
    final named = {for (final n in arguments.named) n.name: n.value};
    for (final p in target.namedParameters) {
      final ty = _cppType(p.type);
      final given = named[p.name];
      if (given != null) {
        out.add(_emitCppExpr(given));
      } else if (p.initializer != null) {
        out.add(_convertNullToType(_emitCppExpr(p.initializer!), ty));
      } else {
        out.add(_cppDefaultValue(ty));
      }
    }
    return out;
  }

  void _emitCppInitializer(Initializer init, String structName) {
    if (emitC && init is RedirectingInitializer) {
      final owner = _cleanName(init.target.enclosingClass.name);
      final ctor = init.target.name.text.isEmpty ? 'new' : 'new_${_cleanName(init.target.name.text)}';
      final args = _cCtorArgs(init.target.function, init.arguments);
      if (emitC) {
        for (var i = 0; i < init.target.enclosingClass.typeParameters.length; i++) {
          args.add('_d2c_tn$i');
        }
      }
      _implBuf.writeln('$_pad${owner}_$ctor(this_${args.isEmpty ? '' : ', ${args.join(', ')}'});');
      return;
    }
    if (init is FieldInitializer) {
      final fieldName = _cleanName(init.field.name.text);
      final value = _emitCppExpr(init.value);
      // 转换 null 值为字段类型的默认值（特别是模板类型参数如 L, R）
      final fieldCppType = _cppType(init.field.type);
      final convertedValue = _convertNullToType(value, fieldCppType);
      _implBuf.writeln('${_pad}this_->$fieldName = $convertedValue;');
    } else if (init is SuperInitializer) {
      // Skip Object super constructor calls
      final superClassName = init.target.enclosingClass.name;
      if (superClassName != 'Object') {
        // 解析合成 mixin 类名（含 &）到真实父类
        String realSuperName = superClassName;
        if (superClassName.contains('&')) {
          final sanitized = _sanitizeSyntheticName(superClassName);
          realSuperName = _classHierarchy[sanitized] ?? '';
          while (realSuperName.isNotEmpty && _syntheticLoweredNames.contains(realSuperName)) {
            final next = _classHierarchy[realSuperName];
            if (next == null || next == 'Object') { realSuperName = ''; break; }
            realSuperName = next;
          }
        }
        // 如果解析后为空（合成类的父类是 Object），跳过 super 调用
        if (realSuperName.isEmpty || realSuperName == 'Object' || _isRuntimeClassName(realSuperName)) {
          return;
        }
        if (!_userClasses.contains(realSuperName)) {
          return;
        }
        final cleanSuperName = _cleanName(realSuperName);
        final superCtorName = init.target.name.text.isEmpty ? 'new' : 'new_${_cleanName(init.target.name.text)}';
        final superFuncName = '${cleanSuperName}_$superCtorName';
        final superFunc = init.target.function;
        final superArgs = <String>[];
        for (var i = 0; i < superFunc.positionalParameters.length; i++) {
          if (i < init.arguments.positional.length) {
            superArgs.add(_emitCppExpr(init.arguments.positional[i]));
          } else if (emitC) {
            final p = superFunc.positionalParameters[i];
            final ty = _cppType(p.type);
            superArgs.add(p.initializer != null
                ? _convertNullToType(_emitCppExpr(p.initializer!), ty)
                : _cppDefaultValue(ty));
          }
        }
        if (emitC) {
          final namedMap = <String, Expression>{
            for (final n in init.arguments.named) n.name: n.value,
          };
          for (final p in superFunc.namedParameters) {
            final ty = _cppType(p.type);
            final given = namedMap[p.name];
            if (given != null) {
              superArgs.add(_emitCppExpr(given));
            } else if (p.initializer != null) {
              superArgs.add(_convertNullToType(_emitCppExpr(p.initializer!), ty));
            } else {
              superArgs.add(_cppDefaultValue(ty));
            }
          }
        }
        if (emitC) {
          final parent = _classNodes[realSuperName];
          final clsNode = _classNodes[_currentClassName];
          if (parent != null && parent.typeParameters.isNotEmpty) {
            var typeArgs = const <DartType>[];
            final st = clsNode?.supertype;
            if (st != null && st.classNode.name == realSuperName) {
              typeArgs = st.typeArguments;
            } else if (clsNode?.mixedInType?.classNode.name == realSuperName) {
              typeArgs = clsNode!.mixedInType!.typeArguments;
            } else if (st != null && st.typeArguments.length == parent.typeParameters.length) {
              typeArgs = st.typeArguments;
            }
            superArgs.addAll(_cTypeNameArgs(parent, typeArgs, ctorParam: true));
          }
        }
        final args = superArgs.join(', ');

        // 检查父类是否为模板类，需要传递模板参数
        String superTemplateArgs = '';
        final superCls = _classNodes[realSuperName];
        final superTypeParams = superCls?.typeParameters ?? [];
        if (superTypeParams.isNotEmpty) {
          // 尝试从当前类的 supertype 获取具体类型参数
          final clsNode = _classNodes[_currentClassName];
          if (clsNode != null && clsNode.supertype != null && clsNode.supertype!.typeArguments.isNotEmpty) {
            final typeArgs = clsNode.supertype!.typeArguments.map((t) => _cppType(t)).join(', ');
            superTemplateArgs = '<$typeArgs>';
          } else {
            superTemplateArgs = '<${superTypeParams.map((_) => 'AnyGC*').join(', ')}>';
          }
        }

        final thisArg = emitC ? '((${cleanSuperName}Value*)this_)' : 'this_';
        _implBuf.writeln('${_pad}${superFuncName}$superTemplateArgs($thisArg${args.isNotEmpty ? ", $args" : ""});');
      }
    }
  }

  // ==========================================================================
  // 方法
  // ==========================================================================

  /// 业务库接口上只声明、不实现的方法。方法名即库导出的全局符号，没有类方法。
  bool _emitNativeBindingForwarder(Procedure proc, Class? classNode) {
    if (classNode == null || !proc.isNoSuchMethodForwarder || proc.isStatic) {
      return false;
    }
    if (proc.isGetter || proc.isSetter || proc.isFactory) return false;
    if (!_extendsNativeLibrary(classNode)) return false;
    if (proc.function.namedParameters.isNotEmpty) {
      _emitNativeReject('unsupported native value');
      return true;
    }
    final kinds = <String>[];
    final names = <String>[];
    for (final param in proc.function.positionalParameters) {
      final kind = _nativeSlotKind(param.type);
      if (kind == null || kind == 'void') {
        _emitNativeReject('unsupported native value');
        return true;
      }
      kinds.add(kind);
      names.add(_cleanName(param.name ?? 'p${names.length}'));
    }
    final retKind = _nativeSlotKind(proc.function.returnType);
    if (retKind == null) {
      _emitNativeReject('unsupported native value');
      return true;
    }
    final symbol = proc.name.text.replaceAll('\\', r'\\').replaceAll('"', r'\"');
    _implBuf.writeln(
        '${_pad}NativeCallsValue* _d2cBound = NativeLibrary__bind(this_);');
    _emitGcRootPin('_d2cBound', _implBuf);
    _implBuf.writeln(
        '${_pad}int64_t _d2cFn = NativeCalls_resolve(_d2cBound, string("$symbol"));');
    if (!emitC) {
      for (var i = 0; i < kinds.length; i++) {
        if (kinds[i] == 'D2C_KIND_BYTES') {
          _implBuf.writeln('${_pad}std::vector<unsigned char> _d2cBytes$i;');
        } else if (kinds[i] == 'D2C_KIND_BOOL_ARRAY') {
          _implBuf.writeln('${_pad}std::vector<unsigned char> _d2cBools$i;');
        }
      }
    }
    if (names.isEmpty) {
      _implBuf.writeln('${_pad}dart2cpp_slot _d2cOut;');
      _implBuf.writeln('${_pad}std::memset(&_d2cOut, 0, sizeof(_d2cOut));');
      _implBuf.writeln('${_pad}dart2cppHostCall(_d2cFn, nullptr, 0, &_d2cOut);');
    } else {
      _implBuf.writeln('${_pad}dart2cpp_slot _d2cArgs[${names.length}];');
      _implBuf.writeln(
          '${_pad}std::memset(_d2cArgs, 0, sizeof(_d2cArgs));');
      for (var i = 0; i < kinds.length; i++) {
        _emitNativeSlotArg(i, kinds[i], names[i]);
      }
      _implBuf.writeln('${_pad}dart2cpp_slot _d2cOut;');
      _implBuf.writeln('${_pad}std::memset(&_d2cOut, 0, sizeof(_d2cOut));');
      _implBuf.writeln(
          '${_pad}dart2cppHostCall(_d2cFn, _d2cArgs, ${names.length}, &_d2cOut);');
    }
    _emitNativeSlotReturn(retKind);
    return true;
  }

  void _emitNativeReject(String message) {
    final escaped = message.replaceAll('\\', r'\\').replaceAll('"', r'\"');
    _implBuf.writeln('${_pad}throw DartStateError(string("$escaped"));');
  }

  /// 签名类型到槽位 kind。只接受全局函数能携带的那几种值。
  String? _nativeSlotKind(DartType type) {
    if (type is VoidType) return 'void';
    if (type.nullability == Nullability.nullable) return null;
    if (type is! InterfaceType) return null;
    final name = type.classNode.name;
    switch (name) {
      case 'int':
        return 'D2C_KIND_INT';
      case 'double':
        return 'D2C_KIND_DOUBLE';
      case 'bool':
        return 'D2C_KIND_BOOL';
      case 'String':
        return 'D2C_KIND_TEXT';
      case 'Bytes':
        final uri = type.classNode.enclosingLibrary.importUri.toString();
        if (!uri.endsWith('/native_bytes.dart')) return null;
        return 'D2C_KIND_BYTES';
      case 'List':
        if (type.typeArguments.length != 1) return null;
        final inner = type.typeArguments[0];
        if (inner is! InterfaceType) return null;
        if (inner.nullability == Nullability.nullable) return null;
        switch (inner.classNode.name) {
          case 'int':
            return 'D2C_KIND_INT_ARRAY';
          case 'double':
            return 'D2C_KIND_DOUBLE_ARRAY';
          case 'bool':
            return 'D2C_KIND_BOOL_ARRAY';
        }
        return null;
    }
    return null;
  }

  void _emitNativeSlotArg(int index, String kind, String name) {
    final slot = '_d2cArgs[$index]';
    switch (kind) {
      case 'D2C_KIND_INT':
        _implBuf.writeln('${_pad}$slot.kind = D2C_KIND_INT;');
        _implBuf.writeln('${_pad}$slot.count = 1;');
        _implBuf.writeln('${_pad}$slot.i = $name;');
        return;
      case 'D2C_KIND_DOUBLE':
        _implBuf.writeln('${_pad}$slot.kind = D2C_KIND_DOUBLE;');
        _implBuf.writeln('${_pad}$slot.count = 1;');
        _implBuf.writeln('${_pad}$slot.d = $name;');
        return;
      case 'D2C_KIND_BOOL':
        _implBuf.writeln('${_pad}$slot.kind = D2C_KIND_BOOL;');
        _implBuf.writeln('${_pad}$slot.count = 1;');
        _implBuf.writeln('${_pad}$slot.i = $name ? 1 : 0;');
        return;
      case 'D2C_KIND_TEXT':
        if (emitC) {
          _implBuf.writeln('${_pad}$slot.kind = D2C_KIND_TEXT;');
          _implBuf.writeln('${_pad}$slot.count = (int)dstr_len($name);');
          _implBuf.writeln('${_pad}$slot.ptr = (void*)dstr_chars($name);');
          return;
        }
        _implBuf.writeln('${_pad}$slot.kind = D2C_KIND_TEXT;');
        _implBuf.writeln(
            '${_pad}$slot.count = static_cast<int32_t>($name.size());');
        _implBuf.writeln(
            '${_pad}$slot.ptr = const_cast<char*>($name.c_str());');
        return;
      case 'D2C_KIND_BYTES':
        if (emitC) {
          _implBuf.writeln('${_pad}if ($name == NULL || $name->data == NULL) {');
          _implBuf.writeln('${_pad}    dart_throw_kind(DART_EX_STATE, dstr_lit("unsupported native value"));');
          _implBuf.writeln('${_pad}}');
          _implBuf.writeln('${_pad}$slot.kind = D2C_KIND_BYTES;');
          _implBuf.writeln('${_pad}$slot.count = dlist_length($name->data);');
          _implBuf.writeln('${_pad}$slot.ptr = $name->data;');
          return;
        }
        _implBuf.writeln(
            '${_pad}if ($name == nullptr || $name->data == nullptr || $name->data->_data == nullptr) {');
        _implBuf.writeln(
            '${_pad}    throw DartStateError(string("unsupported native value"));');
        _implBuf.writeln('${_pad}}');
        _implBuf.writeln('${_pad}{');
        _implBuf.writeln(
            '${_pad}    auto& _d2cSt$index = $name->data->_data->_storage;');
        _implBuf.writeln(
            '${_pad}    _d2cBytes$index.resize(_d2cSt$index.size());');
        _implBuf.writeln(
            '${_pad}    for (size_t _d2cK = 0; _d2cK < _d2cSt$index.size(); ++_d2cK) {');
        _implBuf.writeln(
            '${_pad}        _d2cBytes$index[_d2cK] = static_cast<unsigned char>(_d2cSt$index[_d2cK] & 0xff);');
        _implBuf.writeln('${_pad}    }');
        _implBuf.writeln('${_pad}}');
        _implBuf.writeln('${_pad}$slot.kind = D2C_KIND_BYTES;');
        _implBuf.writeln(
            '${_pad}$slot.count = static_cast<int32_t>(_d2cBytes$index.size());');
        _implBuf.writeln(
            '${_pad}$slot.ptr = _d2cBytes$index.empty() ? nullptr : static_cast<void*>(_d2cBytes$index.data());');
        return;
      case 'D2C_KIND_INT_ARRAY':
      case 'D2C_KIND_DOUBLE_ARRAY':
        if (emitC) {
          _implBuf.writeln('${_pad}if ($name == NULL || $name->data == NULL) {');
          _implBuf.writeln('${_pad}    dart_throw_kind(DART_EX_STATE, dstr_lit("unsupported native value"));');
          _implBuf.writeln('${_pad}}');
          _implBuf.writeln('${_pad}$slot.kind = $kind;');
          _implBuf.writeln('${_pad}$slot.count = dlist_length($name);');
          _implBuf.writeln('${_pad}$slot.ptr = $name;');
          return;
        }
        _implBuf.writeln(
            '${_pad}if ($name == nullptr || $name->_data == nullptr) {');
        _implBuf.writeln(
            '${_pad}    throw DartStateError(string("unsupported native value"));');
        _implBuf.writeln('${_pad}}');
        _implBuf.writeln('${_pad}$slot.kind = $kind;');
        _implBuf.writeln(
            '${_pad}$slot.count = static_cast<int32_t>($name->_data->_storage.size());');
        _implBuf.writeln(
            '${_pad}$slot.ptr = $name->_data->_storage.empty() ? nullptr : static_cast<void*>($name->_data->_storage.data());');
        return;
      case 'D2C_KIND_BOOL_ARRAY':
        if (emitC) {
          _implBuf.writeln('${_pad}if ($name == NULL || $name->data == NULL) {');
          _implBuf.writeln('${_pad}    dart_throw_kind(DART_EX_STATE, dstr_lit("unsupported native value"));');
          _implBuf.writeln('${_pad}}');
          _implBuf.writeln('${_pad}$slot.kind = D2C_KIND_BOOL_ARRAY;');
          _implBuf.writeln('${_pad}$slot.count = dlist_length($name);');
          _implBuf.writeln('${_pad}$slot.ptr = $name;');
          return;
        }
        _implBuf.writeln(
            '${_pad}if ($name == nullptr || $name->_data == nullptr) {');
        _implBuf.writeln(
            '${_pad}    throw DartStateError(string("unsupported native value"));');
        _implBuf.writeln('${_pad}}');
        _implBuf.writeln('${_pad}{');
        _implBuf.writeln(
            '${_pad}    auto& _d2cSt$index = $name->_data->_storage;');
        _implBuf.writeln(
            '${_pad}    _d2cBools$index.resize(_d2cSt$index.size());');
        _implBuf.writeln(
            '${_pad}    for (size_t _d2cK = 0; _d2cK < _d2cSt$index.size(); ++_d2cK) {');
        _implBuf.writeln(
            '${_pad}        _d2cBools$index[_d2cK] = _d2cSt$index[_d2cK] ? 1 : 0;');
        _implBuf.writeln('${_pad}    }');
        _implBuf.writeln('${_pad}}');
        _implBuf.writeln('${_pad}$slot.kind = D2C_KIND_BOOL_ARRAY;');
        _implBuf.writeln(
            '${_pad}$slot.count = static_cast<int32_t>(_d2cBools$index.size());');
        _implBuf.writeln(
            '${_pad}$slot.ptr = _d2cBools$index.empty() ? nullptr : static_cast<void*>(_d2cBools$index.data());');
        return;
    }
  }

  void _emitNativeSlotReturn(String kind) {
    if (kind == 'void') return;
    if (kind == 'D2C_KIND_INT') {
      _implBuf.writeln('${_pad}if (_d2cOut.kind != D2C_KIND_INT) {');
      _implBuf.writeln(
          '${_pad}    throw DartStateError(string("native result kind mismatch"));');
      _implBuf.writeln('${_pad}}');
      _implBuf.writeln('${_pad}return _d2cOut.i;');
      return;
    }
    if (kind == 'D2C_KIND_DOUBLE') {
      _implBuf.writeln('${_pad}if (_d2cOut.kind != D2C_KIND_DOUBLE) {');
      _implBuf.writeln(
          '${_pad}    throw DartStateError(string("native result kind mismatch"));');
      _implBuf.writeln('${_pad}}');
      _implBuf.writeln('${_pad}return _d2cOut.d;');
      return;
    }
    if (kind == 'D2C_KIND_BOOL') {
      _implBuf.writeln('${_pad}if (_d2cOut.kind != D2C_KIND_BOOL) {');
      _implBuf.writeln(
          '${_pad}    throw DartStateError(string("native result kind mismatch"));');
      _implBuf.writeln('${_pad}}');
      _implBuf.writeln('${_pad}return _d2cOut.i != 0;');
      return;
    }
    if (kind == 'D2C_KIND_TEXT') {
      _implBuf.writeln('${_pad}if (_d2cOut.kind != D2C_KIND_TEXT) {');
      _implBuf.writeln(
          '${_pad}    throw DartStateError(string("native result kind mismatch"));');
      _implBuf.writeln('${_pad}}');
      _implBuf.writeln(
          '${_pad}if (_d2cOut.ptr == nullptr || _d2cOut.count <= 0) return string();');
      _implBuf.writeln(
          '${_pad}return string(static_cast<const char*>(_d2cOut.ptr), static_cast<size_t>(_d2cOut.count));');
      return;
    }
    if (kind == 'D2C_KIND_BYTES') {
      _emitNativeCopiedReturn(
          'D2C_KIND_BYTES', 'unsigned char', 'List<int64_t>', 'static_cast<int64_t>(_d2cItem)',
          wrapBytes: true);
      return;
    }
    if (kind == 'D2C_KIND_INT_ARRAY') {
      _emitNativeCopiedReturn(
          'D2C_KIND_INT_ARRAY', 'int64_t', 'List<int64_t>', '_d2cItem');
      return;
    }
    if (kind == 'D2C_KIND_DOUBLE_ARRAY') {
      _emitNativeCopiedReturn(
          'D2C_KIND_DOUBLE_ARRAY', 'double', 'List<double>', '_d2cItem');
      return;
    }
    if (kind == 'D2C_KIND_BOOL_ARRAY') {
      _emitNativeCopiedReturn(
          'D2C_KIND_BOOL_ARRAY', 'unsigned char', 'List<bool>', '_d2cItem != 0');
    }
  }

  void _emitNativeCopiedReturn(
      String kind, String srcType, String listType, String pushed,
      {bool wrapBytes = false}) {
    _implBuf.writeln('${_pad}if (_d2cOut.kind != $kind) {');
    _implBuf.writeln(
        '${_pad}    throw DartStateError(string("native result kind mismatch"));');
    _implBuf.writeln('${_pad}}');
    if (emitC) {
      if (srcType == 'unsigned char') srcType = 'uint8_t';
      final dvalCtor = listType == 'List<double>'
          ? 'dval_f64'
          : listType == 'List<bool>'
              ? 'dval_bool'
              : 'dval_i64';
      _implBuf.writeln('${_pad}DList* _d2cList = dlist_new();');
      _emitGcRootPin('_d2cList', _implBuf);
      _implBuf.writeln('${_pad}if (_d2cOut.ptr != NULL) {');
      _implBuf.writeln(
          '${_pad}    const $srcType* _d2cSrc = (const $srcType*)_d2cOut.ptr;');
      _implBuf.writeln(
          '${_pad}    for (int32_t _d2cI = 0; _d2cI < _d2cOut.count; ++_d2cI) {');
      _implBuf.writeln('${_pad}        $srcType _d2cItem = _d2cSrc[_d2cI];');
      _implBuf.writeln(
          '${_pad}        dlist_push_box(_d2cList, $dvalCtor(($pushed)));');
      _implBuf.writeln('${_pad}    }');
      _implBuf.writeln('${_pad}}');
      if (wrapBytes) {
        _implBuf.writeln(
            '${_pad}auto* _d2cObj = GC::allocateLocal(new BytesValue());');
        _emitGcRootPin('_d2cObj', _implBuf);
        _implBuf.writeln('${_pad}return Bytes_new(_d2cObj, _d2cList);');
      } else {
        _implBuf.writeln('${_pad}return _d2cList;');
      }
      return;
    }
    _implBuf.writeln('${_pad}std::vector<$srcType> _d2cRet;');
    _implBuf.writeln(
        '${_pad}if (_d2cOut.ptr != nullptr && _d2cOut.count > 0) {');
    _implBuf.writeln(
        '${_pad}    const auto* _d2cSrc = static_cast<const $srcType*>(_d2cOut.ptr);');
    _implBuf.writeln(
        '${_pad}    _d2cRet.assign(_d2cSrc, _d2cSrc + _d2cOut.count);');
    _implBuf.writeln('${_pad}}');
    _implBuf.writeln(
        '${_pad}auto* _d2cList = GC::allocateLocal(new $listType());');
    _emitGcRootPin('_d2cList', _implBuf);
    _implBuf.writeln('${_pad}for ($srcType _d2cItem : _d2cRet) {');
    _implBuf.writeln(
        '${_pad}    _d2cList->_data->_storage.push_back($pushed);');
    _implBuf.writeln('${_pad}}');
    if (wrapBytes) {
      _implBuf.writeln(
          '${_pad}auto* _d2cObj = GC::allocateLocal(new BytesValue());');
      _emitGcRootPin('_d2cObj', _implBuf);
      _implBuf.writeln('${_pad}return Bytes_new(_d2cObj, _d2cList);');
    } else {
      _implBuf.writeln('${_pad}return _d2cList;');
    }
  }

  bool _extendsNativeLibrary(Class cls) {
    Class? current = cls.superclass;
    while (current != null) {
      if (current.name == 'NativeLibrary' &&
          current.enclosingLibrary.importUri.toString().endsWith('/native_library.dart')) {
        return true;
      }
      current = current.superclass;
    }
    return false;
  }

  bool _isVmOnlyNativeProcedure(Procedure proc, Class? classNode) {
    if (classNode == null) return false;
    if (classNode.name != 'NativeLibrary') return false;
    if (!classNode.enclosingLibrary.importUri.toString().endsWith('/native_library.dart')) {
      return false;
    }
    final name = proc.name.text;
    return name == 'noSuchMethod' || name == '_symbolText';
  }

  void _emitCppMethod(String className, String structName, Procedure proc, {Class? classNode}) {
    // 保存并清除外部作用域的变量名映射（每个方法有独立作用域）
    final savedVarNameMappings = Map<String, String>.from(_variableNameMappings);
    final savedVariableTypeMap = Map<String, String>.from(_variableTypeMap);
    final savedDeclaredVariables = Set<String>.from(_declaredVariables);
    final savedExpectedMapKeyType = _expectedMapKeyType;
    final savedExpectedMapValueType = _expectedMapValueType;
    _variableNameMappings.clear();
    _declaredVariables.clear();
    _variableTypeMap.clear();
    _expectedMapKeyType = null;
    _expectedMapValueType = null;

    final cleanClassName = _cleanName(className);

    // 工厂构造函数特殊处理：生成为顶层函数 ClassName_new 或 ClassName_new_factoryName
    if (proc.isFactory) {
      _emitCppFactoryConstructor(className, structName, proc, classNode: classNode);
      // 恢复作用域
      _variableNameMappings
        ..clear()
        ..addAll(savedVarNameMappings);
      _variableTypeMap
        ..clear()
        ..addAll(savedVariableTypeMap);
      _declaredVariables
        ..clear()
        ..addAll(savedDeclaredVariables);
      return;
    }

    final methodName = _cleanMethodName(proc.name.text);
    // 根据方法类型确定函数名
    String funcName;
    if (proc.isGetter) {
      funcName = '${cleanClassName}_get_$methodName';
    } else if (proc.isSetter) {
      funcName = '${cleanClassName}_set_$methodName';
    } else {
      funcName = '${cleanClassName}_$methodName';
    }

    // 检查是否已经生成了该方法的实现（防止重复生成）
    if (_emittedImplementations.contains(funcName)) {
      // 恢复作用域
      _variableNameMappings
        ..clear()
        ..addAll(savedVarNameMappings);
      _variableTypeMap
        ..clear()
        ..addAll(savedVariableTypeMap);
      _declaredVariables
        ..clear()
        ..addAll(savedDeclaredVariables);
      _expectedMapKeyType = savedExpectedMapKeyType;
      _expectedMapValueType = savedExpectedMapValueType;
      return;
    }
    _emittedImplementations.add(funcName);

    final func = proc.function;

    // 检测 async 方法
    final isAsync = func.asyncMarker == AsyncMarker.Async;
    final isSyncStar = func.asyncMarker == AsyncMarker.SyncStar;
    final isAsyncStar = func.asyncMarker == AsyncMarker.AsyncStar;
    final isGenerator = isSyncStar || isAsyncStar;
    _isAsyncFunction = isAsync;

    // 检查是否是模板类
    final typeParams = classNode?.typeParameters ?? [];
    final hasTemplate = typeParams.isNotEmpty;
    final templateArgs = hasTemplate
        ? '<${typeParams.map((tp) => tp.name ?? 'T').join(', ')}>'
        : '';

    // 确定返回类型
    String returnType;
    if (proc.isGetter) {
      returnType = _cppType(func.returnType);
    } else if (proc.isSetter) {
      returnType = 'void';
    } else if (isGenerator) {
      // sync*/async* 生成器：返回 List<T>*
      final innerType = _extractIterableInnerType(func.returnType);
      returnType = 'List<$innerType>*';
    } else {
      returnType = _cppType(func.returnType);
    }

    // async 方法：提取内部类型（Promise<T> 中的 T）
    if (isAsync) {
      final innerType = _extractPromiseInnerType(func.returnType);
      _asyncInnerType = innerType;
      // 确保返回类型是 Promise<InnerType>*
      // void → int: Promise<void> 已移除，始终用 innerType 重建返回类型
      returnType = 'Promise<$innerType>*';
    }

    // 如果返回类型是模板类本身，需要添加模板参数
    if (hasTemplate && returnType == '$structName*') {
      returnType = '$structName$templateArgs*';
    }

    _currentReturnType = returnType;
    _currentClassName = className;
    _cHasThis = !proc.isStatic && !proc.isFactory;
    final savedInScopeTypeParams = _inScopeTypeParams;
    _inScopeTypeParams = {};

    // 跟踪函数返回类型（用于后续类型推断）
    _functionReturnTypes[funcName] = returnType;

    // 收集参数 - 使用具体结构体类型而非 AnyPtr
    final params = <String>[];
    if (!proc.isStatic) {
      // 运行时类使用运行时名称（如 Promise<T>*），用户类使用 ClassNameValue
      final thisType = _isRuntimeClassName(className)
          ? '$className$templateArgs'
          : '$structName$templateArgs';
      params.add('$thisType* this_');
      _variableTypeMap['this_'] = '$thisType*';
    }

    for (final param in func.positionalParameters) {
      final paramType = _cppType(param.type);
      final paramName = _cleanName(param.name ?? 'p${params.length}');
      params.add('$paramType $paramName');
      _variableTypeMap[paramName] = paramType;
    }

    // 收集命名参数
    for (final param in func.namedParameters) {
      final paramType = _cppType(param.type);
      final paramName = _cleanName(param.name ?? 'p${params.length}');
      params.add('$paramType $paramName');
      _variableTypeMap[paramName] = paramType;
    }

    // 合并类和方法的类型参数（按 name 去重，避免 template<typename T, typename T>）
    final methodTypeParams = func.typeParameters;
    final allTypeParams = _deduplicateTypeParams([...typeParams, ...methodTypeParams]);
    _inScopeTypeParams = allTypeParams.map((tp) => tp.name ?? 'T').toSet();
    final combinedTemplatePrefix = allTypeParams.isNotEmpty
        ? 'template<${allTypeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
        : '';

    // 函数实现（带模板前缀）
    if (combinedTemplatePrefix.isNotEmpty) {
      _implBuf.writeln(combinedTemplatePrefix);
    }
    _implBuf.writeln('$returnType $funcName(${params.join(', ')}) {');
    _indent = 1;
    _emitGcRootPinsForParams(_implBuf);

    if (isAsync) _emitCppAsyncStart(_implBuf);

    // sync*/async* 生成器：创建结果列表
    if (isGenerator) {
      final innerType = _extractIterableInnerType(func.returnType);
      _currentGeneratorInnerType = innerType;
      if (emitC && isAsyncStar) _implBuf.writeln('${_pad}/*D2C_ASYNC_STAR*/');
      _implBuf.writeln('${_pad}auto _result = GC::allocateLocal(new List<$innerType>());');
      _emitGcRootPin('_result', _implBuf);
    }

    // 函数体
    final nativeForwarder = _emitNativeBindingForwarder(proc, classNode);
    final vmOnlyNative =
        !nativeForwarder && _isVmOnlyNativeProcedure(proc, classNode);
    if (nativeForwarder) {
      // 子类只声明了全局符号签名。C++ 按槽位直接调用。
    } else if (vmOnlyNative) {
      // 这些方法只在 Dart VM 上把签名转到 call。
      if (proc.name.text == 'noSuchMethod') {
        _implBuf.writeln('${_pad}return nullptr;');
      } else {
        _implBuf.writeln('${_pad}return string("");');
      }
    } else if (func.body != null) {
      // 对于 getter 函数，尝试检测简单的字段返回模式
      if (!isAsync && proc.isGetter && !proc.isStatic && classNode != null) {
        final bodyStr = _tryEmitGetterFieldReturn(func.body!, classNode);
        if (bodyStr != null) {
          _implBuf.writeln(bodyStr);
        } else {
          _emitCppStmt(func.body!, _implBuf);
        }
      } else {
        _emitCppStmt(func.body!, _implBuf);
      }
    }

    if (isAsync) {
      _emitCppAsyncEnd(_implBuf);
    } else if (isGenerator) {
      // sync*/async* 生成器：返回收集的结果列表
      _implBuf.writeln('${_pad}return _result;');
    } else if (!nativeForwarder &&
        !vmOnlyNative &&
        returnType != 'void' &&
        (func.body == null || _isEmptyBody(func.body!))) {
      // 非 async 方法：如果函数体为空且返回类型不是 void，添加默认返回
      if (func.body == null && !proc.isGetter) {
        // 抽象方法（body == null）：抛出异常
        _implBuf.writeln('${_pad}throw DartUnimplementedError(dart_str("abstract method ${cleanClassName}.${proc.name.text}"));');
      } else if (proc.isGetter && !proc.isStatic) {
        // Getter 函数：如果默认值是空（模板类型参数），尝试返回字段
        final fieldName = _cleanName(methodName);
        final defaultReturn = _cppDefaultValue(returnType);
        if (defaultReturn.isEmpty) {
          // 模板类型参数的 getter — 生成 return this_->fieldName;
          _implBuf.writeln('${_pad}return this_->$fieldName;');
        } else {
          _implBuf.writeln('${_pad}return $defaultReturn;');
        }
      } else {
        final defaultReturn = _cppDefaultValue(returnType);
        if (defaultReturn.isEmpty) {
          // 模板类型参数：使用默认构造值
          _implBuf.writeln('${_pad}return $returnType{};');
        } else {
          _implBuf.writeln('${_pad}return $defaultReturn;');
        }
      }
    }

    _implBuf.writeln('}\n');
    _indent = 0;

    // 重置 async 标志
    _isAsyncFunction = false;

    // 恢复外部作用域的变量名映射和类型映射
    _variableNameMappings
      ..clear()
      ..addAll(savedVarNameMappings);
    _variableTypeMap
      ..clear()
      ..addAll(savedVariableTypeMap);
    _declaredVariables
      ..clear()
      ..addAll(savedDeclaredVariables);
    _expectedMapKeyType = savedExpectedMapKeyType;
    _expectedMapValueType = savedExpectedMapValueType;
    _inScopeTypeParams = savedInScopeTypeParams;
    _cHasThis = false;
  }
  void _emitCppFactoryConstructor(String className, String structName, Procedure proc, {Class? classNode}) {
    _cHasThis = false;
    final cleanClassName = _cleanName(className);
    final factoryName = proc.name.text;
    final funcName = factoryName.isEmpty
        ? '${cleanClassName}_new'
        : '${cleanClassName}_new_${_cleanName(factoryName)}';

    // 检查是否已经生成了该工厂构造函数的实现（防止重复生成）
    if (_emittedImplementations.contains(funcName)) {
      return;
    }
    _emittedImplementations.add(funcName);

    final func = proc.function;

    // 检查是否是模板类
    final typeParams = classNode?.typeParameters ?? [];
    final hasTemplate = typeParams.isNotEmpty;
    final templateArgs = hasTemplate
        ? '<${typeParams.map((tp) => tp.name ?? 'T').join(', ')}>'
        : '';
    final templatePrefix = hasTemplate
        ? 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
        : '';

    // 确定返回类型 - 工厂构造函数返回类的实例
    final returnType = '$structName$templateArgs*';

    // 收集参数
    final params = <String>[];
    final paramsWithDefaults = <String>[];
    final requiredCount = func.requiredParameterCount;
    for (var i = 0; i < func.positionalParameters.length; i++) {
      final param = func.positionalParameters[i];
      final paramType = _cppType(param.type);
      final paramName = _cleanName(param.name ?? 'p${params.length}');
      params.add('$paramType $paramName');
      _variableTypeMap[paramName] = paramType;
      if (i >= requiredCount && param.initializer != null) {
        final defaultValue = _convertNullToType(_emitCppExpr(param.initializer!), paramType);
        paramsWithDefaults.add('$paramType $paramName = $defaultValue');
      } else {
        paramsWithDefaults.add('$paramType $paramName');
      }
    }

    // 收集命名参数
    for (final param in func.namedParameters) {
      final paramType = _cppType(param.type);
      final paramName = _cleanName(param.name ?? 'p${params.length}');
      params.add('$paramType $paramName');
      _variableTypeMap[paramName] = paramType;
      if (param.initializer != null) {
        final defaultValue = _convertNullToType(_emitCppExpr(param.initializer!), paramType);
        paramsWithDefaults.add('$paramType $paramName = $defaultValue');
      } else {
        paramsWithDefaults.add('$paramType $paramName');
      }
    }

    // 生成前向声明（使用带默认值的参数）
    final fwdDecl = templatePrefix.isNotEmpty
        ? '$templatePrefix $returnType $funcName(${paramsWithDefaults.join(', ')})'
        : '$returnType $funcName(${paramsWithDefaults.join(', ')})';
    _addForwardDecl(fwdDecl);

    // 函数实现
    if (templatePrefix.isNotEmpty) {
      _implBuf.writeln(templatePrefix);
    }
    _implBuf.writeln('$returnType $funcName(${params.join(', ')}) {');
    _indent = 1;

    // 函数体
    if (func.body != null) {
      _emitCppStmt(func.body!, _implBuf);
    }

    // 如果函数体为空，添加默认返回
    if (func.body == null || _isEmptyBody(func.body!)) {
      _implBuf.writeln('${_pad}auto* _obj = GC::allocateLocal(new $structName$templateArgs());');
      _implBuf.writeln('${_pad}_obj->AnyGC::_classInfo = &$structName$templateArgs::_classInfo;');
      _implBuf.writeln('${_pad}return _obj;');
    }

    _implBuf.writeln('}\n');
    _indent = 0;
  }

  bool _isEmptyBody(Statement stmt) {
    if (stmt is Block && stmt.statements.isEmpty) return true;
    if (stmt is EmptyStatement) return true;
    return false;
  }

  /// 检测 getter 函数体是否是简单的 `return this.field;` 模式
  /// 如果是，返回生成的 C++ 代码；否则返回 null
  String? _tryEmitGetterFieldReturn(Statement stmt, Class classNode) {
    ReturnStatement? retStmt;
    if (stmt is ReturnStatement) {
      retStmt = stmt;
    } else if (stmt is Block && stmt.statements.length == 1 && stmt.statements.first is ReturnStatement) {
      retStmt = stmt.statements.first as ReturnStatement;
    }
    if (retStmt == null || retStmt.expression == null) return null;

    final expr = retStmt.expression!;
    if (expr is InstanceGet) {
      // 检查接收器是否是 this
      if (expr.receiver is VariableGet) {
        final recv = expr.receiver as VariableGet;
        if (recv.variable.name == 'this' || recv.variable.name == '#this') {
          final fieldName = _cleanName(expr.name.text);
          // 验证字段确实存在于类中
          for (final f in classNode.fields) {
            if (_cleanName(f.name.text) == fieldName) {
              return '${_pad}return this_->$fieldName;';
            }
          }
        }
      }
    }
    return null;
  }

  // ==========================================================================
  // 顶层函数
  // ==========================================================================

  /// 为顶层函数生成前向声明（不生成实现）
  /// 用于在 wrapper 生成前提供正确的函数签名
  void _emitCppProcedureForwardDecl(Procedure proc) {
    final rawName = proc.name.text;
    if (rawName.contains('&')) return;

    final funcName = _cleanName(rawName);
    if (_emittedForwardDecls.any((decl) => decl.contains('$funcName('))) {
      return; // 已有正确的前向声明
    }

    final func = proc.function;
    final isAsync = func.asyncMarker == AsyncMarker.Async;
    final isSyncStar = func.asyncMarker == AsyncMarker.SyncStar;
    final isAsyncStar = func.asyncMarker == AsyncMarker.AsyncStar;
    final isMainFunc = funcName == 'main';

    String returnType;
    if (isMainFunc) {
      returnType = 'int';
    } else if (isSyncStar || isAsyncStar) {
      final innerType = _extractIterableInnerType(func.returnType);
      returnType = 'List<$innerType>*';
    } else {
      returnType = _cppType(func.returnType);
    }
    if (isAsync && !isMainFunc) {
      final innerType = _extractPromiseInnerType(func.returnType);
      returnType = 'Promise<$innerType>*';
    }

    final typeParams = func.typeParameters;
    final templatePrefix = typeParams.isNotEmpty
        ? 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
        : '';

    final params = <String>[];
    for (final param in func.positionalParameters) {
      final paramType = _cppType(param.type);
      final paramName = _cleanName(param.name ?? 'p${params.length}');
      params.add('$paramType $paramName');
    }
    for (final param in func.namedParameters) {
      final paramType = _cppType(param.type);
      final paramName = _cleanName(param.name ?? 'p${params.length}');
      params.add('$paramType $paramName');
    }

    final fwdDecl = templatePrefix.isNotEmpty
        ? '$templatePrefix $returnType $funcName(${params.join(', ')})'
        : '$returnType $funcName(${params.join(', ')})';
    _addForwardDecl(fwdDecl);

    _resolvedFuncReturnTypes[funcName] = returnType;
  }

  void _emitCppProcedure(Procedure proc) {
    final rawName = proc.name.text;
    // 跳过 mixin 应用类的 lowered 函数（合成类，由 mixin 初始化链处理）
    if (rawName.contains('&')) return;

    // 保存并清除外部作用域的变量名映射
    final savedVarNameMappings = Map<String, String>.from(_variableNameMappings);
    final savedVariableTypeMap = Map<String, String>.from(_variableTypeMap);
    final savedDeclaredVariables = Set<String>.from(_declaredVariables);
    final savedExpectedMapKeyType = _expectedMapKeyType;
    final savedExpectedMapValueType = _expectedMapValueType;
    _variableNameMappings.clear();
    _declaredVariables.clear();
    _variableTypeMap.clear();
    _expectedMapKeyType = null;
    _expectedMapValueType = null;

    final funcName = _cleanName(rawName);
    final func = proc.function;

    // 预分析 Box 化变量
    final savedBoxedVars = Set<VariableDeclaration>.from(_boxedVars);
    _preanalyzeCppBoxedVars(func);

    // 检测 async 函数
    final isAsync = func.asyncMarker == AsyncMarker.Async;
    final isSyncStar = func.asyncMarker == AsyncMarker.SyncStar;
    final isAsyncStar = func.asyncMarker == AsyncMarker.AsyncStar;
    final isGenerator = isSyncStar || isAsyncStar;
    _isAsyncFunction = isAsync;

    // 特殊处理 main 函数：C++ 要求返回 int
    final isMainFunc = funcName == 'main';
    String returnType;
    if (isMainFunc) {
      returnType = 'int';
      _isAsyncFunction = false; // Keep main as the synchronous C++ entry point.
    } else if (isGenerator) {
      // sync*/async* 生成器：返回 List<T>*
      final innerType = _extractIterableInnerType(func.returnType);
      returnType = 'List<$innerType>*';
    } else {
      returnType = _cppType(func.returnType);
    }

    // async 函数：提取内部类型（Promise<T> 中的 T）
    if (isAsync && !isMainFunc) {
      final innerType = _extractPromiseInnerType(func.returnType);
      _asyncInnerType = innerType;
      // 确保返回类型是 Promise<InnerType>*
      if (!returnType.startsWith('Promise<')) {
        returnType = 'Promise<$innerType>*';
      }
    }

    _currentReturnType = returnType;
    _currentClassName = '';
    _cHasThis = false;
    final savedInScopeTypeParams = _inScopeTypeParams;
    _inScopeTypeParams = func.typeParameters.map((tp) => tp.name ?? 'T').toSet();

    // 跟踪函数返回类型（用于后续类型推断）
    _functionReturnTypes[funcName] = returnType;

    // 收集类型参数
    final typeParams = func.typeParameters;
    final hasTemplate = typeParams.isNotEmpty;
    final templatePrefix = hasTemplate
        ? 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
        : '';

    // 收集参数
    final params = <String>[];  // 用于实现（无默认值）
    final paramsWithDefaults = <String>[];  // 用于前向声明（有默认值）
    final requiredCount = func.requiredParameterCount;
    for (var i = 0; i < func.positionalParameters.length; i++) {
      final param = func.positionalParameters[i];
      final paramType = _cppType(param.type);
      final paramName = _cleanName(param.name ?? 'p${params.length}');
      params.add('$paramType $paramName');
      // 可选位置参数：添加默认值
      if (i >= requiredCount && param.initializer != null) {
        final defaultValue = _convertNullToType(_emitCppExpr(param.initializer!), paramType);
        paramsWithDefaults.add('$paramType $paramName = $defaultValue');
      } else {
        paramsWithDefaults.add('$paramType $paramName');
      }
    }

    // 收集命名参数
    for (final param in func.namedParameters) {
      final paramType = _cppType(param.type);
      final paramName = _cleanName(param.name ?? 'p${params.length}');
      params.add('$paramType $paramName');  // 实现中无默认值
      // 如果有默认值，在前向声明中添加
      if (param.initializer != null) {
        final defaultValue = _convertNullToType(_emitCppExpr(param.initializer!), paramType);
        paramsWithDefaults.add('$paramType $paramName = $defaultValue');
      } else {
        paramsWithDefaults.add('$paramType $paramName');
      }
    }

    // 前向声明（带模板前缀，使用带默认值的参数）
    final fwdDecl = templatePrefix.isNotEmpty
        ? '$templatePrefix $returnType $funcName(${paramsWithDefaults.join(', ')})'
        : '$returnType $funcName(${paramsWithDefaults.join(', ')})';
    _addForwardDecl(fwdDecl);

    // 函数实现（使用无默认值的参数）
    if (templatePrefix.isNotEmpty) {
      _implBuf.writeln('$templatePrefix');
    }
    _implBuf.writeln('$returnType $funcName(${params.join(', ')}) {');
    _indent = 1;
    // 登记参数类型后发射精确根（与上方 params 命名一致）
    for (var i = 0; i < func.positionalParameters.length; i++) {
      final param = func.positionalParameters[i];
      final paramType = _cppType(param.type);
      final paramName = _cleanName(param.name ?? 'p$i');
      _variableTypeMap[paramName] = paramType;
    }
    for (var i = 0; i < func.namedParameters.length; i++) {
      final param = func.namedParameters[i];
      final paramType = _cppType(param.type);
      final paramName = _cleanName(
          param.name ?? 'p${func.positionalParameters.length + i}');
      _variableTypeMap[paramName] = paramType;
    }
    _emitGcRootPinsForParams(_implBuf);

    if (isAsync && !isMainFunc) {
      _emitCppAsyncStart(_implBuf);
      if (func.body != null) {
        _emitCppStmt(func.body!, _implBuf);
      }
      _emitCppAsyncEnd(_implBuf);
    } else if (isGenerator) {
      // sync*/async* 生成器：创建结果列表，收集 yield 值，返回列表
      final innerType = _extractIterableInnerType(func.returnType);
      _currentGeneratorInnerType = innerType;
      if (emitC && isAsyncStar) _implBuf.writeln('${_pad}/*D2C_ASYNC_STAR*/');
      _implBuf.writeln('${_pad}auto _result = GC::allocateLocal(new List<$innerType>());');
      _emitGcRootPin('_result', _implBuf);
      if (func.body != null) {
        _emitCppStmt(func.body!, _implBuf);
      }
      _implBuf.writeln('${_pad}return _result;');
    } else {
      if (func.body != null) {
        _emitCppStmt(func.body!, _implBuf);
      }
      if (isMainFunc) {
        // 程序退出前 GC 检查点：回收不可达对象并输出泄漏分析（stderr）
        if (emitC) {
          _implBuf.writeln('${_pad}gc_collect();');
          _implBuf.writeln('${_pad}gc_report_alive("exit");');
        } else {
          _implBuf.writeln('${_pad}GC::collect();');
          _implBuf.writeln('${_pad}GC::reportAlive("exit");');
        }
        _implBuf.writeln('${_pad}return 0;');
      } else if (returnType == 'void') {
        // 每个测试用例（void 顶层函数）结束时 GC 检查点：
        // 精确根（RootPin）保证栈局部可达性；泄漏分析输出到 stderr
        _implBuf.writeln('${_pad}GC::collect();');
        _implBuf.writeln('${_pad}GC::reportAlive("$funcName");');
      }
    }

    _implBuf.writeln('}\n');
    _indent = 0;

    // 重置异步标志
    _isAsyncFunction = false;
    _asyncInnerType = 'AnyGC*';
    _currentGeneratorInnerType = null;

    // 恢复 Box 化变量集合
    _boxedVars
      ..clear()
      ..addAll(savedBoxedVars);

    // 恢复外部作用域的变量名映射和类型映射
    _variableNameMappings
      ..clear()
      ..addAll(savedVarNameMappings);
    _variableTypeMap
      ..clear()
      ..addAll(savedVariableTypeMap);
    _declaredVariables
      ..clear()
      ..addAll(savedDeclaredVariables);
    _expectedMapKeyType = savedExpectedMapKeyType;
    _expectedMapValueType = savedExpectedMapValueType;
    _inScopeTypeParams = savedInScopeTypeParams;
  }

  /// 从 Future/Promise 类型中提取内部类型
  String _extractPromiseInnerType(DartType type) {
    if (type is InterfaceType) {
      if (type.classNode.name == 'Future' || type.classNode.name == '_Future') {
        if (type.typeArguments.isNotEmpty) {
          final inner = _cppType(type.typeArguments[0]);
          // void → int: 所有异步方法默认有返回值，void 更改为 int
          if (inner == 'void') return 'int';
          return inner;
        }
      }
    }
    if (type is FutureOrType) {
      final inner = _cppType(type.typeArgument);
      if (inner == 'void') return 'int';
      return inner;
    }
    // 无法提取时，使用 AnyPtr
    return 'AnyGC*';
  }

  String _extractIterableInnerType(DartType type) {
    if (type is InterfaceType) {
      final name = type.classNode.name;
      if (name == 'Iterable' || name == 'List' || name == 'List' ||
          name == '_Iterable' || name == '_List' || name == '_GrowableList') {
        if (type.typeArguments.isNotEmpty) {
          return _cppType(type.typeArguments[0]);
        }
      }
    }
    return 'AnyGC*';
  }

  // ==========================================================================
  // 顶层字段
  // ==========================================================================

  /// 用户静态字段的存储访问器名。类名必须参与命名，因为 Dart 允许
  /// 不同类声明同名 static 字段，而生成的 C++ 符号处于同一全局命名空间。
  String _staticFieldAccessorName(Field field) {
    final fieldName = _cleanName(field.name.text);
    final owner = field.enclosingClass;
    final qualifiedName =
        owner == null ? fieldName : '${_cleanName(owner.name)}_$fieldName';
    return 'dart2cpp_static_$qualifiedName';
  }

  void _emitCppTopLevelField(Field field) {
    final accessorName = _staticFieldAccessorName(field);
    final fieldType = _cppType(field.type);

    // Dart 顶层字段按首次访问初始化；函数内 static 同时消除跨 TU 初始化顺序依赖。
    _addForwardDecl('$fieldType& $accessorName()');

    if (field.initializer != null) {
      String? savedMapKeyType, savedMapValueType, savedCollElemType;
      final dartType = field.type;
      if (dartType is InterfaceType) {
        final clsName = dartType.classNode.name;
        if (clsName == 'Map' && dartType.typeArguments.length >= 2) {
          savedMapKeyType = _expectedMapKeyType;
          savedMapValueType = _expectedMapValueType;
          _expectedMapKeyType = _cppType(dartType.typeArguments[0]);
          _expectedMapValueType = _cppType(dartType.typeArguments[1]);
        } else if ((clsName == 'List' || clsName == 'Set') &&
            dartType.typeArguments.isNotEmpty) {
          savedCollElemType = _expectedCollectionElementType;
          _expectedCollectionElementType = _cppType(dartType.typeArguments[0]);
        }
      }
      final value = _emitCppExpr(field.initializer!);
      if (savedMapKeyType != null || savedMapValueType != null) {
        _expectedMapKeyType = savedMapKeyType;
        _expectedMapValueType = savedMapValueType;
      }
      if (savedCollElemType != null) {
        _expectedCollectionElementType = savedCollElemType;
      }
      final storageInit = fieldType.endsWith('*') && value != 'nullptr'
          ? 'GC::allocateGlobal($value)'
          : value;
      _implBuf.writeln(
          '$fieldType& $accessorName() { static $fieldType value = $storageInit; return value; }');
    } else {
      final defaultVal = _cppDefaultValue(fieldType);
      _implBuf.writeln(
          '$fieldType& $accessorName() { static $fieldType value\{$defaultVal\}; return value; }');
    }
    _implBuf.writeln();
  }

  // ==========================================================================
  // 枚举
  // ==========================================================================

  void _emitCppEnum(Class cls) {
    final enumName = cls.name;
    if (!_emittedStructs.add(enumName)) return;

    _addForwardDecl(enumName);

    // 收集枚举值
    final enumValues = <String>[];
    for (final field in cls.fields) {
      if (field.isStatic && field.isConst) {
        enumValues.add(field.name.text);
      }
    }

    // 收集自定义字段（非静态、非 const、非内部字段）
    final customFields = <Field>[];
    for (final field in cls.fields) {
      if (!field.isStatic && field.name.text != '_name' && field.name.text != '_index' &&
          !field.name.text.startsWith('_')) {
        customFields.add(field);
      }
    }

    // 收集枚举方法/getter（排除构造函数、合成访问器和内置 name/index getter）
    final enumProcs = cls.procedures.where((p) =>
        !p.isFactory && !p.isStatic &&
        p.name.text != 'name' && p.name.text != 'index' &&
        !p.name.text.startsWith('_')).toList();

    // 生成枚举结构体
    // 先生成 ClassInfo 结构体（如果有自定义方法；C 总是需要，toString 走它）
    final hasClassInfo = enumProcs.isNotEmpty || emitC;
    if (hasClassInfo) {
      _structBuf.writeln('struct ${enumName}ClassInfo : ClassInfo {');
      for (final proc in enumProcs) {
        if (emitC && proc.name.text == 'toString') continue;
        final methodName = _cleanMethodName(proc.name.text);
        String fieldName;
        int argCount;
        if (proc.isGetter) {
          fieldName = 'get_$methodName';
          argCount = 0;
        } else if (proc.isSetter) {
          fieldName = 'set_$methodName';
          argCount = 1;
        } else {
          fieldName = methodName;
          argCount = proc.function.positionalParameters.length + proc.function.namedParameters.length;
        }
        final retType = _procReturnType(proc, isSetter: proc.isSetter);
        _structBuf.writeln('    ${_classInfoFieldDecl(fieldName, argCount, retType: retType)};');
      }
      _structBuf.writeln('};');
      // 编译期 ClassInfo（无方法时也给出最小表）
      _structBuf.writeln(
          'constexpr ${enumName}ClassInfo make_${enumName}ClassInfo() {');
      _structBuf.writeln('    ${enumName}ClassInfo ci{};');
      _structBuf.writeln(
          '    ci.typeId = dart2cpp_type_id("${_typeIdSeedLiteral(cls)}");');
      _structBuf.writeln('    ci.typeName = "$enumName";');
      _structBuf.writeln('    ci.destroy = &_gcDestroy<$enumName>;');
      if (emitC) {
        // C 的 ClassInfo 是只读常量，方法槽不能像 C++ 那样在静态初始化时补。
        _structBuf.writeln('    ci.toString = &_d2c_toString_$enumName;');
        for (final proc in enumProcs) {
          if (proc.name.text == 'toString' || _isOperatorName(proc.name.text)) continue;
          final methodName = _cleanMethodName(proc.name.text);
          final key = proc.isGetter
              ? 'get_$methodName'
              : proc.isSetter ? 'set_$methodName' : methodName;
          _structBuf.writeln('    ci.$key = &_vptr_wrap_${enumName}_$key;');
        }
      }
      _structBuf.writeln('    return ci;');
      _structBuf.writeln('}');
      _structBuf.writeln();
    }
    if (emitC) {
      _implBuf.writeln('string _d2c_toString_$enumName(AnyGC* o) { return ${enumName}_toString(($enumName*)o); }');
      _implBuf.writeln();
    }

    _structBuf.writeln('struct $enumName : AnyGC {');
    _structBuf.writeln('    string _name;');
    _structBuf.writeln('    int64_t _index;');
    // 自定义字段
    for (final field in customFields) {
      final fieldName = _cleanName(field.name.text);
      final fieldType = _cppType(field.type);
      final defaultVal = _cppDefaultValue(fieldType);
      _structBuf.writeln('    $fieldType $fieldName\{$defaultVal\};');
    }
    _structBuf.writeln();

    // ClassInfo 支持（用于方法派发）
    if (hasClassInfo) {
      _structBuf.writeln('    static ${enumName}ClassInfo _classInfo;');
      _structBuf.writeln();
    }

    for (final val in enumValues) {
      final cleanVal = _cleanName(val);
      _structBuf.writeln('    static $enumName* $cleanVal;');
    }
    _structBuf.writeln();

    // 构造函数（含自定义字段参数）
    final ctorParams = <String>['string n', 'int64_t i'];
    final ctorInits = <String>['_name(std::move(n))', '_index(i)'];
    for (final field in customFields) {
      final fieldName = _cleanName(field.name.text);
      final fieldType = _cppType(field.type);
      ctorParams.add('$fieldType $fieldName');
      ctorInits.add('$fieldName($fieldName)');
    }
    // 设置 ClassInfo 指针（用于方法派发）
    final ciInit = hasClassInfo ? ' AnyGC::_classInfo = &_classInfo;' : '';
    _structBuf.writeln('    $enumName(${ctorParams.join(', ')}) : ${ctorInits.join(', ')} {$ciInit}');
    _structBuf.writeln();

    final hasUserToString = enumProcs.any((p) => p.name.text == 'toString');
    if (!(emitC && hasUserToString)) {
      _structBuf.writeln('    string toString() const { return "$enumName." + _name; }');
    }
    _structBuf.writeln('};');
    _structBuf.writeln();

    // ClassInfo 静态成员定义（枚举方法可能在后续静态初始化里打补丁，故非 constexpr）
    if (hasClassInfo) {
      _structBuf.writeln(
          'inline ${enumName}ClassInfo $enumName::_classInfo = make_${enumName}ClassInfo();');
      _structBuf.writeln();
    }

    // 静态实例 (不使用 GC，枚举值是全局常量，生命周期与程序相同)
    for (var i = 0; i < enumValues.length; i++) {
      final cleanVal = _cleanName(enumValues[i]);
      // 从枚举值的 InstanceConstant 初始化器中提取自定义字段值
      final ctorArgs = <String>['"$cleanVal"', '$i'];
      if (customFields.isNotEmpty) {
        final fieldConst = cls.fields.firstWhere(
            (f) => f.name.text == enumValues[i], orElse: () => cls.fields.first);
        final initExpr = fieldConst.initializer;
        if (initExpr is ConstantExpression && initExpr.constant is InstanceConstant) {
          final instConst = initExpr.constant as InstanceConstant;
          final fieldValues = <String, Constant>{};
          for (final entry in instConst.fieldValues.entries) {
            fieldValues[entry.key.asField.name.text] = entry.value;
          }
          for (final field in customFields) {
            final fv = fieldValues[field.name.text];
            if (fv != null) {
              ctorArgs.add(_emitCppConstant(fv));
            } else {
              ctorArgs.add(_cppDefaultValue(_cppType(field.type)));
            }
          }
        } else {
          for (final field in customFields) {
            ctorArgs.add(_cppDefaultValue(_cppType(field.type)));
          }
        }
      }
      // inline 静态成员：多 TU 包含共享头文件时 ODR 安全（C++17 inline 变量）
      _structBuf.writeln('inline $enumName* $enumName::$cleanVal = GC::allocateGlobal(new $enumName(${ctorArgs.join(', ')}));');
      _enumConstantIndices['$enumName.${enumValues[i]}'] = i;
    }
    _structBuf.writeln();

    // 生成枚举方法作为顶层函数 + vptr wrapper + 注册
    for (final proc in enumProcs) {
      final methodName = _cleanMethodName(proc.name.text);
      String funcName;
      String vptrKey;
      if (proc.isGetter) {
        funcName = '${enumName}_get_$methodName';
        vptrKey = 'get_$methodName';
      } else if (proc.isSetter) {
        funcName = '${enumName}_set_$methodName';
        vptrKey = 'set_$methodName';
      } else if (_isOperatorName(proc.name.text)) {
        funcName = '${enumName}_$methodName';
        vptrKey = proc.name.text;
      } else {
        funcName = '${enumName}_$methodName';
        vptrKey = methodName;
      }

      if (!_emittedImplementations.add(funcName)) continue;

      final func = proc.function;
      final returnType = proc.isSetter ? 'void' : _cppType(func.returnType);
      _currentReturnType = returnType;
      _currentClassName = enumName;
      _cHasThis = !proc.isStatic;

      // 参数列表
      final params = <String>['$enumName* this_'];
      for (final param in func.positionalParameters) {
        final paramType = _cppType(param.type);
        final paramName = _cleanName(param.name ?? 'p${params.length}');
        params.add('$paramType $paramName');
      }

      // 前向声明
      _addForwardDecl('$returnType $funcName(${params.join(', ')})');

      // 函数实现
      final savedVarNameMappings = Map<String, String>.from(_variableNameMappings);
      final savedVariableTypeMap = Map<String, String>.from(_variableTypeMap);
      final savedDeclaredVariables = Set<String>.from(_declaredVariables);
      _variableNameMappings.clear();
      _declaredVariables.clear();

      _implBuf.writeln('$returnType $funcName(${params.join(', ')}) {');
      _indent = 1;
      if (func.body != null) {
        _emitCppStmt(func.body!, _implBuf);
      }
      _implBuf.writeln('}\n');

      _variableNameMappings
        ..clear()
        ..addAll(savedVarNameMappings);
      _variableTypeMap
        ..clear()
        ..addAll(savedVariableTypeMap);
      _declaredVariables
        ..clear()
        ..addAll(savedDeclaredVariables);

      // vptr wrapper（统一 AnyGC*/AnyGC* 签名）
      final wrapperName = '_vptr_wrap_${enumName}_${proc.isGetter ? 'get_' : proc.isSetter ? 'set_' : ''}$methodName';
      final wrapperParams = <String>['AnyGC* obj__'];
      for (var i = 0; i < func.positionalParameters.length; i++) {
        wrapperParams.add('AnyGC* arg$i');
      }
      final castArgs = <String>[];
      for (var i = 0; i < func.positionalParameters.length; i++) {
        final paramType = _cppType(func.positionalParameters[i].type);
        if (paramType == 'int64_t') {
          castArgs.add('dynAs<int64_t>(arg$i)');
        } else if (paramType == 'double') {
          castArgs.add('dynAs<double>(arg$i)');
        } else if (paramType == 'bool') {
          castArgs.add('dynAs<bool>(arg$i)');
        } else if (paramType == 'string') {
          castArgs.add('dynAs<string>(arg$i)');
        } else if (paramType.endsWith('*')) {
          castArgs.add('static_cast<$paramType>(arg$i)');
        } else {
          castArgs.add('dynAs<$paramType>(arg$i)');
        }
      }
      final callExpr = '$funcName(static_cast<$enumName*>(obj__)${castArgs.isNotEmpty ? ", ${castArgs.join(', ')}" : ""})';
      final wrapRetType = returnType == 'void' ? 'void'
          : returnType == 'bool' ? 'bool'
          : returnType == 'int64_t' ? 'int64_t'
          : 'AnyGC*';
      _implBuf.writeln('$wrapRetType $wrapperName(${wrapperParams.join(', ')}) {');
      if (wrapRetType == 'void') {
        _implBuf.writeln('    $callExpr;');
      } else if (wrapRetType == 'bool' || wrapRetType == 'int64_t') {
        _implBuf.writeln('    return $callExpr;');
      } else if (returnType == 'int64_t' || returnType == 'double' ||
                 returnType == 'bool' || returnType == 'string') {
        _implBuf.writeln('    return _box($callExpr);');
      } else if (returnType.endsWith('*')) {
        _implBuf.writeln('    return _box($callExpr);');
      } else {
        _implBuf.writeln('    return _box($callExpr);');
      }
      _implBuf.writeln('}\n');

      // 注册到 ClassInfo（在第一个枚举值初始化后）
      _implBuf.writeln('static bool _${enumName}_${methodName}_registered = []{ $enumName::_classInfo.$vptrKey = &$wrapperName; return true; }();');
    }
  }

  // ==========================================================================
  // Mixin 处理
  // ==========================================================================

  void _emitCppMixin(Class cls) {
    final mixinName = _cleanName(cls.name);
    final structName = '${mixinName}Mixin';

    if (!_emittedStructs.add(structName)) return;

    // 检查是否有类型参数
    final typeParams = cls.typeParameters;
    final hasTemplate = typeParams.isNotEmpty;
    final templatePrefix = hasTemplate
        ? 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
        : '';
    final tplArgs = hasTemplate
        ? '<${typeParams.map((tp) => tp.name ?? 'T').join(', ')}>'
        : '';

    // Mixin 作为独立的 struct，包含 vptr 支持和字段
    // 继承 AnyGC 以支持作为 AnyGC* 参数传递
    // 先生成 ClassInfo 结构体
    final mixinProcs = cls.procedures.where((p) =>
        !p.isFactory && !p.isStatic &&
        !p.name.text.startsWith('_')).toList();
    if (templatePrefix.isNotEmpty) {
      _structBuf.writeln('$templatePrefix');
    }
    _structBuf.writeln('struct ${structName}ClassInfo : ClassInfo {');
    for (final proc in mixinProcs) {
      final methodName = _cleanMethodName(proc.name.text);
      String fieldName;
      int argCount;
      if (proc.isGetter) {
        fieldName = 'get_$methodName';
        argCount = 0;
      } else if (proc.isSetter) {
        fieldName = 'set_$methodName';
        argCount = 1;
      } else {
        fieldName = methodName;
        argCount = proc.function.positionalParameters.length + proc.function.namedParameters.length;
      }
      _structBuf.writeln('    ${_classInfoFieldDecl(fieldName, argCount, retType: _procReturnType(proc, isSetter: proc.isSetter))};');
    }
    _structBuf.writeln('};');
    _structBuf.writeln();

    if (templatePrefix.isNotEmpty) {
      _structBuf.writeln('$templatePrefix');
    }
    // 函数名不带 <T>，避免被解析为函数模板偏特化
    _structBuf.writeln(
        'constexpr ${structName}ClassInfo$tplArgs make_${structName}ClassInfo() {');
    _structBuf.writeln('    ${structName}ClassInfo$tplArgs ci{};');
    _structBuf.writeln(
        '    ci.typeId = dart2cpp_type_id("${_typeIdSeedLiteral(cls)}");');
    _structBuf.writeln('    ci.typeName = "$structName";');
    _structBuf.writeln('    ci.destroy = &_gcDestroy<$structName$tplArgs>;');
    _structBuf.writeln('    return ci;');
    _structBuf.writeln('}');
    _structBuf.writeln();

    if (templatePrefix.isNotEmpty) {
      _structBuf.writeln('$templatePrefix');
    }
    _structBuf.writeln('struct $structName : AnyGC {');
    if (hasTemplate) {
      _structBuf.writeln('    static const ${structName}ClassInfo$tplArgs _classInfo;');
    } else {
      _structBuf.writeln('    static const ${structName}ClassInfo _classInfo;');
    }
    // Mixin 字段
    for (final field in cls.fields) {
      if (!field.isStatic) {
        final fieldName = _cleanName(field.name.text);
        final fieldType = _cppType(field.type);
        final defaultVal = _cppDefaultValue(fieldType);
        _structBuf.writeln('    $fieldType $fieldName\{$defaultVal\};');
      }
    }
    _structBuf.writeln('};');
    // 静态成员定义（模板类使用 template 前缀）
    if (hasTemplate) {
      final templateDecl = 'template<${typeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>';
      _structBuf.writeln(
          '$templateDecl inline constexpr ${structName}ClassInfo$tplArgs $structName$tplArgs::_classInfo = make_${structName}ClassInfo$tplArgs();');
    } else {
      _structBuf.writeln(
          'inline constexpr ${structName}ClassInfo $structName::_classInfo = make_${structName}ClassInfo();');
    }
    // Mixin 静态字段同样使用带所属类型前缀的懒初始化访问器。
    for (final field in cls.fields) {
      if (field.isStatic && !field.isConst) {
        final accessorName = _staticFieldAccessorName(field);
        final fieldType = _cppType(field.type);
        _addForwardDecl('$fieldType& $accessorName()');
        final inlinePrefix = hasTemplate ? 'inline ' : '';
        if (field.initializer != null) {
          // 设置期望的集合类型上下文，确保初始化器使用正确的类型参数
          String? savedMapKeyType, savedMapValueType, savedCollElemType;
          final dartType = field.type;
          if (dartType is InterfaceType) {
            final clsName = dartType.classNode.name;
            if ((clsName == 'Map') && dartType.typeArguments.length >= 2) {
              savedMapKeyType = _expectedMapKeyType;
              savedMapValueType = _expectedMapValueType;
              _expectedMapKeyType = _cppType(dartType.typeArguments[0]);
              _expectedMapValueType = _cppType(dartType.typeArguments[1]);
            } else if ((clsName == 'List' || clsName == 'Set') && dartType.typeArguments.isNotEmpty) {
              savedCollElemType = _expectedCollectionElementType;
              _expectedCollectionElementType = _cppType(dartType.typeArguments[0]);
            }
          }
          final initVal = _emitCppExpr(field.initializer!);
          // 恢复期望的类型上下文
          if (savedMapKeyType != null || savedMapValueType != null) {
            _expectedMapKeyType = savedMapKeyType;
            _expectedMapValueType = savedMapValueType;
          }
          if (savedCollElemType != null) {
            _expectedCollectionElementType = savedCollElemType;
          }
          final storageInit = fieldType.endsWith('*') && initVal != 'nullptr'
              ? 'GC::allocateGlobal($initVal)'
              : initVal;
          _implBuf.writeln(
              '${inlinePrefix}$fieldType& $accessorName() { static $fieldType value = $storageInit; return value; }');
        } else {
          final defaultVal = _cppDefaultValue(fieldType);
          _implBuf.writeln(
              '${inlinePrefix}$fieldType& $accessorName() { static $fieldType value\{$defaultVal\}; return value; }');
        }
      }
    }
    _structBuf.writeln();

    // Mixin 方法生成为静态函数
    for (final proc in cls.procedures) {
      final methodName = _cleanMethodName(proc.name.text);
      final funcName = '${mixinName}_$methodName';
      final func = proc.function;

      // 确定返回类型
      String returnType;
      if (proc.isGetter) {
        returnType = _cppType(func.returnType);
      } else if (proc.isSetter) {
        returnType = 'void';
      } else {
        returnType = _cppType(func.returnType);
      }
      // async 方法：覆盖返回类型为 Promise<innerType>*
      final isMixinAsync = func.asyncMarker == AsyncMarker.Async;
      if (isMixinAsync && !proc.isGetter && !proc.isSetter) {
        final innerType = _extractPromiseInnerType(func.returnType);
        returnType = 'Promise<$innerType>*';
      }

      // 收集参数 - 使用具体结构体类型
      final params = <String>[];
      if (!proc.isStatic) {
        final mixinTemplateArgs = hasTemplate
            ? '<${typeParams.map((tp) => tp.name ?? 'T').join(', ')}>'
            : '';
        params.add('$structName$mixinTemplateArgs* this_');
      }

      for (final param in func.positionalParameters) {
        final paramType = _cppType(param.type);
        final paramName = _cleanName(param.name ?? 'p${params.length}');
        params.add('$paramType $paramName');
      }

      // 收集方法级别的类型参数（与类的类型参数合并，按 name 去重）
      final methodTypeParams = func.typeParameters;
      final allTypeParams = _deduplicateTypeParams([...typeParams, ...methodTypeParams]);
      final methodHasTemplate = allTypeParams.isNotEmpty;
      final methodTemplateDecl = methodHasTemplate
          ? 'template<${allTypeParams.map((tp) => 'typename ${tp.name ?? 'T'}').join(', ')}>'
          : '';

      // 前向声明
      final fwdDecl = methodTemplateDecl.isNotEmpty
          ? '$methodTemplateDecl $returnType $funcName(${params.join(', ')})'
          : '$returnType $funcName(${params.join(', ')})';
      _addForwardDecl(fwdDecl);

      // 函数实现
      if (methodTemplateDecl.isNotEmpty) {
        _implBuf.writeln(methodTemplateDecl);
      }
      _implBuf.writeln('$returnType $funcName(${params.join(', ')}) {');
      _indent = 1;

      // 检测 async 方法
      final isAsync = func.asyncMarker == AsyncMarker.Async;
      final savedIsAsync = _isAsyncFunction;
      final savedAsyncInnerType = _asyncInnerType;
      _isAsyncFunction = isAsync;

      // async 方法：提取内部类型（Promise<T> 中的 T）
      if (isAsync) {
        _asyncInnerType = _extractPromiseInnerType(func.returnType);
      }

      // 设置当前返回类型（确保 return 语句正确处理）
      final savedReturnType = _currentReturnType;
      _currentReturnType = returnType;
      final savedClassName = _currentClassName;
      final savedHasThis = _cHasThis;
      _currentClassName = mixinName;
      _cHasThis = true;
      final savedInScopeTypeParams = _inScopeTypeParams;
      _inScopeTypeParams = allTypeParams.map((tp) => tp.name ?? 'T').toSet();

      if (isAsync) _emitCppAsyncStart(_implBuf);

      // 函数体
      if (func.body != null) {
        _emitCppStmt(func.body!, _implBuf);
      }

      if (isAsync) _emitCppAsyncEnd(_implBuf);

      // 如果函数体为空且返回类型不是 void，添加默认返回
      if (!isAsync && returnType != 'void' && (func.body == null || _isEmptyBody(func.body!))) {
        if (func.body == null && !proc.isGetter) {
          // 抽象方法（body == null）：抛出异常
          _implBuf.writeln('${_pad}throw DartUnimplementedError(dart_str("abstract method ${mixinName}.${proc.name.text}"));');
        } else if (proc.isGetter && !proc.isStatic) {
          // Getter 函数：检查是否有对应字段
          final fieldName = _cleanName(methodName);
          final hasField = cls.fields.any((f) => _cleanName(f.name.text) == fieldName);
          if (hasField) {
            _implBuf.writeln('${_pad}return this_->$fieldName;');
          } else {
            final defaultReturn = _cppDefaultValue(returnType);
            if (defaultReturn.isEmpty) {
              _implBuf.writeln('${_pad}return $returnType{};');
            } else {
              _implBuf.writeln('${_pad}return $defaultReturn;');
            }
          }
        } else {
          final defaultReturn = _cppDefaultValue(returnType);
          if (defaultReturn.isEmpty) {
            _implBuf.writeln('${_pad}return $returnType{};');
          } else {
            _implBuf.writeln('${_pad}return $defaultReturn;');
          }
        }
      }

      _implBuf.writeln('}\n');
      _indent = 0;
      _currentReturnType = savedReturnType;
      _currentClassName = savedClassName;
      _cHasThis = savedHasThis;
      _inScopeTypeParams = savedInScopeTypeParams;
      _isAsyncFunction = savedIsAsync;
      _asyncInnerType = savedAsyncInnerType;
    }

    _structBuf.writeln();
  }

  // ==========================================================================
  // 表达式生成
  // ==========================================================================

  String _emitCppExpr(Expression expr) {
    final code = _emitCppExprRaw(expr);
    if (emitC && _isCIntValuedBool(expr) && code.isNotEmpty) return '((bool)($code))';
    return code;
  }

  /// C 的比较和逻辑运算结果是 int；不转成 bool，`_Generic` 分派（print、插值、装箱）
  /// 会按整数处理，打印出 1/0。
  bool _isCIntValuedBool(Expression expr) {
    if (expr is EqualsCall || expr is EqualsNull || expr is Not || expr is BoolLiteral ||
        expr is LogicalExpression || expr is IsExpression) {
      return true;
    }
    if (expr is InstanceInvocation) {
      const relational = {'<', '>', '<=', '>='};
      return relational.contains(expr.name.text);
    }
    if (expr is StaticInvocation) return expr.target.name.text == 'identical';
    final getter = expr is InstanceGet
        ? expr.name.text
        : expr is DynamicGet
            ? expr.name.text
            : null;
    const boolGetters = {
      'isEmpty', 'isNotEmpty', 'isNegative', 'isEven', 'isOdd', 'isNaN', 'isFinite', 'isInfinite',
    };
    return boolGetters.contains(getter);
  }

  String _emitCppExprRaw(Expression expr) {
    if (expr is IntLiteral) return '${expr.value}LL';
    if (expr is DoubleLiteral) {
      final val = expr.value.toString();
      return val.contains('.') ? val : '$val.0';
    }
    if (expr is BoolLiteral) return expr.value ? 'true' : 'false';
    if (expr is StringLiteral) return _cppStringLiteral(expr.value);
    if (expr is NullLiteral) return 'nullptr';

    if (expr is VariableGet) return _emitCppVariableGet(expr);
    if (expr is VariableSet) return _emitCppVariableSet(expr);
    if (expr is ThisExpression) return 'this_';

    if (expr is InstanceGet) return _emitCppInstanceGet(expr);
    if (expr is InstanceSet) return _emitCppInstanceSet(expr);
    if (expr is InstanceInvocation) {
      return _emitCppInstanceInvocation(expr);
    }
    if (expr is StaticInvocation) return _emitCppStaticInvocation(expr);
    if (expr is ConstructorInvocation) return _emitCppConstructorInvocation(expr);

    if (expr is StringConcatenation) return _emitCppStringConcat(expr);
    if (expr is ConditionalExpression) return _emitCppConditional(expr);
    if (expr is LogicalExpression) return _emitCppLogical(expr);
    if (expr is Not) return '!(${_emitCppExpr(expr.operand)})';

    if (expr is ListLiteral) return _emitCppListLiteral(expr);
    if (expr is MapLiteral) return _emitCppMapLiteral(expr);
    if (expr is SetLiteral) return _emitCppSetLiteral(expr);

    if (expr is AsExpression) return _emitCppAsExpression(expr);
    if (expr is IsExpression) return _emitCppIsExpression(expr);
    if (expr is NullCheck) return _emitCppExpr(expr.operand);

    if (expr is FunctionExpression) return _emitCppFunctionExpression(expr);
    if (expr is FunctionInvocation) return _emitCppFunctionInvocation(expr);

    if (expr is AwaitExpression) return _emitCppAwait(expr);
    if (expr is Throw) return _emitCppThrow(expr);

    if (expr is StaticGet) return _emitCppStaticGet(expr);
    if (expr is StaticSet) return _emitCppStaticSet(expr);

    if (expr is EqualsCall) {
      final left = _emitCppExpr(expr.left);
      final right = _emitCppExpr(expr.right);
      if (right == 'nullptr' && left.startsWith('map_at<')) {
        return '(${left.replaceFirst('map_at<', 'map_at_is_null<')})';
      }
      if (left == 'nullptr' && right.startsWith('map_at<')) {
        return '(${right.replaceFirst('map_at<', 'map_at_is_null<')})';
      }
      if (right == 'nullptr' && left.startsWith('dmap_at_i64(')) {
        return '(${left.replaceFirst('dmap_at_i64(', 'dmap_at_is_null(')})';
      }
      if (left == 'nullptr' && right.startsWith('dmap_at_i64(')) {
        return '(${right.replaceFirst('dmap_at_i64(', 'dmap_at_is_null(')})';
      }
      // 当比较 map[key] == null 时，检查指针而不是解引用的值
      if ((right == 'nullptr') && left.startsWith('(*(*') && left.endsWith(')')) {
        // 移除外层解引用：(*(*map)[key]) -> (*map)[key]
        final ptrExpr = left.substring(2, left.length - 1);
        return '(dart_isNull($ptrExpr))';
      }
      if ((left == 'nullptr') && right.startsWith('(*(*') && right.endsWith(')')) {
        final ptrExpr = right.substring(2, right.length - 1);
        return '(dart_isNull($ptrExpr))';
      }
      // 获取操作数类型信息
      final leftType = _getExpressionType(expr.left);
      final rightType = _getExpressionType(expr.right);
      final leftCppType = leftType != null ? _cppType(leftType) : '';
      final rightCppType = rightType != null ? _cppType(rightType) : '';
      // AnyGC* 与具体类型比较：拆箱
      // 排除已被 _unboxElem<> 或 dynAs<> 转换为具体类型的表达式
      // 当类型是 AnyGC*、类型未知、或表达式是直接 ClassInfo 派发结果时，需要拆箱
      // 但 raw-returning ClassInfo dispatch (get_length→int64_t, contains→bool) 不需要
      final leftAlreadyUnboxed = left.startsWith('dynAs<') || left.startsWith('_unboxElem<');
      final rightAlreadyUnboxed = right.startsWith('dynAs<') || right.startsWith('_unboxElem<');
      // ClassInfo dispatch returning AnyGC* (e.g., toString) is not raw even if Dart type maps to raw
      final leftIsAnyGCDispatch = _isDirectClassInfoDispatchResult(left) &&
          !_isRawReturnClassInfoDispatch(left);
      final rightIsAnyGCDispatch = _isDirectClassInfoDispatchResult(right) &&
          !_isRawReturnClassInfoDispatch(right);
      final leftIsRawDispatch = _isDirectClassInfoDispatchResult(left) &&
          _isRawReturnClassInfoDispatch(left);
      final rightIsRawDispatch = _isDirectClassInfoDispatchResult(right) &&
          _isRawReturnClassInfoDispatch(right);
      final leftIsRawType = !leftIsAnyGCDispatch && (leftCppType == 'int64_t' || leftCppType == 'bool' ||
          leftCppType == 'double' || leftCppType == 'string');
      final rightIsRawType = !rightIsAnyGCDispatch && (rightCppType == 'int64_t' || rightCppType == 'bool' ||
          rightCppType == 'double' || rightCppType == 'string');
      final leftIsAnyGC = !leftAlreadyUnboxed && !leftIsRawType && !leftIsRawDispatch &&
          (leftCppType == 'AnyGC*' || _isDirectClassInfoDispatchResult(left) ||
           (leftCppType.isEmpty && (_isAnyGCPtrExpr(left) || left.contains('_classInfo'))));
      final rightIsAnyGC = !rightAlreadyUnboxed && !rightIsRawType && !rightIsRawDispatch &&
          (rightCppType == 'AnyGC*' || _isDirectClassInfoDispatchResult(right) ||
           (rightCppType.isEmpty && (_isAnyGCPtrExpr(right) || right.contains('_classInfo'))));
      if (leftIsAnyGC && !rightIsAnyGC) {
        final unwrapped = _unwrapAnyGCForComparison(left, right);
        if (unwrapped != null) return '($unwrapped == $right)';
        // 特殊处理：index 派发结果与 int 比较
        if (left.contains('->index(') && RegExp(r'^-?\d+(LL)?$').hasMatch(right)) {
          return '(dynAs<int64_t>($left) == $right)';
        }
      }
      if (rightIsAnyGC && !leftIsAnyGC) {
        final unwrapped = _unwrapAnyGCForComparison(right, left);
        if (unwrapped != null) return '($left == $unwrapped)';
        // 特殊处理：index 派发结果与 int 比较
        if (right.contains('->index(') && RegExp(r'^-?\d+(LL)?$').hasMatch(left)) {
          return '($left == dynAs<int64_t>($right))';
        }
      }
      // 集合类型：通过 ClassInfo 派发 == 运算符
      if (leftType is InterfaceType) {
        final typeName = leftType.classNode.name;
        final isListType = typeName == 'List' ||
            typeName == '_List' || typeName == '_GrowableList' ||
            typeName == 'Iterable' || typeName == '_Iterable';
        final isMapType = typeName == 'Map' || typeName == '_Map';
        final isSetType = typeName == 'Set' || typeName == '_Set';
        if (isListType || isMapType || isSetType) {
          return 'static_cast<AnyGC*>($left)->_classInfo->eq(static_cast<AnyGC*>($left), static_cast<AnyGC*>($right))';
        }
      }
      // 用户类（AnyGC 子类）：通过 ClassInfo 派发 == 运算符
      if (leftType is InterfaceType && _userClasses.contains(leftType.classNode.name)) {
        if (emitC) {
          final recv = '((AnyGC*)($left))';
          return '${_classInfoAccess(recv, leftType, 'eq')}($recv, _box_any($right))';
        }
        return 'static_cast<AnyGC*>($left)->_classInfo->eq(static_cast<AnyGC*>($left), _box($right))';
      }
      if (emitC &&
          (leftCppType == 'string' ||
              rightCppType == 'string' ||
              _cStringExpr(left) ||
              _cStringExpr(right))) {
        return 'dstr_eq($left, $right)';
      }
      return '($left == $right)';
    }
    if (expr is EqualsNull) {
      final operand = _emitCppExpr(expr.expression);
      // 直接下标返回值类型，缺键不能靠和 0 / "" 比较。
      if (operand.startsWith('map_at<')) {
        return '(${operand.replaceFirst('map_at<', 'map_at_is_null<')})';
      }
      if (operand.startsWith('dmap_at_i64(')) {
        return '(${operand.replaceFirst('dmap_at_i64(', 'dmap_at_is_null(')})';
      }
      // 当检查 map[key] == null 时，检查指针而不是解引用的值
      if (operand.startsWith('(*(*') && operand.endsWith(')')) {
        final ptrExpr = operand.substring(2, operand.length - 1);
        return '(dart_isNull($ptrExpr))';
      }
      // ClassInfo index dispatch: map[key] via ->index() returns nullptr for missing keys
      if (operand.contains('->index(')) {
        String rawExpr = operand;
        // Unwrap dynAs<T>(...), static_cast<T>(...), _unboxElem<T>(...)
        if (operand.startsWith('dynAs<') || operand.startsWith('static_cast<') || operand.startsWith('_unboxElem<')) {
          int startIdx = operand.startsWith('_unboxElem<') ? 11 : (operand.startsWith('static_cast<') ? 12 : 6);
          int depth = 1;
          int closeIdx = -1;
          for (int i = startIdx; i < operand.length; i++) {
            if (operand[i] == '<') depth++;
            else if (operand[i] == '>') { depth--; if (depth == 0) { closeIdx = i; break; } }
          }
          if (closeIdx >= 0 && closeIdx + 1 < operand.length && operand[closeIdx + 1] == '(') {
            rawExpr = operand.substring(closeIdx + 2, operand.length - 1);
          }
        }
        if (rawExpr.contains('->index(')) {
          return '(dart_isNull($rawExpr))';
        }
      }
      // 根据类型选择不同的空值检查方式
      final type = _getExpressionType(expr.expression);
      if (type != null) {
        final cppType = _cppType(type);
        // 对于 AnyGC* 类型，使用 dart_isNull
        if (cppType == 'AnyGC*') {
          return '(dart_isNull($operand))';
        }
        // 对于指针类型，使用 dart_isNull
        if (cppType.endsWith('*')) {
          return '(dart_isNull($operand))';
        }
        if (emitC && type.nullability == Nullability.nullable) {
          if (cppType == 'int64_t') return '(d2c_isnull_i64($operand))';
          if (cppType == 'double') return '(d2c_isnull_f64($operand))';
        }
        // 对于基本类型（int, double, bool），它们不能为 null
        if (cppType == 'int64_t' || cppType == 'double' || cppType == 'bool') {
          return 'false';  // 基本类型不能为 null
        }
        // string：可空类型用 empty() 检查（null 表示为空字符串）
        if (cppType == 'string') {
          if (type.nullability == Nullability.nullable) {
            return emitC ? 'dstr_is_null($operand)' : '($operand.empty())';
          }
          return 'false';
        }
      }
      // 默认使用 dart_isNull
      return '(dart_isNull($operand))';
    }

    if (expr is Let) return _emitCppLet(expr);
    if (expr is ConstantExpression) return _emitCppConstant(expr.constant);
    if (expr is BlockExpression) return _emitCppBlockExpression(expr);

    // Super access expressions
    if (expr is SuperPropertyGet) return _emitCppSuperPropertyGet(expr);
    if (expr is SuperMethodInvocation) return _emitCppSuperMethodInvocation(expr);
    if (expr is SuperPropertySet) return _emitCppSuperPropertySet(expr);
    if (expr is AbstractSuperPropertyGet) return _emitCppAbstractSuperPropertyGet(expr);
    if (expr is InstanceGetterInvocation) return _emitCppInstanceGetterInvocation(expr);

    // Record expressions (Dart 3)
    if (expr is RecordLiteral) return _emitCppRecordLiteral(expr);
    if (expr is RecordIndexGet) return _emitCppRecordIndexGet(expr);
    if (expr is RecordNameGet) return _emitCppRecordNameGet(expr);

    // Rethrow
    if (expr is Rethrow) return 'throw';

    // Symbol and Type literals
    if (expr is SymbolLiteral) return _emitCppSymbolLiteral(expr);
    if (expr is TypeLiteral) return _emitCppTypeLiteral(expr);

    // Local function invocation
    if (expr is LocalFunctionInvocation) return _emitCppLocalFunctionInvocation(expr);

    // Instance tear-off (method reference)
    if (expr is InstanceTearOff) return _emitCppInstanceTearOff(expr);

    // Deferred loading stubs
    if (expr is CheckLibraryIsLoaded) return 'true';
    if (expr is LoadLibrary) return '/* loadLibrary */';

    return '/* TODO: ${expr.runtimeType} */';
  }

  String _emitCppBlockExpression(BlockExpression expr) {
    // 优先展开为文件级 static inline 糖函数（语法糖展开，消除 IIFE）
    if (_inScopeTypeParams.isEmpty && _letHoistBuf == null) {
      final sugar = _tryExtractSugarBlock(expr);
      if (sugar != null) return sugar;
    }
    // 兜底：IIFE (Immediately Invoked Function Expression) 模式
    final oldBuf = _implBuf;
    final tmpBuf = StringBuffer();
    _implBuf = tmpBuf;
    final value = _withCppFunctionContext(() {
      for (final s in expr.body.statements) {
        _emitCppStmt(s, _implBuf);
      }
      return _emitCppExpr(expr.value);
    });
    _implBuf = oldBuf;
    final cleanedStmts = tmpBuf.toString();
    return '([&]() { $cleanedStmts return $value; })()';
  }

  /// 语法糖展开：将 BlockExpression 提取为文件级
  /// static inline _sugar_<Class>_<N>(<关联变量>...) 函数。
  /// 关联变量（糖体引用的外部变量）作为参数传入：
  ///   - this_ 与指针/Box 变量按值传指针；
  ///   - 其余值类型按引用传入（保持 [&] 捕获的读写语义）。
  /// 返回调用表达式；无法安全提取时返回 null（调用方退回 IIFE）。
  /// 嵌套糖函数在发射糖体时先行展开，定义序天然满足"先内后外"。
  String? _tryExtractSugarBlock(BlockExpression expr) {
    // 1. 收集块内局部声明与标签（首遍），再收集对外部变量的引用（次遍）
    final collector = _SugarCaptureCollector();
    expr.body.accept(collector);
    expr.value.accept(collector);
    if (collector.hasForbidden) return null;

    // 2. 返回值类型（无法确定则不提取，避免调用点类型失配）
    final valueType = _getExpressionType(expr.value);
    if (valueType == null) return null;
    final retType = _cppType(valueType);
    if (retType.isEmpty || retType == 'void') return null;

    // 3. 构建参数列表（保持引用顺序确定性）
    final paramDecls = <String>[];
    final paramArgs = <String>[];
    final seen = <String>{};
    void addParam(String decl, String arg) {
      if (seen.add(arg)) {
        paramDecls.add(decl);
        paramArgs.add(arg);
      }
    }

    if (collector.usesThis) {
      final thisType = _variableTypeMap['this_'];
      if (thisType == null) return null;
      addParam('$thisType this_', 'this_');
    }
    for (final v in collector.captured) {
      final argName = _resolveCapturedVarName(v);
      if (argName == 'this_') continue;
      if (_boxedVars.contains(v) || _scopeBoxedVars.contains(v)) {
        final boxType = _cppBoxTypeName(v.type);
        if (boxType == null) return null;
        addParam('$boxType* $argName', argName);
      } else {
        final type = _variableTypeMap[argName] ?? _cppType(v.type);
        if (type.isEmpty || type == 'void' || _inScopeTypeParams.contains(type)) {
          return null;
        }
        if (type.endsWith('*')) {
          addParam('$type $argName', argName);
        } else {
          addParam('$type& $argName', argName);
        }
      }
    }

    // 4. 发射糖体（隔离发射状态：缩进/声明集/提升缓冲/期望类型）
    final funcName = _currentClassName.isNotEmpty
        ? '_sugar_${_cleanName(_currentClassName)}_${_sugarCounter++}'
        : '_sugar_top_${_sugarCounter++}';

    final savedImplBuf = _implBuf;
    final tmpBuf = StringBuffer();
    _implBuf = tmpBuf;
    final savedIndent = _indent;
    _indent = 1;
    final savedDeclared = Set<String>.from(_declaredVariables);
    final savedHoist = _letHoistBuf;
    _letHoistBuf = null;
    final value = _withCppFunctionContext(() {
      for (final s in expr.body.statements) {
        _emitCppStmt(s, _implBuf);
      }
      return _emitCppExpr(expr.value);
    });
    _letHoistBuf = savedHoist;
    _declaredVariables
      ..clear()
      ..addAll(savedDeclared);
    _indent = savedIndent;
    _implBuf = savedImplBuf;

    // 5. 写入糖函数定义（嵌套糖函数已在发射糖体时先行写入）
    _sugarBuf.writeln(
        'static inline $retType $funcName(${paramDecls.join(', ')}) {');
    _sugarBuf.write(tmpBuf.toString());
    _sugarBuf.writeln('    return $value;');
    _sugarBuf.writeln('}');
    _sugarBuf.writeln();

    return '$funcName(${paramArgs.join(', ')})';
  }

  /// 解析被捕获变量在调用点/参数表中的名称（与 _emitCppVariableGet 的
  /// 名称解析规则保持一致，保证糖体内引用与调用实参同名）。
  String _resolveCapturedVarName(VariableDeclaration v) {
    if (_varDeclNameMap.containsKey(v)) return _varDeclNameMap[v]!;
    if (v.name == null && _nullNamedVarMap.containsKey(v)) {
      return _nullNamedVarMap[v]!;
    }
    final rawName = v.name ?? 'v';
    if (rawName.contains('#') && _currentClosureParamNames.isNotEmpty) {
      final base = _cleanName(rawName.split('#').first);
      if (_currentClosureParamNames.contains(base)) return base;
    }
    final name = _cleanName(rawName);
    if (name == 'this') return 'this_';
    return _variableNameMappings[name] ?? name;
  }

  // ==========================================================================
  // Super access expressions
  // ==========================================================================

  String _emitCppSuperPropertyGet(SuperPropertyGet expr) {
    final fieldName = _cleanName(expr.name.text);
    // 查找父类名
    final superClass = _findSuperClassName();
    if (superClass != null) {
      return '${superClass}_get_$fieldName(this_)';
    }
    return 'this_.$fieldName';
  }

  String _emitCppSuperMethodInvocation(SuperMethodInvocation expr) {
    final methodName = _cleanName(expr.name.text);
    final args = expr.arguments.positional.map((e) => _emitCppExpr(e)).join(', ');
    final superClass = _findSuperClassName();
    if (superClass != null) {
      // For AsyncStateMachine, need to cast to base class and specify template parameter
      if (superClass == 'AsyncStateMachine') {
        final typeParam = _findAsyncStateMachineTypeParam();
        if (typeParam.isNotEmpty) {
          final castExpr = 'static_cast<AsyncStateMachine<$typeParam>*>(this_)';
          final allArgs = args.isNotEmpty ? '$castExpr, $args' : castExpr;
          return '${superClass}_$methodName<$typeParam>($allArgs)';
        }
      }
      final allArgs = args.isNotEmpty ? 'this_, $args' : 'this_';
      // Check if target is a getter — add get_ prefix
      final target = expr.interfaceTarget;
      if (target is Procedure && target.isGetter) {
        return '${superClass}_get_$methodName($allArgs)';
      }
      return '${superClass}_$methodName($allArgs)';
    }
    return 'this_.$methodName(${args})';
  }

  String _findAsyncStateMachineTypeParam() {
    // Find the type parameter for AsyncStateMachine by looking at the current class's superclass
    if (_currentClassName.isEmpty) return '';
    final cls = _classNodes[_currentClassName];
    if (cls == null) return '';
    final supertype = cls.supertype;
    if (supertype == null) return '';
    if (supertype.classNode.name == 'AsyncStateMachine') {
      final typeArgs = supertype.typeArguments;
      if (typeArgs.isNotEmpty) {
        return _cppType(typeArgs[0]);
      }
    }
    return '';
  }

  String _emitCppSuperPropertySet(SuperPropertySet expr) {
    final fieldName = _cleanName(expr.name.text);
    final value = _emitCppExpr(expr.value);
    return '(this_.$fieldName = $value)';
  }

  String _emitCppAbstractSuperPropertyGet(AbstractSuperPropertyGet expr) {
    final fieldName = _cleanName(expr.name.text);
    final superClass = _findSuperClassName();
    if (superClass != null) {
      return '${superClass}_get_$fieldName(this_)';
    }
    return 'this_.$fieldName';
  }

  String _emitCppInstanceGetterInvocation(InstanceGetterInvocation expr) {
    final rawReceiver = _emitCppExpr(expr.receiver);
    final target = expr.interfaceTarget;
    if (target is Procedure && target.isGetter) {
      final methodName = _cleanName(target.name.text);

      // 检查接收器类型，对已知类型使用直接访问
      final receiverType = _getExpressionType(expr.receiver);
      final receiver = _castReceiverToType(rawReceiver, receiverType);
      if (receiverType is InterfaceType) {
        final typeName = receiverType.classNode.name;
        // Promise/Future getter
        if ((typeName == 'Promise' || typeName == 'Future' || typeName == '_Promise') && !_userClasses.contains(typeName)) {
          return _emitCppPromiseGetter(receiver, methodName);
        }
        // String 属性
        if (typeName == 'String') {
          String actualReceiver = receiver;
          if (_isAnyPtrExpr(receiver)) {
            actualReceiver = 'dynAs<string>($receiver)';
          }
          switch (methodName) {
            case 'isEmpty': return '$actualReceiver.empty()';
            case 'isNotEmpty': return '!$actualReceiver.empty()';
            case 'length': return 'static_cast<int64_t>($actualReceiver.length())';
          }
        }
        // 集合类型 getter — ClassInfo 派发
        final isListType = typeName == 'List' ||
            typeName == 'Iterable' || typeName == '_Iterable' ||
            typeName == '_List' || typeName == '_GrowableList';
        final isMapType = typeName == 'Map' || typeName == '_Map';
        final isSetType = typeName == 'Set' || typeName == '_Set';
        if (isListType || isMapType || isSetType) {
          final collectionGetters = {
            'length', 'isEmpty', 'isNotEmpty',
            'first', 'last', 'single', 'reversed', 'iterator',
            'keys', 'values', 'entries',
          };
          if (collectionGetters.contains(methodName)) {
            final directSize = _directCollectionSizeExpr(
                receiver, receiverType, methodName);
            if (directSize != null) return directSize;
            if (_dartTypeHasUnresolvedTypeParam(receiverType)) {
              final collTypeName = _normalizeCollTypeName(typeName);
              final result = _patternGetterFallback(receiver, methodName, collTypeName);
              if (result.isNotEmpty) return result;
            }
            final ciField = _collectionMethodToCiField[methodName] ?? methodName;
            final vptrReceiver = 'static_cast<AnyGC*>($receiver)';
            final ciCall = '${_classInfoAccess(vptrReceiver, receiverType, ciField)}($vptrReceiver)';
            return _unboxCollectionResult(ciCall, receiverType, methodName);
          }
        }
        if (typeName == 'Iterator') {
          if (methodName == 'current') return 'iterator_current(static_cast<AnyGC*>($receiver))';
        }
        if (typeName == 'Array') {
          if (methodName == 'length') return 'static_cast<int>($receiver->_storage.size())';
        }
        // StringBuffer
        if (typeName == 'StringBuffer' || typeName == 'StringBuffer') {
          if (emitC && methodName == 'length') return '((int64_t)(($receiver)->length))';
          if (emitC && methodName == 'isEmpty') return '((bool)(($receiver)->length == 0))';
          if (methodName == 'length') return 'static_cast<int64_t>($receiver->_buf.str().length())';
          if (methodName == 'isEmpty') return '($receiver->_buf.str().empty())';
        }
      }

      // 基于 C++ 表达式模式的 fallback：List/Map/Set → ClassInfo 派发
      {
        final result = _patternGetterFallback(receiver, methodName);
        if (result.isNotEmpty) return result;
      }

      // Pattern-based fallback: methods that return collection types → ClassInfo dispatch via base fields
      if (rawReceiver.contains('->keys()') || rawReceiver.contains('->values()') ||
          rawReceiver.contains('->entries()') || rawReceiver.contains('->toList()')) {
        final vptrRecv = 'static_cast<AnyGC*>($receiver)';
        switch (methodName) {
          case 'length': return 'static_cast<int64_t>($vptrRecv->_classInfo->get_length($vptrRecv))';
          case 'isEmpty': return '$vptrRecv->_classInfo->get_isEmpty($vptrRecv)';
          case 'isNotEmpty': return '$vptrRecv->_classInfo->get_isNotEmpty($vptrRecv)';
          case 'iterator': return '$vptrRecv->_classInfo->get_iterator($vptrRecv)';
        }
      }

      // 通过 ClassInfo 派发 getter 调用
      String vptrReceiver = receiver;
      if (_needsToVPtr(receiver, receiverType)) {
        vptrReceiver = _convertToVPtr(receiver, receiverType);
      }
      final retSuffix = _vptrReturnSuffix(target);
      final ciField = 'get_$methodName';
      final _call = '${_classInfoAccess(vptrReceiver, receiverType, ciField)}($vptrReceiver)';
      if (_isRawReturnField(ciField, target is Procedure ? target : null)) return _call;
      return retSuffix.isNotEmpty ? '$retSuffix($_call)' : _call;
    }
    return rawReceiver;
  }

  /// 查找当前类的父类名
  String? _findSuperClassName() {
    if (_currentClassName.isNotEmpty) {
      var parent = _classHierarchy[_currentClassName];
      // Skip synthetic mixin classes to find the real base class
      while (parent != null && _syntheticLoweredNames.contains(parent)) {
        parent = _classHierarchy[parent];
      }
      if (parent != null && _userClasses.contains(parent)) {
        return parent;
      }
    }
    return null;
  }

  // ==========================================================================
  // Record expressions (Dart 3)
  // ==========================================================================

  String _emitCppRecordLiteral(RecordLiteral expr) {
    final allExprs = <String>[];
    for (final e in expr.positional) {
      allExprs.add(_emitCppExpr(e));
    }
    for (final ne in expr.named) {
      allExprs.add(_emitCppExpr(ne.value));
    }
    final n = allExprs.length;
    if (emitC) {
      final fieldTypes = [
        ...expr.recordType.positional,
        ...expr.recordType.named.map((n) => n.type),
      ];
      final names = expr.named.map((ne) => ne.name).join(',');
      final vals = [
        for (var i = 0; i < n; i++) _dvalElem(allExprs[i], _cppType(fieldTypes[i])),
      ];
      final namesArg = names.isEmpty ? 'NULL' : '"$names"';
      final items = n == 0 ? 'NULL' : '(DVal[]){${vals.join(', ')}}';
      return 'd2c_record_new($n, ${expr.positional.length}, $namesArg, $items)';
    }
    if (n == 0) {
      return 'GC::allocateLocal(new TupleBox(nullptr, string("()")))';
    }
    // 装箱与 "(a, b, c)" 显示串统一由运行时辅助 makeTupleBox 完成（无 IIFE）
    return 'makeTupleBox(${allExprs.join(', ')})';
  }

  String _cRecordField(String receiver, int index, DartType type) {
    final at = 'd2c_record_at($receiver, $index)';
    final t = _cppType(type);
    switch (t) {
      case 'int64_t':
        return 'dval_as_i64($at)';
      case 'double':
        return 'dval_as_f64($at)';
      case 'bool':
        return 'dval_as_bool($at)';
      case 'string':
        return 'dval_as_str($at)';
    }
    return '(($t)dval_box($at))';
  }

  String _emitCppRecordIndexGet(RecordIndexGet expr) {
    final receiver = _emitCppExpr(expr.receiver);
    // Record 索引：Kernel 使用 0-based，std::tuple 也是 0-based
    final index = expr.index;
    // 使用 RecordIndexGet 自带的 receiverType（比从表达式推断更可靠）
    final recordType = expr.receiverType;
    if (emitC) return _cRecordField(receiver, index, recordType.positional[index]);
    final tupleTypes = recordType.positional.map(_cppType).join(', ');
    // 将 AnyGC* 转换为 tuple 指针并解引用
    return 'std::get<$index>(*reinterpret_cast<std::tuple<$tupleTypes>*>(static_cast<TupleBox*>($receiver)->data))';
  }

  String _emitCppRecordNameGet(RecordNameGet expr) {
    final receiver = _emitCppExpr(expr.receiver);
    final name = _cleanName(expr.name);
    // 命名字段：找到在 tuple 中的索引（positional 字段之后）
    final recordType = expr.receiverType;
    final namedIndex = recordType.named.indexWhere((n) => n.name == name);
    final tupleIndex = recordType.positional.length + namedIndex;
    if (emitC) return _cRecordField(receiver, tupleIndex, recordType.named[namedIndex].type);
    // 构建 tuple 类型（positional + named）
    final allTypes = [
      ...recordType.positional.map(_cppType),
      ...recordType.named.map((n) => _cppType(n.type)),
    ];
    final tupleTypes = allTypes.join(', ');
    return 'std::get<$tupleIndex>(*reinterpret_cast<std::tuple<$tupleTypes>*>(static_cast<TupleBox*>($receiver)->data))';
  }

  // ==========================================================================
  // Symbol and Type literals
  // ==========================================================================

  String _emitCppSymbolLiteral(SymbolLiteral expr) {
    // Symbol → 字符串表示
    return _cppStringLiteral('#${expr.value}');
  }

  String _emitCppTypeLiteral(TypeLiteral expr) {
    final t = expr.type;
    if (emitC && t is TypeParameterType) return _cTypeParamLiteral(t);
    if (t is InterfaceType) {
      return _cppStringLiteral(t.classNode.name);
    }
    return _cppStringLiteral(t.toString());
  }

  /// `$T` 在运行时是构造这个对象时记下的类型参数名，不是 Kernel 的调试字符串。
  String _cTypeParamLiteral(TypeParameterType t) {
    final read = _cTypeArgRead(t.parameter);
    if (read.startsWith('"') && read.endsWith('"')) {
      return _cppStringLiteral(read.substring(1, read.length - 1));
    }
    return 'string_from_c_str($read)';
  }

  /// 实例方法里的类类型参数读对象上记下的名字。静态方法和泛型方法没有 this。
  String _cTypeArgRead(TypeParameter p) {
    final cls = _classNodes[_currentClassName];
    if (_cHasThis && cls != null) {
      for (var i = 0; i < cls.typeParameters.length; i++) {
        final tp = cls.typeParameters[i];
        if (identical(tp, p) || tp.name == p.name) {
          return 'd2c_type_arg((AnyGC*)this_, $i)';
        }
      }
    }
    return '"${p.name ?? 'T'}"';
  }

  int _cTypeParamIndex(TypeParameter p) {
    final cls = _classNodes[_currentClassName];
    if (cls != null) {
      for (var i = 0; i < cls.typeParameters.length; i++) {
        final tp = cls.typeParameters[i];
        if (identical(tp, p) || tp.name == p.name) return i;
      }
    }
    return 0;
  }

  String _cDartTypeExpr(DartType t, {required bool ctorParam}) {
    final nullable = t.nullability == Nullability.nullable ? '?' : '';
    if (t is TypeParameterType) {
      if (ctorParam && _cHasThis) {
        final i = _cTypeParamIndex(t.parameter);
        return '_d2c_tn$i';
      }
      final expr = _cTypeArgRead(t.parameter);
      return nullable.isEmpty ? expr : 'd2c_type_apply($expr, 0, NULL)';
    }
    if (t is DynamicType) return '"dynamic$nullable"';
    if (t is VoidType) return '"void"';
    if (t is NullType) return '"Null"';
    if (t is NeverType) return '"Never$nullable"';
    if (t is InterfaceType) {
      final name = t.classNode.name;
      if (t.typeArguments.isEmpty) return '"$name$nullable"';
      final parts = t.typeArguments.map((a) => _cDartTypeExpr(a, ctorParam: ctorParam)).toList();
      final literal = parts.every((p) => p.startsWith('"') && p.endsWith('"'));
      if (literal) {
        final inner = parts.map((p) => p.substring(1, p.length - 1)).join(', ');
        return '"$name<$inner>$nullable"';
      }
      return 'd2c_type_apply("$name", ${parts.length}, (const char*[]){${parts.join(', ')}})';
    }
    if (t is FutureOrType) {
      final inner = _cDartTypeExpr(t.typeArgument, ctorParam: ctorParam);
      if (inner.startsWith('"') && inner.endsWith('"')) {
        return '"FutureOr<${inner.substring(1, inner.length - 1)}>$nullable"';
      }
      return 'd2c_type_apply("FutureOr", 1, (const char*[]){$inner})';
    }
    if (t is FunctionType) return '"Function$nullable"';
    return '"dynamic"';
  }

  void _cAddTypeNameParams(List<String> params, Class? cls) {
    if (!emitC || cls == null) return;
    for (var i = 0; i < cls.typeParameters.length; i++) {
      params.add('const char* _d2c_tn$i');
    }
  }

  List<String> _cTypeNameArgs(Class cls, List<DartType> types, {required bool ctorParam}) {
    if (!emitC) return [];
    final out = <String>[];
    for (var i = 0; i < cls.typeParameters.length; i++) {
      if (i < types.length) {
        out.add(_cDartTypeExpr(types[i], ctorParam: ctorParam));
      } else {
        out.add('"${cls.typeParameters[i].name ?? 'dynamic'}"');
      }
    }
    return out;
  }

  // ==========================================================================
  // Local function invocation and tear-off
  // ==========================================================================

  String _emitCppLocalFunctionInvocation(LocalFunctionInvocation expr) {
    final funcName = _cleanName(expr.variable.name ?? 'func');
    final args = expr.arguments.positional.map((e) => _emitCppExpr(e)).toList();
    final parent = expr.variable.parent;
    if (parent is FunctionDeclaration) {
      for (final p in parent.function.namedParameters) {
        Expression? given;
        for (final n in expr.arguments.named) {
          if (n.name == p.name) given = n.value;
        }
        if (given != null) {
          args.add(_emitCppExpr(given));
        } else if (emitC && _cLocalInvoke.containsKey(funcName)) {
          final ty = _cppType(p.type);
          args.add(p.initializer != null
              ? _convertNullToType(_emitCppExpr(p.initializer!), ty)
              : _cppDefaultValue(ty));
        }
      }
    }
    final argText = args.join(', ');
    final invoke = _cLocalInvoke[funcName];
    if (emitC && invoke != null) {
      final recv = _cLocalFnStack.isNotEmpty && _cLocalFnStack.last == funcName
          ? '_env'
          : funcName;
      final all = argText.isEmpty ? recv : '$recv, $argText';
      return '$invoke($all)';
    }
    return argText.isEmpty ? '$funcName()' : '$funcName($argText)';
  }

  String _emitCppInstanceTearOff(InstanceTearOff expr) {
    final receiver = _emitCppExpr(expr.receiver);
    final methodName = _cleanName(expr.name.text);
    // Determine return type from the tear-off's function type
    String returnType = 'AnyGC*';
    final exprType = _getExpressionType(expr);
    if (exprType is FunctionType) {
      returnType = _cppType(exprType.returnType);
    }
    // Tear-off → 创建 TypeFunction 包装，捕获 receiver
    final closureId = _closureCounter++;
    final targetClass = expr.interfaceTarget.enclosingClass?.name;
    final ownerName = targetClass != null && !targetClass.contains('&')
        ? targetClass
        : _currentClassName;
    final className = '${ownerName}Value';
    _structBuf.writeln('struct TearOff_${closureId}ClassInfo : ClassInfo {};');
    _structBuf.writeln('struct TearOff_$closureId : TypeFunction0<$returnType> {');
    _structBuf.writeln('    $className* recv_;');
    _structBuf.writeln('    static const TearOff_${closureId}ClassInfo _classInfo;');
    _structBuf.writeln('    TearOff_$closureId($className* r) : recv_(r) {');
    _structBuf.writeln('        this->fnPtr = &_trampoline;');
    _structBuf.writeln('        AnyGC::_classInfo = &_classInfo;');
    _structBuf.writeln('    }');
    _structBuf.writeln('    static AnyGC* _trampoline(AnyGC* _env) {');
    _structBuf.writeln('        auto* _self = static_cast<TearOff_$closureId*>(_env);');
    // tear-off 派发：ready selector 走 slots，否则走 ClassInfo 字段
    final tearSel = _usesSelectorTable(methodName)
        ? methodName
        : (_usesSelectorTable('get_$methodName') ? 'get_$methodName' : null);
    if (tearSel != null) {
      final fnType = _selectorFnPtrType(tearSel);
      final sel = _selectorEnumName(tearSel);
      _structBuf.writeln(
          '        return (($fnType)_slot(_self->recv_, $sel))(_self->recv_);');
    } else {
      _structBuf.writeln(
          '        return (static_cast<const ${ownerName}ClassInfo*>(_self->recv_->AnyGC::_classInfo)->$methodName)((AnyGC*)_self->recv_);');
    }
    _structBuf.writeln('    }');
    _structBuf.writeln('    static void _gcMark_impl(AnyGC* self, int flag) {');
    _structBuf.writeln('        auto* _env = static_cast<TearOff_$closureId*>(self);');
    _structBuf.writeln('        if (_env->recv_) _gcEdge(_env->recv_, flag);');
    _structBuf.writeln('    }');
    _structBuf.writeln('};');
    _structBuf.writeln(
        'constexpr TearOff_${closureId}ClassInfo make_TearOff_${closureId}ClassInfo() {');
    _structBuf.writeln('    TearOff_${closureId}ClassInfo ci{};');
    _structBuf.writeln('    ci.typeId = dart2cpp_type_id("Closure");');
    _structBuf.writeln('    ci.typeName = "Closure";');
    _structBuf.writeln('    ci.destroy = &_gcDestroy<TearOff_$closureId>;');
    _structBuf.writeln('    ci.gcMark = &TearOff_$closureId::_gcMark_impl;');
    _structBuf.writeln('    return ci;');
    _structBuf.writeln('}');
    _structBuf.writeln(
        'inline constexpr TearOff_${closureId}ClassInfo TearOff_$closureId::_classInfo = make_TearOff_${closureId}ClassInfo();');
    _structBuf.writeln();
    final alloc = 'GC::allocateLocal(new TearOff_$closureId($receiver))';
    return emitC ? '((DFn*)($alloc))' : alloc;
  }

  String _cppStringLiteral(String value) {
    final escaped = _cEscaped(value);
    if (emitC) return 'dstr_lit("$escaped")';
    return 'string("$escaped")';
  }

  /// C 字符串字面量转义（typeId 种子嵌入 dart2cpp_type_id("...") 用）
  String _cEscaped(String value) {
    return value
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"')
        .replaceAll('\n', '\\n')
        .replaceAll('\r', '\\r')
        .replaceAll('\t', '\\t');
  }

  String _emitCppVariableGet(VariableGet expr) {
    if (_cPtrCaptures.contains(expr.variable)) {
      return '(*${_cppVarName(expr.variable)})';
    }
    // Box 化变量：通过 box->value 访问
    if (_boxedVars.contains(expr.variable) || _scopeBoxedVars.contains(expr.variable)) {
      final rawName = expr.variable.name ?? 'v';
      final name = _cleanName(rawName);
      final mappedName = _variableNameMappings[name] ?? name;
      return '$mappedName->value';
    }
    // 优先检查 VariableDeclaration 对象映射（最精确）
    if (_varDeclNameMap.containsKey(expr.variable)) {
      return _varDeclNameMap[expr.variable]!;
    }
    // 检查是否是 null 命名的变量
    if (expr.variable.name == null && _nullNamedVarMap.containsKey(expr.variable)) {
      return _nullNamedVarMap[expr.variable]!;
    }
    final rawName = expr.variable.name ?? 'v';
    // 如果变量名包含 # 后缀（如 n#6），且基础名匹配当前闭包参数，使用参数名
    if (rawName.contains('#') && _currentClosureParamNames.isNotEmpty) {
      final baseName = rawName.split('#').first;
      final cleanedBase = _cleanName(baseName);
      if (_currentClosureParamNames.contains(cleanedBase)) {
        return cleanedBase;
      }
    }
    final name = _cleanName(rawName);
    if (name == 'this') return 'this_';
    // 检查变量名映射
    if (_variableNameMappings.containsKey(name)) {
      return _variableNameMappings[name]!;
    }
    return name;
  }

  String _emitCppVariableSet(VariableSet expr) {
    if (_cPtrCaptures.contains(expr.variable)) {
      final value = _emitCppExpr(expr.value);
      final varCppType = _cppType(expr.variable.type);
      final unwrapped = _unwrapFromAnyPtrIfNeeded(value, varCppType);
      return '(*${_cppVarName(expr.variable)} = $unwrapped)';
    }
    // Box 化变量：通过 box->value 赋值
    if (_boxedVars.contains(expr.variable) || _scopeBoxedVars.contains(expr.variable)) {
      final rawName = expr.variable.name ?? 'v';
      final name = _cleanName(rawName);
      final mappedName = _variableNameMappings[name] ?? name;
      final value = _emitCppExpr(expr.value);
      final varCppType = _cppType(expr.variable.type);
      final unwrappedValue = _unwrapFromAnyPtrIfNeeded(value, varCppType);
      return '($mappedName->value = $unwrappedValue)';
    }
    // 优先检查 VariableDeclaration 对象映射
    if (_varDeclNameMap.containsKey(expr.variable)) {
      final varName = _varDeclNameMap[expr.variable]!;
      final value = _emitCppExpr(expr.value);
      final varCppType = _variableTypeMap[varName] ?? _cppType(expr.variable.type);
      final unwrappedValue = _unwrapFromAnyPtrIfNeeded(value, varCppType);
      return '($varName = $unwrappedValue)';
    }
    // 检查是否是 null 命名的变量
    if (expr.variable.name == null && _nullNamedVarMap.containsKey(expr.variable)) {
      final varName = _nullNamedVarMap[expr.variable]!;
      final value = _emitCppExpr(expr.value);
      // 应用类型转换（如 AnyGC* → int64_t）
      final varCppType = _variableTypeMap[varName] ?? _cppType(expr.variable.type);
      final unwrappedValue = _unwrapFromAnyPtrIfNeeded(value, varCppType);
      return '($varName = $unwrappedValue)';
    }
    final rawName = expr.variable.name ?? 'v';
    String name;
    // 如果变量名包含 # 后缀，且基础名匹配当前闭包参数，使用参数名
    if (rawName.contains('#') && _currentClosureParamNames.isNotEmpty) {
      final baseName = rawName.split('#').first;
      final cleanedBase = _cleanName(baseName);
      if (_currentClosureParamNames.contains(cleanedBase)) {
        name = cleanedBase;
      } else {
        name = _cleanName(rawName);
      }
    } else {
      name = _cleanName(rawName);
    }
    final value = _emitCppExpr(expr.value);
    // 检查变量名映射
    final mappedName = _variableNameMappings.containsKey(name)
        ? _variableNameMappings[name]!
        : name;
    // 如果值是 AnyGC* 但变量类型是具体类型，自动解包
    var varCppType = _cppType(expr.variable.type);
    if (varCppType.isEmpty || varCppType == 'AnyGC*') {
      // 从类型映射中查找
      varCppType = _variableTypeMap[mappedName] ?? varCppType;
    }
    final unwrappedValue = _unwrapFromAnyPtrIfNeeded(value, varCppType);
    return '($mappedName = $unwrappedValue)';
  }

  String _emitCppInstanceGet(InstanceGet expr) {
    final rawReceiver = _emitCppExpr(expr.receiver);
    final fieldName = _cleanName(expr.name.text);

    // 对 this.field，优先使用直接字段访问（避免 ClassInfo dispatch 返回 AnyGC* 的类型不匹配）
    // 跳过枚举类型（枚举有特殊的字段名映射，如 index → _index）
    if (rawReceiver == 'this_' && _currentClassName.isNotEmpty &&
        !_enumNames.contains(_currentClassName)) {
      if (_classHasStructField(_currentClassName, expr.name.text)) {
        return 'this_->$fieldName';
      }
    }

    // 检查接收器类型
    final receiverType = _getExpressionType(expr.receiver);
    // 将 AnyGC* 接收器转换为真实类型（仿照 Dart 的 dynamic dispatch）
    final receiver = _castReceiverToType(rawReceiver, receiverType);

    // 枚举内置字段映射：index → _index, name → _name
    if (receiverType is InterfaceType && _enumNames.contains(receiverType.classNode.name)) {
      if (fieldName == 'index') return '$receiver->_index';
      if (fieldName == 'name') return '$receiver->_name';
    }
    // 枚举方法体中 this_.index / this_.name
    if (receiver == 'this_' && _enumNames.contains(_currentClassName)) {
      if (fieldName == 'index') return 'this_->_index';
      if (fieldName == 'name') return 'this_->_name';
    }

    if (receiverType != null) {
      final cppType = _cppType(receiverType);

      // 特殊处理 String 类型的属性
      if (receiverType is InterfaceType && receiverType.classNode.name == 'String') {
        // 检查是否是可空类型
        final isNullable = receiverType.nullability == Nullability.nullable;
        switch (fieldName) {
          case 'isEmpty':
            // string 是非空的，直接使用 empty()
            return '$receiver.empty()';
          case 'isNotEmpty':
            // string 是非空的，直接使用 !empty()
            return '!$receiver.empty()';
          case 'length':
            // string 是非空的，直接调用 length()
            return 'static_cast<int64_t>($receiver.length())';
          case 'hashCode':
            return 'static_cast<int64_t>(std::hash<string>{}($receiver))';
        }
      }

      // 特殊处理 int/double 类型的属性
      if (receiverType is InterfaceType && (receiverType.classNode.name == 'int' || receiverType.classNode.name == 'double')) {
        final typeName = receiverType.classNode.name;
        switch (fieldName) {
          case 'hashCode':
            if (typeName == 'int') return 'static_cast<int64_t>($receiver)';
            return 'static_cast<int64_t>(std::hash<double>{}($receiver))';
          case 'sign':
            if (typeName == 'int') return '(($receiver > 0) ? 1LL : (($receiver < 0) ? -1LL : 0LL))';
            return '(std::isnan($receiver) ? $receiver : (($receiver == 0.0) ? $receiver : (($receiver > 0.0) ? 1.0 : -1.0)))';
          case 'isNegative':
            if (typeName == 'int') return '($receiver < 0)';
            return '(($receiver < 0.0) || ($receiver == 0.0 && std::signbit($receiver)))';
          case 'isNaN':
            if (typeName == 'double') return 'std::isnan($receiver)';
            return 'false';
          case 'isInfinite':
            if (typeName == 'double') return 'std::isinf($receiver)';
            return 'false';
        }
      }

      // 集合类型 getter — ClassInfo 派发
      if (receiverType is InterfaceType) {
        final typeName = receiverType.classNode.name;
        final isListType = typeName == 'List' ||
            typeName == 'Iterable' || typeName == '_Iterable' ||
            typeName == '_List' || typeName == '_GrowableList';
        final isMapType = typeName == 'Map' || typeName == '_Map';
        final isSetType = typeName == 'Set' || typeName == '_Set';
        if (isListType || isMapType || isSetType) {
          final collectionGetters = {
            'length', 'isEmpty', 'isNotEmpty',
            'first', 'last', 'single', 'reversed', 'iterator',
            'keys', 'values', 'entries',
          };
          if (collectionGetters.contains(fieldName)) {
            final directSize =
                _directCollectionSizeExpr(receiver, receiverType, fieldName);
            if (directSize != null) return directSize;
            // 含未解析类型参数时使用 ClassInfo 派发（AnyGC* 替代未解析类型参数）
            if (_dartTypeHasUnresolvedTypeParam(receiverType)) {
              final collTypeName = _normalizeCollTypeName(typeName);
              final result = _patternGetterFallback(receiver, fieldName, collTypeName);
              if (result.isNotEmpty) return result;
            }
            final ciField = _collectionMethodToCiField[fieldName] ?? fieldName;
            final vptrReceiver = 'static_cast<AnyGC*>($receiver)';
            final ciCall = '${_classInfoAccess(vptrReceiver, receiverType, ciField)}($vptrReceiver)';
            return _unboxCollectionResult(ciCall, receiverType, fieldName);
          }
        }
      }

      // 特殊处理 Iterator 类型的属性
      if (receiverType is InterfaceType && receiverType.classNode.name == 'Iterator') {
        switch (fieldName) {
          case 'current':
            return 'iterator_current(static_cast<AnyGC*>($receiver))';
        }
      }

      // 特殊处理 Array 类型的属性
      if (receiverType is InterfaceType && receiverType.classNode.name == 'Array') {
        switch (fieldName) {
          case 'length':
            return 'static_cast<int>($receiver->_storage.size())';
          case 'isEmpty':
            return '($receiver->_storage.empty())';
          case 'isNotEmpty':
            return '(!$receiver->_storage.empty())';
        }
      }

      // 特殊处理 Set 类型的属性 — 已由上方统一 ClassInfo 派发处理

      // 特殊处理 Promise/Future 类型的属性
      if (receiverType is InterfaceType && (receiverType.classNode.name == 'Promise' || receiverType.classNode.name == 'Future')) {
        return _emitCppPromiseGetter(receiver, fieldName);
      }

      // 特殊处理 StringBuffer 类型的属性
      if (receiverType is InterfaceType && (receiverType.classNode.name == 'StringBuffer' || receiverType.classNode.name == 'StringBuffer')) {
        if (emitC) {
          switch (fieldName) {
            case 'length': return '((int64_t)(($receiver)->length))';
            case 'isEmpty': return '((bool)(($receiver)->length == 0))';
            case 'isNotEmpty': return '((bool)(($receiver)->length != 0))';
          }
        }
        switch (fieldName) {
          case 'length': return 'static_cast<int64_t>($receiver->_buf.str().length())';
          case 'isEmpty': return '($receiver->_buf.str().empty())';
          case 'isNotEmpty': return '(!$receiver->_buf.str().empty())';
          default: return '$receiver->$fieldName';
        }
      }

      // 特殊处理 Duration/Duration 类型的属性（Duration* 指针语义）
      if (receiverType is InterfaceType &&
          (receiverType.classNode.name == 'Duration' || receiverType.classNode.name == 'Duration')) {
        // receiver 可能是 AnyGC*（来自 vptr 派发），需要向下转型
        String durReceiver = receiver;
        if (_isAnyPtrResult(receiver)) {
          durReceiver = 'static_cast<Duration*>($receiver)';
        }
        switch (fieldName) {
          case 'inMilliseconds': return '$durReceiver->inMilliseconds()';
          case 'inSeconds': return '$durReceiver->inSeconds()';
          case 'inMinutes': return '$durReceiver->inMinutes()';
          case 'inHours': return '$durReceiver->inHours()';
          case 'inDays': return '$durReceiver->inDays()';
          case 'inMicroseconds': return '$durReceiver->inMicroseconds';
        }
      }

      // 如果不是指针类型，使用 . 访问
      if (!cppType.endsWith('*')) {
        return '$receiver.$fieldName';
      }

      // 如果接收器类型是指向声明字段的类的指针，直接使用 -> 访问
      if (expr.interfaceTarget is Field && cppType.endsWith('*')) {
        final fieldTarget = expr.interfaceTarget as Field;
        final declaringClass = fieldTarget.enclosingClass;
        if (declaringClass != null) {
          final declaringClassName = _cleanName(declaringClass.name);
          final receiverClassName = receiverType is InterfaceType ? _cleanName(receiverType.classNode.name) : '';
          if (receiverClassName == declaringClassName) {
            // 接收器类型匹配字段声明类 → 直接 -> 访问
            return '$receiver->$fieldName';
          }
        }
      }
    }

    // 基于 C++ 表达式模式的 fallback：List/Map/Set → ClassInfo 派发
    {
      final result = _patternGetterFallback(receiver, fieldName);
      if (result.isNotEmpty) return result;
    }

    // Pattern-based fallback: methods that return collection types → ClassInfo dispatch via base fields
    if (receiver.contains('->keys()') || receiver.contains('->values()') ||
        receiver.contains('->entries()') || receiver.contains('->toList()')) {
      final vptrReceiver = 'static_cast<AnyGC*>($receiver)';
      switch (fieldName) {
        case 'length': return 'static_cast<int64_t>($vptrReceiver->_classInfo->get_length($vptrReceiver))';
        case 'isEmpty': return '$vptrReceiver->_classInfo->get_isEmpty($vptrReceiver)';
        case 'isNotEmpty': return '$vptrReceiver->_classInfo->get_isNotEmpty($vptrReceiver)';
        case 'iterator': return '$vptrReceiver->_classInfo->get_iterator($vptrReceiver)';
      }
    }

    // 后备：检查接收器是否返回 string（基于 C++ 表达式模式）
    if (_cppExprReturnsString(receiver)) {
      switch (fieldName) {
        case 'isEmpty': return '$receiver.empty()';
        case 'isNotEmpty': return '!$receiver.empty()';
        case 'length': return 'static_cast<int64_t>($receiver.length())';
        case 'hashCode': return 'static_cast<int64_t>(std::hash<string>{}($receiver))';
      }
    }

    // 检查是否是 getter（通过 interfaceTarget）
    final target = expr.interfaceTarget;
    if (target is Procedure && target.isGetter) {
      // 如果类有对应的 struct 字段，说明是字段的合成 getter，直接访问
      if (receiverType is InterfaceType &&
          _classHasStructField(receiverType.classNode.name, expr.name.text)) {
        return '$receiver->$fieldName';
      }
      // 通过 ClassInfo 访问 getter
      String vptrReceiver = receiver;
      if (_needsToVPtr(receiver, receiverType)) {
        vptrReceiver = _convertToVPtr(receiver, receiverType);
      }
      final ciField = 'get_$fieldName';
      final vptrCall = '${_classInfoAccess(vptrReceiver, receiverType, ciField)}($vptrReceiver)';
      if (_isRawReturnField(ciField, target is Procedure ? target : null)) return vptrCall;
      // 如果 getter 返回基本类型，需要从 AnyGC* 提取值
      final returnType = target.function.returnType;
      if (returnType is InterfaceType) {
        final returnTypeName = returnType.classNode.name;
        if (returnTypeName == 'double') return 'dynAs<double>($vptrCall)';
        if (returnTypeName == 'String') return 'dynAs<string>($vptrCall)';
        // int/bool now return raw from ClassInfo — no dynAs needed
        final cppRetType = _cppType(returnType);
        if (cppRetType == 'int64_t' || cppRetType == 'bool') return vptrCall;
        // 集合和用户类返回指针类型（排除不存在的 TypeValue）
        if (cppRetType.endsWith('*') && cppRetType != 'AnyGC*' && cppRetType != 'TypeValue*') return 'static_cast<$cppRetType>($vptrCall)';
        if (_isConcreteCppReturnType(cppRetType)) return 'dynAs<$cppRetType>($vptrCall)';
      }
      // 回退：从表达式静态类型推断
      final exprType = _getExpressionType(expr);
      if (exprType != null && exprType is InterfaceType) {
        final exprTypeName = exprType.classNode.name;
        if (exprTypeName == 'double') return 'dynAs<double>($vptrCall)';
        if (exprTypeName == 'String') return 'dynAs<string>($vptrCall)';
        final cppExprType = _cppType(exprType);
        if (cppExprType == 'int64_t' || cppExprType == 'bool') return vptrCall;
        if (cppExprType.endsWith('*') && cppExprType != 'AnyGC*' && cppExprType != 'TypeValue*') return 'static_cast<$cppExprType>($vptrCall)';
        if (_isConcreteCppReturnType(cppExprType)) return 'dynAs<$cppExprType>($vptrCall)';
      }
      // 已知字段名回退 — index still returns AnyGC* (boxed)
      if (fieldName == 'index') return 'dynAs<int64_t>($vptrCall)';
      return vptrCall;
    }

    // 当接收器是 AnyGC* 但访问的是具体类的字段时，需要向下转型
    if (target is Field) {
      final declaringClass = target.enclosingClass;
      if (declaringClass != null) {
        final declaringClassName = _cleanName(declaringClass.name);
        // 构建模板参数（如果声明类有类型参数）
        String castTypeName = '${declaringClassName}Value';
        if (declaringClass.typeParameters.isNotEmpty) {
          // 尝试从接收器类型获取类型参数
          if (receiverType is InterfaceType && receiverType.classNode == declaringClass && receiverType.typeArguments.isNotEmpty) {
            final typeArgs = receiverType.typeArguments.map(_cppType).join(', ');
            castTypeName = '${declaringClassName}Value<$typeArgs>';
          } else if (receiverType is InterfaceType && receiverType.typeArguments.isNotEmpty) {
            // 接收器是子类，使用子类的类型参数
            final typeArgs = receiverType.typeArguments.map(_cppType).join(', ');
            // 只有当类型参数数量匹配时才使用
            if (receiverType.typeArguments.length == declaringClass.typeParameters.length) {
              castTypeName = '${declaringClassName}Value<$typeArgs>';
            }
          } else {
            // 回退：使用变量类型中的模板参数
            final receiverVarType = _variableTypeMap[receiver];
            if (receiverVarType != null && receiverVarType.contains('<')) {
              final match = RegExp(r'<(.+)>').firstMatch(receiverVarType);
              if (match != null) {
                castTypeName = '${declaringClassName}Value<${match.group(1)}>';
              }
            }
          }
        }
        // 检查接收器是否是 AnyGC* 类型
        if (receiverType != null) {
          final receiverCppType = _cppType(receiverType);
          if (receiverCppType == 'AnyGC*') {
            // 向下转型到声明字段的类
            return '${_castPtrExpr(receiver, castTypeName, receiverCppType)}->$fieldName';
          }
          // 检查接收器类型和字段声明类型是否不同（子类字段访问）
          if (receiverCppType.endsWith('*') && receiverCppType != '$castTypeName*') {
            // 接收器是父类指针，但字段在子类中声明 → 需要 static_cast
            if (receiverCppType != '${declaringClassName}*') {
              return '${_castPtrExpr(receiver, castTypeName, receiverCppType)}->$fieldName';
            }
          }
        } else {
          // 类型未知 — 检查 C++ 表达式类型是否和字段声明类匹配
          final receiverVarType = _variableTypeMap[receiver];
          if (receiverVarType != null && receiverVarType.endsWith('*') &&
              receiverVarType != '$castTypeName*') {
            return '${_castPtrExpr(receiver, castTypeName, receiverVarType)}->$fieldName';
          }
        }
      }
    }

    // Duration 属性访问的特殊处理：AnyGC* 接收器（dynamic 类型）经 DurationClassInfo 派发
    if (_isAnyPtrResult(receiver)) {
      String? ciGetter;
      switch (fieldName) {
        case 'inMilliseconds': ciGetter = 'get_inMilliseconds'; break;
        case 'inSeconds': ciGetter = 'get_inSeconds'; break;
        case 'inMinutes': ciGetter = 'get_inMinutes'; break;
        case 'inHours': ciGetter = 'get_inHours'; break;
        case 'inDays': ciGetter = 'get_inDays'; break;
        case 'inMicroseconds': ciGetter = 'get_inMicroseconds'; break;
      }
      if (ciGetter != null) {
        return 'static_cast<const DurationClassInfo*>($receiver->_classInfo)->$ciGetter($receiver)';
      }
    }

    final receiverVarType = _variableTypeMap[receiver];
    if (receiverVarType != null && receiverVarType.endsWith('&')) {
      return '$receiver.$fieldName';
    }
    return '$receiver->$fieldName';
  }

  String _emitCppInstanceSet(InstanceSet expr) {
    final receiver = _emitCppExpr(expr.receiver);
    final rawFieldName = expr.name.text;
    final fieldName = _cleanName(rawFieldName);
    final value = _emitCppExpr(expr.value);

    // 查找字段类型以便进行类型转换
    String? fieldCppType;
    final target = expr.interfaceTarget;
    if (target is Field) {
      fieldCppType = _cppType(target.type);
    } else if (target is Procedure && target.isSetter && target.function.positionalParameters.isNotEmpty) {
      fieldCppType = _cppType(target.function.positionalParameters.first.type);
    }

    // 如果值是 AnyGC* 但字段是具体类型，需要解包
    String convertedValue = value;
    if (fieldCppType != null && fieldCppType != 'AnyGC*') {
      convertedValue = _unwrapFromAnyPtrIfNeeded(value, fieldCppType);
      // 对于模板类型参数字段（如 L, R），将 nullptr 转换为默认构造值
      convertedValue = _convertNullToType(convertedValue, fieldCppType);
    }

    // 私有字段直接字段赋值（不在 vtable 中）
    if (rawFieldName.startsWith('_')) {
      return '($receiver->$fieldName = $convertedValue)';
    }

    // 检查是否是 setter（通过 interfaceTarget）
    final receiverType = _getExpressionType(expr.receiver);
    if (target is Procedure && target.isSetter) {
      // 获取接收者的类名
      if (receiverType is InterfaceType) {
        final receiverClassName = receiverType.classNode.name;
        // 如果类有对应的 struct 字段，说明是字段的合成 setter，直接赋值
        if (_classHasStructField(receiverClassName, rawFieldName)) {
          return '($receiver->$fieldName = $convertedValue)';
        }
        // 用户自定义类或 mixin 的 setter 调用 → 通过 ClassInfo
        if (_userClasses.contains(receiverClassName) || _mixinNames.contains(receiverClassName)) {
          String vptrReceiver = receiver;
          if (_needsToVPtr(receiver, receiverType)) {
            vptrReceiver = _convertToVPtr(receiver, receiverType);
          }
          return '${_classInfoAccess(vptrReceiver, receiverType, 'set_$fieldName')}($vptrReceiver, _box($convertedValue))';
        }
      }
    }

    // 后备：如果接收器是 mixin 或用户类，且字段是公开的 setter（非普通字段），使用 vptr setter
    // 注意：普通字段（target is Field）应直接赋值，不走 vptr
    if (target is! Field) {
      String? receiverClassName;
      if (receiverType is InterfaceType) {
        receiverClassName = receiverType.classNode.name;
      } else if (receiver == 'this_' && _currentClassName.isNotEmpty) {
        // 如果接收器是 this_ 且当前在类/混上下文中，使用当前类名
        receiverClassName = _currentClassName;
      }
      if (receiverClassName != null &&
          (_userClasses.contains(receiverClassName) || _mixinNames.contains(receiverClassName)) &&
          !rawFieldName.startsWith('_')) {
        String vptrReceiver = receiver;
        if (_needsToVPtr(receiver, receiverType)) {
          vptrReceiver = _convertToVPtr(receiver, receiverType);
        }
        return '${_classInfoAccess(vptrReceiver, receiverType, 'set_$fieldName')}($vptrReceiver, _box($convertedValue))';
      }
    }

    // 检查接收器类型
    if (receiverType != null) {
      final cppType = _cppType(receiverType);
      // 如果不是指针类型，使用 . 访问
      if (!cppType.endsWith('*')) {
        return '($receiver.$fieldName = $convertedValue)';
      }
    }

    // 默认使用 -> 访问指针
    return '($receiver->$fieldName = $convertedValue)';
  }

  String _emitCppInstanceInvocation(InstanceInvocation expr) {
    final rawReceiver = _emitCppExpr(expr.receiver);
    final rawMethodName = expr.name.text;
    // 收集位置参数和命名参数（命名参数如 fold 的 onSuccess/onFailure 回调）
    final positionalArgs = expr.arguments.positional.map((e) => _emitCppExpr(e)).toList();
    final namedArgs = expr.arguments.named.map((e) => _emitCppExpr(e.value)).toList();
    final allArgExprs = [...positionalArgs, ...namedArgs];
    final args = allArgExprs.join(', ');

    // For catch block exception variables, use direct method calls (DartException does not use ClassInfo dispatch)
    if (_catchExceptionVars.contains(rawReceiver)) {
      final methodName = _cleanName(rawMethodName);
      if (methodName == 'toString') return '$rawReceiver.toString()';
      if (methodName == 'get_message' || methodName == 'message') return '$rawReceiver.message';
      return '$rawReceiver.$methodName($args)';
    }

    // 检查接收器类型
    final receiverType = _getExpressionType(expr.receiver);
    // 将 AnyGC* 接收器转换为真实类型（仿照 Dart 的 dynamic dispatch）
    final receiver = _castReceiverToType(rawReceiver, receiverType);

    // 推断接收器的有效类型名 — 检查 C++ 表达式的后缀模式
    String? inferredTypeName;
    if (receiver.startsWith('dynAs<string>')) inferredTypeName = 'String';
    else if (receiver.startsWith('dynAs<int64_t>')) inferredTypeName = 'int';
    else if (receiver.startsWith('dynAs<double>')) inferredTypeName = 'double';
    else if (receiver.startsWith('dynAs<bool>')) inferredTypeName = 'bool';

    // 如果类型信息表明是基本类型，使用它
    if (inferredTypeName == null && receiverType != null && _isPrimitiveType(receiverType)) {
      inferredTypeName = (receiverType as InterfaceType).classNode.name;
    }

    // 后备：如果 receiverType 未检测到但 C++ 表达式返回 string，推断为 String
    if (inferredTypeName == null && _cppExprReturnsString(receiver)) {
      inferredTypeName = 'String';
    }

    // 后备：如果接收器看起来像算术表达式（包含运算符），推断为 int/double
    if (inferredTypeName == null && _looksLikeArithmeticExpr(receiver)) {
      inferredTypeName = 'int';  // 默认推断为 int，clamp 等方法对 int/double 通用
    }

    // 检查是否是运算符调用（使用原始方法名）
    if (_isOperatorName(rawMethodName)) {
      return _emitCppOperatorCall(expr, rawReceiver, rawMethodName, args);
    }

    // 清理方法名用于非运算符调用
    final methodName = _cleanName(rawMethodName);

    // 如果接收器表达式是 string 类型，处理字符串方法
    if (_cppExprReturnsString(receiver) || receiver.startsWith('dynAs<string>')) {
      final strResult = _emitCppStringMethodCall(receiver, methodName, args);
      if (strResult != null) return strResult;
    }

    if (receiverType != null) {
      // 检查是否为基本类型（int, double, bool, string）
      if (_isPrimitiveType(receiverType)) {
        return _emitCppPrimitiveMethodCallByName(receiver, methodName, args, (receiverType as InterfaceType).classNode.name);
      }

      // 检查是否为集合类型（List, Set, Map, Iterable, List, Set, Map, Iterator, Array, Iterator）
      if (receiverType is InterfaceType) {
        final typeName = receiverType.classNode.name;
        if (typeName == 'List' || typeName == 'Set' || typeName == 'Map' || typeName == 'Iterable' ||
            typeName == 'List' || typeName == 'Set' || typeName == 'Map' ||
            typeName == 'Iterator' || typeName == 'Array' || typeName == 'Iterator' ||
            typeName == '_List' || typeName == '_GrowableList' || typeName == '_Iterable' ||
            typeName == '_Set' || typeName == '_Map' ||
            typeName.contains('Iterator')) {
          return _emitCppCollectionMethodCall(receiver, methodName, expr.arguments, receiverType, expr.arguments.types);
        }

        // 检查是否为 Promise/Future 类型
        if (typeName == 'Promise' || typeName == 'Future') {
          return _emitCppPromiseMethodCall(receiver, methodName, args, receiverType, expr.arguments.types);
        }

        // 检查是否为 Stream 类型
        if (typeName == 'Stream' || typeName == 'StreamValue') {
          return _emitCppStreamMethodCall(receiver, methodName, args, receiverType);
        }

        // 检查是否为 StringBuffer 类型
        if (typeName == 'StringBuffer' || typeName == 'StringBuffer') {
          return _emitCppStringBufferMethodCall(receiver, methodName, args);
        }

        // 检查是否为 GlobalScheduler 类型
        if (typeName == 'GlobalScheduler') {
          return _emitCppGlobalSchedulerMethodCall(receiver, methodName, args);
        }
      }
    }

    // 如果类型未知但方法是集合方法
    final _isCollectionMethod = _collectionMethods.values.any((s) => s.contains(methodName));
    if (_isCollectionMethod &&
        (receiverType == null || _classInfoTypeName(receiverType) == 'ClassInfo')) {
      final collTypeName = _detectCollTypeFromPattern(receiver);
      if (collTypeName != null && _collectionMethods[collTypeName]!.contains(methodName)) {
        final ciField = _collectionMethodToCiField[methodName] ?? methodName;
        final argList = args.isEmpty ? <String>[] : _splitTopLevel(args);
        final boxedArgs = argList.map((a) => _boxCollectionArg(a, null)).toList();
        final maxArgs = _collectionMethodMaxArgs[methodName];
        if (maxArgs != null) {
          while (boxedArgs.length < maxArgs) {
            boxedArgs.add('nullptr');
          }
        }
        final ciCall = _patternClassInfoDispatch(receiver, collTypeName, ciField, boxedArgs);
        if (ciCall.isNotEmpty) {
          if (methodName == 'map' || methodName == 'expand' || methodName == 'cast' ||
              methodName == 'fold' || methodName == 'whereType') {
            return _castTemplateMethodResult(ciCall, methodName, collTypeName, expr.arguments.types);
          }
          return _unboxPatternMethodResult(ciCall, methodName, collTypeName);
        }
      }
      if (args.isEmpty) return '$receiver->$methodName()';
      return '$receiver->$methodName($args)';
    }

    // 仅在接收器本身是基本类型（或类型未知）时走基本类型方法。
    // 已知的类接收器必须继续走后面的 ClassInfo 派发，不能被表达式里的
    // `*`（指针）误判成 int。
    if (inferredTypeName != null &&
        (receiverType == null || _isPrimitiveType(receiverType))) {
      return _emitCppPrimitiveMethodCallByName(receiver, methodName, args, inferredTypeName);
    }

    // 模板类型参数上的方法调用：使用 if constexpr 兼容指针和值类型
    if (receiverType is TypeParameterType) {
      return _emitCppTemplateParamMethodCall(receiver, methodName, args, expr);
    }

    // TypeFunction.call() → cast to typed TypeFunctionN<AnyGC*, ...> and call fnPtr()
    if (methodName == 'call' && (receiverType == null || _isDynamicOrAnyGC(receiverType))) {
      final argList = args.isEmpty ? <String>[] : _splitTopLevel(args);
      final anyArgs = List.filled(argList.length, 'AnyGC*').join(', ');
      final typeArgs = anyArgs.isEmpty ? 'AnyGC*' : 'AnyGC*, $anyArgs';
      final castReceiver = 'static_cast<TypeFunctionN<$typeArgs>*>($receiver)';
      if (args.isEmpty) return '$castReceiver->fnPtr($castReceiver)';
      return '$castReceiver->fnPtr($castReceiver, ${_wrapVptrArgs(args)})';
    }

    // 私有方法调用 — 不在 ClassInfo dispatch 中，直接调用静态函数
    if (rawMethodName.startsWith('_') && receiver == 'this_' && _currentClassName.isNotEmpty) {
      final cls = _classNodes[_currentClassName];
      if (cls != null && _userClasses.contains(_currentClassName) && cls.typeParameters.isEmpty) {
        final className = _cleanName(_currentClassName);
        final funcName = '${className}_${_cleanName(rawMethodName)}';
        final callArgs = allArgExprs.isNotEmpty ? '$receiver, $args' : receiver;
        return '$funcName($callArgs)';
      }
    }

    // 虚方法调用 - 通过 ClassInfo 派发
    // 填充可选参数的默认值（vptr wrapper 需要全部参数）
    final vptrPositionalArgs = [...positionalArgs];
    vptrPositionalArgs.addAll(
        _collectDefaultPositionalArgs(expr.interfaceTarget, expr.arguments.positional.length));
    final vptrAllArgs = [...vptrPositionalArgs, ...namedArgs];
    final vptrArgsStr = vptrAllArgs.join(', ');
    final argCount = vptrAllArgs.length;
    String vptrReceiver = receiver;

    if (_needsToVPtr(receiver, receiverType)) {
      vptrReceiver = _convertToVPtr(receiver, receiverType);
    }
    final wrappedArgs = _wrapVptrArgs(vptrArgsStr);
    final selfArg = emitC ? '((AnyGC*)($receiver))' : receiver;
    final allArgs = wrappedArgs.isNotEmpty ? '$selfArg, $wrappedArgs' : selfArg;
    var retSuffix = _vptrReturnSuffix(expr.interfaceTarget);
    final ciField = _cleanMethodName(methodName);
    final _call = '${_classInfoAccess(vptrReceiver, receiverType, ciField)}($allArgs)';
    if (_isRawReturnField(ciField, expr.interfaceTarget is Procedure ? expr.interfaceTarget : null)) return _call;
    // 泛型方法：retSuffix 为空时，从函数签名的返回类型推断返回值转换
    if (retSuffix.isEmpty) {
      // 优先使用 functionType.returnType（含已解析的类型参数）
      DartType? exprType = expr.functionType.returnType is! VoidType ? expr.functionType.returnType : null;
      // 回退到表达式静态类型
      if (exprType == null || _cppType(exprType) == 'AnyGC*') {
        exprType = _getExpressionType(expr);
      }
      if (exprType != null) {
        final cppRetType = _cppType(exprType);
        if (cppRetType == 'double') {
          retSuffix = emitC ? 'd2c_unbox_f64' : 'dynAs<double>';
        } else if (cppRetType == 'string') {
          retSuffix = emitC ? 'dstr_unbox' : 'dynAs<string>';
        }
        else if (cppRetType == 'int64_t') retSuffix = 'dynAs<int64_t>';
        else if (cppRetType == 'bool') retSuffix = 'dynAs<bool>';
        else if (cppRetType.endsWith('*') && cppRetType != 'AnyGC*') {
          // Collection template methods return type-erased AnyGC* — skip cast
          if (methodName == 'map' || methodName == 'expand' || methodName == 'cast' || methodName == 'whereType') return _call;
          return 'static_cast<$cppRetType>($_call)';
        }
        else if (exprType is TypeParameterType) {
          // ClassInfo 字段对泛型方法已是 T(*)(...); slots 擦除为 AnyGC* 才需要 dynAs
          if (_usesSelectorTable(ciField)) {
            retSuffix = 'dynAs<$cppRetType>';
          } else {
            return _call;
          }
        }
      }
    }
    return retSuffix.isNotEmpty ? '$retSuffix($_call)' : _call;
  }

  /// 收集方法签名中未提供的可选位置参数的默认值。
  /// vptr wrapper 的签名是固定的 (AnyGC*, AnyGC*, ...)，
  /// 调用时必须提供全部参数，否则会因参数不足而崩溃。
  List<String> _collectDefaultPositionalArgs(Member? target, int providedArgCount) {
    if (target is! Procedure) return [];
    final params = target.function.positionalParameters;
    final defaults = <String>[];
    for (var i = providedArgCount; i < params.length; i++) {
      final param = params[i];
      if (param.initializer != null) {
        defaults.add(_emitCppExpr(param.initializer!));
      } else {
        break;
      }
    }
    return defaults;
  }

  /// 生成模板类型参数上的方法调用
  /// 使用 if constexpr 兼容指针类型（ClassInfo 派发）和值类型（直接操作）
  String _emitCppTemplateParamMethodCall(String receiver, String methodName, String args, InstanceInvocation expr) {
    final argCount = expr.arguments.positional.length;

    // compareTo: 指针类型用 ClassInfo 派发，值类型用 > 运算符
    if (methodName == 'compareTo' && argCount == 1) {
      final arg = args;
      final vptrCall = 'static_cast<AnyGC*>($receiver)->_classInfo->compareTo(static_cast<AnyGC*>($receiver), _box($arg))';
      final valueCall = '(($receiver) > ($arg) ? 1LL : (($receiver) < ($arg) ? -1LL : 0LL))';
      return 'dart_compareTo($receiver, $arg)';
    }

    // toString: 指针类型用 ClassInfo 派发，值类型用 dart_str
    if (methodName == 'toString' && argCount == 0) {
      final vptrCall = 'static_cast<AnyGC*>($receiver)->_classInfo->toString(static_cast<AnyGC*>($receiver))';
      final valueCall = 'dart_str($receiver)';
      return 'to_string_boxed($receiver)';
    }

    // 默认：通过 ClassInfo 派发（13 个常用方法在基类 ClassInfo 中）
    final wrappedArgs = _wrapVptrArgs(args);
    final allArgs = wrappedArgs.isNotEmpty ? 'static_cast<AnyGC*>($receiver), $wrappedArgs' : 'static_cast<AnyGC*>($receiver)';
    final vptrCall = '(static_cast<const ClassInfo*>(static_cast<AnyGC*>($receiver)->_classInfo)->$methodName)($allArgs)';
    return '([&]() { if constexpr (std::is_pointer_v<decltype($receiver)>) { return $vptrCall; } else { return _box($receiver); } })()';
  }

  /// 生成集合类型的方法调用
  /// 集合类型方法名 → 无参数方法集合
  static const _noArgMethods = <String>{
    'clear', 'isEmpty', 'isNotEmpty', 'length', 'toList', 'toSet',
    'reversed', 'first', 'last', 'single', 'removeLast',
    'keys', 'values', 'entries', 'moveNext', 'current', 'reset', 'iterator',
  };

  /// 集合类型 → 支持的方法名集合
  static final _collectionMethods = <String, Set<String>>{
    'List': {
      'add', 'addAll', 'clear', 'contains', 'isEmpty', 'isNotEmpty', 'length',
      'map', 'expand', 'where', 'forEach', 'join', 'toList', 'toSet', 'sort', 'sublist',
      'first', 'last', 'single', 'any', 'every', 'fold', 'reduce', 'reversed',
      'indexOf', 'insert', 'insertAll', 'remove', 'removeAt', 'removeLast', 'removeWhere',
      'retainWhere', 'removeRange', 'fillRange', 'iterator', 'take', 'skip', 'takeWhile', 'skipWhile',
      'firstWhere', 'lastWhere', 'singleWhere', 'indexWhere', 'lastIndexWhere', 'lastIndexOf',
      'getRange', 'cast', 'whereType', 'toString', 'asMap', 'followedBy', 'elementAt',
    },
    'Iterable': {
      'contains', 'isEmpty', 'isNotEmpty', 'length', 'map', 'expand', 'where', 'forEach',
      'join', 'toList', 'toSet', 'first', 'last', 'single', 'any', 'every',
      'fold', 'reduce', 'reversed', 'iterator', 'take', 'skip', 'takeWhile',
      'skipWhile', 'firstWhere', 'lastWhere', 'singleWhere', 'indexWhere',
      'cast', 'whereType', 'toString', 'followedBy', 'elementAt',
    },
    'Set': {
      'add', 'addAll', 'clear', 'contains', 'isEmpty', 'isNotEmpty', 'length',
      'map', 'expand', 'where', 'forEach', 'join', 'toList', 'toSet', 'first', 'last',
      'single', 'any', 'every', 'iterator', 'take', 'skip', 'takeWhile',
      'skipWhile', 'firstWhere', 'lastWhere', 'singleWhere',
      'remove', 'containsAll', 'removeWhere', 'retainWhere', 'lookup',
      'union', 'unionSet', 'union_', 'intersection', 'difference',
      'reduce', 'cast', 'whereType', 'toString', 'fold', 'elementAt',
    },
    'Map': {
      'clear', 'containsKey', 'containsValue', 'isEmpty', 'isNotEmpty', 'length',
      'map', 'forEach', 'keys', 'values', 'entries', 'remove', 'putIfAbsent',
      'update', 'updateAll', 'addAll', 'addEntries', 'removeWhere',
      'set', 'cast', 'toString',
    },
    'Array': {
      'add', 'clear', 'contains', 'indexOf', 'insert', 'length',
      'removeAt', 'isEmpty', 'isNotEmpty',
    },
    'Iterator': {'moveNext', 'current', 'reset'},
  };

  /// Promise/Future 类型方法调用 — 直接调用而非 vptr 派发
  String _emitCppPromiseMethodCall(String receiver, String methodName, String args, InterfaceType type, [List<DartType>? methodTypeArgs]) {
    switch (methodName) {
      case 'then':
        String R = 'AnyGC*';
        if (methodTypeArgs != null && methodTypeArgs.isNotEmpty) {
          final resolved = _cppType(methodTypeArgs.first);
          if (!_isCppTypeParameter(resolved)) R = resolved;
        }
        // void → int: Promise<void> 已移除
        if (R == 'void') R = 'int';
        if (args.contains('[') && args.contains('](') && !args.contains('TypeFunction')) {
          return 'promise_then<$R>($receiver, $args)';
        }
        return '_PromiseThen<$R>::call($receiver, $args)';
      case 'catchError':
        if (emitC) {
          return '({ Promise* _source = $receiver; D2C_PIN(_source); '
              'void* _callback = (void*)($args); D2C_PIN(_callback); '
              'Promise* _next = promise_catchError(_source, _callback); '
              'promise_addKeepAlive(_next, (AnyGC*)_callback); _next; })';
        }
        final inner = _extractPromiseInnerType(type);
        // Dart closures use fnPtr; the runtime accepts std::function. Keep the
        // closure alive both while handling an immediate error and when pending.
        final call = '_handler->fnPtr(_handler, _error)';
        return '([&]() { '
            'auto* _source = $receiver; GC::RootPin _source_pin(_source); '
            'auto* _callback = $args; GC::RootPin _callback_pin(_callback); '
            'auto* _next = promise_catchError<$inner>(_source, '
            'std::function<$inner(AnyGC*)>([_callback](AnyGC* _error) -> $inner { '
            'auto* _handler = _callback; GC::RootPin _handler_pin(_handler); '
            'GC::RootPin _error_pin(_error); '
            'return dynAs<$inner>($call); })); '
            '_next->addKeepAlive(_callback); return _next; })()';
      case 'whenComplete': return 'promise_whenComplete($receiver, $args)';
      case 'complete': return 'promise_complete($receiver, $args)';
      case 'completeError': return 'promise_completeError($receiver, $args)';
      case 'completeWith': return 'promise_complete($receiver, $args)';
      case 'completeWithError': return 'promise_completeError($receiver, $args)';
      case 'toList': return '$receiver->toList()';
      case 'toString': return '_anyToString($receiver)';
      // Promise getters
      case 'get_result': return 'promise_typedResult($receiver)';
      case 'get_isPending': return 'promise_isPending($receiver)';
      case 'get_isCompleted': return 'promise_isCompleted($receiver)';
      case 'get_isError': return 'promise_isError($receiver)';
      case 'get_error': return '$receiver->error';
      case 'get_isReady': return 'promise_isReady($receiver)';
      default:
        // 对于未知方法，尝试直接调用
        if (args.isNotEmpty) {
          return '$receiver->$methodName($args)';
        }
        return '$receiver->$methodName()';
    }
  }

  /// Stream 类型方法调用
  String _emitCppStreamMethodCall(String receiver, String methodName, String args, InterfaceType type) {
    switch (methodName) {
      case 'toList':
        // Stream.toList() returns Future<List<T>>, which is Promise<List<T>*>*
        // Create a resolved promise with the list
        final typeArg = type.typeArguments.isNotEmpty ? _cppType(type.typeArguments.first) : 'AnyGC*';
        return 'stream_to_list_promise<$typeArg>(static_cast<AnyGC*>($receiver))';
      case 'map':
        return 'stream_map(static_cast<AnyGC*>($receiver), $args)';
      case 'where':
        return 'stream_where(static_cast<AnyGC*>($receiver), $args)';
      case 'fold':
        return 'stream_fold(static_cast<AnyGC*>($receiver), $args)';
      default:
        if (args.isNotEmpty) {
          return '$receiver->$methodName($args)';
        }
        return '$receiver->$methodName()';
    }
  }

  /// Promise getter 访问
  String _emitCppPromiseGetter(String receiver, String fieldName) {
    switch (fieldName) {
      case 'result': return 'promise_typedResult($receiver)';
      case 'isPending': return 'promise_isPending($receiver)';
      case 'isCompleted': return 'promise_isCompleted($receiver)';
      case 'isError': return 'promise_isError($receiver)';
      case 'error': return '$receiver->error';
      case 'isReady': return 'promise_isReady($receiver)';
      default: return '$receiver->$fieldName';
    }
  }

  /// StringBuffer 类型方法调用
  String _emitCppStringBufferMethodCall(String receiver, String methodName, String args) {
    switch (methodName) {
      case 'write': return 'string_buffer_write($receiver, $args)';
      case 'writeln': return 'string_buffer_writeln($receiver, $args)';
      case 'clear': return 'string_buffer_clear($receiver)';
      case 'toString': return '_anyToString($receiver)';
      default:
        if (args.isNotEmpty) {
          return '$receiver->$methodName($args)';
        }
        return '$receiver->$methodName()';
    }
  }

  /// GlobalScheduler 方法调用
  String _emitCppGlobalSchedulerMethodCall(String receiver, String methodName, String args) {
    // 无论 receiver 是什么形式（instance、GlobalScheduler::instance() 等），
    // 都直接使用 GlobalScheduler::instance() 调用
    switch (methodName) {
      case 'reset': return 'GlobalScheduler::instance().reset()';
      case 'tick': return 'GlobalScheduler::instance().tick()';
      case 'registerActivePromise': return 'GlobalScheduler::instance().registerActivePromise($args)';
      case 'registerDelayedTask': return 'GlobalScheduler::instance().registerDelayedTask($args)';
      case 'registerReadyPromise': return 'GlobalScheduler::instance().registerReadyPromise($args)';
      case 'hasActiveWork': return 'GlobalScheduler::instance().hasActiveWork()';
      case 'get_currentTick': return 'GlobalScheduler::instance().tickCount()';
      default:
        if (args.isNotEmpty) {
          return 'GlobalScheduler::instance().$methodName($args)';
        }
        return 'GlobalScheduler::instance().$methodName()';
    }
  }

  /// 集合方法的可选参数最大数量（不含 self）
  static const _collectionMethodMaxArgs = <String, int>{
    'firstWhere': 2, 'lastWhere': 2, 'singleWhere': 2,
    'indexOf': 2, 'lastIndexOf': 2, 'indexWhere': 2, 'lastIndexWhere': 2,
    'sublist': 2, 'getRange': 2, 'join': 1, 'sort': 1, 'update': 3,
    'fillRange': 3, 'setRange': 4,
    'map': 1, 'expand': 1, 'fold': 2,
  };

  /// Dart method名 → ClassInfo field名映射
  static const _collectionMethodToCiField = <String, String>{
    'isEmpty': 'get_isEmpty',
    'isNotEmpty': 'get_isNotEmpty',
    'first': 'get_first',
    'last': 'get_last',
    'single': 'get_single',
    'reversed': 'get_reversed',
    'iterator': 'get_iterator',
    'keys': 'get_keys',
    'values': 'get_values',
    'entries': 'get_entries',
    'length': 'get_length',
    'any': 'any_',
    'every': 'every_',
    'union': 'unionSet',
    'union_': 'unionSet',
    'cast': 'cast_',
  };

  /// 规范化集合类型名：将所有 Dart 集合类型别名映射到 C++ ClassInfo 对应的规范名
  static String _normalizeCollTypeName(String typeName) {
    if (['List', '_List', '_GrowableList', 'Iterable', '_Iterable'].contains(typeName)) return 'List';
    if (['Set', '_Set'].contains(typeName)) return 'Set';
    if (['Map', '_Map'].contains(typeName)) return 'Map';
    return typeName;
  }

  /// Pattern-based ClassInfo dispatch: when Dart type info is lost but the collection
  /// type can be inferred from the C++ expression pattern, generate ClassInfo dispatch.
  /// Base ClassInfo fields use static_cast<const ClassInfo*>, collection-specific fields
  /// use static_cast<const StaticXxxClassInfo<AnyGC*>*> (safe because all specializations
  /// have identical struct layouts — function pointers only use AnyGC* signatures).
  String _patternClassInfoDispatch(String receiver, String collTypeName, String ciField, [List<String> boxedArgs = const []]) {
    final vptrReceiver = 'static_cast<AnyGC*>($receiver)';
    String ciType;
    // Prefer the collection-specific ClassInfo subclass so that shadowed fields
    // (e.g. List's lastIndexOf) resolve to the correct implementation.
    // Base fields are inherited, so accessing them through the derived cast is safe.
    if (collTypeName == 'List') {
      ciType = 'ListClassInfo<AnyGC*>';
    } else if (collTypeName == 'Set') {
      ciType = 'SetClassInfo<AnyGC*>';
    } else if (collTypeName == 'Map') {
      ciType = 'MapClassInfo<AnyGC*, AnyGC*>';
    } else if (_onBaseClassInfo(ciField)) {
      ciType = 'ClassInfo';
    } else {
      return '';
    }
    final allArgs = boxedArgs.isNotEmpty ? '$vptrReceiver, ${boxedArgs.join(', ')}' : vptrReceiver;
    return 'static_cast<const $ciType*>(${vptrReceiver}->AnyGC::_classInfo)->$ciField($allArgs)';
  }

  /// Unbox collection method result for pattern-based dispatch (element type unknown).
  String _unboxPatternMethodResult(String ciCall, String methodName, String collTypeName) {
    final ciField = _collectionMethodToCiField[methodName] ?? methodName;
    if (_voidCollectionMethods.contains(methodName)) return ciCall;
    if (_stringCollectionMethods.contains(ciField)) return 'dynAs<string>($ciCall)';
    return ciCall;
  }

  /// Detect collection type name from C++ expression pattern
  String? _detectCollTypeFromPattern(String expr) {
    if (expr.contains('List<')) return 'List';
    if (expr.contains('Set<')) return 'Set';
    if (expr.contains('Map<')) return 'Map';
    return null;
  }

  /// Pattern-based getter fallback: ClassInfo dispatch for primitive-return getters,
  /// direct call for typed-return getters (element type can't be determined from pattern).
  /// [collTypeName] overrides pattern detection when the collection type is known from Dart type info.
  String _patternGetterFallback(String receiver, String fieldName, [String? collTypeName]) {
    collTypeName ??= _detectCollTypeFromPattern(receiver);
    if (collTypeName == null) return '';

    final primitiveGetters = {'length', 'isEmpty', 'isNotEmpty'};
    if (primitiveGetters.contains(fieldName)) {
      final ciField = _collectionMethodToCiField[fieldName] ?? 'get_$fieldName';
      final ciCall = _patternClassInfoDispatch(receiver, collTypeName, ciField);
      if (ciCall.isNotEmpty) return ciCall;
    }

    final typedGetters = {'first', 'last', 'single', 'reversed', 'iterator', 'keys', 'values', 'entries'};
    if (typedGetters.contains(fieldName)) {
      final ciField = 'get_$fieldName';
      final ciCall = _patternClassInfoDispatch(receiver, collTypeName, ciField);
      if (ciCall.isNotEmpty) return ciCall;
    }

    return '';
  }

  /// 将 C++ 参数表达式 boxing 为 AnyGC*
  String _boxCollectionArg(String argExpr, DartType? argType) {
    if (argType == null) {
      // 无类型信息：经运行时辅助函数 _boxElem（编译期区分指针/值类型）
      return '_boxElem($argExpr)';
    }
    final cppType = _cppType(argType);
    if (cppType == 'int64_t' || cppType == 'int') {
      return '_box(static_cast<int64_t>($argExpr))';
    }
    if (cppType == 'double') {
      return '_box($argExpr)';
    }
    if (cppType == 'bool') {
      return '_box($argExpr)';
    }
    if (cppType == 'string') {
      return '_box($argExpr)';
    }
    if (cppType == 'AnyGC*') {
      return argExpr;
    }
    if (cppType.endsWith('*')) {
      return 'static_cast<AnyGC*>($argExpr)';
    }
    // 兜底：理论不可达（具体类型均为基础值类型或 AnyGC 指针）；
    // 若命中说明有新的值类型未指针化，通用 _box 已删除，会在编译期暴露
    return '_box($argExpr)';
  }

  /// 集合方法的 void 返回（返回 nullptr，结果不使用）
  static const _voidCollectionMethods = <String>{
    'add', 'addAll', 'clear', 'forEach', 'insert', 'insertAll',
    'removeWhere', 'retainWhere', 'removeRange', 'fillRange', 'sort', 'updateAll', 'addEntries',
    'put',
  };

  /// 集合方法的 bool 返回
  static const _boolCollectionMethods = <String>{
    'get_isEmpty', 'get_isNotEmpty', 'contains', 'containsKey', 'containsValue',
    'any_', 'every_',
  };

  /// 集合方法的 int 返回
  static const _intCollectionMethods = <String>{
    'get_length', 'indexOf', 'lastIndexOf', 'indexWhere', 'lastIndexWhere',
  };

  /// 集合方法的 String 返回
  static const _stringCollectionMethods = <String>{
    'join',
  };

  /// 元素返回方法（返回 T）：first, last, single, firstWhere, lastWhere, singleWhere,
  /// reduce, removeAt, removeLast, lookup, remove(Map→V)
  static const _elementReturnMethods = <String>{
    'get_first', 'get_last', 'get_single',
    'firstWhere', 'lastWhere', 'singleWhere',
    'reduce', 'removeAt', 'removeLast', 'lookup',
    'remove',  // Map.remove returns V
    'elementAt',  // List.elementAt and Set.elementAt return T
  };

  /// 将 ClassInfo dispatch 调用结果 unboxing 为正确的 C++ 类型
  String _unboxCollectionResult(String ciCall, InterfaceType type, String methodName) {
    final ciField = _collectionMethodToCiField[methodName] ?? methodName;
    final typeName = type.classNode.name;
    final isSetType = typeName == 'Set' || typeName == '_Set';
    final isMapType = typeName == 'Map' || typeName == '_Map';
    final isListType = typeName == 'List' ||
        typeName == '_List' || typeName == '_GrowableList' ||
        typeName == 'Iterable' || typeName == '_Iterable';

    // Set.add 返回 bool（List.add 返回 void）— now returns bool directly
    if (methodName == 'add' && isSetType) {
      return ciCall;
    }
    // List.remove / Set.remove 返回 bool（Map.remove 返回 V）— now returns bool directly
    if (methodName == 'remove' && (isListType || isSetType)) {
      return ciCall;
    }

    // void 方法 — 返回 nullptr，结果不使用
    if (_voidCollectionMethods.contains(methodName)) {
      return ciCall;
    }
    // bool 返回 — now returns bool directly
    if (_boolCollectionMethods.contains(ciField)) {
      return ciCall;
    }
    // int 返回 — now returns int64_t directly
    if (_intCollectionMethods.contains(ciField)) {
      return ciCall;
    }
    // String 返回
    if (_stringCollectionMethods.contains(ciField)) {
      return 'dynAs<string>($ciCall)';
    }
    // 元素返回 — 需要 _unboxElem<T>
    if (_elementReturnMethods.contains(ciField)) {
      String elemCppType;
      if (isMapType) {
        // Map.remove returns V
        final typeArgs = type.typeArguments;
        if (typeArgs.length >= 2) {
          if (_dartTypeHasUnresolvedTypeParam(typeArgs[1])) return ciCall;
          elemCppType = _cppType(typeArgs[1]);
        } else {
          return ciCall;
        }
      } else {
        final typeArgs = type.typeArguments;
        if (typeArgs.isNotEmpty) {
          if (_dartTypeHasUnresolvedTypeParam(typeArgs[0])) return ciCall;
          elemCppType = _cppType(typeArgs[0]);
        } else {
          return ciCall;
        }
      }
      return '_unboxElem<$elemCppType>($ciCall)';
    }
    // 集合返回 — static_cast 到期望的 C++ 类型
    final returnType = _collectionMethodReturnType(ciField, type);
    if (returnType != null && returnType != 'AnyGC*') {
      return 'static_cast<$returnType>($ciCall)';
    }
    // 默认：返回 AnyGC* 不转换
    return ciCall;
  }

  /// 获取集合方法的返回 C++ 类型
  String? _collectionMethodReturnType(String methodName, InterfaceType type) {
    // Strip get_ prefix — getter ciField names (get_iterator, get_keys, etc.)
    // need to match switch cases that use bare method names (iterator, keys, etc.)
    if (methodName.startsWith('get_')) {
      methodName = methodName.substring(4);
    }
    final typeName = type.classNode.name;
    final typeArgs = type.typeArguments;
    final isList = typeName == 'List' ||
        typeName == '_List' || typeName == '_GrowableList' ||
        typeName == 'Iterable' || typeName == '_Iterable';
    final isSet = typeName == 'Set' || typeName == '_Set';
    final isMap = typeName == 'Map' || typeName == '_Map';

    String? elemType;
    if (typeArgs.isNotEmpty) {
      if (_dartTypeHasUnresolvedTypeParam(typeArgs[0])) {
        return null;
      }
      elemType = _cppType(typeArgs[0]);
    }

    switch (methodName) {
      case 'where':
      case 'take':
      case 'skip':
      case 'takeWhile':
      case 'skipWhile':
        if (isList) return 'List<$elemType>*';
        if (isSet) return 'Set<$elemType>*';
        return null;
      case 'sublist':
      case 'reversed':
      case 'followedBy':
      case 'plus':
        if (isList) return 'List<$elemType>*';
        return null;
      case 'toList':
        if (isList) return 'List<$elemType>*';
        if (isSet) return 'List<$elemType>*';
        return null;
      case 'toSet':
        if (isSet) return 'Set<$elemType>*';
        if (isList) return 'Set<$elemType>*';
        return null;
      case 'iterator':
        if (isList || isSet) return 'Iterator<$elemType>*';
        return null;
      case 'asMap':
        if (isList) return 'Map<int, $elemType>*';
        return null;
      case 'keys':
        if (isMap && typeArgs.isNotEmpty) return 'List<${_cppType(typeArgs[0])}>*';
        return null;
      case 'values':
        if (isMap && typeArgs.length >= 2) return 'List<${_cppType(typeArgs[1])}>*';
        return null;
      case 'entries':
        if (isMap && typeArgs.length >= 2) {
          return 'List<MapEntry<${_cppType(typeArgs[0])}, ${_cppType(typeArgs[1])}>*>*';
        }
        return null;
      case 'unionSet':
      case 'intersection':
      case 'difference':
        if (isSet) return 'Set<$elemType>*';
        return null;
      case 'lookup':
        if (isSet) return '$elemType*';
        return null;
      default:
        return null;
    }
  }

  /// 具体 List/Set/Map 的增删查直接调运行库，参数保持原类型，不装箱、不走虚表。
  /// Iterable 不在这里：静态类型不保证对象是 DList。
  String? _cDirectCollMethod(
      String receiver, String rawTypeName, String methodName, List<String> args) {
    final list = rawTypeName == 'List' || rawTypeName == '_List' || rawTypeName == '_GrowableList';
    final set = rawTypeName == 'Set' || rawTypeName == '_Set';
    final map = rawTypeName == 'Map' || rawTypeName == '_Map';
    String one() => args.length == 1 ? 'd2c_as_dval(${args.first})' : '';
    if (list) {
      final xs = '((DList*)($receiver))';
      switch (methodName) {
        case 'add':
          if (args.length != 1) return null;
          return 'dlist_push_box($xs, ${args.first})';
        case 'clear':
          return 'dlist_clear($xs)';
        case 'contains':
          if (args.length != 1) return null;
          return 'dlist_contains_val($xs, ${one()})';
        case 'remove':
          if (args.length != 1) return null;
          return 'dlist_remove_val($xs, ${one()})';
        case 'isEmpty':
          return '(dlist_length($xs) == 0)';
        case 'isNotEmpty':
          return '(dlist_length($xs) != 0)';
        case 'length':
          return '((int64_t)dlist_length($xs))';
      }
    }
    if (set) {
      final xs = '((DSet*)($receiver))';
      switch (methodName) {
        case 'add':
          if (args.length != 1) return null;
          return 'dset_add_val($xs, ${one()})';
        case 'contains':
          if (args.length != 1) return null;
          return 'dset_contains_val($xs, ${one()})';
        case 'remove':
          if (args.length != 1) return null;
          return 'dset_remove_val($xs, ${one()})';
        case 'clear':
          return 'dset_clear($xs)';
        case 'isEmpty':
          return '(dset_length($xs) == 0)';
        case 'isNotEmpty':
          return '(dset_length($xs) != 0)';
        case 'length':
          return '((int64_t)dset_length($xs))';
      }
    }
    if (map) {
      final xs = '((DMap*)($receiver))';
      switch (methodName) {
        case 'containsKey':
          if (args.length != 1) return null;
          return '(!dmap_missing_v($xs, ${one()}))';
        case 'clear':
          return 'dmap_clear($xs)';
        case 'isEmpty':
          return '(dmap_length($xs) == 0)';
        case 'isNotEmpty':
          return '(dmap_length($xs) != 0)';
        case 'length':
          return '((int64_t)dmap_length($xs))';
      }
    }
    return null;
  }

  String _emitCppCollectionMethodCall(String receiver, String methodName, Arguments arguments, InterfaceType type, [List<DartType>? methodTypeArgs]) {
    // Normalize type name to canonical collection type
    final rawTypeName = type.classNode.name;
    final typeName = _normalizeCollTypeName(rawTypeName);
    final methods = _collectionMethods[typeName];
    // Build args string from arguments (for template methods and fallback)
    final positionalArgs = arguments.positional.map((e) => _emitCppExpr(e)).toList();
    final namedArgs = arguments.named.map((e) => _emitCppExpr(e.value)).toList();
    final allArgExprs = [...positionalArgs, ...namedArgs];
    final args = allArgExprs.join(', ');
    
    if (methods == null || !methods.contains(methodName)) {
      return '(throw DartUnsupportedError("unsupported collection method: $methodName on $typeName"), $receiver)';
    }

    // toList on List/Iterable returns self; toSet on Set returns self
    if (methodName == 'toList' && (typeName == 'Iterable' || typeName == 'List' ||
        typeName == 'List' || typeName == '_List' || typeName == '_GrowableList' ||
        typeName == '_Iterable')) {
      return emitC ? '((DList*)d2c_list_copy((AnyGC*)($receiver)))' : receiver;
    }
    if (methodName == 'toSet' && (typeName == 'Set' || typeName == '_Set')) {
      return receiver;
    }

    // Array 类型 — 内部 C++ 类型，直接访问 _storage
    if (typeName == 'Array') {
      switch (methodName) {
        case 'isEmpty': return '($receiver->_storage.empty())';
        case 'isNotEmpty': return '(!$receiver->_storage.empty())';
        case 'length': return 'static_cast<int>($receiver->_storage.size())';
        case 'add': return '$receiver->_storage.push_back($args)';
        case 'clear': return '$receiver->_storage.clear()';
        case 'contains': return 'array_contains($receiver, $args)';
        case 'indexOf': return 'array_indexOf($receiver, $args)';
        case 'removeAt': return 'array_removeAt($receiver, $args)';
        case 'insert': return 'array_insert($receiver, $args)';
        default:
          if (args.isNotEmpty) return '$receiver->$methodName($args)';
          return '$receiver->$methodName()';
      }
    }

    // Iterator — 通过 ClassInfo 派发
    if (typeName == 'Iterator' || typeName == 'Iterator' || typeName.contains('Iterator')) {
      switch (methodName) {
        case 'moveNext': return 'iterator_moveNext(static_cast<AnyGC*>($receiver))';
        case 'current': return 'iterator_current(static_cast<AnyGC*>($receiver))';
        case 'reset': return 'iterator_reset(static_cast<AnyGC*>($receiver))';
        default:
          if (args.isNotEmpty) return '$receiver->$methodName($args)';
          return '$receiver->$methodName()';
      }
    }

    if (emitC && !_dartTypeHasUnresolvedTypeParam(type)) {
      final direct = _cDirectCollMethod(receiver, rawTypeName, methodName, allArgExprs);
      if (direct != null) return direct;
    }

    // ── ClassInfo 派发 ──
    final ciField = _collectionMethodToCiField[methodName] ?? methodName;
    // 完全未知类型且非 base ClassInfo 字段 → 无法派发，使用直接调用
    if (_classInfoTypeName(type) == 'ClassInfo' && !_onBaseClassInfo(ciField)) {
      // 剥离 static_cast<AnyGC*>(...) 包装以访问具体类型的方法
      String directReceiver = receiver;
      final castPrefix = 'static_cast<AnyGC*>(';
      if (directReceiver.startsWith(castPrefix) && directReceiver.endsWith(')')) {
        directReceiver = directReceiver.substring(castPrefix.length, directReceiver.length - 1);
      }
      if (_noArgMethods.contains(methodName)) {
        return '$directReceiver->$methodName()';
      }
      return '$directReceiver->$methodName($args)';
    }
    // 含未解析类型参数时，_classInfoTypeName 将类型参数替换为 AnyGC*，
    // 生成 StaticXxxClassInfo<AnyGC*> 派发（所有特化结构布局相同）

    final vptrReceiver = 'static_cast<AnyGC*>($receiver)';

    // Build boxed args
    final allArgNodes = <Expression>[
      ...arguments.positional,
      ...arguments.named.map((e) => e.value),
    ];
    final boxedArgs = <String>[];
    for (int i = 0; i < allArgExprs.length; i++) {
      final argExpr = allArgExprs[i];
      final argNode = i < allArgNodes.length ? allArgNodes[i] : null;
      // 字面量直接 boxing（_getExpressionType 对字面量返回 null）
      if (argNode is IntLiteral) {
        boxedArgs.add('_box(static_cast<int64_t>($argExpr))');
      } else if (argNode is DoubleLiteral) {
        boxedArgs.add('_box($argExpr)');
      } else if (argNode is BoolLiteral) {
        boxedArgs.add('_box($argExpr)');
      } else if (argNode is StringLiteral) {
        boxedArgs.add('_box($argExpr)');
      } else if (argNode is NullLiteral) {
        boxedArgs.add('nullptr');
      } else {
        final argType = argNode != null ? _getExpressionType(argNode) : null;
        boxedArgs.add(_boxCollectionArg(argExpr, argType));
      }
    }

    // Build the ClassInfo dispatch call
    // 可选参数用 nullptr 填充以匹配 ClassInfo 函数指针的固定参数数量
    final maxArgs = _collectionMethodMaxArgs[methodName];
    if (maxArgs != null) {
      while (boxedArgs.length < maxArgs) {
        boxedArgs.add('nullptr');
      }
    }
    final ciCallArgs = boxedArgs.isNotEmpty ? '$vptrReceiver, ${boxedArgs.join(', ')}' : vptrReceiver;
    final ciAccess = _classInfoAccess(vptrReceiver, type, ciField);
    final ciCall = '$ciAccess($ciCallArgs)';

    // Template methods: cast AnyGC* result back to concrete type
    if (methodName == 'map' || methodName == 'expand' || methodName == 'cast' ||
        methodName == 'fold' || methodName == 'whereType') {
      return _castTemplateMethodResult(ciCall, methodName, typeName, methodTypeArgs);
    }

    return _unboxCollectionResult(ciCall, type, methodName);
  }

  /// Cast ClassInfo dispatch result for template methods (map, expand, cast, fold, whereType).
  /// The _vptr_* trampolines erase return type to AnyGC*; this casts it back to the
  /// concrete collection type or primitive based on the method's type arguments.
  String _castTemplateMethodResult(String ciCall, String methodName, String collTypeName, List<DartType>? methodTypeArgs) {
    final isSetType = collTypeName == 'Set' || collTypeName == '_Set';
    final isMapType = collTypeName == 'Map' || collTypeName == 'Map' || collTypeName == '_Map';

    // fold<R> returns R (primitive or pointer)
    if (methodName == 'fold') {
      if (methodTypeArgs != null && methodTypeArgs.isNotEmpty) {
        final R = _cppType(methodTypeArgs.first);
        if (R == 'int64_t' || R == 'double' || R == 'bool' || R == 'string') {
          return 'dynAs<$R>($ciCall)';
        }
        return 'static_cast<$R>($ciCall)';
      }
      return ciCall;
    }

    // Map.map<K2,V2> and Map.cast<K2,V2> return Map<K2,V2>*
    // but _vptr_map creates Map<AnyGC*,AnyGC*>*, so the cast would be
    // between unrelated types. All chained calls use ClassInfo dispatch
    // (identical layout regardless of type args), so return as AnyGC*.
    if ((methodName == 'map' || methodName == 'cast') && isMapType) {
      return ciCall;
    }

    // Determine R from method type args
    String R = 'AnyGC*';
    if (methodTypeArgs != null && methodTypeArgs.isNotEmpty) {
      R = _cppType(methodTypeArgs.first);
    }
    // If R contains unresolved type parameters not in scope, fall back to AnyGC*
    if (R != 'AnyGC*' && _containsUnresolvedTypeParam(R, _inScopeTypeParams)) {
      R = 'AnyGC*';
    }

    // expand, map, whereType, cast on Set/List → return AnyGC* (type-erased
    // List/Set). The _vptr_* trampolines create List<AnyGC*>*,
    // so static_cast to List<R>* would be invalid. ClassInfo dispatch
    // works correctly regardless of the type parameter.
    return ciCall;
  }

  /// 检查是否是运算符名称
  bool _isOperatorName(String name) {
    const operators = {
      '+', '-', '*', '/', '%', '<', '>', '<=', '>=', '==', '!=',
      '&', '|', '^', '~', '<<', '>>', '>>>', '~/', '_', 'unary-',
      '[]', '[]=',  // 索引运算符
    };
    return operators.contains(name);
  }

  /// 检查 C++ 表达式是否看起来像算术表达式（包含运算符）
  bool _looksLikeArithmeticExpr(String expr) {
    // 排除 C++ 构造：指针访问 (->), IIFE (([&]), 命名空间 (::), new, auto
    if (expr.contains('->') || expr.contains('[&]') || expr.contains('::') ||
        expr.contains('new ') || expr.contains('auto')) {
      return false;
    }
    // 乘法只认两侧有空格的 ` * `。`T*` 是指针类型，不是乘号。
    if (expr.contains('+') || expr.contains('-') || expr.contains(' * ') || expr.contains('/')) {
      return true;
    }
    return false;
  }

  /// 检查 C++ 表达式是否返回 string（基于函数调用模式）
  bool _cStringExpr(String expr) {
    final t = expr.trim();
    return t.startsWith('dstr_') ||
        t.startsWith('dart_str(') ||
        t.contains('->toString(') ||
        _cppExprReturnsString(t);
  }

  bool _cppExprReturnsString(String expr) {
    // 检查是否是已知的返回 string 的函数调用
    if (expr.startsWith('string_') || expr.startsWith('_toStr')) {
      return true;
    }
    // 检查是否是 dart_str() 调用
    if (expr.startsWith('dart_str(')) {
      return true;
    }
    // 检查是否是 dynAs<string>() 调用
    if (expr.startsWith('dynAs<string>')) {
      return true;
    }
    // 检查是否是 Dart 字符串字面量生成的 string("...")
    if (expr.startsWith('string("') && expr.endsWith('")')) {
      return true;
    }
    // 检查是否是 List<string> 的索引访问: (*var)[i]
    final listAccess = RegExp(r'^\(\*([A-Za-z_][A-Za-z0-9_]*)\)\[').firstMatch(expr);
    if (listAccess != null) {
      final varName = listAccess.group(1)!;
      final varType = _variableTypeMap[varName];
      if (varType != null && varType.contains('List<string>')) {
        return true;
      }
    }
    // 检查是否是已跟踪的函数调用
    final match = RegExp(r'^([A-Za-z_][A-Za-z0-9_]*)\(').firstMatch(expr);
    if (match != null) {
      final funcName = match.group(1)!;
      if (_functionReturnTypes.containsKey(funcName)) {
        return _functionReturnTypes[funcName] == 'string';
      }
    }
    return false;
  }

  bool _isConcreteListName(String name) =>
      name == 'List' || name == '_List' || name == '_GrowableList';

  /// 具体 List/Set/Map 的 length、isEmpty、isNotEmpty 直接读存储。
  /// Iterable 仍走虚调用：静态类型不保证对象是 List。
  String? _directCollectionSizeExpr(
      String receiver, InterfaceType type, String fieldName) {
    if (fieldName != 'length' &&
        fieldName != 'isEmpty' &&
        fieldName != 'isNotEmpty') {
      return null;
    }
    if (_dartTypeHasUnresolvedTypeParam(type)) return null;
    final name = type.classNode.name;
    final isList = _isConcreteListName(name);
    final isMap = name == 'Map' || name == '_Map';
    final isSet = name == 'Set' || name == '_Set';
    if (!isList && !isMap && !isSet) return null;
    if (emitC) {
      final len = isList
          ? 'dlist_length((DList*)($receiver))'
          : isSet
              ? 'dset_length((DSet*)($receiver))'
              : 'dmap_length((DMap*)($receiver))';
      if (fieldName == 'length') return '((int64_t)($len))';
      if (fieldName == 'isEmpty') return '(($len) == 0)';
      return '(($len) != 0)';
    }
    final obj = 'static_cast<${_cppType(type)}>($receiver)';
    final len = isMap
        ? '$obj->_keys->_storage.size()'
        : '$obj->_data->_storage.size()';
    if (fieldName == 'length') return 'static_cast<int64_t>($len)';
    if (fieldName == 'isEmpty') return '($len == 0)';
    return '($len != 0)';
  }

  /// 具体 List/Map 的 []。未解析类型参数和 Iterable 返回 null，调用方继续虚派发。
  String? _directCollectionIndexRead(
      String receiver, InterfaceType type, String indexExpr) {
    if (_dartTypeHasUnresolvedTypeParam(type)) return null;
    final name = type.classNode.name;
    final obj = 'static_cast<${_cppType(type)}>($receiver)';
    if (_isConcreteListName(name)) {
      final elem = type.typeArguments.isNotEmpty
          ? _cppType(type.typeArguments.first)
          : 'AnyGC*';
      if (emitC) return _cListSlotRead(receiver, indexExpr, elem);
      return 'list_at<$elem>($obj, $indexExpr)';
    }
    if (name == 'Map' || name == '_Map') {
      final k = type.typeArguments.isNotEmpty
          ? _cppType(type.typeArguments[0])
          : 'AnyGC*';
      final v = type.typeArguments.length > 1
          ? _cppType(type.typeArguments[1])
          : 'AnyGC*';
      if (emitC && k == 'string' && (v == 'int64_t' || v == 'int')) {
        return 'dmap_at_i64((DMap*)($receiver), dstr_as($indexExpr))';
      }
      return 'map_at<$k, $v>($obj, $indexExpr)';
    }
    return null;
  }

  String? _directCollectionIndexWrite(String receiver, InterfaceType type,
      String indexExpr, String valueExpr) {
    if (_dartTypeHasUnresolvedTypeParam(type)) return null;
    final name = type.classNode.name;
    final obj = 'static_cast<${_cppType(type)}>($receiver)';
    if (_isConcreteListName(name)) {
      final elem = type.typeArguments.isNotEmpty
          ? _cppType(type.typeArguments.first)
          : 'AnyGC*';
      if (emitC) return _cListSlotWrite(receiver, indexExpr, valueExpr, elem);
      return 'list_put<$elem>($obj, $indexExpr, $valueExpr)';
    }
    if (name == 'Map' || name == '_Map') {
      final k = type.typeArguments.isNotEmpty
          ? _cppType(type.typeArguments[0])
          : 'AnyGC*';
      final v = type.typeArguments.length > 1
          ? _cppType(type.typeArguments[1])
          : 'AnyGC*';
      if (emitC && k == 'string' && (v == 'int64_t' || v == 'int')) {
        return 'dmap_put_i64((DMap*)($receiver), dstr_as($indexExpr), d2c_to_i64($valueExpr))';
      }
      return 'map_put<$k, $v>($obj, $indexExpr, $valueExpr)';
    }
    return null;
  }

  /// 生成运算符调用
  String _emitCppOperatorCall(Expression expr, String receiver, String op, String args) {
    // 清理运算符名称：operator== -> ==, operator[] -> [], etc.
    if (op.startsWith('operator')) {
      op = op.substring('operator'.length);
    }
    final right = args.isNotEmpty ? _splitTopLevel(args).first.trim() : '';

    // 特殊处理索引运算符
    if (op == '[]') {
      final receiverExpr = (expr is InstanceInvocation) ? expr.receiver : expr;
      final receiverType = _getExpressionType(receiverExpr);
      final receiverCppType = receiverType != null ? _cppType(receiverType) : '';

      // 如果接收器是 AnyPtr/AnyGC* 且类型未知，通过 ClassInfo 派发 [] 运算符
      if (_needsToVPtr(receiver, receiverType) && (receiverCppType.isEmpty || receiverCppType == 'AnyGC*')) {
        final vptrRecv = _convertToVPtr(receiver, receiverType);
        final call = 'static_cast<AnyGC*>($vptrRecv)->_classInfo->index(static_cast<AnyGC*>($vptrRecv), _box($right))';
        // 根据表达式静态类型添加返回值转换
        var exprType = _getExpressionType(expr);
        // 回退：从接收器的类型参数推断元素类型
        if (exprType == null && receiverType is InterfaceType && receiverType.typeArguments.isNotEmpty) {
          exprType = receiverType.typeArguments.first;
        }
        if (exprType != null) {
          final cppRetType = _cppType(exprType);
          if (cppRetType == 'int64_t') return 'dynAs<int64_t>($call)';
          if (cppRetType == 'double') return 'dynAs<double>($call)';
          if (cppRetType == 'bool') return 'dynAs<bool>($call)';
          if (cppRetType == 'string') return 'dynAs<string>($call)';
          if (cppRetType.endsWith('*') && cppRetType != 'AnyGC*') return 'static_cast<$cppRetType>($call)';
        }
        return call;
      }

      // 集合类型通过 ClassInfo 派发 [] 运算符
      if (receiverType is InterfaceType) {
        final typeName = receiverType.classNode.name;
        final isListType = typeName == 'List' ||
            typeName == '_List' || typeName == '_GrowableList' ||
            typeName == 'Iterable' || typeName == '_Iterable';
        final isMapType = typeName == 'Map' || typeName == '_Map';
        if (isListType || isMapType) {
          // 未解析类型参数时使用直接访问
          if (!_dartTypeHasUnresolvedTypeParam(receiverType)) {
            final direct =
                _directCollectionIndexRead(receiver, receiverType, right);
            if (direct != null) return direct;
            final vptrRecv = 'static_cast<AnyGC*>($receiver)';
            final ciCall = '${_classInfoAccess(vptrRecv, receiverType, 'index')}($vptrRecv, _box($right))';
            // 根据 element/value 类型 unbox
            final elementType = isMapType
                ? (receiverType.typeArguments.length > 1 ? receiverType.typeArguments[1] : null)
                : (receiverType.typeArguments.isNotEmpty ? receiverType.typeArguments.first : null);
            if (elementType != null) {
              final elemCppType = _cppType(elementType);
              if (elemCppType == 'int64_t') return 'dynAs<int64_t>($ciCall)';
              if (elemCppType == 'double') return 'dynAs<double>($ciCall)';
              if (elemCppType == 'bool') return 'dynAs<bool>($ciCall)';
              if (elemCppType == 'string') return 'dynAs<string>($ciCall)';
              if (elemCppType.endsWith('*') && elemCppType != 'AnyGC*') return 'static_cast<$elemCppType>($ciCall)';
              if (_isCppTypeParameter(elemCppType)) return '_unboxElem<$elemCppType>($ciCall)';
            }
            return ciCall;
          }
        }
      }

      // 集合类型（未解析类型参数）通过 base ClassInfo 派发 [] 运算符
      if (receiverType is InterfaceType) {
        final typeName = receiverType.classNode.name;
        final isListType = typeName == 'List' ||
            typeName == '_List' || typeName == '_GrowableList';
        final isMapType = typeName == 'Map' || typeName == '_Map';
        if (isListType || isMapType) {
          final vptrRecv = 'static_cast<AnyGC*>($receiver)';
          final ciCall = 'static_cast<const ClassInfo*>(${vptrRecv}->AnyGC::_classInfo)->index($vptrRecv, _box($right))';
          final elementType = isMapType
              ? (receiverType.typeArguments.length > 1 ? receiverType.typeArguments[1] : null)
              : (receiverType.typeArguments.isNotEmpty ? receiverType.typeArguments.first : null);
          if (elementType != null) {
            final elemCppType = _cppType(elementType);
            if (elemCppType == 'int64_t') return 'dynAs<int64_t>($ciCall)';
            if (elemCppType == 'double') return 'dynAs<double>($ciCall)';
            if (elemCppType == 'bool') return 'dynAs<bool>($ciCall)';
            if (elemCppType == 'string') return 'dynAs<string>($ciCall)';
            if (elemCppType.endsWith('*') && elemCppType != 'AnyGC*') return 'static_cast<$elemCppType>($ciCall)';
            if (_isCppTypeParameter(elemCppType) && !_dartTypeHasUnresolvedTypeParam(elementType)) return '_unboxElem<$elemCppType>($ciCall)';
          }
          return ciCall;
        }
      }
      // 非指针类型（如 string）不需要解引用
      if (receiverCppType.isNotEmpty && !receiverCppType.endsWith('*')) {
        // string 的 operator[] 返回 char，但 Dart 中 String[index] 返回单字符 String
        if (receiverCppType == 'string') {
          return 'string(1, $receiver[$right])';
        }
        return '$receiver[$right]';
      }
      // 用户自定义类的 [] 运算符通过 ClassInfo 派发
      if (receiverType is InterfaceType && _userClasses.contains(receiverType.classNode.name)) {
        String vptrRecv = receiver;
        if (_needsToVPtr(receiver, receiverType)) {
          vptrRecv = _convertToVPtr(receiver, receiverType);
        }
        return '${_classInfoAccess(vptrRecv, receiverType, 'index')}($vptrRecv, _box($right))';
      }
      return '(*$receiver)[$right]';
    }
    if (op == '[]=') {
      final argList = _splitTopLevel(args);
      if (argList.length >= 2) {
        final index = argList[0].trim();
        final value = argList[1].trim();
        final receiverExpr = (expr is InstanceInvocation) ? expr.receiver : expr;
      final receiverType = _getExpressionType(receiverExpr);
        final receiverCppType = receiverType != null ? _cppType(receiverType) : '';
        // 集合类型通过 ClassInfo 派发 []= 运算符
        if (receiverType is InterfaceType) {
          final typeName = receiverType.classNode.name;
          final isListType = typeName == 'List' ||
              typeName == '_List' || typeName == '_GrowableList';
          final isMapType = typeName == 'Map' || typeName == '_Map';
          if ((isListType || isMapType) && !_dartTypeHasUnresolvedTypeParam(receiverType)) {
            final direct = _directCollectionIndexWrite(
                receiver, receiverType, index, value);
            if (direct != null) return direct;
            final vptrRecv = 'static_cast<AnyGC*>($receiver)';
            return '${_classInfoAccess(vptrRecv, receiverType, 'setIndex')}($vptrRecv, _box($index), _box($value))';
          }
        }
        // 集合类型（未解析类型参数）通过 base ClassInfo 派发 []= 运算符
        if (receiverType is InterfaceType) {
          final typeName = receiverType.classNode.name;
          final isListType = typeName == 'List' ||
              typeName == '_List' || typeName == '_GrowableList';
          final isMapType = typeName == 'Map' || typeName == '_Map';
          if (isListType || isMapType) {
            final vptrRecv = 'static_cast<AnyGC*>($receiver)';
            return 'static_cast<const ClassInfo*>(${vptrRecv}->AnyGC::_classInfo)->setIndex($vptrRecv, _box($index), _box($value))';
          }
        }
        // AnyGC* receiver: use ClassInfo dispatch
        if (receiverCppType.isEmpty || receiverCppType == 'AnyGC*') {
          return 'static_cast<AnyGC*>($receiver)->_classInfo->setIndex(static_cast<AnyGC*>($receiver), _box($index), _box($value))';
        }
        // 用户自定义类的 []= 运算符通过 ClassInfo 派发
        if (receiverType is InterfaceType && _userClasses.contains(receiverType.classNode.name)) {
          String vptrRecv = receiver;
          if (_needsToVPtr(receiver, receiverType)) {
            vptrRecv = _convertToVPtr(receiver, receiverType);
          }
          return '${_classInfoAccess(vptrRecv, receiverType, 'setIndex')}($vptrRecv, _box($index), _box($value))';
        }
        // 非指针类型不需要解引用
        if (receiverCppType.isNotEmpty && !receiverCppType.endsWith('*')) {
          return '$receiver[$index] = $value';
        }
        return '(*$receiver)[$index] = $value';
      }
    }

    // 用户自定义类的运算符通过 vptr 调度（指针类型不能直接用 C++ 运算符）
    final opReceiverExpr = (expr is InstanceInvocation) ? expr.receiver : expr;
    final receiverType = _getExpressionType(opReceiverExpr);
    if (receiverType is InterfaceType && _userClasses.contains(receiverType.classNode.name)) {
      final receiverCppType = _cppType(receiverType);
      String vptrReceiver = receiver;
      if (_needsToVPtr(receiver, receiverType)) {
        vptrReceiver = _convertToVPtr(receiver, receiverType);
      }
      if (right.isEmpty) {
        // 一元运算符
        final cleanOp = _cleanMethodName(op);
        final raw = '${_classInfoAccess(vptrReceiver, receiverType, cleanOp)}($vptrReceiver)';
        // 如果返回类型是指针，需要转换
        if (receiverCppType.endsWith('*')) {
          return 'reinterpret_cast<$receiverCppType>($raw)';
        }
        return raw;
      }
      final cleanOp = _cleanMethodName(op);
      final raw = '${_classInfoAccess(vptrReceiver, receiverType, cleanOp)}($vptrReceiver, _box($right))';
      // 对于比较运算符，返回 bool — ClassInfo dispatch returns bool directly
      if (['==', '!=', '<', '>', '<=', '>='].contains(op)) {
        return raw;
      }
      // 如果返回类型是指针，需要转换
      if (receiverCppType.endsWith('*')) {
        return 'reinterpret_cast<$receiverCppType>($raw)';
      }
      return raw;
    }

    // 对 AnyGC* 接收器的算术运算符，需要先拆箱
    final opReceiverExpr2 = (expr is InstanceInvocation) ? expr.receiver : null;
    final opReceiverType2 = opReceiverExpr2 != null ? _getExpressionType(opReceiverExpr2) : null;
    final opReceiverCppType2 = opReceiverType2 != null ? _cppType(opReceiverType2) : '';
    if (opReceiverCppType2 == 'AnyGC*' && ['+', '-', '*', '/', '%'].contains(op)) {
      final numType = right.contains('.') ? 'double' : 'int64_t';
      final unboxed = 'dynAs<$numType>($receiver)';
      switch (op) {
        case '+': return '($unboxed + $right)';
        case '-': return right.isEmpty ? '(-$unboxed)' : '($unboxed - $right)';
        case '*': return '($unboxed * $right)';
        case '/': return numType == 'int64_t' ? '(static_cast<double>($unboxed) / static_cast<double>($right))' : '($unboxed / $right)';
        case '%': return '($unboxed % $right)';
      }
    }

    // 当右操作数是 AnyGC* 时（如 Promise->result），需要根据接收器类型转换
    if (_isAnyPtrResult(right) && ['+', '-', '*', '/', '%'].contains(op)) {
      final numType = receiver.contains('.') ? 'double' : 'int64_t';
      final unboxedRight = 'dynAs<$numType>($right)';
      switch (op) {
        case '+': return '($receiver + $unboxedRight)';
        case '-': return '($receiver - $unboxedRight)';
        case '*': return '($receiver * $unboxedRight)';
        case '/': return numType == 'int64_t' ? '(static_cast<double>($receiver) / static_cast<double>($unboxedRight))' : '($receiver / $unboxedRight)';
        case '%': return '($receiver % $unboxedRight)';
      }
    }

    // 对 AnyGC* 接收器的比较运算符，也需要先拆箱
    final effectiveReceiverCppType = opReceiverCppType2.isNotEmpty
        ? opReceiverCppType2
        : (_isAnyGCPtrExpr(receiver) ? 'AnyGC*' : '');
    if (effectiveReceiverCppType == 'AnyGC*' && ['==', '!=', '<', '>', '<=', '>='].contains(op)) {
      // 根据右操作数判断拆箱类型
      if (RegExp(r'^-?\d+(LL)?$').hasMatch(right) || right.endsWith('LL')) {
        final unboxed = 'dynAs<int64_t>($receiver)';
        return '($unboxed $op $right)';
      }
      if (RegExp(r'^-?\d+\.\d+$').hasMatch(right)) {
        final unboxed = 'dynAs<double>($receiver)';
        return '($unboxed $op $right)';
      }
      if (right.startsWith('string(') || right.startsWith('"')) {
        final unboxed = 'dynAs<string>($receiver)';
        return '($unboxed $op $right)';
      }
      if (right == 'true' || right == 'false') {
        final unboxed = 'dynAs<bool>($receiver)';
        return '($unboxed $op $right)';
      }
      // 右操作数也是 AnyGC*：直接比较指针
      if (_isAnyGCPtrExpr(right)) {
        return '($receiver $op $right)';
      }
    }

    // 对 AnyGC* 右操作数的比较，左操作数是具体类型时，拆箱右操作数
    if (_isAnyGCPtrExpr(right) && ['==', '!=', '<', '>', '<=', '>='].contains(op)) {
      if (effectiveReceiverCppType == 'int64_t' || effectiveReceiverCppType == 'int') {
        return '($receiver $op dynAs<int64_t>($right))';
      }
      if (effectiveReceiverCppType == 'double') {
        return '($receiver $op dynAs<double>($right))';
      }
      if (effectiveReceiverCppType == 'string') {
        if (emitC && op == '+') return 'dstr_concat2($receiver, $right)';
        return '($receiver $op ${emitC ? right : 'dynAs<string>($right)'})';
      }
      if (effectiveReceiverCppType == 'bool') {
        return '($receiver $op dynAs<bool>($right))';
      }
    }

    // List + List 通过 ClassInfo 派发
    if (op == '+') {
      final opReceiverExpr = (expr is InstanceInvocation) ? expr.receiver : expr;
      final opType = _getExpressionType(opReceiverExpr);
      if (opType is InterfaceType) {
        final typeName = opType.classNode.name;
        final isListType = typeName == 'List' ||
            typeName == '_List' || typeName == '_GrowableList';
        if (isListType && !_dartTypeHasUnresolvedTypeParam(opType)) {
          final vptrRecv = 'static_cast<AnyGC*>($receiver)';
          final ciCall = '${_classInfoAccess(vptrRecv, opType, 'plus')}($vptrRecv, _box($right))';
          final elemType = opType.typeArguments.isNotEmpty ? _cppType(opType.typeArguments.first) : 'AnyGC*';
          return 'static_cast<List<$elemType>*>($ciCall)';
        }
      }
    }

    switch (op) {
      case '+':
        if (emitC &&
            (receiver.startsWith('dstr_') ||
                right.startsWith('dstr_') ||
                _cppExprReturnsString(receiver))) {
          return 'dstr_concat2($receiver, $right)';
        }
        return '($receiver + $right)';
      case '-': return right.isEmpty ? '(-$receiver)' : '($receiver - $right)';
      case '*': return '($receiver * $right)';
      case '/':
        if (effectiveReceiverCppType == 'int64_t' || effectiveReceiverCppType == 'int') {
          return '(static_cast<double>($receiver) / static_cast<double>($right))';
        }
        return '($receiver / $right)';
      case '%':
        if (emitC) return 'd2c_mod($receiver, $right)';
        return '($receiver % $right)';
      case '<': return '($receiver < $right)';
      case '>': return '($receiver > $right)';
      case '<=': return '($receiver <= $right)';
      case '>=': return '($receiver >= $right)';
      case '==':
        if (emitC && (_cStringExpr(receiver) || _cStringExpr(right))) {
          return 'dstr_eq($receiver, $right)';
        }
        // 当比较 map[key] == null 时，检查指针而不是解引用的值
        if ((right == 'nullptr') && receiver.startsWith('(*(*') && receiver.endsWith(')')) {
          // 移除外层解引用：(*(*map)[key]) -> (*map)[key]
          final ptrExpr = receiver.substring(2, receiver.length - 1);
          return '(dart_isNull($ptrExpr))';
        }
        return '($receiver == $right)';
      case '!=':
        if (emitC && (_cStringExpr(receiver) || _cStringExpr(right))) {
          return '!dstr_eq($receiver, $right)';
        }
        // 当比较 map[key] != null 时，检查指针而不是解引用的值
        if ((right == 'nullptr') && receiver.startsWith('(*(*') && receiver.endsWith(')')) {
          final ptrExpr = receiver.substring(2, receiver.length - 1);
          return '($ptrExpr != nullptr)';
        }
        return '($receiver != $right)';
      case '&': return '($receiver & $right)';
      case '|': return '($receiver | $right)';
      case '^': return '($receiver ^ $right)';
      case '~': return '(~$receiver)';
      case '<<': return '($receiver << $right)';
      case '>>': return '($receiver >> $right)';
      case '>>>': return 'static_cast<int64_t>(static_cast<uint64_t>($receiver) >> $right)';
      case '~/': return '($receiver / $right)';  // Integer division
      case 'unary-': return '(-$receiver)';
      default: return '(throw DartUnsupportedError("unsupported operator: $op"), $receiver)';
    }
  }

  /// 获取表达式的类型信息
  DartType? _getExpressionType(Expression expr) {
    if (expr is VariableGet) {
      return expr.variable.type;
    } else if (expr is InstanceGet) {
      final target = expr.interfaceTarget;
      if (target is Field) {
        return target.type;
      } else if (target is Procedure && target.isGetter) {
        return target.function.returnType;
      }
    } else if (expr is StaticGet) {
      final target = expr.target;
      if (target is Field) {
        return target.type;
      } else if (target is Procedure && target.isGetter) {
        return target.function.returnType;
      }
    } else if (expr is StaticInvocation) {
      final target = expr.target;
      return target.function.returnType;
    } else if (expr is InstanceInvocation) {
      final target = expr.interfaceTarget;
      // 对于运算符调用，使用接收器类型作为结果类型（int+int→int, double+double→double）
      final opName = target.name.text;
      if (_isOperatorName(opName) && opName != '[]' && opName != '[]=') {
        if (opName == '/' || opName == '>=' || opName == '<=' || opName == '>' || opName == '<' || opName == '==' || opName == '!=') {
          return target.function.returnType;
        }
        final receiverType = _getExpressionType(expr.receiver);
        if (receiverType != null && _isPrimitiveType(receiverType)) {
          return receiverType;
        }
      }
      // 对于 [] 操作符，从接收器的泛型参数推断元素类型
      if (opName == '[]') {
        final receiverType = _getExpressionType(expr.receiver);
        if (receiverType is InterfaceType && receiverType.typeArguments.isNotEmpty) {
          // List<T>、Set<T> 返回 T，Map<K,V> 返回 V
          final typeName = receiverType.classNode.name;
          if (typeName == 'List' || typeName == 'Set') {
            return receiverType.typeArguments.first;
          }
          if (typeName == 'Map') {
            return receiverType.typeArguments.length >= 2 ? receiverType.typeArguments[1] : null;
          }
        }
      }
      final returnType = target.function.returnType;
      // If return type has unresolved type parameters, try substituting from receiver
      if (_dartTypeHasUnresolvedTypeParam(returnType)) {
        final recvType = _getExpressionType(expr.receiver);
        if (recvType is InterfaceType) {
          final substituted = _trySubstTypeParams(returnType, recvType);
          if (substituted != null && !_dartTypeHasUnresolvedTypeParam(substituted)) {
            return substituted;
          }
        }
      }
      return returnType;
    } else if (expr is ConstructorInvocation) {
      final target = expr.target;
      final enclosing = target.enclosingClass;
      if (expr.arguments.types.isNotEmpty) {
        return InterfaceType(enclosing, Nullability.nonNullable, expr.arguments.types);
      }
      return InterfaceType(enclosing, Nullability.nonNullable);
    } else if (expr is NullCheck) {
      return _getExpressionType(expr.operand);
    } else if (expr is AsExpression) {
      // AsExpression 的类型就是目标类型
      return expr.type;
    } else if (expr is Let) {
      return _getExpressionType(expr.body);
    } else if (expr is MapLiteral) {
      // MapLiteral 的类型信息需要从上下文推断，简化返回 null
      return null;
    } else if (expr is ListLiteral) {
      // ListLiteral 在 C++ 中映射为 List<T>，但无法构造 InterfaceType
      // 返回 null，由调用方检查 expr is ListLiteral
      return null;
    } else if (expr is SetLiteral) {
      // SetLiteral 在 C++ 中映射为 Set<T>
      return null;
    } else if (expr is RecordIndexGet) {
      // Record 字段访问：使用 RecordIndexGet 自带的 receiverType
      final recordType = expr.receiverType;
      if (expr.index < recordType.positional.length) {
        return recordType.positional[expr.index];
      }
    } else if (expr is RecordNameGet) {
      // Record 命名字段访问
      final receiverType = _getExpressionType(expr.receiver);
      if (receiverType is RecordType) {
        final name = expr.name;
        for (final n in receiverType.named) {
          if (n.name == name) return n.type;
        }
      }
    } else if (expr is VariableSet) {
      return expr.variable.type;
    } else if (expr is InstanceSet) {
      final target = expr.interfaceTarget;
      if (target is Field) {
        return target.type;
      } else if (target is Procedure && target.isSetter && target.function.positionalParameters.isNotEmpty) {
        return target.function.positionalParameters.first.type;
      }
      return null;
    } else if (expr is ConstantExpression) {
      final c = expr.constant;
      if (c is InstanceConstant) {
        if (c.typeArguments.isNotEmpty) {
          return InterfaceType(c.classNode, Nullability.nonNullable, c.typeArguments);
        }
        return InterfaceType(c.classNode, Nullability.nonNullable);
      } else if (c is StringConstant) {
        // 返回 String 类型 — 需要查找 String 类
        // 简化处理，返回 null（string 不是 InterfaceType）
        return null;
      } else if (c is IntConstant) {
        return null;
      } else if (c is DoubleConstant) {
        return null;
      } else if (c is BoolConstant) {
        return null;
      } else if (c is ListConstant || c is SetConstant || c is MapConstant) {
        final name = c is ListConstant ? 'List' : c is SetConstant ? 'Set' : 'Map';
        final cls = _coreCollectionClasses[name];
        if (cls == null) return null;
        final args = c is ListConstant
            ? [c.typeArgument]
            : c is SetConstant
                ? [c.typeArgument]
                : [(c as MapConstant).keyType, c.valueType];
        return InterfaceType(cls, Nullability.nonNullable, args);
      }
    } else if (expr is ThisExpression) {
      // 返回当前类类型，但排除 mixin（mixin 自调用需要 null 类型走 mixin 专用派发路径）
      // 且所有类型参数必须在作用域内（避免静态上下文中 T 未声明）
      if (_currentClassName.isNotEmpty && !_mixinNames.contains(_currentClassName)) {
        final cls = _classNodes[_currentClassName];
        if (cls != null) {
          if (cls.typeParameters.isNotEmpty) {
            final allInScope = cls.typeParameters.every((tp) =>
              _inScopeTypeParams.contains(tp.name ?? 'T'));
            if (!allInScope) return null;
            final typeArgs = cls.typeParameters.map((tp) =>
              TypeParameterType(tp, Nullability.nonNullable)
            ).toList();
            return InterfaceType(cls, Nullability.nonNullable, typeArgs);
          }
          return InterfaceType(cls, Nullability.nonNullable);
        }
      }
      return null;
    }
    return null;
  }

  /// 检查是否是基本类型
  bool _isPrimitiveType(DartType? type) {
    if (type is InterfaceType) {
      final name = type.classNode.name;
      return name == 'int' || name == 'double' || name == 'bool' || name == 'String';
    }
    return false;
  }

  bool _isDynamicOrAnyGC(DartType? type) {
    if (type is DynamicType) return true;
    if (type is InterfaceType) {
      final name = type.classNode.name;
      return name == 'Object' || name.startsWith('TypeFunction');
    }
    return false;
  }

  /// 检查 C++ 表达式是否需要转换为 AnyGC* 才能使用 -> 访问
  /// 综合模式匹配和类型信息判断
  bool _needsToVPtr(String expr, DartType? type) {
    if (_isAnyPtrExpr(expr)) return true;
    if (type != null && _cppType(type) == 'AnyGC*') return true;
    if (_isAnyGCPtrExpr(expr)) return true;
    return false;
  }

  /// 将 AnyPtr/AnyGC* 转换为 AnyGC*（用于访问 _classInfo）
  String _convertToVPtr(String expr, DartType? type) {
    return 'static_cast<AnyGC*>($expr)';
  }

  /// 检查 C++ 表达式字符串是否可能是 AnyGC* 值类型（非指针）
  /// 用于在 vptr 派发时决定是否需要 static_cast 到 AnyGC*
  bool _isAnyPtrExpr(String expr) {
    // 已经通过 dynAs<T>(...) 转换的，是具体类型值
    if (expr.startsWith('dynAs<')) return false;
    if (expr.endsWith('this_')) return false;       // 本地 this 指针
    if (expr.startsWith('new ')) return false;      // new 表达式返回指针
    if (expr.startsWith('static_cast<')) return false; // 类型转换
    if (expr.startsWith('reinterpret_cast<')) return false;
    if (expr.contains('::')) return false;           // 命名空间/静态访问
    if (expr.contains('->')) return false;           // 指针成员访问
    if (expr.contains('_new(')) return false;        // 构造函数返回指针
    // 明确是 AnyGC* 值类型的模式
    if (expr.startsWith('(*')) return true;        // 解引用的指针（如 Map 访问）
    if (expr.startsWith('_box(')) return true;   // AnyGC* 构造
    if (expr == '_box()') return true;
    // 默认认为不是 AnyPtr（保守，避免误加 static_cast 到 AnyGC*）
    return false;
  }

  /// 按顶层逗号拆分已拼接的参数字符串（括号/引号内的逗号不参与拆分，
  /// 避免 GC::allocateLocal(new RegExp(p, false, true, ...)) 这类实参被切碎）
  List<String> _splitTopLevelArgs(String args) {
    final result = <String>[];
    var depth = 0;
    var inString = false;
    var start = 0;
    for (var i = 0; i < args.length; i++) {
      final c = args[i];
      if (inString) {
        if (c == '"') inString = false;
        continue;
      }
      switch (c) {
        case '"':
          inString = true;
          break;
        case '(':
        case '[':
        case '{':
          depth++;
          break;
        case ')':
        case ']':
        case '}':
          depth--;
          break;
        case ',':
          if (depth == 0) {
            result.add(args.substring(start, i));
            start = i + 1;
          }
      }
    }
    result.add(args.substring(start));
    return result;
  }

  /// 根据类型名生成基本类型方法调用（不需要 DartType 对象）
  String _emitCppPrimitiveMethodCallByName(String receiver, String methodName, String args, String typeName) {

    // String 类型的方法
    if (typeName == 'String') {
      switch (methodName) {
        case 'startsWith':
          final arg = _splitTopLevelArgs(args).first.trim();
          return '($receiver.find($arg) == 0)';
        case 'endsWith':
          final arg = _splitTopLevelArgs(args).first.trim();
          return '($receiver.length() >= $arg.length() && $receiver.substr($receiver.length() - $arg.length()) == $arg)';
        case 'contains':
          final arg = _splitTopLevelArgs(args).first.trim();
          return '($receiver.find($arg) != string::npos)';
        case 'indexOf':
          final arg = _splitTopLevelArgs(args).first.trim();
          return 'static_cast<int64_t>($receiver.find($arg))';
        case 'substring':
          final argList = _splitTopLevelArgs(args);
          if (argList.length == 1) {
            return '$receiver.substr(${argList[0].trim()})';
          } else {
            return '$receiver.substr(${argList[0].trim()}, ${argList[1].trim()} - ${argList[0].trim()})';
          }
        case 'toLowerCase':
          return 'string_toLower($receiver)';
        case 'toUpperCase':
          return 'string_toUpper($receiver)';
        case 'trim':
          return 'string_trim($receiver)';
        case 'split':
          final arg = _splitTopLevelArgs(args).first.trim();
          return 'string_split($receiver, $arg)';
        case 'replaceAll':
          final argList = _splitTopLevelArgs(args);
          return 'string_replaceAll($receiver, ${argList[0].trim()}, ${argList[1].trim()})';
        case 'replaceFirst':
          final argList = _splitTopLevelArgs(args);
          final from = argList[0].trim();
          final to = argList[1].trim();
          final start = argList.length > 2 ? argList[2].trim() : '0';
          return 'string_replaceFirst($receiver, $from, $to, $start)';
        case 'replaceRange':
          final argList = _splitTopLevelArgs(args);
          return 'string_replaceRange($receiver, ${argList[0].trim()}, ${argList[1].trim()}, ${argList[2].trim()})';
        case 'padLeft':
          final argList = _splitTopLevelArgs(args);
          final width = argList[0].trim();
          final padding = argList.length > 1 ? argList[1].trim() : 'string(" ")';
          return 'string_padLeft($receiver, $width, $padding)';
        case 'padRight':
          final argList = _splitTopLevelArgs(args);
          final width = argList[0].trim();
          final padding = argList.length > 1 ? argList[1].trim() : 'string(" ")';
          return 'string_padRight($receiver, $width, $padding)';
        case 'trimLeft':
          return 'string_trimLeft($receiver)';
        case 'trimRight':
          return 'string_trimRight($receiver)';
        case 'lastIndexOf':
          final argList = _splitTopLevelArgs(args);
          final pattern = argList[0].trim();
          final start = argList.length > 1 ? argList[1].trim() : 'static_cast<int64_t>($receiver.size()) - 1';
          return 'string_lastIndexOf($receiver, $pattern, $start)';
        case 'codeUnitAt':
          final arg = _splitTopLevelArgs(args).first.trim();
          return 'string_codeUnitAt($receiver, $arg)';
        case 'length':
          return 'static_cast<int64_t>($receiver.length())';
        case 'isEmpty':
          return '$receiver.empty()';
        case 'isNotEmpty':
          return '!$receiver.empty()';
        case 'compareTo':
          final arg = _splitTopLevelArgs(args).first.trim();
          return 'static_cast<int64_t>($receiver.compare($arg))';
        case 'hashCode':
          return 'static_cast<int64_t>(std::hash<string>{}($receiver))';
        default:
          return '(throw DartUnsupportedError("unsupported String method: $methodName"), $receiver)';
      }
    }

    // int/double 类型的方法
    if (typeName == 'int' || typeName == 'double') {
      switch (methodName) {
        case 'abs':
          return 'std::abs($receiver)';
        case 'toString':
          if (typeName == 'double') return '_toStr($receiver)';
          return '_toStr($receiver)';
        case 'toInt':
          return 'static_cast<int64_t>($receiver)';
        case 'toDouble':
          return 'static_cast<double>($receiver)';
        case 'hashCode':
          if (typeName == 'int') {
            return 'static_cast<int64_t>($receiver)';
          } else {
            return 'static_cast<int64_t>(std::hash<double>{}($receiver))';
          }
        case 'clamp':
          final argList = _splitTopLevelArgs(args);
          if (argList.length >= 2) {
            final lower = argList[0].trim();
            final upper = argList[1].trim();
            final cppType = typeName == 'int' ? 'int64_t' : 'double';
            return 'std::max(static_cast<$cppType>($lower), std::min($receiver, static_cast<$cppType>($upper)))';
          }
          return '(throw DartUnsupportedError("unsupported clamp arguments"), $receiver)';
        case 'toStringAsFixed':
          if (typeName == 'double') {
            final fracDigits = _splitTopLevelArgs(args).first.trim();
            return 'double_toStringAsFixed($receiver, $fracDigits)';
          }
          return '_toStr($receiver)';
        case 'toStringAsPrecision':
          if (typeName == 'double') {
            final precision = _splitTopLevelArgs(args).first.trim();
            return 'double_toStringAsPrecision($receiver, $precision)';
          }
          return '_toStr($receiver)';
        case 'toRadixString':
          if (typeName == 'int') {
            final radix = _splitTopLevelArgs(args).first.trim();
            return 'int_toRadixString($receiver, $radix)';
          }
          return '_toStr($receiver)';
        case 'round':
          if (typeName == 'double') return 'static_cast<int64_t>(std::round($receiver))';
          return '$receiver';
        case 'floor':
          if (typeName == 'double') return 'static_cast<int64_t>(std::floor($receiver))';
          return '$receiver';
        case 'ceil':
          if (typeName == 'double') return 'static_cast<int64_t>(std::ceil($receiver))';
          return '$receiver';
        case 'truncate':
          if (typeName == 'double') return 'static_cast<int64_t>($receiver)';
          return '$receiver';
        case 'sign':
          if (typeName == 'int') return '(($receiver > 0) ? 1LL : (($receiver < 0) ? -1LL : 0LL))';
          return '(std::isnan($receiver) ? $receiver : (($receiver == 0.0) ? $receiver : (($receiver > 0.0) ? 1.0 : -1.0)))';
        case 'isNaN':
          if (typeName == 'double') return 'std::isnan($receiver)';
          return 'false';
        case 'isInfinite':
          if (typeName == 'double') return 'std::isinf($receiver)';
          return 'false';
        case 'isNegative':
          if (typeName == 'double') return '(($receiver < 0.0) || ($receiver == 0.0 && std::signbit($receiver)))';
          return '($receiver < 0)';
        case 'compareTo':
          final cmpType = typeName == 'int' ? 'int64_t' : 'double';
          return '(($receiver) > static_cast<$cmpType>($args) ? 1LL : (($receiver) < static_cast<$cmpType>($args) ? -1LL : 0LL))';
        case 'ceilToDouble':
          return 'static_cast<double>(std::ceil($receiver))';
        case 'floorToDouble':
          return 'static_cast<double>(std::floor($receiver))';
        case 'roundToDouble':
          return 'static_cast<double>(std::round($receiver))';
        case 'truncateToDouble':
          return 'static_cast<double>(static_cast<int64_t>($receiver))';
        case 'toStringAsExponential':
          if (typeName == 'double') {
            final fracDigits = _splitTopLevelArgs(args).first.trim();
            return 'double_toStringAsExponential($receiver, $fracDigits)';
          }
          return '_toStr($receiver)';
        case 'remainder':
          if (typeName == 'double') {
            final other = _splitTopLevelArgs(args).first.trim();
            return 'std::remainder($receiver, static_cast<double>($other))';
          }
          return 'static_cast<double>(0)';
        default:
          return '(throw DartUnsupportedError("unsupported ${typeName} method: $methodName"), $receiver)';
      }
    }

    return '(throw DartUnsupportedError("unsupported primitive method: $methodName on $typeName"), $receiver)';
  }

  /// 当接收器是 string C++ 表达式时，处理字符串方法调用
  /// 返回 null 如果方法无法处理
  String? _emitCppStringMethodCall(String receiver, String methodName, String args) {
    switch (methodName) {
      case 'contains':
        final arg = _splitTopLevelArgs(args).first.trim();
        return '($receiver.find($arg) != string::npos)';
      case 'startsWith':
        final arg = _splitTopLevelArgs(args).first.trim();
        return '($receiver.find($arg) == 0)';
      case 'endsWith':
        final arg = _splitTopLevelArgs(args).first.trim();
        return '($receiver.length() >= $arg.length() && $receiver.substr($receiver.length() - $arg.length()) == $arg)';
      case 'indexOf':
        final arg = _splitTopLevelArgs(args).first.trim();
        return 'static_cast<int64_t>($receiver.find($arg))';
      case 'length':
        return 'static_cast<int64_t>($receiver.length())';
      case 'isEmpty':
        return '$receiver.empty()';
      case 'isNotEmpty':
        return '!$receiver.empty()';
      case 'substring':
        final argList = _splitTopLevelArgs(args);
        if (argList.length == 1) return '$receiver.substr(${argList[0].trim()})';
        return '$receiver.substr(${argList[0].trim()}, ${argList[1].trim()} - ${argList[0].trim()})';
      case 'trim': return 'string_trim($receiver)';
      case 'toLowerCase': return 'string_toLower($receiver)';
      case 'toUpperCase': return 'string_toUpper($receiver)';
      case 'split':
        final arg = _splitTopLevelArgs(args).first.trim();
        return 'string_split($receiver, $arg)';
      case 'replaceAll':
        final argList = _splitTopLevelArgs(args);
        return 'string_replaceAll($receiver, ${argList[0].trim()}, ${argList[1].trim()})';
      case 'replaceFirst':
        final argList = _splitTopLevelArgs(args);
        final from = argList[0].trim();
        final to = argList[1].trim();
        final start = argList.length > 2 ? argList[2].trim() : '0';
        return 'string_replaceFirst($receiver, $from, $to, $start)';
      case 'replaceRange':
        final argList = _splitTopLevelArgs(args);
        return 'string_replaceRange($receiver, ${argList[0].trim()}, ${argList[1].trim()}, ${argList[2].trim()})';
      case 'padLeft':
        final argList = _splitTopLevelArgs(args);
        final width = argList[0].trim();
        final padding = argList.length > 1 ? argList[1].trim() : 'string(" ")';
        return 'string_padLeft($receiver, $width, $padding)';
      case 'padRight':
        final argList = _splitTopLevelArgs(args);
        final width = argList[0].trim();
        final padding = argList.length > 1 ? argList[1].trim() : 'string(" ")';
        return 'string_padRight($receiver, $width, $padding)';
      case 'trimLeft':
        return 'string_trimLeft($receiver)';
      case 'trimRight':
        return 'string_trimRight($receiver)';
      case 'lastIndexOf':
        final argList = _splitTopLevelArgs(args);
        final pattern = argList[0].trim();
        final start = argList.length > 1 ? argList[1].trim() : 'static_cast<int64_t>($receiver.size()) - 1';
        return 'string_lastIndexOf($receiver, $pattern, $start)';
      case 'codeUnitAt':
        final arg = _splitTopLevelArgs(args).first.trim();
        return 'string_codeUnitAt($receiver, $arg)';
      case 'hashCode':
        return 'static_cast<int64_t>(std::hash<string>{}($receiver))';
      case 'compareTo':
        final arg = _splitTopLevelArgs(args).first.trim();
        return 'static_cast<int64_t>($receiver.compare($arg))';
      default:
        return null;
    }
  }

  String _emitCppStaticInvocation(StaticInvocation expr) {
    final Member? target = expr.target;
    if (target == null) return '/* null target */';

    // 处理 _GrowableList (Dart 内部列表实现) → List
    if (target.enclosingClass != null && target.enclosingClass!.name == '_GrowableList') {
      final typeArgs = expr.arguments.types;
      final name = target.name.text;

      // 辅助函数：获取列表元素类型，优先使用外层泛型构造函数期望的类型
      String resolveListElementType() {
        if (typeArgs.isNotEmpty) {
          final typeArg = _cppType(typeArgs.first);
          if (typeArg == 'AnyGC*' && _expectedCollectionElementType != null) {
            return _expectedCollectionElementType!;
          }
          return typeArg;
        }
        if (_expectedCollectionElementType != null) {
          return _expectedCollectionElementType!;
        }
        return 'AnyGC*';
      }

      // 处理 _literal* 系列 (列表字面量)
      if (name.startsWith('_literal')) {
        var typeArg = resolveListElementType();
        final rawElems = expr.arguments.positional.toList();
        final emittedElems = rawElems.map((e) => _emitCppExpr(e)).toList();
        typeArg = _correctListInnerType(typeArg, emittedElems);
        final elements = emittedElems.asMap().entries.map((entry) {
          return _coerceListElemToType(entry.value, typeArg, rawElems[entry.key]);
        }).join(', ');
        if (emitC) {
          final n = rawElems.length;
          if (n == 0) return 'dlist_new()';
          final wrapped = emittedElems.map((e) => _dvalElem(e, typeArg)).join(', ');
          return 'dlist_of($n, (DVal[]){$wrapped})';
        }
        return 'GC::allocateLocal(new List<$typeArg>({$elements}))';
      }

      // 处理空构造函数
      if (name.isEmpty) {
        final typeArg = resolveListElementType();
        if (emitC) return 'dlist_new()';
        return 'GC::allocateLocal(new List<$typeArg>())';
      }
    }

    // 检查是否是 print
    if (target.name.text == 'print') {
      final arg = expr.arguments.positional.isNotEmpty
          ? _emitCppExpr(expr.arguments.positional.first)
          : '""';
      return 'dart_print($arg)';
    }

    // identical(a, b) → (a == b)
    if (target.name.text == 'identical' && expr.arguments.positional.length == 2) {
      final a = _emitCppExpr(expr.arguments.positional[0]);
      final b = _emitCppExpr(expr.arguments.positional[1]);
      return '($a == $b)';
    }

    // RegExp 构造函数 → RegExp 堆对象（正则语义，见 string_replaceAll/split 重载）
    if (target.enclosingClass != null && target.enclosingClass!.name == 'RegExp') {
      return _emitRegExpCtor(expr.arguments);
    }

    // 检查是否是 sm_await (异步等待运行时函数)
    if (target.name.text == 'sm_await') {
      final arg = expr.arguments.positional.isNotEmpty
          ? _emitCppExpr(expr.arguments.positional.first)
          : 'nullptr';
      // 从类型参数推断返回类型
      String resultType = 'AnyGC*';
      if (expr.arguments.types.isNotEmpty) {
        resultType = _cppType(expr.arguments.types.first);
      }
      // void → int: Promise<void> 已移除，void 默认更改为 int
      if (resultType == 'void') resultType = 'int';
      // sm_await<T> returns T, so no conversion needed
      // When T is AnyGC*, primitive args need boxing
      final boxedArg = resultType == 'AnyGC*' ? '_box($arg)' : arg;
      return 'sm_await<$resultType>($boxedArg)';
    }

    // 检查是否是构造函数
    if (target is Constructor) {
      final Class? enclosing = target.enclosingClass;
      if (enclosing != null) {
        return _emitCppConstructorCall(enclosing.name, target, expr.arguments);
      }
    }


    // 检查是否是集合类型的工厂构造函数或静态方法
    if (target is Procedure) {
      final enclosing = target.enclosingClass;
      if (enclosing != null) {
        final className = enclosing.name;
        final isCollection = (className == 'List' ||
                             className == 'Set' ||
                             className == 'Map');

        // 处理集合类型的 .of() 方法
        if (isCollection && target.name.text == 'of') {
          if (className == 'List') {
            if (expr.arguments.positional.length == 1) {
              final arg = expr.arguments.positional.first;
              if (arg is ListLiteral) {
                // List.of([list_literal]) - extract elements directly
                // Set expected map types if element type is a map
                String? savedMapKeyType, savedMapValueType;
                if (expr.arguments.types.isNotEmpty) {
                  final elemDartType = expr.arguments.types.first;
                  if (elemDartType is InterfaceType &&
                      (elemDartType.classNode.name == 'Map' || elemDartType.classNode.name == 'Map') &&
                      elemDartType.typeArguments.length >= 2) {
                    savedMapKeyType = _expectedMapKeyType;
                    savedMapValueType = _expectedMapValueType;
                    _expectedMapKeyType = _cppType(elemDartType.typeArguments[0]);
                    _expectedMapValueType = _cppType(elemDartType.typeArguments[1]);
                  }
                }
                final typeArg = expr.arguments.types.isNotEmpty
                    ? _cppType(expr.arguments.types.first)
                    : 'AnyGC*';
                final rawElems = arg.expressions.toList();
                final emittedElems = rawElems.map((e) => _emitCppExpr(e)).toList();
                final correctedTypeArg =
                    _correctListInnerType(typeArg, emittedElems);
                final elements = emittedElems.asMap().entries.map((entry) {
                  return _coerceListElemToType(entry.value, correctedTypeArg, rawElems[entry.key]);
                }).join(', ');
                // Restore expected map types
                if (savedMapKeyType != null || savedMapValueType != null) {
                  _expectedMapKeyType = savedMapKeyType;
                  _expectedMapValueType = savedMapValueType;
                }
                return 'GC::allocateLocal(new List<$correctedTypeArg>({$elements}))';
              } else if (arg is StaticInvocation) {
                // List.of(List<int>({1, 2, 3, 4, 5})) - the inner List is already created
                // Use List::from() to copy elements from the source
                final innerExpr = _emitCppExpr(arg);
                if (expr.arguments.types.isNotEmpty) {
                  final typeArg = _cppType(expr.arguments.types.first);
                  return 'List<$typeArg>::from($innerExpr)';
                }
                return 'List<AnyGC*>::from($innerExpr)';
              } else if (arg is ConstructorInvocation) {
                // Handle constructor invocations (e.g., _GrowableList._literal)
                final innerExpr = _emitCppExpr(arg);
                if (expr.arguments.types.isNotEmpty) {
                  final typeArg = _cppType(expr.arguments.types.first);
                  return 'List<$typeArg>::from($innerExpr)';
                }
                return 'List<AnyGC*>::from($innerExpr)';
              } else {
                // List.of(other_list) - need to copy elements
                final listExpr = _emitCppExpr(arg);
                if (expr.arguments.types.isNotEmpty) {
                  final typeArg = _cppType(expr.arguments.types.first);
                  // If the inner expression is already a List pointer, use ::from()
                  if (listExpr.startsWith('GC::allocateLocal(new List')) {
                    return 'List<$typeArg>::from($listExpr)';
                  }
                  // Create a new List and copy from the source
                  return 'listCopiedFrom<$typeArg>($listExpr)';
                }
                if (listExpr.startsWith('GC::allocateLocal(new List')) {
                  return 'List<AnyGC*>::from($listExpr)';
                }
                return 'listCopiedFrom<AnyGC*>($listExpr)';
              }
            }
          } else if (className == 'Set') {
            if (expr.arguments.positional.length == 1) {
              final arg = expr.arguments.positional.first;
              if (arg is ListLiteral) {
                final typeArg = expr.arguments.types.isNotEmpty
                    ? _cppType(expr.arguments.types.first)
                    : 'AnyGC*';
                final rawElems = arg.expressions.toList();
                final emittedElems = rawElems.map((e) => _emitCppExpr(e)).toList();
                final correctedTypeArg =
                    _correctListInnerType(typeArg, emittedElems);
                final elements = emittedElems.asMap().entries.map((entry) {
                  return _coerceListElemToType(entry.value, correctedTypeArg, rawElems[entry.key]);
                }).join(', ');
                return 'GC::allocateLocal(new Set<$correctedTypeArg>({$elements}))';
              } else if (arg is StaticInvocation) {
                // Set.of(List<int>({1, 2, 3})) - need to convert List to Set
                final listExpr = _emitCppExpr(arg);
                if (expr.arguments.types.isNotEmpty) {
                  final typeArg = _cppType(expr.arguments.types.first);
                  return 'setCopiedFrom<$typeArg>($listExpr)';
                }
                return 'setCopiedFrom<AnyGC*>($listExpr)';
              } else {
                final listExpr = _emitCppExpr(arg);
                if (expr.arguments.types.isNotEmpty) {
                  final typeArg = _cppType(expr.arguments.types.first);
                  return 'setCopiedFrom<$typeArg>($listExpr)';
                }
                return 'setCopiedFrom<AnyGC*>($listExpr)';
              }
            }
          }
          // 处理 Map.of(map_expr) — 类型转换（copy or cast）
          if (className == 'Map') {
            if (expr.arguments.positional.length == 1) {
              // Set expected map types before emitting the argument
              String? savedMapKeyType, savedMapValueType;
              if (expr.arguments.types.length >= 2) {
                savedMapKeyType = _expectedMapKeyType;
                savedMapValueType = _expectedMapValueType;
                _expectedMapKeyType = _cppType(expr.arguments.types[0]);
                _expectedMapValueType = _cppType(expr.arguments.types[1]);
              }
              final innerExpr = _emitCppExpr(expr.arguments.positional.first);
              // Restore expected map types
              if (savedMapKeyType != null || savedMapValueType != null) {
                _expectedMapKeyType = savedMapKeyType;
                _expectedMapValueType = savedMapValueType;
              }
              // Map<K,V>.of(expr) → static_cast to Map<K,V>*
              if (expr.arguments.types.length >= 2) {
                final keyType = _cppType(expr.arguments.types[0]);
                final valType = _cppType(expr.arguments.types[1]);
                // If the inner expression is a map literal, it was already generated with the right type
                if (expr.arguments.positional.first is MapLiteral) {
                  return innerExpr;
                }
                // Otherwise cast: AnyGC* → Map<K,V>* or reinterpret_cast
                if (_isAnyGCPtrExpr(innerExpr) || innerExpr.startsWith('(*(*')) {
                  return 'static_cast<Map<$keyType, $valType>*>($innerExpr)';
                }
                if (innerExpr.startsWith('_box(') || _isAnyPtrResult(innerExpr)) {
                  return 'static_cast<Map<$keyType, $valType>*>($innerExpr)';
                }
                return 'static_cast<Map<$keyType, $valType>*>($innerExpr)';
              }
              return innerExpr;
            }
          }
        }

        // 处理集合类型的默认构造函数
        // 检查是否是默认构造函数（空名称、'new'、'_new'、'#new' 等）
        final isDefaultCtor = target.name.text.isEmpty ||
                               target.name.text == '_new' ||
                               target.name.text == 'new' ||
                               target.name.text == '#new' ||
                               target.name.text == '';
        if (isCollection && isDefaultCtor) {
          if (className == 'List') {
            if (expr.arguments.positional.isEmpty && expr.arguments.named.isEmpty) {
              if (expr.arguments.types.isNotEmpty) {
                final typeArg = _cppType(expr.arguments.types.first);
                return 'GC::allocateLocal(new List<$typeArg>())';
              }
              return 'GC::allocateLocal(new List<AnyGC*>())';
            }
          } else if (className == 'Set') {
            if (expr.arguments.positional.isEmpty && expr.arguments.named.isEmpty) {
              if (expr.arguments.types.isNotEmpty) {
                final typeArg = _cppType(expr.arguments.types.first);
                return 'GC::allocateLocal(new Set<$typeArg>())';
              }
              return 'GC::allocateLocal(new Set<AnyGC*>())';
            }
          } else if (className == 'Map') {
            if (expr.arguments.positional.isEmpty && expr.arguments.named.isEmpty) {
              if (expr.arguments.types.length >= 2) {
                final keyType = _cppType(expr.arguments.types[0]);
                final valueType = _cppType(expr.arguments.types[1]);
                return 'GC::allocateLocal(new Map<$keyType, $valueType>())';
              }
              return 'GC::allocateLocal(new Map<AnyGC*, AnyGC*>())';
            }
          }
        }
      }
    }

    // Future/Promise 静态方法映射
    if (target is Procedure) {
      final enclosing = target.enclosingClass;
      // 运行时 Promise 类的工厂：与 lowered.h 的 promise_* 对齐
      if (enclosing != null && enclosing.name == 'Promise') {
        final methodName = target.name.text;
        final args = expr.arguments.positional.map((e) => _emitCppExpr(e)).join(', ');
        final typeArgs = expr.arguments.types;
        final typeArg = typeArgs.isNotEmpty ? _cppType(typeArgs.first) : 'AnyGC*';
        final safeTypeArg = _isCppTypeParameter(typeArg) ? 'AnyGC*' : typeArg;
        if (methodName == 'value') {
          return 'promise_value<$safeTypeArg>($args)';
        }
        if (methodName == 'delayed') {
          return 'promise_delayed<$safeTypeArg>($args)';
        }
        if (methodName == 'error' || methodName == 'rejected') {
          return 'Promise<$safeTypeArg>::rejected($args)';
        }
      }
      if (enclosing != null && (enclosing.name == 'Future' || enclosing.name == '_Future')) {
        final methodName = target.name.text;
        final args = expr.arguments.positional.map((e) => _emitCppExpr(e)).join(', ');
        final typeArgs = expr.arguments.types;
        final typeArg = typeArgs.isNotEmpty ? _cppType(typeArgs.first) : 'AnyGC*';
        final safeTypeArg = _isCppTypeParameter(typeArg) ? 'AnyGC*' : typeArg;

        if (methodName == 'delayed') {
          // Future.delayed(Duration, [computation]) → promise_delayed(ticks, computation)
          // 参数1: Duration → ticks (1 tick = 10ms)
          // 参数2: 可选的 computation，默认为返回 null
          final argList = expr.arguments.positional;
          String ticksExpr;
          String computationExpr;

          if (argList.isNotEmpty) {
            // 尝试从 Duration 提取 ticks
            final durExpr = argList[0];
            if (durExpr is ConstructorInvocation &&
                (durExpr.target.enclosingClass.name == 'Duration' ||
                 durExpr.target.enclosingClass.name == 'DurationValue')) {
              // 提取 Duration 各分量的毫秒数：字面量在编译期折叠，
              // 非常量表达式生成运行时换算（duration_ticks）
              int? literalMs;
              final msExprs = <String>[];
              void addComponent(String name, Expression value) {
                const factors = {
                  'days': 86400000,
                  'hours': 3600000,
                  'minutes': 60000,
                  'seconds': 1000,
                  'milliseconds': 1,
                };
                final factor = factors[name];
                if (factor == null) return; // microseconds 等不足 1ms 的分量忽略
                if (value is IntLiteral) {
                  literalMs = (literalMs ?? 0) + value.value * factor;
                } else {
                  final e = _emitCppExpr(value);
                  msExprs.add(factor == 1 ? e : '(($e) * $factor)');
                }
              }
              for (final named in durExpr.arguments.named) {
                addComponent(named.name, named.value);
              }
              if (durExpr.arguments.positional.isNotEmpty) {
                addComponent('milliseconds', durExpr.arguments.positional[0]);
              }
              if (msExprs.isEmpty) {
                final ms = literalMs ?? 0;
                final ticks = (ms / 10).ceil().clamp(1, 100000);
                ticksExpr = '$ticks';
              } else {
                if (literalMs != null && literalMs != 0) msExprs.add('$literalMs');
                ticksExpr = 'duration_ticks(${msExprs.join(' + ')})';
              }
            } else {
              // 通用情况：使用表达式的 inMilliseconds 换算 ticks（Duration* 指针语义）
              final durCpp = _emitCppExpr(durExpr);
              ticksExpr = 'duration_ticks(($durCpp)->inMilliseconds())';
            }
          } else {
            ticksExpr = '1';
          }

          if (argList.length >= 2) {
            computationExpr = _emitCppExpr(argList[1]);
          } else {
            computationExpr = 'nullptr';
          }

          return 'promise_delayed<$safeTypeArg>($ticksExpr, $computationExpr)';
        }
        if (methodName == 'value') {
          return 'Promise<$safeTypeArg>::resolved($args)';
        }
        if (methodName == 'error' || methodName == 'rejected') {
          return 'Promise<$safeTypeArg>::rejected($args)';
        }
      }
    }

    // 处理基本类型的静态方法（如 int.parse, double.parse）
    if (target is Procedure && target.enclosingClass != null) {
      final className = target.enclosingClass!.name;
      final methodName = target.name.text;

      if (className == 'int' && methodName == 'parse') {
        final arg = expr.arguments.positional.isNotEmpty
            ? _emitCppExpr(expr.arguments.positional.first)
            : '""';
        return 'string_toInt($arg)';
      }
      if (className == 'double' && methodName == 'parse') {
        final arg = expr.arguments.positional.isNotEmpty
            ? _emitCppExpr(expr.arguments.positional.first)
            : '""';
        return 'string_toDouble($arg)';
      }
      // Handle List.from, Set.from, Map.from static methods
      if ((className == 'List') && methodName == 'from') {
        String? savedExpectedType;
        if (expr.arguments.types.isNotEmpty) {
          savedExpectedType = _expectedCollectionElementType;
          _expectedCollectionElementType = _cppType(expr.arguments.types.first);
        }
        final arg = expr.arguments.positional.isNotEmpty
            ? _emitCppExpr(expr.arguments.positional.first)
            : 'nullptr';
        if (savedExpectedType != null) {
          _expectedCollectionElementType = savedExpectedType;
        }
        if (expr.arguments.types.isNotEmpty) {
          final typeArg = _cppType(expr.arguments.types.first);
          return 'List<$typeArg>::from($arg)';
        }
        return 'List<AnyGC*>::from($arg)';
      }
      if ((className == 'Set') && methodName == 'from') {
        String? savedExpectedType;
        if (expr.arguments.types.isNotEmpty) {
          savedExpectedType = _expectedCollectionElementType;
          _expectedCollectionElementType = _cppType(expr.arguments.types.first);
        }
        final arg = expr.arguments.positional.isNotEmpty
            ? _emitCppExpr(expr.arguments.positional.first)
            : 'nullptr';
        if (savedExpectedType != null) {
          _expectedCollectionElementType = savedExpectedType;
        }
        if (expr.arguments.types.isNotEmpty) {
          final typeArg = _cppType(expr.arguments.types.first);
          return 'Set<$typeArg>::from($arg)';
        }
        return 'Set<AnyGC*>::from($arg)';
      }
      if ((className == 'Map') && methodName == 'from') {
        final arg = expr.arguments.positional.isNotEmpty
            ? _emitCppExpr(expr.arguments.positional.first)
            : 'nullptr';
        if (expr.arguments.types.length >= 2) {
          final keyType = _cppType(expr.arguments.types[0]);
          final valType = _cppType(expr.arguments.types[1]);
          return 'Map<$keyType, $valType>::from($arg)';
        }
        return 'Map<AnyGC*, AnyGC*>::from($arg)';
      }
      // Handle String.fromCharCode(code) / String.fromCharCodes(list)
      if (className == 'String' && methodName == 'fromCharCode') {
        final arg = _emitCppExpr(expr.arguments.positional.first);
        return 'string_fromCharCode($arg)';
      }
      if (className == 'String' && methodName == 'fromCharCodes') {
        final arg = _emitCppExpr(expr.arguments.positional.first);
        return 'string_fromCharCodes($arg)';
      }
      // Handle List.filled(count, value) → create List with count copies of value
      if ((className == 'List') && methodName == 'filled') {
        final args = expr.arguments.positional;
        if (args.length >= 2) {
          final countExpr = _emitCppExpr(args[0]);
          final valueExpr = _emitCppExpr(args[1]);
          final typeArg = expr.arguments.types.isNotEmpty
              ? _cppType(expr.arguments.types.first)
              : 'AnyGC*';
          return 'list_filled<$typeArg>($countExpr, $valueExpr)';
        }
      }
      // Handle List.generate(count, generator) → create List by calling generator for each index
      if ((className == 'List') && methodName == 'generate') {
        final args = expr.arguments.positional;
        if (args.length >= 2) {
          final countExpr = _emitCppExpr(args[0]);
          final genExpr = _emitCppExpr(args[1]);
          final typeArg = expr.arguments.types.isNotEmpty
              ? _cppType(expr.arguments.types.first)
              : 'AnyGC*';
          return 'list_generated<$typeArg>($countExpr, $genExpr)';
        }
      }
    }

    // 处理运行时类的静态方法（如 List.filled, List.generate）
    // 这些方法可能没有 enclosingClass（因为是 C++ 运行时类）
    final funcNameLower = target.name.text.toLowerCase();
    if (funcNameLower == 'filled' && expr.arguments.positional.length >= 2) {
      final countExpr = _emitCppExpr(expr.arguments.positional[0]);
      final valueExpr = _emitCppExpr(expr.arguments.positional[1]);
      final typeArg = expr.arguments.types.isNotEmpty
          ? _cppType(expr.arguments.types.first)
          : 'AnyGC*';
      return 'list_filled<$typeArg>($countExpr, $valueExpr)';
    }
    if (funcNameLower == 'generate' && expr.arguments.positional.length >= 2) {
      final countExpr = _emitCppExpr(expr.arguments.positional[0]);
      final genExpr = _emitCppExpr(expr.arguments.positional[1]);
      final typeArg = expr.arguments.types.isNotEmpty
          ? _cppType(expr.arguments.types.first)
          : 'AnyGC*';
      return 'list_generated<$typeArg>($countExpr, $genExpr)';
    }

    var funcName = _cleanName(target.name.text);
    // 对参数进行类型转换（AnyGC* 装箱 + nullptr 转换 + 命名参数映射）
    FunctionNode? targetFunc;
    if (target is Procedure) targetFunc = target.function;
    else if (target is Constructor) targetFunc = target.function;
    final argExprs = <String>[];
    // 处理位置参数
    for (var i = 0; i < expr.arguments.positional.length; i++) {
      var argStr = _emitCppExpr(expr.arguments.positional[i]);
      if (targetFunc != null && i < targetFunc.positionalParameters.length) {
        final paramDartType = targetFunc.positionalParameters[i].type;
        // 解析类型参数：如果函数有类型参数且调用提供了类型实参，则解析
        String paramCppType;
        if (targetFunc.typeParameters.isNotEmpty && expr.arguments.types.isNotEmpty) {
          paramCppType = _resolveTypeParamInType(paramDartType, targetFunc.typeParameters, expr.arguments.types);
        } else {
          paramCppType = _cppType(paramDartType);
        }
        if (paramCppType == 'AnyGC*') {
          argStr = _cppMaybeBoxForAnyGC(argStr, expr.arguments.positional[i]);
        } else if (paramCppType.endsWith('*') && paramCppType != 'AnyGC*' &&
                   (argStr.contains('static_cast<AnyGC*>') || _isAnyGCPtrExpr(argStr) ||
                    argStr.contains('-> AnyGC*'))) {
          // 参数期望具体指针类型但实参是 AnyGC*，需要 static_cast
          argStr = 'static_cast<$paramCppType>($argStr)';
        } else {
          argStr = _convertNullToType(argStr, paramCppType);
        }
      }
      argExprs.add(argStr);
    }
    if (emitC && targetFunc != null) {
      for (var i = expr.arguments.positional.length;
          i < targetFunc.positionalParameters.length;
          i++) {
        final p = targetFunc.positionalParameters[i];
        final ty = _cppType(p.type);
        argExprs.add(p.initializer != null
            ? _convertNullToType(_emitCppExpr(p.initializer!), ty)
            : _cppDefaultValue(ty));
      }
    }
    // 处理命名参数：映射到位置参数顺序
    if (targetFunc != null && targetFunc.namedParameters.isNotEmpty) {
      // 构建命名参数映射
      final namedArgMap = <String, Expression>{};
      for (final named in expr.arguments.named) {
        namedArgMap[named.name] = named.value;
      }
      // 按函数定义的命名参数顺序填充
      for (final param in targetFunc.namedParameters) {
        final paramName = param.name ?? '';
        final paramCppType = _cppType(param.type);
        if (namedArgMap.containsKey(paramName)) {
          // 设置期望的集合/映射类型（供字面量发射使用）
          String? savedMapKeyType, savedMapValueType, savedCollElemType;
          final paramDartType = param.type;
          if (paramDartType is InterfaceType) {
            final clsName = paramDartType.classNode.name;
            if ((clsName == 'Map') && paramDartType.typeArguments.length >= 2) {
              savedMapKeyType = _expectedMapKeyType;
              savedMapValueType = _expectedMapValueType;
              _expectedMapKeyType = _cppType(paramDartType.typeArguments[0]);
              _expectedMapValueType = _cppType(paramDartType.typeArguments[1]);
            }
            if ((clsName == 'List' || clsName == 'Set') && paramDartType.typeArguments.isNotEmpty) {
              savedCollElemType = _expectedCollectionElementType;
              _expectedCollectionElementType = _cppType(paramDartType.typeArguments[0]);
            }
          }
          var argStr = _emitCppExpr(namedArgMap[paramName]!);
          // 恢复期望的类型
          if (savedMapKeyType != null || savedMapValueType != null) {
            _expectedMapKeyType = savedMapKeyType;
            _expectedMapValueType = savedMapValueType;
          }
          if (savedCollElemType != null) {
            _expectedCollectionElementType = savedCollElemType;
          }
          if (paramCppType == 'AnyGC*') {
            argStr = _cppMaybeBoxForAnyGC(argStr, namedArgMap[paramName]!);
          } else {
            argStr = _convertNullToType(argStr, paramCppType);
          }
          argExprs.add(argStr);
        } else if (param.initializer != null) {
          // 调用方未提供该命名参数，使用 Dart 默认值
          var defaultStr = _emitCppExpr(param.initializer!);
          defaultStr = _convertNullToType(defaultStr, paramCppType);
          argExprs.add(defaultStr);
        } else if (emitC) {
          argExprs.add(_cppDefaultValue(paramCppType));
        }
      }
    }
    final args = argExprs.join(', ');
    var nameAlreadyQualified = false;

    // 处理合成/空名称的静态调用（如 lowered 构造函数辅助函数）
    final _isUnnamedCtor = (funcName == '_unnamed' && target.name.text.isEmpty) ||
                           (funcName == '_' && target.name.text == '_' && target is Procedure && target.isFactory);
    if (_isUnnamedCtor && target.enclosingClass != null) {
      final encClassName = target.enclosingClass!.name;
      // Exception 特殊处理：直接生成 DartException
      if (encClassName == 'Exception' || encClassName == 'ExceptionValue') {
        // 从 StringBox 中提取字符串值
        final boxMatch = RegExp(r'GC::allocateLocal\(new StringBox\((.+)\)\)$').firstMatch(args);
        if (boxMatch != null) {
          return 'DartException(${boxMatch.group(1)})';
        }
        return 'DartException($args)';
      }
      // MapEntry/MapEntry 特殊处理
      if (encClassName == 'MapEntry' || encClassName == 'MapEntry') {
        final posArgs = argExprs;
        String keyType = 'string';
        String valType = 'AnyGC*';
        if (expr.arguments.types.length >= 2) {
          keyType = _cppType(expr.arguments.types[0]);
          valType = _cppType(expr.arguments.types[1]);
        }
        final keyExpr = posArgs.isNotEmpty ? posArgs[0] : '""';
        String valExpr = posArgs.length > 1 ? posArgs[1] : 'nullptr';
        if (valType == 'AnyGC*' && expr.arguments.positional.length > 1) {
          valExpr = _cppMaybeBoxForAnyGC(valExpr, expr.arguments.positional[1]);
        }
        return 'GC::allocateLocal(new MapEntry<$keyType, $valType>($keyExpr, $valExpr))';
      }
      funcName = '${_cleanName(encClassName)}_new';
      nameAlreadyQualified = true;
    }

    // 静态方法调用：加上类名前缀（如 MathUtils.factorial → MathUtils_factorial）
    if (!nameAlreadyQualified && target is Procedure && target.enclosingClass != null) {
      final encClassName = _cleanName(target.enclosingClass!.name);
      // 跳过 SDK 内置类的静态方法（已特殊处理的除外）
      final isUserClass = _userClasses.contains(target.enclosingClass!.name);
      if (isUserClass) {
        if (target.isFactory) {
          // 工厂构造函数：ClassName_new_name
          funcName = '${encClassName}_new_$funcName';
        } else if (target.isGetter) {
          // getter：ClassName_get_name
          funcName = '${encClassName}_get_$funcName';
        } else if (target.isSetter) {
          // setter：ClassName_set_name
          funcName = '${encClassName}_set_$funcName';
        } else {
          funcName = '${encClassName}_$funcName';
        }
      }
    }

    // 添加显式模板参数（当函数有类型参数且调用提供了类型实参时）
    String templateArgs = '';
    if (expr.arguments.types.isNotEmpty) {
      final targetHasTypeParams = (target is Procedure && target.function.typeParameters.isNotEmpty) ||
                                  (target is Constructor && target.function.typeParameters.isNotEmpty);
      if (targetHasTypeParams) {
        // 检查是否有类型参数解析为 AnyGC*（如 Comparable, Object 等接口类型）
        // 如果所有类型参数都是 AnyGC*，让 C++ 从函数参数推断类型
        final cppTypeArgsList = expr.arguments.types.map((t) => _cppType(t)).toList();
        final allAnyGC = cppTypeArgsList.every((t) => t == 'AnyGC*');
        if (!allAnyGC) {
          templateArgs = '<${cppTypeArgsList.join(', ')}>';
        }
      }
    }

    // Catch-all for collection .from() factory methods that weren't caught earlier
    // (e.g., when enclosingClass name doesn't match expected patterns)
    if (funcName == 'from' && target.enclosingClass != null) {
      final encName = target.enclosingClass!.name;
      if (encName == 'Map' || encName == '_Map' ||
          encName == '_InternalLinkedHashMap' || encName == 'LinkedHashMap' ||
          encName == '_LinkedHashMap') {
        if (expr.arguments.types.length >= 2) {
          final keyType = _cppType(expr.arguments.types[0]);
          final valType = _cppType(expr.arguments.types[1]);
          return 'Map<$keyType, $valType>::from($args)';
        }
        return 'Map<AnyGC*, AnyGC*>::from($args)';
      }
      if (encName == 'List' || encName == '_GrowableList') {
        if (expr.arguments.types.isNotEmpty) {
          final typeArg = _cppType(expr.arguments.types.first);
          return 'List<$typeArg>::from($args)';
        }
        return 'List<AnyGC*>::from($args)';
      }
      if (encName == 'Set') {
        if (expr.arguments.types.isNotEmpty) {
          final typeArg = _cppType(expr.arguments.types.first);
          return 'Set<$typeArg>::from($args)';
        }
        return 'Set<AnyGC*>::from($args)';
      }
    }

    return '$funcName$templateArgs($args)';
  }

  String _emitCppConstructorInvocation(ConstructorInvocation expr) {
    return _emitCppConstructorCall(expr.target.enclosingClass.name, expr.target, expr.arguments);
  }

  /// RegExp 构造 → GC::allocateLocal(new RegExp(pattern, multiLine, caseSensitive, unicode, dotAll))
  String _emitRegExpCtor(Arguments args) {
    final pattern = args.positional.isNotEmpty
        ? _emitCppExpr(args.positional.first)
        : 'string("")';
    final flags = <String, String>{
      'multiLine': 'false',
      'caseSensitive': 'true',
      'unicode': 'false',
      'dotAll': 'false',
    };
    for (final named in args.named) {
      if (flags.containsKey(named.name)) {
        flags[named.name] = _emitCppExpr(named.value);
      }
    }
    return 'GC::allocateLocal(new RegExp($pattern, ${flags['multiLine']}, ${flags['caseSensitive']}, ${flags['unicode']}, ${flags['dotAll']}))';
  }

  String _emitCppConstructorCall(String className, Constructor ctor, Arguments args) {
    // RegExp 构造函数 → RegExp 堆对象（正则语义）
    if (className == 'RegExp') {
      return _emitRegExpCtor(args);
    }

    // 处理 _GrowableList (Dart 内部列表实现) → List
    if (className == '_GrowableList') {
      final ctorName = ctor.name.text;
      final typeArgs = args.types;

      // 辅助函数：获取列表元素类型，优先使用外层泛型构造函数期望的类型
      String resolveListElementType() {
        if (typeArgs.isNotEmpty) {
          final typeArg = _cppType(typeArgs.first);
          // 如果类型参数映射到 AnyGC* 且有外层期望的类型，使用期望的类型
          if (typeArg == 'AnyGC*' && _expectedCollectionElementType != null) {
            return _expectedCollectionElementType!;
          }
          return typeArg;
        }
        if (_expectedCollectionElementType != null) {
          return _expectedCollectionElementType!;
        }
        return 'AnyGC*';
      }

      // 处理 _literal* 系列 (列表字面量)
      if (ctorName.startsWith('_literal')) {
        final typeArg = resolveListElementType();
        final rawElems = args.positional.toList();
        final emittedElems = rawElems.map((e) => _emitCppExpr(e)).toList();
        final correctedTypeArg = _correctListInnerType(typeArg, emittedElems);
        final elements = emittedElems.asMap().entries.map((entry) {
          return _coerceListElemToType(
              entry.value, correctedTypeArg, rawElems[entry.key]);
        }).join(', ');
        return 'GC::allocateLocal(new List<$correctedTypeArg>({$elements}))';
      }

      // 处理空构造函数
      if (ctorName.isEmpty) {
        final typeArg = resolveListElementType();
        return 'GC::allocateLocal(new List<$typeArg>())';
      }
    }

    // 处理内置类型的构造函数
    if (className == 'ArgumentError' || className == 'ArgumentErrorValue') {
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      return 'DartArgumentError(${_extractStringFromBox(callArgs)})';
    }
    if (className == 'Exception' || className == 'ExceptionValue') {
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      return 'DartException(${_extractStringFromBox(callArgs)})';
    }
    if (className == 'StateError' || className == 'StateErrorValue') {
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      return 'DartStateError(${_extractStringFromBox(callArgs)})';
    }
    if (className == 'RangeError' || className == 'RangeErrorValue') {
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      return 'DartRangeError(${_extractStringFromBox(callArgs)})';
    }
    if (className == 'FormatException' || className == 'FormatExceptionValue') {
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      return 'DartFormatException(${_extractStringFromBox(callArgs)})';
    }
    if (className == 'UnsupportedError' || className == 'UnsupportedErrorValue') {
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      return 'DartUnsupportedError(${_extractStringFromBox(callArgs)})';
    }
    if (className == 'UnimplementedError' || className == 'UnimplementedErrorValue') {
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      return 'DartUnimplementedError(${_extractStringFromBox(callArgs)})';
    }
    if (className == 'ReachabilityError') {
      final msg = args.positional.isNotEmpty
          ? _emitCppExpr(args.positional.first)
          : 'string("")';
      return 'ReachabilityError{._msg = $msg}';
    }
    if (className == 'Duration' || className == 'DurationValue') {
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      if (args.named.isNotEmpty) {
        // 处理命名参数，转换为 Duration 的静态工厂（返回 GC 堆指针）
        for (final named in args.named) {
          final name = named.name;
          final value = _emitCppExpr(named.value);
          if (name == 'milliseconds') {
            return 'Duration::milliseconds($value)';
          } else if (name == 'seconds') {
            return 'Duration::seconds($value)';
          } else if (name == 'minutes') {
            return 'Duration::minutes($value)';
          } else if (name == 'hours') {
            return 'Duration::hours($value)';
          } else if (name == 'days') {
            return 'Duration::days($value)';
          } else if (name == 'microseconds') {
            return 'GC::allocateLocal(new Duration($value))';
          }
        }
      }
      return 'GC::allocateLocal(new Duration($callArgs))';
    }

    // 处理 DateTime 构造函数 → DateTime（指针语义）
    if (className == 'DateTime' || className == 'DateTimeValue') {
      final ctorName = ctor.name.text;
      if (ctorName == 'now') {
        return 'DateTime::now()';
      }
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      return 'GC::allocateLocal(new DateTime($callArgs))';
    }

    // 处理 MapEntry / MapEntry 构造函数
    if (className == 'MapEntry' || className == 'MapEntry') {
      final keyExpr = args.positional.length > 0 ? _emitCppExpr(args.positional[0]) : '""';
      final valExpr = args.positional.length > 1 ? _emitCppExpr(args.positional[1]) : 'nullptr';
      String keyType = 'string';
      String valType = 'AnyGC*';
      if (args.types.length >= 2) {
        keyType = _cppType(args.types[0]);
        valType = _cppType(args.types[1]);
      }
      // 对值进行装箱（如果目标是 AnyGC* 但值是基本类型）
      String boxedVal = valExpr;
      if (valType == 'AnyGC*' && args.positional.length > 1) {
        boxedVal = _cppMaybeBoxForAnyGC(valExpr, args.positional[1]);
      }
      return 'GC::allocateLocal(new MapEntry<$keyType, $valType>($keyExpr, $boxedVal))';
    }

    // 处理集合类型的构造函数
    if (className == 'List') {
      if (args.positional.isEmpty && args.named.isEmpty) {
        // 空列表：List<T>()
        if (args.types.isNotEmpty) {
          final typeArg = _cppType(args.types.first);
          return 'GC::allocateLocal(new List<$typeArg>())';
        }
        return 'GC::allocateLocal(new List<AnyGC*>())';
      }
      // 带参数的列表构造函数
      // 检查是否是 List.of([list_literal]) 模式
      if (args.positional.length == 1) {
        final arg = args.positional.first;
        if (arg is ListLiteral) {
          // Direct list literal
          // Set expected map types if element type is a map
          String? savedMapKeyType, savedMapValueType;
          if (args.types.isNotEmpty) {
            final elemDartType = args.types.first;
            if (elemDartType is InterfaceType &&
                (elemDartType.classNode.name == 'Map' || elemDartType.classNode.name == 'Map') &&
                elemDartType.typeArguments.length >= 2) {
              savedMapKeyType = _expectedMapKeyType;
              savedMapValueType = _expectedMapValueType;
              _expectedMapKeyType = _cppType(elemDartType.typeArguments[0]);
              _expectedMapValueType = _cppType(elemDartType.typeArguments[1]);
            }
          }
          final typeArg = args.types.isNotEmpty ? _cppType(args.types.first) : 'AnyGC*';
          final rawElems = arg.expressions.toList();
          final emittedElems = rawElems.map((e) => _emitCppExpr(e)).toList();
          final correctedTypeArg = _correctListInnerType(typeArg, emittedElems);
          final elements = emittedElems.asMap().entries.map((entry) {
            return _coerceListElemToType(entry.value, correctedTypeArg, rawElems[entry.key]);
          }).join(', ');
          // Restore expected map types
          if (savedMapKeyType != null || savedMapValueType != null) {
            _expectedMapKeyType = savedMapKeyType;
            _expectedMapValueType = savedMapValueType;
          }
          return 'GC::allocateLocal(new List<$correctedTypeArg>({$elements}))';
        } else if (arg is ConstructorInvocation) {
          // Handle _GrowableList._literal* (Dart lowers [1,2,3] to _GrowableList._literal3(1,2,3))
          final innerClassName = arg.target.enclosingClass.name;
          final innerCtorName = arg.target.name.text;
          if (innerClassName == '_GrowableList' && innerCtorName.startsWith('_literal')) {
            final typeArg = args.types.isNotEmpty ? _cppType(args.types.first) : 'AnyGC*';
            final rawElems = arg.arguments.positional.toList();
            final emittedElems = rawElems.map((e) => _emitCppExpr(e)).toList();
            final correctedTypeArg = _correctListInnerType(typeArg, emittedElems);
            final elements = emittedElems.asMap().entries.map((entry) {
              return _coerceListElemToType(entry.value, correctedTypeArg, rawElems[entry.key]);
            }).join(', ');
            return 'GC::allocateLocal(new List<$correctedTypeArg>({$elements}))';
          }
        } else if (arg is StaticInvocation) {
          // Check if it's a List creation (e.g., from List literal compilation)
          final target = arg.target;
          // Handle _GrowableList._literal* (Dart lowers [1,2,3] to _GrowableList._literal3(1,2,3))
          if (target is Procedure && target.enclosingClass != null) {
            final enclosingName = target.enclosingClass!.name;
            if (enclosingName == '_GrowableList' && target.name.text.startsWith('_literal')) {
              final typeArg = args.types.isNotEmpty ? _cppType(args.types.first) : 'AnyGC*';
              final rawElems = arg.arguments.positional.toList();
              final emittedElems = rawElems.map((e) => _emitCppExpr(e)).toList();
              final correctedTypeArg = _correctListInnerType(typeArg, emittedElems);
              final elements = emittedElems.asMap().entries.map((entry) {
                return _coerceListElemToType(entry.value, correctedTypeArg, rawElems[entry.key]);
              }).join(', ');
              return 'GC::allocateLocal(new List<$correctedTypeArg>({$elements}))';
            }
          }
          if (target is Constructor && target.enclosingClass != null &&
              (target.enclosingClass!.name == 'List' || target.enclosingClass!.name == 'List')) {
            // Extract the elements from the nested List creation
            if (arg.arguments.positional.length == 1 && arg.arguments.positional.first is ListLiteral) {
              final listLiteral = arg.arguments.positional.first as ListLiteral;
              final typeArg = args.types.isNotEmpty ? _cppType(args.types.first) : 'AnyGC*';
              final rawElems = listLiteral.expressions.toList();
              final emittedElems = rawElems.map((e) => _emitCppExpr(e)).toList();
              final correctedTypeArg = _correctListInnerType(typeArg, emittedElems);
              final elements = emittedElems.asMap().entries.map((entry) {
                return _coerceListElemToType(entry.value, correctedTypeArg, rawElems[entry.key]);
              }).join(', ');
              return 'GC::allocateLocal(new List<$correctedTypeArg>({$elements}))';
            }
          }
        }
      }
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      if (args.types.isNotEmpty) {
        final typeArg = _cppType(args.types.first);
        return 'GC::allocateLocal(new List<$typeArg>($callArgs))';
      }
      return 'GC::allocateLocal(new List<AnyGC*>($callArgs))';
    }

    if (className == 'Set' || className == '_Set') {
      if (args.positional.isEmpty && args.named.isEmpty) {
        // 空集合：Set<T>()
        if (args.types.isNotEmpty) {
          final typeArg = _cppType(args.types.first);
          return 'GC::allocateLocal(new Set<$typeArg>())';
        }
        return 'GC::allocateLocal(new Set<AnyGC*>())';
      }
      // 带参数的集合构造函数
      // 检查是否是 Set.of([list_literal]) 模式
      if (args.positional.length == 1) {
        final arg = args.positional.first;
        if (arg is ListLiteral) {
          final elements = arg.expressions.map((e) => _emitCppExpr(e)).join(', ');
          if (args.types.isNotEmpty) {
            final typeArg = _cppType(args.types.first);
            return 'GC::allocateLocal(new Set<$typeArg>({$elements}))';
          }
          return 'GC::allocateLocal(new Set<AnyGC*>({$elements}))';
        } else if (arg is ConstructorInvocation) {
          // Handle _GrowableList._literal* (Dart lowers [1,2,3] to _GrowableList._literal3(1,2,3))
          final innerClassName = arg.target.enclosingClass.name;
          final innerCtorName = arg.target.name.text;
          if (innerClassName == '_GrowableList' && innerCtorName.startsWith('_literal')) {
            final elements = arg.arguments.positional.map((e) => _emitCppExpr(e)).join(', ');
            if (args.types.isNotEmpty) {
              final typeArg = _cppType(args.types.first);
              return 'GC::allocateLocal(new Set<$typeArg>({$elements}))';
            }
            return 'GC::allocateLocal(new Set<AnyGC*>({$elements}))';
          }
        } else if (arg is StaticInvocation) {
          final target = arg.target;
          // Handle _GrowableList._literal* (Dart lowers [1,2,3] to _GrowableList._literal3(1,2,3))
          if (target is Procedure && target.enclosingClass != null) {
            final enclosingName = target.enclosingClass!.name;
            if (enclosingName == '_GrowableList' && target.name.text.startsWith('_literal')) {
              final elements = arg.arguments.positional.map((e) => _emitCppExpr(e)).join(', ');
              if (args.types.isNotEmpty) {
                final typeArg = _cppType(args.types.first);
                return 'GC::allocateLocal(new Set<$typeArg>({$elements}))';
              }
              return 'GC::allocateLocal(new Set<AnyGC*>({$elements}))';
            }
          }
          if (target is Constructor && target.enclosingClass != null &&
              (target.enclosingClass!.name == 'List' || target.enclosingClass!.name == 'List')) {
            if (arg.arguments.positional.length == 1 && arg.arguments.positional.first is ListLiteral) {
              final listLiteral = arg.arguments.positional.first as ListLiteral;
              final elements = listLiteral.expressions.map((e) => _emitCppExpr(e)).join(', ');
              if (args.types.isNotEmpty) {
                final typeArg = _cppType(args.types.first);
                return 'GC::allocateLocal(new Set<$typeArg>({$elements}))';
              }
              return 'GC::allocateLocal(new Set<AnyGC*>({$elements}))';
            }
          }
        }
      }
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      if (args.types.isNotEmpty) {
        final typeArg = _cppType(args.types.first);
        return 'GC::allocateLocal(new Set<$typeArg>($callArgs))';
      }
      return 'GC::allocateLocal(new Set<AnyGC*>($callArgs))';
    }

    if (className == 'Map') {
      // Handle Map.from(source) → Map<K,V>::from(source)
      final ctorName = ctor.name.text;
      if (ctorName == 'from' && args.positional.length == 1) {
        // Set expected map types before emitting the argument
        String? savedMapKeyType, savedMapValueType;
        if (args.types.length >= 2) {
          savedMapKeyType = _expectedMapKeyType;
          savedMapValueType = _expectedMapValueType;
          _expectedMapKeyType = _cppType(args.types[0]);
          _expectedMapValueType = _cppType(args.types[1]);
        }
        final argExpr = _emitCppExpr(args.positional.first);
        if (savedMapKeyType != null || savedMapValueType != null) {
          _expectedMapKeyType = savedMapKeyType;
          _expectedMapValueType = savedMapValueType;
        }
        if (args.types.length >= 2) {
          final keyType = _cppType(args.types[0]);
          final valueType = _cppType(args.types[1]);
          return 'Map<$keyType, $valueType>::from($argExpr)';
        }
        return 'Map<AnyGC*, AnyGC*>::from($argExpr)';
      }
      if (ctorName == 'of' && args.positional.length == 1) {
        // Set expected map types before emitting the argument
        String? savedMapKeyType, savedMapValueType;
        if (args.types.length >= 2) {
          savedMapKeyType = _expectedMapKeyType;
          savedMapValueType = _expectedMapValueType;
          _expectedMapKeyType = _cppType(args.types[0]);
          _expectedMapValueType = _cppType(args.types[1]);
        }
        final argExpr = _emitCppExpr(args.positional.first);
        if (savedMapKeyType != null || savedMapValueType != null) {
          _expectedMapKeyType = savedMapKeyType;
          _expectedMapValueType = savedMapValueType;
        }
        // If argument is a MapLiteral, it was already generated as the right type
        if (args.positional.first is MapLiteral) {
          return argExpr;
        }
        if (args.types.length >= 2) {
          final keyType = _cppType(args.types[0]);
          final valueType = _cppType(args.types[1]);
          return 'Map<$keyType, $valueType>::from($argExpr)';
        }
        return 'Map<AnyGC*, AnyGC*>::from($argExpr)';
      }
      if (args.positional.isEmpty && args.named.isEmpty) {
        // 空映射：Map<K, V>()
        if (args.types.length >= 2) {
          final keyType = _cppType(args.types[0]);
          final valueType = _cppType(args.types[1]);
          return 'GC::allocateLocal(new Map<$keyType, $valueType>())';
        }
        return 'GC::allocateLocal(new Map<AnyGC*, AnyGC*>())';
      }
      // 带参数的映射构造函数
      // 如果参数是 MapLiteral，设置期望的键值类型
      String? savedMapKeyType;
      String? savedMapValueType;
      if (args.types.length >= 2) {
        savedMapKeyType = _expectedMapKeyType;
        savedMapValueType = _expectedMapValueType;
        _expectedMapKeyType = _cppType(args.types[0]);
        _expectedMapValueType = _cppType(args.types[1]);
      }
      // 如果参数是 MapLiteral，map 字面量已经生成完整的 Map*，直接返回
      if (args.positional.length == 1 && args.positional.first is MapLiteral) {
        final mapExpr = _emitCppExpr(args.positional.first);
        // 恢复期望的类型
        if (savedMapKeyType != null || savedMapValueType != null) {
          _expectedMapKeyType = savedMapKeyType;
          _expectedMapValueType = savedMapValueType;
        }
        return mapExpr;
      }
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      // 恢复期望的类型
      if (savedMapKeyType != null || savedMapValueType != null) {
        _expectedMapKeyType = savedMapKeyType;
        _expectedMapValueType = savedMapValueType;
      }
      if (args.types.length >= 2) {
        final keyType = _cppType(args.types[0]);
        final valueType = _cppType(args.types[1]);
        return 'GC::allocateLocal(new Map<$keyType, $valueType>($callArgs))';
      }
      return 'GC::allocateLocal(new Map<AnyGC*, AnyGC*>($callArgs))';
    }

    // 处理 Array 类型
    if (className == 'Array' || className == 'ArrayValue') {
      final typeArg = args.types.isNotEmpty ? _cppType(args.types.first) : 'AnyGC*';
      if (args.positional.isEmpty && args.named.isEmpty) {
        // 空数组
        return 'GC::allocateLocal(new Array<$typeArg>())';
      }
      // Array(size, fill) 或 Array.from(list)
      if (args.positional.isNotEmpty) {
        final sizeArg = _emitCppExpr(args.positional.first);
        if (args.named.isNotEmpty) {
          // 处理命名参数
          for (final named in args.named) {
            if (named.name == 'fill') {
              final fillArg = _emitCppExpr(named.value);
              return 'GC::allocateLocal(new Array<$typeArg>($sizeArg, $fillArg))';
            }
          }
        }
        return 'GC::allocateLocal(new Array<$typeArg>($sizeArg))';
      }
      return 'GC::allocateLocal(new Array<$typeArg>())';
    }

    // 处理 StringBuffer 构造函数 → StringBuffer
    if (className == 'StringBuffer' || className == 'StringBuffer') {
      final callArgs = args.positional.map((e) => _emitCppExpr(e)).join(', ');
      return 'GC::allocateLocal(new StringBuffer($callArgs))';
    }

    final structName = _isRuntimeClassName(className) ? _cleanName(className) : '${_cleanName(className)}Value';
    final ctorName = ctor.name.text.isEmpty ? 'new' : 'new_${_cleanName(ctor.name.text)}';
    final funcName = '${_cleanName(className)}_$ctorName';

    // 检查是否是模板类
    final enclosingClass = ctor.enclosingClass;
    final typeParams = enclosingClass.typeParameters;
    final hasTemplate = typeParams.isNotEmpty;

    // 生成模板参数
    String templateArgs = '';
    if (hasTemplate) {
      // 优先使用调用时提供的类型参数
      if (args.types.isNotEmpty) {
        final typeArgs = args.types.map((t) => _cppType(t)).join(', ');
        templateArgs = '<$typeArgs>';
      } else {
        // 如果没有提供类型参数，使用类型参数名
        final typeArgs = typeParams.map((tp) => tp.name ?? 'T').join(', ');
        templateArgs = '<$typeArgs>';
      }
    }

    // 泛型类的构造函数：传递期望的集合元素类型给嵌套的列表/映射字面量
    final savedExpectedType = _expectedCollectionElementType;
    if (hasTemplate && args.types.isNotEmpty) {
      _expectedCollectionElementType = _cppType(args.types.first);
    }
    final positionalArgs = <String>[];
    final ctorFunc = ctor.function;
    for (var i = 0; i < args.positional.length; i++) {
      var argStr = _emitCppExpr(args.positional[i]);
      // Convert argument to appropriate parameter type
      if (i < ctorFunc.positionalParameters.length) {
        final paramDartType = ctorFunc.positionalParameters[i].type;
        String paramCppType;
        if (hasTemplate && args.types.isNotEmpty) {
          paramCppType = _resolveTypeParamInType(paramDartType, typeParams, args.types);
        } else {
          paramCppType = _cppType(paramDartType);
        }
        if (paramCppType == 'AnyGC*') {
          argStr = _cppMaybeBoxForAnyGC(argStr, args.positional[i]);
        } else if (paramCppType.endsWith('*') && paramCppType != 'AnyGC*' &&
                   (argStr.contains('static_cast<AnyGC*>') || _isAnyGCPtrExpr(argStr) ||
                    argStr.contains('-> AnyGC*') || argStr.endsWith(''))) {
          argStr = 'static_cast<$paramCppType>($argStr)';
        } else {
          argStr = _wrapToType(argStr, paramCppType, args.positional[i]);
        }
      }
      positionalArgs.add(argStr);
    }
    if (emitC) {
      for (var i = args.positional.length; i < ctorFunc.positionalParameters.length; i++) {
        final p = ctorFunc.positionalParameters[i];
        final ty = _cppType(p.type);
        positionalArgs.add(p.initializer != null
            ? _convertNullToType(_emitCppExpr(p.initializer!), ty)
            : _cppDefaultValue(ty));
      }
    }
    _expectedCollectionElementType = savedExpectedType;

    // 处理命名参数：映射到位置参数顺序
    if (ctorFunc.namedParameters.isNotEmpty &&
        (args.named.isNotEmpty || emitC)) {
      final namedArgMap = <String, Expression>{};
      for (final named in args.named) {
        namedArgMap[named.name] = named.value;
      }
      for (final param in ctorFunc.namedParameters) {
        final paramName = param.name ?? '';
        if (namedArgMap.containsKey(paramName)) {
          final argStr = _emitCppExpr(namedArgMap[paramName]!);
          final paramCppType = _cppType(param.type);
          if (paramCppType == 'AnyGC*') {
            positionalArgs.add(_cppMaybeBoxForAnyGC(argStr, namedArgMap[paramName]!));
          } else {
            positionalArgs.add(argStr);
          }
        } else if (emitC) {
          final ty = _cppType(param.type);
          positionalArgs.add(param.initializer != null
              ? _convertNullToType(_emitCppExpr(param.initializer!), ty)
              : _cppDefaultValue(ty));
        }
      }
    }
    if (emitC && typeParams.isNotEmpty) {
      positionalArgs.addAll(_cTypeNameArgs(enclosingClass, args.types, ctorParam: false));
    }

    final callArgs = positionalArgs.join(', ');
    if (emitC) {
      return '$funcName(($structName*)gc_alloc(sizeof($structName), (const ClassInfo*)&${structName}_classInfo)${callArgs.isNotEmpty ? ", $callArgs" : ""})';
    }
    return '$funcName$templateArgs(GC::allocateLocal(new $structName$templateArgs())${callArgs.isNotEmpty ? ", $callArgs" : ""})';
  }

  String _emitCppStringConcat(StringConcatenation expr) {
    final parts = expr.expressions.map((e) {
      final part = _emitCppExpr(e);
      if (part.startsWith('string(') ||
          part.startsWith('dart_str(') ||
          part.startsWith('dstr_') ||
          part.startsWith('string::concat(')) {
        return part;
      }
      return 'dart_str($part)';
    }).toList();
    if (parts.isEmpty) return emitC ? 'dstr_lit("")' : 'string()';
    if (parts.length == 1) return parts.first;
    if (emitC) {
      if (parts.length == 2) {
        return 'dstr_concat2(${parts[0]}, ${parts[1]})';
      }
      if (parts.length == 3) {
        return 'dstr_concat3(${parts[0]}, ${parts[1]}, ${parts[2]})';
      }
      return 'dstr_concat_n(${parts.length}, (string[]){${parts.join(', ')}})';
    }
    return 'string::concat({${parts.join(', ')}})';
  }

  String _emitCppConditional(ConditionalExpression expr) {
    final cond = _emitCppExpr(expr.condition);
    final then = _emitCppExpr(expr.then);
    final otherwise = _emitCppExpr(expr.otherwise);

    // 如果一个分支是 void（如 setter 调用），需要特殊处理
    // 将 void 分支包装为 (expr, nullptr) 使其返回 AnyPtr
    String thenFinal = then;
    String otherwiseFinal = otherwise;
    if (_isVoidExpression(then) && !_isVoidExpression(otherwise)) {
      thenFinal = '($then, nullptr)';
    } else if (_isVoidExpression(otherwise) && !_isVoidExpression(then)) {
      otherwiseFinal = '($otherwise, nullptr)';
    } else if (_isVoidExpression(then) && _isVoidExpression(otherwise)) {
      // 两边都是 void，使用 if-else 语句模式
      return '($cond ? ($then) : ($otherwise))';
    }

    // 检查是否需要类型转换 — 使用实际类型信息而非表达式字符串
    final thenDartType = _getExpressionType(expr.then);
    final otherwiseDartType = _getExpressionType(expr.otherwise);
    final thenCppTypeStr = thenDartType != null ? _cppType(thenDartType) : '';
    final otherwiseCppTypeStr = otherwiseDartType != null ? _cppType(otherwiseDartType) : '';
    thenFinal = _convertNullToType(thenFinal, otherwiseCppTypeStr.isNotEmpty ? otherwiseCppTypeStr : otherwiseFinal);
    otherwiseFinal = _convertNullToType(otherwiseFinal, thenCppTypeStr.isNotEmpty ? thenCppTypeStr : thenFinal);

    // 处理 AnyGC* 与原始类型的歧义（如 int 0 与 AnyGC* 在三元表达式中）
    thenFinal = _wrapForAnyPtrContext(thenFinal, otherwiseFinal, expr.then, expr.otherwise);
    otherwiseFinal = _wrapForAnyPtrContext(otherwiseFinal, thenFinal, expr.otherwise, expr.then);

    // 统一三元表达式两个分支的模板类型（如 Either_new_right<A,B> vs Either_new_left<A,C>）
    final unified = _unifyTernaryTemplateTypes(thenFinal, otherwiseFinal);
    thenFinal = unified[0];
    otherwiseFinal = unified[1];

    if (cond == 'true') return thenFinal;
    if (cond == 'false') return otherwiseFinal;
    return '($cond ? $thenFinal : $otherwiseFinal)';
  }

  /// 尝试统一三元表达式两个分支的返回类型。
  /// 当两个分支都是同一类模板的工厂函数调用但类型参数不同时
  /// （如 Either_new_right<string,string> vs Either_new_left<string,AnyGC*>），
  /// 使用 reinterpret_cast 将具体类型分支转换为 AnyGC* 版本，以便三元表达式类型匹配。
  List<String> _unifyTernaryTemplateTypes(String thenStr, String otherwiseStr) {
    // 匹配: ClassName_method<TypeArgs>(GC::allocateLocal(new ValueType<TypeArgs>()), ...)
    final pattern = RegExp(
      r'^(\w+)_new_(\w+)<([^>]+)>\(GC::allocateLocal\(new (\w+)<([^>]+)>\(\)\)(.*)$',
    );
    final thenMatch = pattern.firstMatch(thenStr);
    final otherwiseMatch = pattern.firstMatch(otherwiseStr);
    if (thenMatch == null || otherwiseMatch == null) return [thenStr, otherwiseStr];

    // 检查是否是同一个类和值类型
    final thenClass = thenMatch.group(1)!;
    final otherwiseClass = otherwiseMatch.group(1)!;
    final thenValueType = thenMatch.group(4)!;
    final otherwiseValueType = otherwiseMatch.group(4)!;
    if (thenClass != otherwiseClass || thenValueType != otherwiseValueType) {
      return [thenStr, otherwiseStr];
    }

    // 解析 ValueType 的模板参数（group 5）
    final thenTypeArgs = _splitTemplateArgs(thenMatch.group(5)!);
    final otherwiseTypeArgs = _splitTemplateArgs(otherwiseMatch.group(5)!);
    if (thenTypeArgs.length != otherwiseTypeArgs.length) return [thenStr, otherwiseStr];

    // 检查是否有不一致的 AnyGC* vs 具体类型
    bool hasAnyGCMismatch = false;
    for (var i = 0; i < thenTypeArgs.length; i++) {
      final a = thenTypeArgs[i].trim();
      final b = otherwiseTypeArgs[i].trim();
      if (a != b && (a == 'AnyGC*' || b == 'AnyGC*')) {
        hasAnyGCMismatch = true;
      }
    }
    if (!hasAnyGCMismatch) return [thenStr, otherwiseStr];

    // 构建统一的 AnyGC* 类型（用于 reinterpret_cast 目标）
    final unifiedArgs = <String>[];
    for (var i = 0; i < thenTypeArgs.length; i++) {
      final a = thenTypeArgs[i].trim();
      final b = otherwiseTypeArgs[i].trim();
      if (a == b) {
        unifiedArgs.add(a);
      } else if (a == 'AnyGC*' || b == 'AnyGC*') {
        unifiedArgs.add('AnyGC*');
      } else {
        unifiedArgs.add(a);
      }
    }
    final targetType = '$thenValueType<${unifiedArgs.join(', ')}>*';

    // 保持原始模板参数不变（值参数匹配），用 reinterpret_cast 转换指针类型
    var newThen = thenStr;
    var newOtherwise = otherwiseStr;
    final thenArgsStr = thenTypeArgs.map((s) => s.trim()).join(', ');
    final otherwiseArgsStr = otherwiseTypeArgs.map((s) => s.trim()).join(', ');
    if (thenArgsStr != unifiedArgs.join(', ')) {
      newThen = 'reinterpret_cast<$targetType>($thenStr)';
    }
    if (otherwiseArgsStr != unifiedArgs.join(', ')) {
      newOtherwise = 'reinterpret_cast<$targetType>($otherwiseStr)';
    }
    return [newThen, newOtherwise];
  }

  /// 拆分模板参数（处理嵌套的 <> 如 `Map<String, int>`)
  List<String> _splitTemplateArgs(String args) {
    final result = <String>[];
    var depth = 0;
    var start = 0;
    for (var i = 0; i < args.length; i++) {
      if (args[i] == '<') depth++;
      else if (args[i] == '>') depth--;
      else if (args[i] == ',' && depth == 0) {
        result.add(args.substring(start, i));
        start = i + 1;
      }
    }
    result.add(args.substring(start));
    return result;
  }

  /// 拆分函数参数（处理嵌套的 ()、{}、[]、<> 如 `func(a, b)` 或 `static_cast<Type<A, B>>`）
  List<String> _splitTopLevel(String args) {
    final result = <String>[];
    var depth = 0;
    var angleDepth = 0;
    var start = 0;
    for (var i = 0; i < args.length; i++) {
      final c = args[i];
      if (c == '(' || c == '{' || c == '[') depth++;
      else if (c == ')' || c == '}' || c == ']') depth--;
      else if (c == '<') angleDepth++;
      else if (c == '>' && i > 0 && args[i - 1] != '-') { if (angleDepth > 0) angleDepth--; }
      else if (c == ',' && depth == 0 && angleDepth == 0) {
        result.add(args.substring(start, i));
        start = i + 1;
      }
    }
    result.add(args.substring(start));
    return result;
  }

  /// 检查表达式是否为 void（如 setter 调用）
  bool _isVoidExpression(String expr) {
    // vptr setter 调用返回 void
    if (expr.startsWith('static_cast<') && expr.contains('->set_')) return true;
    // 直接字段赋值返回 void（在某些情况下）
    if (expr.contains(' = ') && !expr.startsWith('(')) return true;
    return false;
  }

  /// 如果一个分支是 AnyGC* 而另一个是裸原始值，包装原始值以避免转换歧义
  String _wrapForAnyPtrContext(String thisValue, String otherValue, Expression thisExpr, Expression otherExpr) {
    // 如果对方是 AnyGC* 相关值，而本值是裸数字/字面量
    final otherIsAnyGCVal = otherValue.startsWith('AnyGC*') ||
        otherValue == 'nullptr' ||
        otherValue.contains('_box(');
    // 也检查对方表达式的类型
    final otherExprType = _getExpressionType(otherExpr);
    final otherTypeIsAnyGCVal = otherExprType != null && _cppType(otherExprType) == 'AnyGC*';
    if (!otherIsAnyGCVal && !otherTypeIsAnyGCVal) return thisValue;
    // 如果本值已经是 AnyGC* 包装
    if (thisValue.startsWith('AnyGC*') || thisValue.contains('_box(')) return thisValue;
    // 检查本表达式类型是否已经是 AnyPtr
    final thisExprType = _getExpressionType(thisExpr);
    if (thisExprType != null && _cppType(thisExprType) == 'AnyGC*') return thisValue;
    // 裸整数
    if (RegExp(r'^-?\d+$').hasMatch(thisValue)) {
      return '_box($thisValue)';
    }
    // 裸浮点数
    if (RegExp(r'^-?\d+\.\d+$').hasMatch(thisValue)) {
      return '_box($thisValue)';
    }
    if (thisValue == 'true' || thisValue == 'false') {
      return '_box($thisValue)';
    }
    return thisValue;
  }

  /// 如果 value 是 nullptr，根据 targetType 转换为对应的默认值
  String _convertNullToType(String value, String targetType) {
    if (value != 'nullptr') {
      return value;
    }

    // 指针类型优先检查（避免与模板参数中的类型名冲突）
    if (targetType.endsWith('*') && !targetType.contains('AnyGC*')) {
      return 'nullptr';
    } else if (targetType == 'int64_t' || targetType == 'int') {
      return emitC ? 'D2C_NULL_I64' : '0';
    } else if (targetType == 'double') {
      return emitC ? 'd2c_null_f64()' : '0.0';
    } else if (targetType == 'bool') {
      return 'false';
    } else if (targetType == 'string') {
      return emitC ? 'dstr_null()' : '""';
    } else if (_isCppTypeParameter(targetType) || _containsTypeParameter(targetType)) {
      // 模板类型参数（如 L, R, T）：使用默认构造值
      // 当 L=string 时 L{} = ""，当 L=AnyGC* 时 L{} = nullptr
      return '$targetType{}';
    } else {
      return value;
    }
  }

  String _emitCppLogical(LogicalExpression expr) {
    final left = _emitCppExpr(expr.left);
    final right = _emitCppExpr(expr.right);
    final op = expr.operatorEnum == LogicalExpressionOperator.AND ? '&&' : '||';
    return '($left $op $right)';
  }

  String _emitCppListLiteral(ListLiteral expr) {
    String innerType = 'AnyGC*';
    bool isDynamicList = true; // true = Dart type is dynamic/unknown
    final listType = _getExpressionType(expr);
    if (listType is InterfaceType && listType.typeArguments.isNotEmpty) {
      final typeArg = listType.typeArguments[0];
      isDynamicList = typeArg is DynamicType;
      innerType = _cppType(typeArg);
    }
    // 仅当列表 Dart 类型是 dynamic（innerType 为 AnyGC*）时，
    // 才使用外层期望的元素类型来推断具体类型。
    // 对于已有具体类型参数的列表，保持其类型不变。
    if (isDynamicList && innerType == 'AnyGC*' && _expectedCollectionElementType != null) {
      innerType = _expectedCollectionElementType!;
    }
    // 如果 innerType 是未在作用域内的类型参数（如 T），使用 AnyGC*
    if (_isCppTypeParameter(innerType) && !_inScopeTypeParams.contains(innerType)) {
      innerType = 'AnyGC*';
    }

    // If element type is a map, set expected map key/value types for inner map literals
    String? savedMapKeyType, savedMapValueType;
    if (listType is InterfaceType && listType.typeArguments.isNotEmpty) {
      final elemDartType = listType.typeArguments[0];
      if (elemDartType is InterfaceType &&
          (elemDartType.classNode.name == 'Map' || elemDartType.classNode.name == 'Map') &&
          elemDartType.typeArguments.length >= 2) {
        savedMapKeyType = _expectedMapKeyType;
        savedMapValueType = _expectedMapValueType;
        _expectedMapKeyType = _cppType(elemDartType.typeArguments[0]);
        _expectedMapValueType = _cppType(elemDartType.typeArguments[1]);
      }
    }

    if (expr.expressions.isEmpty) {
      // Restore expected map types
      if (savedMapKeyType != null || savedMapValueType != null) {
        _expectedMapKeyType = savedMapKeyType;
        _expectedMapValueType = savedMapValueType;
      }
      return 'GC::allocateLocal(new List<$innerType>())';
    }
    // 先发出元素（暂不装箱），然后根据修正后的 innerType 决定是否需要装箱
    final rawElements = expr.expressions.toList();
    final emittedElements = rawElements.map((e) => _emitCppExpr(e)).toList();

    // Restore expected map types
    if (savedMapKeyType != null || savedMapValueType != null) {
      _expectedMapKeyType = savedMapKeyType;
      _expectedMapValueType = savedMapValueType;
    }

    // 使用共享的修正函数检测元素类型不匹配
    innerType = _correctListInnerType(innerType, emittedElements);

    // 如果最终 innerType 是 AnyGC*，对基本类型元素装箱；
    // 否则对 implements 接口元素做经 AnyGC* 的指针转型。
    final finalElements = <String>[];
    for (var i = 0; i < emittedElements.length; i++) {
      finalElements.add(
          _coerceListElemToType(emittedElements[i], innerType, rawElements[i]));
    }
    final elements = finalElements.join(', ');

    return 'GC::allocateLocal(new List<$innerType>({$elements}))';
  }

  /// 将列表元素强制到目标指针类型（implements 接口上转型经 AnyGC*）
  String _coerceListElemToType(String elemStr, String targetType, [Expression? src]) {
    if (targetType == 'AnyGC*') {
      return src != null ? _cppMaybeBoxForAnyGC(elemStr, src) : elemStr;
    }
    if (!targetType.endsWith('*')) return elemStr;
    final srcCpp = _inferCppPtrTypeFromExpr(elemStr) ??
        (src != null && _getExpressionType(src) != null
            ? _cppType(_getExpressionType(src)!)
            : '');
    if (srcCpp.endsWith('*') && srcCpp != targetType) {
      final base = targetType.substring(0, targetType.length - 1);
      return 'static_cast<$base*>(static_cast<AnyGC*>($elemStr))';
    }
    if (src != null) return _wrapToType(elemStr, targetType, src);
    return elemStr;
  }

  /// 根据已发出的元素字符串修正列表的内部类型。
  /// 如果 innerType 不是 AnyGC* 但元素含有 AnyGC* 值、异构基本类型、
  /// 或 innerType 是函数指针类型但元素不是函数，则改为 AnyGC*。
  String _correctListInnerType(String innerType, List<String> emittedElements) {
    if (innerType == 'AnyGC*') return innerType;
    // 仅检测真正产生 AnyGC* 的模式，不包括 GC::allocateLocal（所有 GC 对象都用它）
    final hasAnyGCElements = emittedElements.any((emitted) =>
      emitted.contains('TupleBox') || emitted.contains('_box(') ||
      emitted.startsWith('[&]') || emitted.contains('-> AnyGC*')
    );
    bool hasHeterogeneousElements = false;
    if (emittedElements.length > 1) {
      final typeCategories = <String>{};
      for (final e in emittedElements) {
        if (RegExp(r'^-?\d+LL$').hasMatch(e)) {
          typeCategories.add('int');
        } else if (RegExp(r'^-?\d+\.\d+$').hasMatch(e)) {
          typeCategories.add('double');
        } else if (e == 'true' || e == 'false') {
          typeCategories.add('bool');
        } else if (e.startsWith('string(') || e.startsWith('"')) {
          typeCategories.add('string');
        } else if (e.contains('TupleBox') || e.contains('_box(') ||
                   e.startsWith('[&]') || e.contains('-> AnyGC*')) {
          typeCategories.add('anycg');
        } else {
          // 对象/指针等 — 不参与异构检测
        }
      }
      // 仅在有 2 个或以上基本类型类别时才视为异构
      hasHeterogeneousElements = typeCategories.length > 1;
    }
    final isFunctionPtrType = innerType.contains('TypeFunction');
    if (hasAnyGCElements || hasHeterogeneousElements || isFunctionPtrType) {
      return 'AnyGC*';
    }
    return innerType;
  }

  String _emitCppMapLiteral(MapLiteral expr) {
    // 从 MapLiteral 的类型推断键值类型
    String keyType = 'AnyGC*';
    String valType = 'AnyGC*';
    bool hasExplicitType = false;
    final mapType = _getExpressionType(expr);
    if (mapType is InterfaceType && mapType.typeArguments.length >= 2) {
      keyType = _cppType(mapType.typeArguments[0]);
      valType = _cppType(mapType.typeArguments[1]);
      hasExplicitType = true;
    }
    // Only use expected types if the map literal has NO explicit type information
    if (!hasExplicitType) {
      if (keyType == 'AnyGC*' && _expectedMapKeyType != null) {
        keyType = _expectedMapKeyType!;
      }
      if (valType == 'AnyGC*' && _expectedMapValueType != null) {
        valType = _expectedMapValueType!;
      }
    }
    // 后备：从实际的 key 表达式推断类型（keys 通常是同质的）
    if (keyType == 'AnyGC*' && expr.entries.isNotEmpty) {
      final firstKeyType = _getExpressionType(expr.entries.first.key);
      if (firstKeyType is InterfaceType) {
        final name = firstKeyType.classNode.name;
        if (name == 'String') keyType = 'string';
        else if (name == 'int') keyType = 'int64_t';
        else if (name == 'double') keyType = 'double';
        else if (name == 'bool') keyType = 'bool';
      } else {
        // 后备：检查 C++ 表达式模式
        final firstKeyExpr = _emitCppExpr(expr.entries.first.key);
        if (firstKeyExpr.startsWith('string(') || firstKeyExpr.startsWith('"')) {
          keyType = 'string';
        } else if (RegExp(r'^-?\d+$').hasMatch(firstKeyExpr)) {
          keyType = 'int64_t';
        }
      }
    }
    // 对于 value，只有当所有 values 类型相同时才推断，否则保持 AnyGC*
    if (valType == 'AnyGC*' && expr.entries.isNotEmpty) {
      final firstValType = _getExpressionType(expr.entries.first.value);
      if (firstValType is InterfaceType) {
        final firstName = firstValType.classNode.name;
        // 检查所有 values 是否都是同一类型
        final allSame = expr.entries.every((e) {
          final t = _getExpressionType(e.value);
          return t is InterfaceType && t.classNode.name == firstName;
        });
        if (allSame) {
          if (firstName == 'String') valType = 'string';
          else if (firstName == 'int') valType = 'int64_t';
          else if (firstName == 'double') valType = 'double';
          else if (firstName == 'bool') valType = 'bool';
        }
      }
    }
    if (expr.entries.isEmpty) {
      return 'Map<$keyType, $valType>::empty()';
    }
    // 非空 map 字面量：经运行时辅助 mapOf 构造（花括号初始化列表保证条目从左到右求值）
    final entries = expr.entries.map((e) {
      var k = _emitCppExpr(e.key);
      var v = _emitCppExpr(e.value);
      // 如果 key/value 类型不匹配，需要 boxing
      k = _boxForMapComponent(k, e.key, keyType);
      v = _boxForMapComponent(v, e.value, valType);
      return 'GC::allocateLocal(new MapEntry<$keyType, $valType>($k, $v))';
    }).join(', ');
    return 'mapOf<$keyType, $valType>({$entries})';
  }

  /// 为 Map 的 key 或 value 进行 boxing（当期望 AnyGC* 但实际是基本类型时）
  String _boxForMapComponent(String expr, Expression origExpr, String expectedType) {
    if (expectedType != 'AnyGC*') return expr;
    // 检查是否是比较运算表达式（>=, <=, >, <, ==, !=）— 这些产生 bool
    if (origExpr is InstanceInvocation) {
      final opName = origExpr.interfaceTarget.name.text;
      if (opName == '>=' || opName == '<=' || opName == '>' || opName == '<' ||
          opName == '==' || opName == '!=') {
        return 'GC::allocateLocal(new BoolBox($expr))';
      }
    }
    // 检查表达式的实际类型
    final actualType = _getExpressionType(origExpr);
    if (actualType is InterfaceType) {
      final name = actualType.classNode.name;
      if (name == 'String') {
        return 'GC::allocateLocal(new StringBox($expr))';
      }
      if (name == 'int') {
        return 'GC::allocateLocal(new IntBox($expr))';
      }
      if (name == 'double') {
        return 'GC::allocateLocal(new DoubleBox($expr))';
      }
      if (name == 'bool') {
        return 'GC::allocateLocal(new BoolBox($expr))';
      }
    }
    // 检查 C++ 表达式模式
    if (expr.startsWith('string(') || expr.startsWith('"') || expr.startsWith('dart_str(')) {
      return 'GC::allocateLocal(new StringBox($expr))';
    }
    if (expr.startsWith('GC::allocateLocal(new IntBox(') ||
        expr.startsWith('GC::allocateLocal(new StringBox(') ||
        expr.startsWith('GC::allocateLocal(new DoubleBox(') ||
        expr.startsWith('GC::allocateLocal(new BoolBox(')) {
      return expr; // already boxed
    }
    if (expr.startsWith('dynAs<int64_t>(') || RegExp(r'^-?\d+$').hasMatch(expr) || RegExp(r'^-?\d+LL$').hasMatch(expr)) {
      return 'GC::allocateLocal(new IntBox($expr))';
    }
    if (expr.startsWith('dynAs<double>(') || RegExp(r'^-?\d+\.\d+$').hasMatch(expr)) {
      return 'GC::allocateLocal(new DoubleBox($expr))';
    }
    if (expr.startsWith('dynAs<bool>(') || expr == 'true' || expr == 'false') {
      return 'GC::allocateLocal(new BoolBox($expr))';
    }
    return expr;
  }

  String _emitCppSetLiteral(SetLiteral expr) {
    String innerType = 'AnyGC*';
    final setType = _getExpressionType(expr);
    if (setType is InterfaceType && setType.typeArguments.isNotEmpty) {
      innerType = _cppType(setType.typeArguments[0]);
    }
    if (expr.expressions.isEmpty) {
      return 'GC::allocateLocal(new Set<$innerType>())';
    }
    final rawElems = expr.expressions.toList();
    final emittedElems = rawElems.map((e) => _emitCppExpr(e)).toList();
    final correctedInnerType = _correctListInnerType(innerType, emittedElems);
    final elements = emittedElems.asMap().entries.map((entry) {
      return _coerceListElemToType(entry.value, correctedInnerType, rawElems[entry.key]);
    }).join(', ');
    return 'GC::allocateLocal(new Set<$correctedInnerType>({$elements}))';
  }

  String _emitCppAsExpression(AsExpression expr) {
    final operand = _emitCppExpr(expr.operand);
    final targetType = _cppType(expr.type);
    if (targetType == 'AnyGC*') return operand;

    // Check if operand is already the target type
    final operandType = _getExpressionType(expr.operand);
    final operandCppType = operandType != null ? _cppType(operandType) : '';
    if (operandCppType == targetType) return operand;

    if (targetType.endsWith('*')) {
      final baseType = targetType.substring(0, targetType.length - 1);
      if (_isCppTypeParameter(baseType)) {
        return 'static_cast<AnyGC*>($operand)';
      }
      // implements 接口 / 无 C++ 继承关系：经 AnyGC* 中转
      if (operandCppType.endsWith('*') &&
          operandCppType != targetType &&
          _needsInterfacePtrCast(operandType, targetType)) {
        return 'static_cast<$baseType*>(static_cast<AnyGC*>($operand))';
      }
      // 源已是 AnyGC*：直接 static_cast 到目标
      if (operandCppType == 'AnyGC*' || operandCppType.isEmpty) {
        return 'static_cast<$baseType*>($operand)';
      }
      return 'static_cast<$baseType*>($operand)';
    }
    // 检查操作数是否为 AnyGC* 或 AnyGC*

    // Raw-returning ClassInfo dispatch (e.g., contains→bool, get_length→int64_t):
    // no dynAs needed — the field returns the raw type directly
    if (_isRawReturnClassInfoDispatch(operand)) {
      return operand;
    }

    // AnyGC* → 基本类型：使用 dynAs
    if (operandCppType == 'AnyGC*') {
      if (targetType == 'int64_t') return 'dynAs<int64_t>($operand)';
      if (targetType == 'double') return 'dynAs<double>($operand)';
      if (targetType == 'bool') return 'dynAs<bool>($operand)';
      if (targetType == 'string') return 'dynAs<string>($operand)';
      return 'static_cast<$targetType>($operand)';
    }

    // AnyGC* → 具体类型
    final isAnyGCVal = operandCppType == 'AnyGC*' ||
                     operandCppType.isEmpty ||
                     operand.startsWith('(*') ||
                     operand.startsWith('AnyGC*') ||
                     operand.endsWith('->result') ||
                     operand.endsWith('->error');
    if (isAnyGCVal) {
      if (targetType == 'int64_t') return 'dynAs<int64_t>($operand)';
      if (targetType == 'double') return 'dynAs<double>($operand)';
      if (targetType == 'bool') return 'dynAs<bool>($operand)';
      if (targetType == 'string') return 'dynAs<string>($operand)';
      return 'dynAs<$targetType>($operand)';
    }

    // 后备：表达式实际产生 AnyGC* 但类型系统未识别（如 promise_typedResult()）
    if (operand.contains('promise_typedResult(') || _isAnyGCPtrExpr(operand)) {
      if (targetType == 'int64_t') return 'dynAs<int64_t>($operand)';
      if (targetType == 'double') return 'dynAs<double>($operand)';
      if (targetType == 'bool') return 'dynAs<bool>($operand)';
      if (targetType == 'string') return 'dynAs<string>($operand)';
      if (targetType.endsWith('*')) {
        final baseType = targetType.substring(0, targetType.length - 1);
        return 'static_cast<$baseType*>($operand)';
      }
    }

    return 'static_cast<$targetType>($operand)';
  }

  String _emitCppIsExpression(IsExpression expr) {
    final operand = _emitCppExpr(expr.operand);
    final type = expr.type;
    if (type is InterfaceType && type.classNode.enclosingLibrary.importUri.toString() == 'dart:core') {
      final name = type.classNode.name;
      const kinds = {'StateError', 'ArgumentError', 'RangeError',
        'FormatException', 'UnsupportedError', 'UnimplementedError'};
      if (kinds.contains(name) || name == 'Exception' || name == 'Error') {
        String kindTest(String kind) {
          if (name == 'Exception') {
            return '($kind == DartException::Kind::Exception || $kind == DartException::Kind::FormatException)';
          }
          if (name == 'Error') {
            return '($kind != DartException::Kind::Exception && $kind != DartException::Kind::FormatException)';
          }
          if (name == 'ArgumentError') {
            return '($kind == DartException::Kind::ArgumentError || $kind == DartException::Kind::RangeError)';
          }
          return '$kind == DartException::Kind::$name';
        }
        if (_catchExceptionVars.contains(operand)) return kindTest('$operand.kind');
        return '([&](AnyGC* _error) { return dart_is<DartExceptionBox>(_error) && '
            '${kindTest('static_cast<DartExceptionBox*>(_error)->value.kind')}; })(_box($operand))';
      }
    }
    if (emitC) return _emitCIsTest(operand, expr.type);
    final targetType = _cppType(expr.type);
    if (targetType.endsWith('Value*') ||
        (targetType.endsWith('*') &&
            !targetType.startsWith('Static') &&
            targetType != 'AnyGC*')) {
      final baseType = targetType.substring(0, targetType.length - 1);
      // 用户类 / 接口 / enum：走 ClassInfo _parent + inherits
      if (!_isCppTypeParameter(baseType)) {
        return 'dart_is<$baseType>($operand)';
      }
    }
    String gcOperand = operand;
    if (_isAnyPtrResult(operand) || _getExpressionType(expr.operand) == null) {
      gcOperand = '$operand';
    }
    if (expr.type is InterfaceType) {
      final typeName = (expr.type as InterfaceType).classNode.name;
      switch (typeName) {
        case 'int': return 'dart_is<IntBox>($gcOperand)';
        case 'double': return 'dart_is<DoubleBox>($gcOperand)';
        case 'bool': return 'dart_is<BoolBox>($gcOperand)';
        case 'String': return 'dart_is<StringBox>($gcOperand)';
        case 'List':
          // 各 List<T> 特化拥有独立 ClassInfo 实例，擦除路径用 typeName 判定
          if (targetType == 'List<AnyGC*>*') {
            return '($gcOperand && static_cast<AnyGC*>($gcOperand)->_classInfo && _ciTypeNameIs(static_cast<AnyGC*>($gcOperand)->_classInfo, "List"))';
          }
          final baseType = targetType.substring(0, targetType.length - 1);
          return 'dart_is<$baseType>($gcOperand)';
        case 'Map':
          if (targetType == 'Map<AnyGC*, AnyGC*>*') {
            return '($gcOperand && static_cast<AnyGC*>($gcOperand)->_classInfo && _ciTypeNameIs(static_cast<AnyGC*>($gcOperand)->_classInfo, "Map"))';
          }
          final baseType = targetType.substring(0, targetType.length - 1);
          return 'dart_is<$baseType>($gcOperand)';
        case 'Set':
          if (targetType == 'Set<AnyGC*>*') {
            return '($gcOperand && static_cast<AnyGC*>($gcOperand)->_classInfo && _ciTypeNameIs(static_cast<AnyGC*>($gcOperand)->_classInfo, "Set"))';
          }
          if (targetType.endsWith('*')) {
            final baseType = targetType.substring(0, targetType.length - 1);
            return 'dart_is<$baseType>($gcOperand)';
          }
          break;
      }
      // 其余用户接口 / 抽象类：统一 dart_is
      if (_userClasses.contains(typeName) || _mixinNames.contains(typeName) || _enumNames.contains(typeName)) {
        final baseType = targetType.endsWith('*')
            ? targetType.substring(0, targetType.length - 1)
            : targetType;
        return 'dart_is<$baseType>($gcOperand)';
      }
    }
    return 'false /* is ${expr.type} */';
  }

  String _emitCIsTest(String operand, DartType type) {
    final allowNull = type.nullability == Nullability.nullable ? 'true' : 'false';
    if (type is DynamicType || type is VoidType) return 'true';
    if (type is NullType) return 'dart_isNull($operand)';
    if (type is InterfaceType) {
      final cls = type.classNode;
      if (cls.enclosingLibrary.importUri.toString() == 'dart:core') {
        const kinds = {
          'int': 'D2C_IS_INT',
          'double': 'D2C_IS_DOUBLE',
          'num': 'D2C_IS_NUM',
          'bool': 'D2C_IS_BOOL',
          'String': 'D2C_IS_STRING',
          'List': 'D2C_IS_LIST',
          'Set': 'D2C_IS_SET',
          'Map': 'D2C_IS_MAP',
        };
        final kind = kinds[cls.name];
        if (kind != null) return 'd2c_is_kind($operand, $kind, $allowNull)';
        if (cls.name == 'Object') {
          return allowNull == 'true' ? 'true' : 'dart_is($operand)';
        }
      }
      final symbol = _cClassInfoSymbol(cls);
      if (symbol != null) return 'd2c_is_class($operand, &$symbol, $allowNull)';
    }
    return allowNull == 'true' ? 'true' : 'dart_is($operand)';
  }

  /// 用户类型在 C 输出里的 ClassInfo 常量名；没有对应常量时返回 null。
  String? _cClassInfoSymbol(Class cls) {
    final name = cls.name;
    if (name.contains('&')) return null;
    final clean = _cleanName(name);
    if (_enumNames.contains(name)) return '${clean}_classInfo';
    if (_mixinNames.contains(name)) return '${clean}Mixin_classInfo';
    if (_isRuntimeClassName(name)) return null;
    if (_userClasses.contains(name) || _classNodes.containsKey(name)) return '${clean}Value_classInfo';
    return null;
  }

  /// 判断类型是否需要装箱（基础值类型被闭包捕获时需要装箱以保持引用语义）
  bool _cppNeedsBoxing(DartType type) {
    return _cppBoxTypeName(type) != null;
  }

  /// 返回基础类型对应的 Box 类型名，非基础类型返回 null
  String? _cppBoxTypeName(DartType type) {
    if (type is InterfaceType) {
      final name = type.classNode.name;
      if (name == 'int') return 'IntBox';
      if (name == 'double') return 'DoubleBox';
      if (name == 'bool') return 'BoolBox';
      if (name == 'String') return 'StringBox';
    }
    // 泛型类型参数在 C++ 中解析为 AnyGC*（已是指针），不需要装箱
    return null;
  }

  /// 预分析函数体，识别被内层闭包捕获的可变基础类型变量，标记为需要 Box 化
  void _preanalyzeCppBoxedVars(FunctionNode func) {
    if (func.body == null) return;
    // 收集本层作用域的局部变量（不含参数 — 参数按值捕获即可）
    final localOfThisLevel = <VariableDeclaration>{};
    _collectShallowCppDecls(func.body!, localOfThisLevel);

    // 收集所有嵌套闭包
    final innerClosures = <FunctionExpression>[];
    _collectAllCppFunctionExpressions(func.body!, innerClosures);

    for (final fe in innerClosures) {
      final captured = <VariableDeclaration>[];
      _collectCapturedVars(fe.function.body ?? EmptyStatement(), captured);
      for (final v in captured) {
        if (!localOfThisLevel.contains(v)) continue;
        final parent = v.parent;
        if (parent is ForStatement && parent.variables.contains(v)) continue;
        if (!_cppNeedsBoxing(v.type)) continue;
        _boxedVars.add(v);
      }
    }
  }

  /// 浅层收集变量声明（不穿透进 FunctionExpression）
  void _collectShallowCppDecls(TreeNode node, Set<VariableDeclaration> out) {
    if (node is VariableDeclaration) {
      out.add(node);
    } else if (node is FunctionExpression) {
      // 不穿透进闭包
    } else if (node is Let) {
      out.add(node.variable);
      _collectShallowCppDecls(node.body, out);
      if (node.variable.initializer != null) {
        _collectShallowCppDecls(node.variable.initializer!, out);
      }
    } else if (node is Block) {
      for (final s in node.statements) {
        _collectShallowCppDecls(s, out);
      }
    } else if (node is ExpressionStatement) {
      _collectShallowCppDecls(node.expression, out);
    } else if (node is IfStatement) {
      _collectShallowCppDecls(node.then, out);
      if (node.otherwise != null) _collectShallowCppDecls(node.otherwise!, out);
    } else if (node is ForStatement) {
      for (final v in node.variables) {
        out.add(v);
      }
      _collectShallowCppDecls(node.body, out);
    } else if (node is WhileStatement) {
      _collectShallowCppDecls(node.body, out);
    } else if (node is ReturnStatement) {
      if (node.expression != null) _collectShallowCppDecls(node.expression!, out);
    }
  }

  /// 收集所有嵌套的 FunctionExpression（任意深度）
  void _collectAllCppFunctionExpressions(TreeNode node, List<FunctionExpression> out) {
    if (node is FunctionExpression) {
      out.add(node);
      // 穿透进闭包体以发现更深层的闭包
      _collectAllCppFunctionExpressions(node.function.body ?? EmptyStatement(), out);
    } else if (node is Let) {
      if (node.variable.initializer != null) _collectAllCppFunctionExpressions(node.variable.initializer!, out);
      _collectAllCppFunctionExpressions(node.body, out);
    } else if (node is Block) {
      for (final s in node.statements) {
        _collectAllCppFunctionExpressions(s, out);
      }
    } else if (node is ExpressionStatement) {
      _collectAllCppFunctionExpressions(node.expression, out);
    } else if (node is IfStatement) {
      _collectAllCppFunctionExpressions(node.then, out);
      if (node.otherwise != null) _collectAllCppFunctionExpressions(node.otherwise!, out);
    } else if (node is ForStatement) {
      _collectAllCppFunctionExpressions(node.body, out);
    } else if (node is WhileStatement) {
      _collectAllCppFunctionExpressions(node.body, out);
    } else if (node is ReturnStatement) {
      if (node.expression != null) _collectAllCppFunctionExpressions(node.expression!, out);
    } else if (node is VariableDeclaration) {
      if (node.initializer != null) _collectAllCppFunctionExpressions(node.initializer!, out);
    } else if (node is TryCatch) {
      _collectAllCppFunctionExpressions(node.body, out);
      for (final catch_ in node.catches) {
        _collectAllCppFunctionExpressions(catch_.body, out);
      }
    } else if (node is TryFinally) {
      _collectAllCppFunctionExpressions(node.body, out);
      _collectAllCppFunctionExpressions(node.finalizer, out);
    } else if (node is InstanceInvocation) {
      // F7 修复：闭包常作为调用实参传递（如 map.forEach((k,v){...})），
      // 必须穿透进 receiver 与实参，否则预分析漏掉闭包 → 可变捕获变量
      // 不会在声明处装箱 → 闭包内修改无法传播到外层
      _collectAllCppFunctionExpressions(node.receiver, out);
      _collectAllCppFunctionExpressionsFromArgs(node.arguments, out);
    } else if (node is StaticInvocation) {
      _collectAllCppFunctionExpressionsFromArgs(node.arguments, out);
    } else if (node is FunctionInvocation) {
      _collectAllCppFunctionExpressions(node.receiver, out);
      _collectAllCppFunctionExpressionsFromArgs(node.arguments, out);
    } else if (node is ConstructorInvocation) {
      _collectAllCppFunctionExpressionsFromArgs(node.arguments, out);
    } else if (node is SuperMethodInvocation) {
      _collectAllCppFunctionExpressionsFromArgs(node.arguments, out);
    } else if (node is LocalFunctionInvocation) {
      _collectAllCppFunctionExpressionsFromArgs(node.arguments, out);
    } else if (node is ConditionalExpression) {
      _collectAllCppFunctionExpressions(node.condition, out);
      _collectAllCppFunctionExpressions(node.then, out);
      _collectAllCppFunctionExpressions(node.otherwise, out);
    } else if (node is LogicalExpression) {
      _collectAllCppFunctionExpressions(node.left, out);
      _collectAllCppFunctionExpressions(node.right, out);
    } else if (node is EqualsCall) {
      _collectAllCppFunctionExpressions(node.left, out);
      _collectAllCppFunctionExpressions(node.right, out);
    } else if (node is Not) {
      _collectAllCppFunctionExpressions(node.operand, out);
    } else if (node is StringConcatenation) {
      for (final e in node.expressions) {
        _collectAllCppFunctionExpressions(e, out);
      }
    } else if (node is ListLiteral) {
      for (final e in node.expressions) {
        _collectAllCppFunctionExpressions(e, out);
      }
    } else if (node is SetLiteral) {
      for (final e in node.expressions) {
        _collectAllCppFunctionExpressions(e, out);
      }
    } else if (node is MapLiteral) {
      for (final entry in node.entries) {
        _collectAllCppFunctionExpressions(entry.key, out);
        _collectAllCppFunctionExpressions(entry.value, out);
      }
    } else if (node is AwaitExpression) {
      _collectAllCppFunctionExpressions(node.operand, out);
    } else if (node is Throw) {
      _collectAllCppFunctionExpressions(node.expression, out);
    } else if (node is AsExpression) {
      _collectAllCppFunctionExpressions(node.operand, out);
    } else if (node is IsExpression) {
      _collectAllCppFunctionExpressions(node.operand, out);
    } else if (node is InstanceGet) {
      _collectAllCppFunctionExpressions(node.receiver, out);
    } else if (node is InstanceSet) {
      _collectAllCppFunctionExpressions(node.receiver, out);
      _collectAllCppFunctionExpressions(node.value, out);
    }
  }

  /// 穿透调用实参（位置 + 命名）收集 FunctionExpression
  void _collectAllCppFunctionExpressionsFromArgs(
      Arguments args, List<FunctionExpression> out) {
    for (final arg in args.positional) {
      _collectAllCppFunctionExpressions(arg, out);
    }
    for (final named in args.named) {
      _collectAllCppFunctionExpressions(named.value, out);
    }
  }

  String _emitCppFunctionExpression(FunctionExpression expr) {
    final func = expr.function;
    final closureId = _closureCounter++;
    final closureName = 'ClosureEnv_$closureId';

    // 预分析闭包体内的 Box 化变量（闭包体内声明的变量被更深层闭包捕获时需要装箱）
    _preanalyzeCppBoxedVars(func);

    // 收集函数内部声明的局部变量（不包括函数参数）
    final localVars = <VariableDeclaration>{};
    _collectLocalVars(func.body ?? EmptyStatement(), localVars);

    // 收集当前函数的参数
    final funcParams = <VariableDeclaration>{};
    funcParams.addAll(func.positionalParameters);
    funcParams.addAll(func.namedParameters);

    // 收集捕获的变量（排除局部变量和当前函数参数）
    final capturedVars = <VariableDeclaration>[];
    _collectCapturedVars(func.body ?? EmptyStatement(), capturedVars);

    // 过滤掉局部变量和当前函数参数，只保留真正需要捕获的外部变量
    // 同时过滤掉无名称的编译器中间变量
    // 以及编译器生成的 _letN 变量（这些是跨函数的中间变量，不应被捕获）
    capturedVars.removeWhere((v) => localVars.contains(v) ||
        funcParams.contains(v) ||
        v.name == null ||
        v.name!.isEmpty ||
        RegExp(r'^_let\d+$').hasMatch(v.name!));

    // 计算需要在 env 中装箱的值类型捕获变量
    // _envBoxedVars: 当前闭包新装箱的（不在 _boxedVars 也不在 _scopeBoxedVars 中）
    // _scopeBoxedVars: 累积所有作用域中已装箱的变量（用于 ->value 访问）
    final savedEnvBoxedVars = Set<VariableDeclaration>.from(_envBoxedVars);
    final savedScopeBoxedVars = Set<VariableDeclaration>.from(_scopeBoxedVars);
    _envBoxedVars.clear();
    for (final v in capturedVars) {
      if (_cppNeedsBoxing(v.type) && !_boxedVars.contains(v) && !_scopeBoxedVars.contains(v)) {
        _envBoxedVars.add(v);
        _scopeBoxedVars.add(v);
      }
    }

    // 检查是否需要模板参数
    final typeParams = <String>[];

    // 检查闭包体是否使用了 ThisExpression（即捕获了 this）
    final capturesThis = _bodyUsesThis(func.body);

    // 如果捕获了 this，获取当前类的指针类型
    String? thisType;
    if (capturesThis && _currentClassName.isNotEmpty) {
      final cls = _classNodes[_currentClassName];
      if (cls != null && cls.typeParameters.isNotEmpty) {
        final targs = cls.typeParameters.map((tp) => tp.name ?? 'T').join(', ');
        thisType = '${_currentClassName}Value<$targs>*';
        // 收集类模板参数
        for (final tp in cls.typeParameters) {
          final tpName = tp.name ?? 'T';
          if (!typeParams.contains(tpName)) {
            typeParams.add(tpName);
          }
        }
      } else {
        thisType = '${_currentClassName}Value*';
      }
    }

    // 检查是否需要模板参数
    for (final v in capturedVars) {
      _collectTypeParameters(v.type, typeParams);
    }

    // 也从闭包自身的返回类型和参数类型中收集模板参数
    _collectTypeParameters(func.returnType, typeParams);
    for (final p in func.positionalParameters) {
      _collectTypeParameters(p.type, typeParams);
    }
    for (final p in func.namedParameters) {
      _collectTypeParameters(p.type, typeParams);
    }

    // 确定 TypeFunction 基类类型
    String returnType;
    if (func.returnType is NeverType ||
        func.returnType is DynamicType ||
        func.returnType is NullType) {
      // 推断返回类型：先从调用上下文推断，再从闭包体推断
      final inferred = _inferNeverReturnType(expr);
      if (inferred != null) {
        returnType = inferred;
      } else {
        returnType = _inferReturnTypeFromBody(func) ?? _cppType(func.returnType);
      }
    } else {
      returnType = _cppType(func.returnType);
    }
    // A throw-only async closure may infer Future<Never>; C++ Promise<T> is
    // invariant, so use its declared function context when one is available.
    final parent = expr.parent;
    if (func.asyncMarker == AsyncMarker.Async && parent is VariableDeclaration &&
        parent.type is FunctionType) {
      final contextualReturn = _cppType((parent.type as FunctionType).returnType);
      if (contextualReturn.startsWith('Promise<')) returnType = contextualReturn;
    }
    final paramTypes = func.positionalParameters.map((p) => _cppType(p.type)).toList();

    String typeFunctionBase;
    if (paramTypes.isEmpty) {
      typeFunctionBase = 'TypeFunction0<$returnType>';
    } else {
      final paramTypesStr = paramTypes.join(', ');
      typeFunctionBase = 'TypeFunction${paramTypes.length}<$returnType, $paramTypesStr>';
    }

    // 生成闭包结构体（带模板参数如果需要）
    final templatePrefix = typeParams.isNotEmpty
        ? 'template<${typeParams.map((tp) => 'typename $tp').join(', ')}>'
        : '';
    final templateArgs = typeParams.isNotEmpty
        ? '<${typeParams.join(', ')}>'
        : '';

    // call 方法 - 设置当前返回类型
    final paramNames = <String>[];
    final paramDecls = paramTypes.isNotEmpty
        ? func.positionalParameters.asMap().entries.map((e) {
            final paramName = _safeTrampParamName(e.value.name ?? 'p${e.key}');
            paramNames.add(paramName);
            return '${paramTypes[e.key]} $paramName';
          }).join(', ')
        : '';

    // 保存并设置当前返回类型
    final savedReturnType = _currentReturnType;
    // 闭包 trampoline 返回 AnyGC*（boxed），但 body 内的 return 语句需要返回原始类型 R
    // 设置 _currentReturnType=returnType 让 return 语句正确处理（lambda 内返回 R，外部 _box）
    _currentReturnType = returnType;
    final savedInClosureTrampoline = _inClosureTrampoline;
    _inClosureTrampoline = true;
    final savedInScopeTypeParams = _inScopeTypeParams;
    // 闭包不是模板函数，但继承外部作用域的模板参数
    // _inScopeTypeParams 保持不变

    // 保存并清除 async 标志（闭包本身不是 async 函数）
    final savedIsAsync = _isAsyncFunction;
    _isAsyncFunction = false;

    // 保存并设置闭包参数名称（用于解决 # 后缀变量名问题）
    final savedParamNames = Set<String>.from(_currentClosureParamNames);
    _currentClosureParamNames
      ..clear()
      ..addAll(paramNames);

    // 保存并清除外部作用域的变量名映射（闭包有自己的作用域）
    // 外部 Let 表达式的变量重命名不应泄漏到闭包体中
    final savedVarNameMappings = Map<String, String>.from(_variableNameMappings);
    final savedDeclaredVariables = Set<String>.from(_declaredVariables);
    _variableNameMappings.clear();
    _declaredVariables.clear();

    // 先生成函数体（以发现嵌套闭包，它们的 struct 需要先定义）
    // 嵌套闭包的 struct 定义写到独立的缓冲区
    final savedStructBuf = _structBuf;
    final nestedClosureBuf = StringBuffer();
    _structBuf = nestedClosureBuf;

    final bodyBuf = StringBuffer();
    if (func.body != null) {
      _emitCppNestedFunctionBody(func, returnType, bodyBuf);
      // 被擦除返回类型（Never/Dynamic/Null）被推断为具体类型时，添加兜底 return
      if ((func.returnType is NeverType ||
           func.returnType is DynamicType ||
           func.returnType is NullType) && returnType != 'void') {
        bodyBuf.writeln('        return ${_cppDefaultValue(returnType)}; /* unreachable */');
      }
    } else {
      if (returnType != 'void') {
        bodyBuf.writeln('        return ${_cppDefaultValue(returnType)};');
      }
    }

    // 恢复 _structBuf
    _structBuf = savedStructBuf;

    // 恢复返回类型和 async 标志
    _currentReturnType = savedReturnType;
    _inClosureTrampoline = savedInClosureTrampoline;
    _isAsyncFunction = savedIsAsync;
    _inScopeTypeParams = savedInScopeTypeParams;
    // 恢复闭包参数名称
    _currentClosureParamNames
      ..clear()
      ..addAll(savedParamNames);
    // 恢复外部作用域的变量名映射
    _variableNameMappings
      ..clear()
      ..addAll(savedVarNameMappings);
    _declaredVariables
      ..clear()
      ..addAll(savedDeclaredVariables);

    // 先输出嵌套闭包的 struct 定义（在被当前闭包引用之前）
    if (nestedClosureBuf.isNotEmpty) {
      _structBuf.write(nestedClosureBuf);
    }

    // ClassInfo subclass declaration（编译期 make_* 初始化）
    if (templatePrefix.isNotEmpty) {
      _structBuf.writeln('$templatePrefix');
    }
    _structBuf.writeln('struct ${closureName}ClassInfo : ClassInfo {};');
    if (templatePrefix.isNotEmpty) {
      _structBuf.writeln('$templatePrefix');
    }
    _structBuf.writeln('struct $closureName : $typeFunctionBase {');

    // 字段：先放 this_（如果捕获了 this），再放其他捕获变量
    if (capturesThis && thisType != null) {
      _structBuf.writeln('    $thisType this_;');
    }
    for (final v in capturedVars) {
      final varName = _cleanName(v.name ?? 'v');
      if (_boxedVars.contains(v) || _scopeBoxedVars.contains(v)) {
        // Box 化变量：存储 box 指针（共享引用）
        final boxType = _cppBoxTypeName(v.type)!;
        _structBuf.writeln('    $boxType* $varName;');
      } else {
        final varType = _cppType(v.type);
        _structBuf.writeln('    $varType $varName;');
      }
    }
    _structBuf.writeln('    static const ${closureName}ClassInfo$templateArgs _classInfo;');

    // 构造函数 — 设置 fnPtr 指向静态 trampoline
    final allCtorParams = <String>[];
    final allInitList = <String>[];
    if (capturesThis && thisType != null) {
      allCtorParams.add('$thisType this_');
      allInitList.add('this_(this_)');
    }
    for (final v in capturedVars) {
      final varName = _cleanName(v.name ?? 'v');
      if (_boxedVars.contains(v) || _scopeBoxedVars.contains(v)) {
        // Box 化变量：接收 box 指针
        final boxType = _cppBoxTypeName(v.type)!;
        allCtorParams.add('$boxType* $varName');
        allInitList.add('$varName($varName)');
      } else {
        final varType = _cppType(v.type);
        allCtorParams.add('$varType $varName');
        allInitList.add('$varName(std::move($varName))');
      }
    }

    // _invoke 参数：直接使用具体类型和参数名
    final typedParams = paramTypes.isNotEmpty
        ? paramTypes.asMap().entries.map((e) => '${paramTypes[e.key]} ${paramNames[e.key]}').join(', ')
        : '';
    final anyPtrParam = 'AnyGC* _env';
    final allTypedParams = typedParams.isNotEmpty
        ? '$anyPtrParam, $typedParams'
        : anyPtrParam;

    // 擦除（boxed）trampoline 参数：统一为 AnyGC*，与 TypeFunctionN::FnPtr 一致
    final erasedParams = <String>['AnyGC* _env'];
    for (var i = 0; i < paramTypes.length; i++) {
      erasedParams.add('AnyGC* _arg$i');
    }
    final allErasedParams = erasedParams.join(', ');
    // 入口拆箱：指针/AnyGC* 参数 static_cast，值类型经 dynAs 拆箱
    final erasedUnboxLines = StringBuffer();
    for (var i = 0; i < paramTypes.length; i++) {
      final paramType = paramTypes[i];
      final paramName = paramNames[i];
      if (paramType == 'AnyGC*' || paramType.endsWith('*')) {
        erasedUnboxLines.writeln('        $paramType $paramName = static_cast<$paramType>(_arg$i);');
      } else {
        erasedUnboxLines.writeln('        $paramType $paramName = dynAs<$paramType>(_arg$i);');
      }
    }

    if (allCtorParams.isNotEmpty) {
      _structBuf.writeln('    $closureName(${allCtorParams.join(', ')}) : ${allInitList.join(', ')} {');
      _structBuf.writeln('        this->fnPtr = &_trampoline;');
      _structBuf.writeln('        AnyGC::_classInfo = &_classInfo;');
      _structBuf.writeln('    }');
    } else {
      _structBuf.writeln('    $closureName() {');
      _structBuf.writeln('        this->fnPtr = &_trampoline;');
      _structBuf.writeln('        AnyGC::_classInfo = &_classInfo;');
      _structBuf.writeln('    }');
    }

    // _invoke — 函数体的唯一宿主，返回具体类型 R。
    // 仅供 _trampoline 委托调用，不对外暴露。
    _structBuf.writeln('    static $returnType _invoke($allTypedParams) {');
    if (capturesThis || capturedVars.isNotEmpty) {
      _structBuf.writeln('        auto* _self = static_cast<$closureName$templateArgs*>(_env);');
      if (capturesThis && thisType != null) {
        _structBuf.writeln('        auto& this_ = _self->this_;');
      }
      for (final v in capturedVars) {
        final varName = _cleanName(v.name ?? 'v');
        _structBuf.writeln('        auto& $varName = _self->$varName;');
      }
    }
    _structBuf.write(bodyBuf);
    _structBuf.writeln('    }');

    // 擦除 trampoline — fnPtr 的统一签名（AnyGC* 参数，AnyGC* 返回）。
    // 入口 dynAs 拆箱 → 委托 _invoke → _box 装箱返回值。
    _structBuf.writeln('    static AnyGC* _trampoline($allErasedParams) {');
    _structBuf.write(erasedUnboxLines.toString());
    final delegateArgs = [paramNames.map((n) => n).join(', ')];
    if (delegateArgs.first.isEmpty) delegateArgs.removeLast();
    final delegateCall = '_invoke(_env${delegateArgs.isNotEmpty ? ', ${delegateArgs.first}' : ''})';
    if (returnType == 'void') {
      _structBuf.writeln('        $delegateCall;');
      _structBuf.writeln('        return nullptr;');
    } else if (emitC) {
      _structBuf.writeln('        return ${_boxReturned(delegateCall, returnType)};');
    } else {
      _structBuf.writeln('        return _box($delegateCall);');
    }
    _structBuf.writeln('    }');
    // GC mark function — marks captured GC pointer fields
    _structBuf.writeln('    static void _gcMark_impl(AnyGC* self, int flag) {');
    _structBuf.writeln('        auto* _env = static_cast<$closureName$templateArgs*>(self);');
    if (capturesThis && thisType != null && _isGcPointerType(thisType)) {
      _structBuf.writeln('        if (_env->this_) _gcEdge(_env->this_, flag);');
    }
    for (final v in capturedVars) {
      final varName = _cleanName(v.name ?? 'v');
      if (_boxedVars.contains(v) || _scopeBoxedVars.contains(v)) {
        _structBuf.writeln('        if (_env->$varName) _gcEdge(_env->$varName, flag);');
      } else {
        final varType = _cppType(v.type);
        if (_isGcPointerType(varType)) {
          _structBuf.writeln('        if (_env->$varName) _gcEdge(_env->$varName, flag);');
        }
      }
    }
    _structBuf.writeln('    }');
    _structBuf.writeln('};');
    if (templatePrefix.isNotEmpty) {
      _structBuf.writeln(templatePrefix);
    }
    _structBuf.writeln(
        'constexpr ${closureName}ClassInfo$templateArgs make_${closureName}ClassInfo() {');
    _structBuf.writeln('    ${closureName}ClassInfo$templateArgs ci{};');
    _structBuf.writeln('    ci.typeId = dart2cpp_type_id("Closure");');
    _structBuf.writeln('    ci.typeName = "Closure";');
    _structBuf.writeln('    ci.destroy = &_gcDestroy<$closureName$templateArgs>;');
    _structBuf.writeln('    ci.gcMark = &$closureName$templateArgs::_gcMark_impl;');
    _structBuf.writeln('    return ci;');
    _structBuf.writeln('}');
    if (templatePrefix.isNotEmpty) {
      _structBuf.writeln(templatePrefix);
    }
    _structBuf.writeln(
        'inline constexpr ${closureName}ClassInfo$templateArgs $closureName$templateArgs::_classInfo = make_${closureName}ClassInfo$templateArgs();');
    _structBuf.writeln();

    // 创建闭包实例
    final allArgs = <String>[];
    if (capturesThis && thisType != null) {
      allArgs.add('this_');
    }
    for (final v in capturedVars) {
      final varName = _cleanName(v.name ?? 'v');
      if (_boxedVars.contains(v)) {
        // 已在声明处装箱 — 直接传递 box 指针
        allArgs.add(varName);
      } else if (_envBoxedVars.contains(v)) {
        // 未在声明处装箱 — 创建新 box 包装值
        final boxType = _cppBoxTypeName(v.type)!;
        allArgs.add('new $boxType($varName)');
      } else {
        allArgs.add(varName);
      }
    }
    final args = allArgs.join(', ');
    // 使用 static_cast 确保返回类型与声明的 TypeFunction 基类匹配
    final result = 'GC::allocateLocal(static_cast<$typeFunctionBase*>(new $closureName$templateArgs($args)))';
    // 恢复 _envBoxedVars 和 _scopeBoxedVars
    _envBoxedVars
      ..clear()
      ..addAll(savedEnvBoxedVars);
    _scopeBoxedVars
      ..clear()
      ..addAll(savedScopeBoxedVars);
    return result;
  }

  /// 从调用上下文推断闭包返回类型（支持 Never/Dynamic/Null）
  String? _inferNeverReturnType(FunctionExpression expr) {
    // 查找父节点：FunctionExpression → Arguments → StaticInvocation/ConstructorInvocation
    final parent = expr.parent;
    if (parent is Arguments) {
      final grandParent = parent.parent;
      StaticInvocation? staticInv;
      ConstructorInvocation? ctorInv;
      if (grandParent is StaticInvocation) {
        staticInv = grandParent;
      } else if (grandParent is ConstructorInvocation) {
        ctorInv = grandParent;
      }

      if (staticInv != null || ctorInv != null) {
        final args = staticInv?.arguments ?? ctorInv!.arguments;
        final idx = parent.positional.indexOf(expr);
        if (idx >= 0 && idx < args.positional.length) {
          // 从目标函数的参数类型获取期望的 TypeFunction 类型
          final target = staticInv?.target ?? ctorInv!.target;
          FunctionNode? targetFunc;
          if (target is Procedure) targetFunc = target.function;
          else if (target is Constructor) targetFunc = target.function;
          if (targetFunc != null && idx < targetFunc.positionalParameters.length) {
            final paramType = targetFunc.positionalParameters[idx].type;
            // 处理 InterfaceType (TypeFunction0<R>*)
            if (paramType is InterfaceType) {
              final name = paramType.classNode.name;
              if (name.startsWith('TypeFunction') && paramType.typeArguments.isNotEmpty) {
                final resolved = _resolveClosureTypeArg(
                    paramType.typeArguments[0], targetFunc, args.types);
                if (resolved != null) return resolved;
              }
            }
            // 处理 FunctionType (T Function())
            if (paramType is FunctionType) {
              final resolved = _resolveClosureTypeArg(
                  paramType.returnType, targetFunc, args.types);
              if (resolved != null) return resolved;
            }
          }
        }
      }
    }
    return null;
  }

  /// 解析闭包返回类型中的类型参数（支持 Never/Dynamic/Null 推断）
  String? _resolveClosureTypeArg(
      DartType typeArg, FunctionNode targetFunc, List<DartType> callTypes) {
    if (typeArg is TypeParameterType) {
      final paramName = typeArg.parameter.name;
      final tpIdx = targetFunc.typeParameters.indexWhere((tp) => tp.name == paramName);
      if (tpIdx >= 0 && tpIdx < callTypes.length) {
        return _cppType(callTypes[tpIdx]);
      }
    } else if (typeArg is VoidType) {
      return 'void';
    } else if (typeArg is! DynamicType) {
      return _cppType(typeArg);
    }
    return null;
  }

  /// 从闭包体的 return 语句推断返回类型
  String? _inferReturnTypeFromBody(FunctionNode func) {
    final returnTypes = <String>{};
    _collectReturnTypes(func.body, returnTypes);
    if (returnTypes.isEmpty) return 'void';
    if (returnTypes.length == 1) return returnTypes.first;
    return null;
  }

  void _collectReturnTypes(Statement? stmt, Set<String> out) {
    if (stmt == null) return;
    if (stmt is ReturnStatement) {
      if (stmt.expression != null) {
        final type = _getReturnTypeOfExpression(stmt.expression!);
        if (type != null) out.add(type);
      }
      return;
    }
    if (stmt is Block) {
      for (final s in stmt.statements) {
        _collectReturnTypes(s, out);
      }
    } else if (stmt is IfStatement) {
      _collectReturnTypes(stmt.then, out);
      if (stmt.otherwise != null) {
        _collectReturnTypes(stmt.otherwise!, out);
      }
    } else if (stmt is WhileStatement) {
      _collectReturnTypes(stmt.body, out);
    } else if (stmt is ForStatement) {
      _collectReturnTypes(stmt.body, out);
    } else if (stmt is ForInStatement) {
      _collectReturnTypes(stmt.body, out);
    } else if (stmt is DoStatement) {
      _collectReturnTypes(stmt.body, out);
    } else if (stmt is TryCatch) {
      _collectReturnTypes(stmt.body, out);
      for (final catch_ in stmt.catches) {
        _collectReturnTypes(catch_.body, out);
      }
    } else if (stmt is TryFinally) {
      _collectReturnTypes(stmt.body, out);
      _collectReturnTypes(stmt.finalizer, out);
    } else if (stmt is LabeledStatement) {
      _collectReturnTypes(stmt.body, out);
    } else if (stmt is SwitchStatement) {
      for (final case_ in stmt.cases) {
        _collectReturnTypes(case_.body, out);
      }
    }
  }

  String? _getReturnTypeOfExpression(Expression expr) {
    if (expr is IntLiteral) return 'int64_t';
    if (expr is DoubleLiteral) return 'double';
    if (expr is BoolLiteral) return 'bool';
    if (expr is StringLiteral) return 'string';
    if (expr is NullLiteral) return 'AnyGC*';
    if (expr is FunctionExpression) return null;
    final dartType = _getExpressionType(expr);
    if (dartType == null) return null;
    final cppType = _cppType(dartType);
    if (cppType == 'AnyGC*') return null;
    return cppType;
  }

  /// 收集函数内部声明的局部变量
  void _collectLocalVars(TreeNode node, Set<VariableDeclaration> out) {
    if (node is VariableDeclaration) {
      out.add(node);
    }
    if (node is Statement) {
      _collectLocalVarsFromStatement(node, out);
    } else if (node is Expression) {
      _collectLocalVarsFromExpression(node, out);
    }
  }

  void _collectLocalVarsFromStatement(Statement stmt, Set<VariableDeclaration> out) {
    if (stmt is Block) {
      for (final s in stmt.statements) {
        _collectLocalVarsFromStatement(s, out);
      }
    } else if (stmt is ExpressionStatement) {
      _collectLocalVarsFromExpression(stmt.expression, out);
    } else if (stmt is ReturnStatement && stmt.expression != null) {
      _collectLocalVarsFromExpression(stmt.expression!, out);
    } else if (stmt is VariableDeclaration) {
      out.add(stmt);
      if (stmt.initializer != null) {
        _collectLocalVarsFromExpression(stmt.initializer!, out);
      }
    } else if (stmt is IfStatement) {
      _collectLocalVarsFromExpression(stmt.condition, out);
      _collectLocalVarsFromStatement(stmt.then, out);
      if (stmt.otherwise != null) {
        _collectLocalVarsFromStatement(stmt.otherwise!, out);
      }
    } else if (stmt is WhileStatement) {
      _collectLocalVarsFromExpression(stmt.condition, out);
      _collectLocalVarsFromStatement(stmt.body, out);
    } else if (stmt is ForStatement) {
      for (final v in stmt.variables) {
        out.add(v);
        _collectLocalVarsFromStatement(v, out);
      }
      if (stmt.condition != null) {
        _collectLocalVarsFromExpression(stmt.condition!, out);
      }
      for (final u in stmt.updates) {
        _collectLocalVarsFromExpression(u, out);
      }
      _collectLocalVarsFromStatement(stmt.body, out);
    } else if (stmt is TryCatch) {
      _collectLocalVarsFromStatement(stmt.body, out);
      for (final catch_ in stmt.catches) {
        if (catch_.exception != null) out.add(catch_.exception!);
        if (catch_.stackTrace != null) out.add(catch_.stackTrace!);
        _collectLocalVarsFromStatement(catch_.body, out);
      }
    } else if (stmt is TryFinally) {
      _collectLocalVarsFromStatement(stmt.body, out);
      _collectLocalVarsFromStatement(stmt.finalizer, out);
    } else if (stmt is FunctionDeclaration) {
      out.add(stmt.variable);
    }
  }

  void _collectLocalVarsFromExpression(Expression expr, Set<VariableDeclaration> out) {
    if (expr is Let) {
      out.add(expr.variable);
      if (expr.variable.initializer != null) {
        _collectLocalVarsFromExpression(expr.variable.initializer!, out);
      }
      _collectLocalVarsFromExpression(expr.body, out);
    } else if (expr is ConditionalExpression) {
      _collectLocalVarsFromExpression(expr.condition, out);
      _collectLocalVarsFromExpression(expr.then, out);
      _collectLocalVarsFromExpression(expr.otherwise, out);
    } else if (expr is InstanceInvocation) {
      _collectLocalVarsFromExpression(expr.receiver, out);
      for (final arg in expr.arguments.positional) {
        _collectLocalVarsFromExpression(arg, out);
      }
    } else if (expr is StaticInvocation) {
      for (final arg in expr.arguments.positional) {
        _collectLocalVarsFromExpression(arg, out);
      }
    } else if (expr is StringConcatenation) {
      for (final e in expr.expressions) {
        _collectLocalVarsFromExpression(e, out);
      }
    }
  }


  /// 从类型中收集所有类型参数
  void _collectTypeParameters(DartType type, List<String> typeParams) {
    if (type is TypeParameterType) {
      final paramName = type.parameter.name ?? 'T';
      if (!typeParams.contains(paramName)) {
        typeParams.add(paramName);
      }
    } else if (type is InterfaceType && type.typeArguments.isNotEmpty) {
      for (final arg in type.typeArguments) {
        _collectTypeParameters(arg, typeParams);
      }
    } else if (type is FunctionType) {
      _collectTypeParameters(type.returnType, typeParams);
      for (final param in type.positionalParameters) {
        _collectTypeParameters(param, typeParams);
      }
      for (final param in type.namedParameters) {
        _collectTypeParameters(param.type, typeParams);
      }
    }
  }

  /// 检查闭包体中是否使用了 ThisExpression 或 this 变量
  bool _bodyUsesThis(TreeNode? node) {
    if (node == null) return false;
    if (node is ThisExpression) return true;
    if (node is VariableGet && (node.variable.name == 'this' || node.variable.name == 'this_')) return true;
    if (node is FunctionExpression) return false; // 不进入嵌套闭包
    bool found = false;
    if (node is Block) {
      for (final s in node.statements) {
        if (_bodyUsesThis(s)) return true;
      }
    } else if (node is ExpressionStatement) {
      return _bodyUsesThis(node.expression);
    } else if (node is ReturnStatement) {
      return _bodyUsesThis(node.expression);
    } else if (node is VariableDeclaration) {
      return _bodyUsesThis(node.initializer);
    } else if (node is Let) {
      return _bodyUsesThis(node.variable.initializer) || _bodyUsesThis(node.body);
    } else if (node is StaticInvocation) {
      for (final a in node.arguments.positional) {
        if (_bodyUsesThis(a)) return true;
      }
    } else if (node is FunctionInvocation) {
      if (_bodyUsesThis(node.receiver)) return true;
      for (final a in node.arguments.positional) {
        if (_bodyUsesThis(a)) return true;
      }
    } else if (node is InstanceInvocation) {
      if (_bodyUsesThis(node.receiver)) return true;
      for (final a in node.arguments.positional) {
        if (_bodyUsesThis(a)) return true;
      }
    } else if (node is InstanceGet) {
      return _bodyUsesThis(node.receiver);
    } else if (node is InstanceSet) {
      return _bodyUsesThis(node.receiver) || _bodyUsesThis(node.value);
    } else if (node is ConditionalExpression) {
      return _bodyUsesThis(node.condition) || _bodyUsesThis(node.then) || _bodyUsesThis(node.otherwise);
    } else if (node is StringConcatenation) {
      for (final e in node.expressions) {
        if (_bodyUsesThis(e)) return true;
      }
    } else if (node is LogicalExpression) {
      return _bodyUsesThis(node.left) || _bodyUsesThis(node.right);
    } else if (node is Not) {
      return _bodyUsesThis(node.operand);
    } else if (node is ConstructorInvocation) {
      for (final a in node.arguments.positional) {
        if (_bodyUsesThis(a)) return true;
      }
    } else if (node is TryCatch) {
      if (_bodyUsesThis(node.body)) return true;
      for (final catch_ in node.catches) {
        if (_bodyUsesThis(catch_.body)) return true;
      }
    } else if (node is TryFinally) {
      if (_bodyUsesThis(node.body)) return true;
      if (_bodyUsesThis(node.finalizer)) return true;
    } else if (node is IfStatement) {
      if (_bodyUsesThis(node.condition)) return true;
      if (_bodyUsesThis(node.then)) return true;
      if (node.otherwise != null && _bodyUsesThis(node.otherwise)) return true;
    } else if (node is WhileStatement) {
      if (_bodyUsesThis(node.condition)) return true;
      if (_bodyUsesThis(node.body)) return true;
    } else if (node is ForStatement) {
      for (final v in node.variables) {
        if (_bodyUsesThis(v)) return true;
      }
      if (node.condition != null && _bodyUsesThis(node.condition)) return true;
      for (final u in node.updates) {
        if (_bodyUsesThis(u)) return true;
      }
      if (_bodyUsesThis(node.body)) return true;
    }
    return found;
  }

  void _collectCapturedVars(TreeNode node, List<VariableDeclaration> out) {
    if (node is VariableGet) {
      final decl = node.variable;
      if (!out.contains(decl)) {
        out.add(decl);
      }
    }
    // 使用递归遍历代替 visitChildren
    if (node is Statement) {
      _collectCapturedVarsFromStatement(node, out);
    } else if (node is Expression) {
      _collectCapturedVarsFromExpression(node, out);
    }
  }

  void _collectCapturedVarsFromStatement(Statement stmt, List<VariableDeclaration> out) {
    if (stmt is Block) {
      for (final s in stmt.statements) {
        _collectCapturedVarsFromStatement(s, out);
      }
    } else if (stmt is ExpressionStatement) {
      _collectCapturedVarsFromExpression(stmt.expression, out);
    } else if (stmt is ReturnStatement && stmt.expression != null) {
      _collectCapturedVarsFromExpression(stmt.expression!, out);
    } else if (stmt is VariableDeclaration && stmt.initializer != null) {
      _collectCapturedVarsFromExpression(stmt.initializer!, out);
    } else if (stmt is IfStatement) {
      _collectCapturedVarsFromExpression(stmt.condition, out);
      _collectCapturedVarsFromStatement(stmt.then, out);
      if (stmt.otherwise != null) {
        _collectCapturedVarsFromStatement(stmt.otherwise!, out);
      }
    } else if (stmt is WhileStatement) {
      _collectCapturedVarsFromExpression(stmt.condition, out);
      _collectCapturedVarsFromStatement(stmt.body, out);
    } else if (stmt is ForStatement) {
      for (final v in stmt.variables) {
        _collectCapturedVarsFromStatement(v, out);
      }
      if (stmt.condition != null) {
        _collectCapturedVarsFromExpression(stmt.condition!, out);
      }
      for (final u in stmt.updates) {
        _collectCapturedVarsFromExpression(u, out);
      }
      _collectCapturedVarsFromStatement(stmt.body, out);
    } else if (stmt is TryCatch) {
      _collectCapturedVarsFromStatement(stmt.body, out);
      for (final catch_ in stmt.catches) {
        _collectCapturedVarsFromStatement(catch_.body, out);
      }
    } else if (stmt is TryFinally) {
      _collectCapturedVarsFromStatement(stmt.body, out);
      _collectCapturedVarsFromStatement(stmt.finalizer, out);
    } else if (stmt is FunctionDeclaration && stmt.function.body != null) {
      final nested = <VariableDeclaration>[];
      _collectCapturedVarsFromStatement(stmt.function.body!, nested);
      final skip = <VariableDeclaration>{
        stmt.variable,
        ...stmt.function.positionalParameters,
        ...stmt.function.namedParameters,
      };
      final locals = <VariableDeclaration>{};
      _collectLocalVars(stmt.function.body!, locals);
      for (final v in nested) {
        if (!skip.contains(v) && !locals.contains(v) && !out.contains(v)) out.add(v);
      }
    }
  }

  /// 穿透调用实参（位置 + 命名）收集捕获变量
  void _collectCapturedVarsFromArgs(Arguments args, List<VariableDeclaration> out) {
    for (final arg in args.positional) {
      _collectCapturedVarsFromExpression(arg, out);
    }
    for (final named in args.named) {
      _collectCapturedVarsFromExpression(named.value, out);
    }
  }

  void _collectCapturedVarsFromExpression(Expression expr, List<VariableDeclaration> out) {
    if (expr is VariableGet) {
      final decl = expr.variable;
      if (!out.contains(decl)) {
        out.add(decl);
      }
    } else if (expr is VariableSet) {
      // VariableSet 修改捕获的变量，需要同时收集该变量
      final decl = expr.variable;
      if (!out.contains(decl)) {
        out.add(decl);
      }
      _collectCapturedVarsFromExpression(expr.value, out);
    } else if (expr is InstanceInvocation) {
      _collectCapturedVarsFromExpression(expr.receiver, out);
      _collectCapturedVarsFromArgs(expr.arguments, out);
    } else if (expr is StaticInvocation) {
      _collectCapturedVarsFromArgs(expr.arguments, out);
    } else if (expr is StringConcatenation) {
      for (final e in expr.expressions) {
        _collectCapturedVarsFromExpression(e, out);
      }
    } else if (expr is ConditionalExpression) {
      _collectCapturedVarsFromExpression(expr.condition, out);
      _collectCapturedVarsFromExpression(expr.then, out);
      _collectCapturedVarsFromExpression(expr.otherwise, out);
    } else if (expr is EqualsCall) {
      _collectCapturedVarsFromExpression(expr.left, out);
      _collectCapturedVarsFromExpression(expr.right, out);
    } else if (expr is InstanceGet) {
      _collectCapturedVarsFromExpression(expr.receiver, out);
    } else if (expr is InstanceSet) {
      _collectCapturedVarsFromExpression(expr.receiver, out);
      _collectCapturedVarsFromExpression(expr.value, out);
    } else if (expr is Not) {
      _collectCapturedVarsFromExpression(expr.operand, out);
    } else if (expr is LogicalExpression) {
      _collectCapturedVarsFromExpression(expr.left, out);
      _collectCapturedVarsFromExpression(expr.right, out);
    } else if (expr is ListLiteral) {
      for (final e in expr.expressions) {
        _collectCapturedVarsFromExpression(e, out);
      }
    } else if (expr is MapLiteral) {
      for (final entry in expr.entries) {
        _collectCapturedVarsFromExpression(entry.key, out);
        _collectCapturedVarsFromExpression(entry.value, out);
      }
    } else if (expr is SetLiteral) {
      for (final e in expr.expressions) {
        _collectCapturedVarsFromExpression(e, out);
      }
    } else if (expr is AsExpression) {
      _collectCapturedVarsFromExpression(expr.operand, out);
    } else if (expr is IsExpression) {
      _collectCapturedVarsFromExpression(expr.operand, out);
    } else if (expr is FunctionInvocation) {
      _collectCapturedVarsFromExpression(expr.receiver, out);
      _collectCapturedVarsFromArgs(expr.arguments, out);
    } else if (expr is LocalFunctionInvocation) {
      if (!out.contains(expr.variable)) out.add(expr.variable);
      _collectCapturedVarsFromArgs(expr.arguments, out);
    } else if (expr is AwaitExpression) {
      _collectCapturedVarsFromExpression(expr.operand, out);
    } else if (expr is Throw) {
      _collectCapturedVarsFromExpression(expr.expression, out);
    } else if (expr is ConstructorInvocation) {
      _collectCapturedVarsFromArgs(expr.arguments, out);
    } else if (expr is Let) {
      if (expr.variable.initializer != null) {
        _collectCapturedVarsFromExpression(expr.variable.initializer!, out);
      }
      _collectCapturedVarsFromExpression(expr.body, out);
    } else if (expr is FunctionExpression) {
      // 递归收集嵌套闭包中引用的变量，但排除嵌套闭包自己的参数
      final func = expr.function;
      if (func.body != null) {
        // 先收集嵌套闭包体中引用的所有变量
        final nestedCaptured = <VariableDeclaration>[];
        _collectCapturedVarsFromStatement(func.body!, nestedCaptured);

        // 排除嵌套闭包自己的参数
        final nestedParams = <VariableDeclaration>{};
        nestedParams.addAll(func.positionalParameters);
        nestedParams.addAll(func.namedParameters);

        // 只添加不在嵌套闭包参数中的变量
        for (final v in nestedCaptured) {
          if (!nestedParams.contains(v) && !out.contains(v)) {
            out.add(v);
          }
        }
      }
    }
  }

  void _emitCppStmtToBuffer(Statement stmt, StringBuffer buf) {
    final oldBuf = _implBuf;
    _implBuf = buf;
    _emitCppStmt(stmt, buf);
    _implBuf = oldBuf;
  }

  String _emitCppFunctionInvocation(FunctionInvocation expr) {
    // 检查是否是 IIFE (Immediately Invoked Function Expression) 模式
    // 即 (() { ... })() 形式的调用，应该生成内联 lambda
    if (expr.receiver is FunctionExpression) {
      final funcExpr = expr.receiver as FunctionExpression;
      final func = funcExpr.function;
      // 如果函数没有参数且没有捕获变量，可以生成简单的内联 lambda
      if (func.positionalParameters.isEmpty && func.namedParameters.isEmpty) {
        final returnType = _cppType(func.returnType);
        final bodyBuf = StringBuffer();
        _emitCppNestedFunctionBody(func, returnType, bodyBuf);
        var body = bodyBuf.toString().trim();
        // 如果 body 是 return 语句，提取表达式并包装在 lambda 中
        if (body.startsWith('return ') && body.endsWith(';')) {
          final exprStr = body.substring(7, body.length - 1).trim();
          // 使用 IIFE 确保 Let 表达式的变量在作用域内
          return '([&]() -> $returnType { return $exprStr; })()';
        }
        return '([&]() -> $returnType { $body })()';
      }
    }

    final receiver = _emitCppExpr(expr.receiver);
    final argExprs = expr.arguments.positional.map((e) => _emitCppExpr(e)).toList();

    // Typed dispatch: when receiver has a known FunctionType, call fnPtr directly
    final receiverType = _getExpressionType(expr.receiver);
    if (receiverType is FunctionType) {
      final returnType = _cppType(receiverType.returnType);
      final paramTypes = receiverType.positionalParameters.map(_cppType).toList();

      final convertedArgs = <String>[];
      for (var i = 0; i < argExprs.length; i++) {
        final arg = argExprs[i];
        // fnPtr 统一擦除签名：实参一律装箱为 AnyGC*（指针 static_cast，值类型 _box）
        convertedArgs.add(_isAnyPtrResult(arg) ? arg : '_box($arg)');
      }

      final callExpr = convertedArgs.isEmpty
          ? '$receiver->fnPtr($receiver)'
          : '$receiver->fnPtr($receiver, ${convertedArgs.join(', ')})';

      if (returnType == 'void') {
        return callExpr;
      }
      if (returnType == 'AnyGC*') {
        return callExpr;
      }
      return 'dynAs<$returnType>($callExpr)';
    }

    // Type-erased fallback: downcast from AnyGC* (legal) for unknown receiver types
    final argCount = argExprs.length;
    final anyArgs = List.filled(argCount, 'AnyGC*').join(', ');
    final typeArgs = anyArgs.isEmpty ? 'AnyGC*' : 'AnyGC*, $anyArgs';
    final castReceiver = 'static_cast<TypeFunctionN<$typeArgs>*>($receiver)';
    if (argExprs.isEmpty) return '$castReceiver->fnPtr($castReceiver)';
    final wrappedArgs = argExprs.map((a) => '_box($a)').join(', ');
    return '$castReceiver->fnPtr($castReceiver, $wrappedArgs)';
  }

  String _emitCppAwait(AwaitExpression expr) {
    final operand = _emitCppExpr(expr.operand);
    // 推断返回类型，默认为 AnyPtr
    final resultType = _inferAwaitReturnType(expr.operand);
    // sm_await<T> returns T, so no conversion needed
    // When T is AnyGC*, primitive args need boxing
    final boxedOperand = resultType == 'AnyGC*' ? '_box($operand)' : operand;
    return 'sm_await<$resultType>($boxedOperand)';
  }

  String _inferAwaitReturnType(Expression expr) {
    // 尝试从表达式类型推断 await 的返回类型
    // 由于无法直接获取静态类型，我们从表达式的结构推断
    if (expr is StaticInvocation) {
      final target = expr.target;
      final returnType = target.function.returnType;
      if (returnType is InterfaceType && returnType.classNode.name == 'Future') {
        final typeArgs = returnType.typeArguments;
        if (typeArgs.isNotEmpty) {
          final resolved = _cppType(typeArgs[0]);
          // 避免使用裸类型参数（如 T），改为 AnyPtr
          if (_isCppTypeParameter(resolved)) return 'AnyGC*';
          if (resolved == 'void') return 'int';
          return resolved;
        }
      }
      if (returnType is FutureOrType) {
        final resolved = _cppType(returnType.typeArgument);
        if (_isCppTypeParameter(resolved)) return 'AnyGC*';
        if (resolved == 'void') return 'int';
        return resolved;
      }
    } else if (expr is InstanceInvocation) {
      final target = expr.interfaceTarget;
      final returnType = target.function.returnType;
      if (returnType is InterfaceType && returnType.classNode.name == 'Future') {
        final typeArgs = returnType.typeArguments;
        if (typeArgs.isNotEmpty) {
          final resolved = _cppType(typeArgs[0]);
          if (_isCppTypeParameter(resolved)) return 'AnyGC*';
          if (resolved == 'void') return 'int';
          return resolved;
        }
      }
      if (returnType is FutureOrType) {
        final resolved = _cppType(returnType.typeArgument);
        if (_isCppTypeParameter(resolved)) return 'AnyGC*';
        if (resolved == 'void') return 'int';
        return resolved;
      }
    } else if (expr is ConstructorInvocation) {
      final target = expr.target;
      final enclosing = target.enclosingClass;
      if (enclosing.name == 'Future' || enclosing.name == '_Future') {
        final typeArgs = expr.arguments.types;
        if (typeArgs.isNotEmpty) {
          final resolved = _cppType(typeArgs[0]);
          if (_isCppTypeParameter(resolved)) return 'AnyGC*';
          if (resolved == 'void') return 'int';
          return resolved;
        }
      }
    }
    return 'AnyGC*';
  }

  /// 检查 C++ 类型名是否是裸类型参数（如 T, E, R 等），
  /// 这些在非模板上下文中不可用
  bool _isCppTypeParameter(String cppType) {
    if (cppType.isEmpty) return false;
    // 裸类型参数通常是单个大写字母
    if (cppType.length == 1 && cppType.codeUnitAt(0) >= 65 && cppType.codeUnitAt(0) <= 90) {
      return true;
    }
    // 以 T 开头后跟大写字母的名称（如 TInput, TOutput, TNewOutput, TR, TKey, TValue）
    if (cppType.startsWith('T') && cppType.length > 1 &&
        cppType.codeUnitAt(1) >= 65 && cppType.codeUnitAt(1) <= 90 &&
        !cppType.contains('::') && !cppType.contains('*') && !cppType.contains('<')) {
      return true;
    }
    return false;
  }

  /// 检查 C++ 类型字符串是否包含未解析的类型参数（如 PipelineValue<TInput, TNewOutput>）
  bool _containsTypeParameter(String cppType) {
    // 检查模板参数部分 <...>
    final templateMatch = RegExp(r'<(.+)>').firstMatch(cppType);
    if (templateMatch != null) {
      final args = _splitTemplateArgs(templateMatch.group(1)!);
      for (final arg in args) {
        final trimmed = arg.trim();
        if (_isCppTypeParameter(trimmed)) return true;
        // 递归检查嵌套模板
        if (trimmed.contains('<') && _containsTypeParameter(trimmed)) return true;
      }
    }
    return false;
  }

  /// 检查 C++ 类型是否包含不在给定作用域名称集合内的模板类型参数
  bool _containsUnresolvedTypeParam(String cppType, Set<String> inScopeNames) {
    final templateMatch = RegExp(r'<(.+)>').firstMatch(cppType);
    if (templateMatch != null) {
      final args = _splitTemplateArgs(templateMatch.group(1)!);
      for (final arg in args) {
        final trimmed = arg.trim();
        if (_isCppTypeParameter(trimmed) && !inScopeNames.contains(trimmed)) return true;
        if (trimmed.contains('<') && _containsUnresolvedTypeParam(trimmed, inScopeNames)) return true;
      }
    }
    return false;
  }

  /// 检查类型字符串是否包含不在作用域内的类型参数（如 R2, T 等）
  bool _typeHasUnresolvedParam(String cppType, Set<String> inScopeNames) {
    // 提取所有看起来像类型参数的标识符（单个大写字母，或大写字母开头后跟字母/数字）
    final matches = RegExp(r'\b([A-Z][A-Za-z0-9]*)\b').allMatches(cppType);
    for (final m in matches) {
      final name = m.group(1)!;
      // 排除已知的 C++ 类型名
      if (['AnyGC*', 'AnyGC', 'List', 'Map', 'Set', 'TypeFunction0',
            'TypeFunction1', 'TypeFunction2', 'Promise'].contains(name)) continue;
      // 如果看起来像类型参数（短名称）且不在作用域内
      if (name.length <= 3 && name.codeUnitAt(0) >= 65 && name.codeUnitAt(0) <= 90 &&
          !inScopeNames.contains(name)) {
        return true;
      }
    }
    return false;
  }

  /// 替换复合类型（如 TypeFunction1<R, T>*）中未解析的类型参数为 AnyPtr
  String _replaceUnresolvedTypeParamsInComposite(String cppType, Set<String> classParamNames, Set<String> methodParamNames) {
    final templateMatch = RegExp(r'<(.+)>').firstMatch(cppType);
    if (templateMatch == null) return cppType;

    final allInScope = {...classParamNames, ...methodParamNames};
    final argsStr = templateMatch.group(1)!;
    final args = _splitTopLevel(argsStr);
    bool changed = false;
    final newArgs = args.map((arg) {
      final trimmed = arg.trim();
      if (_isTemplateTypeParam(trimmed) && !allInScope.contains(trimmed)) {
        changed = true;
        return 'AnyGC*';
      }
      // 递归处理嵌套模板
      if (trimmed.contains('<')) {
        final replaced = _replaceUnresolvedTypeParamsInComposite(trimmed, classParamNames, methodParamNames);
        if (replaced != trimmed) changed = true;
        return replaced;
      }
      return arg;
    }).toList();

    if (!changed) return cppType;
    final prefix = cppType.substring(0, templateMatch.start);
    final suffix = cppType.substring(templateMatch.end);
    return '$prefix<${newArgs.join(',')}>$suffix';
  }

  /// 检查 C++ 类型是否包含不在当前作用域内的模板类型参数
  bool _hasOutOfScopeTypeParam(String cppType) {
    final templateMatch = RegExp(r'<(.+)>').firstMatch(cppType);
    if (templateMatch != null) {
      final args = _splitTemplateArgs(templateMatch.group(1)!);
      for (final arg in args) {
        final trimmed = arg.trim();
        if (_isCppTypeParameter(trimmed) && !_inScopeTypeParams.contains(trimmed)) return true;
        if (trimmed.contains('<') && _hasOutOfScopeTypeParam(trimmed)) return true;
      }
    }
    return false;
  }

  String _emitCppThrow(Throw expr) {
    final value = _emitCppExpr(expr.expression);
    if (emitC) {
      final thrownType = _getExpressionType(expr.expression);
      if (thrownType is InterfaceType && _userClasses.contains(thrownType.classNode.name)) {
        return 'dart_throw_obj((AnyGC*)($value))';
      }
    }
    // 检查是否已经是 DartException 或其子类
    if (value.startsWith('DartException') ||
        value.startsWith('DartArgumentError') ||
        value.startsWith('DartStateError') ||
        value.startsWith('DartRangeError') ||
        value.startsWith('DartFormatException') ||
        value.startsWith('DartUnsupportedError') ||
        value.startsWith('DartUnimplementedError')) {
      return 'throw $value';
    }
    // 检查是否已经是 std::exception 子类（排除 string）
    if (value.startsWith('std::') && !value.startsWith('string')) {
      return 'throw $value';
    }
    // 如果 value 已经是字符串字面量或 string，直接使用
    if (value.startsWith('"') || value.startsWith('dart_str(') || value.startsWith('string(')) {
      return 'throw DartException($value)';
    }
    // 检查是否是 Box 类型（StringBox, IntBox, DoubleBox, BoolBox, ObjectBox）
    // 从 GC::allocateLocal(new XxxBox(...)) 提取值
    final boxMatch = RegExp(r'GC::allocateLocal\(new (String|Int|Double|Bool|Object)Box\((.+)\)\)$').firstMatch(value);
    if (boxMatch != null) {
      final boxType = boxMatch.group(1)!;
      final innerValue = boxMatch.group(2)!;
      if (boxType == 'String') {
        return 'throw DartException($innerValue)';
      }
      // 对于非字符串类型，转换为字符串
      return 'throw DartException(_toStr($innerValue))';
    }
    // 检查是否是 StringBox* 变量
    if (value.endsWith('Box') || value.contains('Box(')) {
      return 'throw DartException(dart_str($value))';
    }
    // 兜底：尝试 dart_str
    return 'throw DartException(dart_str($value))';
  }

  String _emitCppStaticGet(StaticGet expr) {
    final target = expr.target;
    if (target is Field) {
      final fieldName = _cleanName(target.name.text);
      // 检查是否属于特定类（如 GlobalScheduler.instance）
      final enclosingClass = target.enclosingClass;
      if (enclosingClass != null) {
        final className = enclosingClass.name;
        if (className == 'GlobalScheduler' && fieldName == 'instance') {
          return 'GlobalScheduler::instance()';
        }
        // 对于枚举类的静态字段，使用 ClassName::fieldName
        if (_enumNames.contains(className)) {
          return '$className::$fieldName';
        }
        // 用户类的静态字段通过懒初始化访问器读取。
        if (_userClasses.contains(className) || _mixinNames.contains(className)) {
          return '${_staticFieldAccessorName(target)}()';
        }
        return fieldName;
      }
      return '${_staticFieldAccessorName(target)}()';
    }
    if (target is Procedure) {
      final procName = _cleanName(target.name.text);
      final enclosingClass = target.enclosingClass;
      if (enclosingClass != null) {
        if (enclosingClass.name == 'GlobalScheduler') {
          return 'GlobalScheduler::$procName';
        }
        // 用户类的静态 getter：调用 lowered getter 函数
        if (_userClasses.contains(enclosingClass.name) && target.isGetter) {
          final cleanClassName = _cleanName(enclosingClass.name);
          return '${cleanClassName}_get_$procName()';
        }
        // 用户类的其他静态方法引用
        if (_userClasses.contains(enclosingClass.name)) {
          final cleanClassName = _cleanName(enclosingClass.name);
          return '${cleanClassName}_$procName';
        }
      }
      return procName;
    }
    return '/* StaticGet */';
  }

  String _emitCppStaticSet(StaticSet expr) {
    final target = expr.target;
    final value = _emitCppExpr(expr.value);
    if (target is Field) {
      final ownerName = target.enclosingClass?.name;
      final fieldName = _cleanName(target.name.text);
      final fieldAccess = ownerName == null ||
              _userClasses.contains(ownerName) ||
              _mixinNames.contains(ownerName)
          ? '${_staticFieldAccessorName(target)}()'
          : fieldName;
      final fieldType = _cppType(target.type);
      // F3/F4 修复：GC 对象指针类型的静态字段赋值时，
      // 旧值移出 root 集（避免永久钉住），新值注册为 root
      if (fieldType.endsWith('*') &&
          !_enumNames.contains(target.enclosingClass?.name ?? '')) {
        if (value == 'nullptr') {
          return '(GC::removeRoot($fieldAccess), $fieldAccess = nullptr)';
        }
        return '(GC::removeRoot($fieldAccess), $fieldAccess = GC::allocateGlobal($value))';
      }
      return '$fieldAccess = $value';
    }
    return '/* StaticSet */';
  }

  String _emitCppLet(Let expr) {
    // 如果变量没有名称，分配一个（与 Dart restorer 保持一致）
    if (expr.variable.name == null) {
      expr.variable.name = '_let${_varCounter++}';
    }
    final originalName = expr.variable.name!;
    final varName = _cleanName(originalName);
    final varType = _cppType(expr.variable.type);

    // void 类型变量：直接执行表达式，不声明变量
    if (varType == 'void') {
      final init = expr.variable.initializer != null
          ? _emitLetChainExpr(expr.variable.initializer!)
          : '';
      final body = _emitLetChainExpr(expr.body);
      if (init.isNotEmpty) {
        if (_letHoistBuf != null) {
          _letHoistBuf!.writeln('$init;');
          return body;
        }
        if (emitC) return '({ $init; $body; })';
        return '([&]() { $init; return $body; })()';
      }
      return body;
    }

    // 如果 initializer 是 Let 表达式，将其作为嵌套 Let 处理
    if (expr.variable.initializer is Let) {
      final innerLet = expr.variable.initializer as Let;
      // 将 innerLet 的 body 设置为 expr，形成嵌套结构
      // 但实际上我们应该直接处理嵌套的 Let
      return _emitCppNestedLetFromInit(innerLet, expr, varName, varType);
    }

    final init = expr.variable.initializer != null
        ? _emitLetChainExpr(expr.variable.initializer!)
        : _cppDefaultValue(varType);

    // 包装初始化器以匹配目标类型
    String wrappedInit;
    if (expr.variable.initializer != null) {
      wrappedInit = _wrapToType(init, varType, expr.variable.initializer!);
      // 如果目标类型是 AnyGC* 但初始化器产生了非指针类型（如 int64_t, string），
      // 使用 IIFE 执行副作用并返回 nullptr（提升模式下副作用语句前置）
      if (varType == 'AnyGC*') {
        final initType = _getExpressionType(expr.variable.initializer!);
        final initCppType = initType != null ? _cppType(initType) : '';
        if (initCppType.isNotEmpty && initCppType != 'AnyGC*' && initCppType != 'AnyGC*' &&
            !initCppType.endsWith('*')) {
          if (_letHoistBuf != null) {
            _letHoistBuf!.writeln('(void)($init);');
            wrappedInit = 'nullptr';
          } else if (emitC) {
            wrappedInit = '({ (void)($init); (AnyGC*)nullptr; })';
          } else {
            wrappedInit = '([&]() { (void)($init); return nullptr; })()';
          }
        }
      }
    } else {
      wrappedInit = init;
    }

    // 设置变量名映射
    if (originalName != varName) {
      _variableNameMappings[originalName] = varName;
    }
    // 记录变量类型
    _variableTypeMap[varName] = varType;

    // 检查是否是嵌套的 Let 表达式（用于 ?. 操作符链）
    if (expr.body is Let) {
      final result = _emitCppNestedLet(expr, varName, varType, init);
      // 清理变量名映射
      if (originalName != varName) {
        _variableNameMappings.remove(originalName);
      }
      return result;
    }

    // 尝试识别 ?. 或 ?? 操作符的脱糖形式。
    // 探测期间停用提升：探测会发射子表达式，若模式不匹配则不能污染提升缓冲。
    final savedHoist = _letHoistBuf;
    _letHoistBuf = null;
    final nullSafe = _tryEmitNullSafeOperator(expr, varName, varType, init);
    _letHoistBuf = savedHoist;
    if (nullSafe != null) {
      // null-safe 结果是自包含表达式（可能含 IIFE），提升模式下原样返回
      // 清理变量名映射
      if (originalName != varName) {
        _variableNameMappings.remove(originalName);
      }
      return nullSafe;
    }

    // 提升模式：先写入声明（init 先于 body 求值），再发射 body
    if (_letHoistBuf != null) {
      _declaredVariables.add(varName);
      for (final line in _gcLetDeclLines(varType, varName, wrappedInit)) {
        _letHoistBuf!.writeln(line);
      }
      final body = _emitLetChainExpr(expr.body);
      // 清理变量名映射
      if (originalName != varName) {
        _variableNameMappings.remove(originalName);
      }
      return body;
    }

    final body = _emitCppExpr(expr.body);

    // 清理变量名映射
    if (originalName != varName) {
      _variableNameMappings.remove(originalName);
    }

    final pin = _isGcPointerType(varType)
        ? ' GC::RootPin _gc_pin_$varName($varName);'
        : '';
    return '([&]() { $varType $varName = $wrappedInit;$pin return $body; })()';
  }

  /// 处理 initializer 是 Let 表达式的情况
  String _emitCppNestedLetFromInit(Let innerLet, Let outerLet, String outerVarName, String outerVarType) {
    // 收集所有嵌套的 Let 变量（从 innerLet 开始，到 outerLet）
    // 收集期间停用提升：收集循环自行发射声明，避免子 let 重复发射
    final savedHoistBuf = _letHoistBuf;
    _letHoistBuf = null;
    final vars = <String>[];
    final originalNames = <String>[];
    final types = <String>[];
    final inits = <String>[];

    // 先处理 innerLet 链
    Let? current = innerLet;
    while (current != null) {
      if (current.variable.name == null) {
        current.variable.name = '_let${_varCounter++}';
      }
      final originalName = current.variable.name!;
      final name = _cleanName(originalName);
      final type = _cppType(current.variable.type);
      final initVal = current.variable.initializer != null
          ? _emitCppExpr(current.variable.initializer!)
          : _cppDefaultValue(type);

      vars.add(name);
      originalNames.add(originalName);
      types.add(type);
      inits.add(initVal);

      if (originalName != name) {
        _variableNameMappings[originalName] = name;
      }

      if (current.body is Let) {
        current = current.body as Let;
      } else {
        // innerLet 的 body 不是 Let，跳出循环
        break;
      }
    }

    // 然后处理 outerLet
    vars.add(outerVarName);
    originalNames.add(outerVarName);
    types.add(outerVarType);

    // outerLet 的 initializer 是 innerLet，我们需要生成 innerLet 的完整表达式
    // 检查 innerLet 的 body 是否是 null-safe 或 null-coalescing 模式
    final innerBody = current!.body;
    if (innerBody is ConditionalExpression) {
      // 使用 current（内层 Let）变量的类型和名称（EqualsNull 检查的是 current.variable）
      final innerVarName = _cleanName(current.variable.name ?? 'v');
      final innerVarType = _cppType(current.variable.type);
      final innerVarInit = current.variable.initializer != null
          ? _emitCppExpr(current.variable.initializer!)
          : _cppDefaultValue(innerVarType);
      final nullSafe = _tryEmitNullSafeOperator(current, innerVarName, innerVarType, innerVarInit);
      if (nullSafe != null) {
        inits.add(nullSafe);
      } else {
        inits.add(_emitCppExpr(innerBody));
      }
    } else {
      inits.add(_emitCppExpr(innerBody));
    }

    if (outerVarName != _cleanName(outerVarName)) {
      _variableNameMappings[outerVarName] = _cleanName(outerVarName);
    }

    // 恢复提升状态后发射 body（链可继续提升）
    _letHoistBuf = savedHoistBuf;
    final body = savedHoistBuf != null
        ? _emitLetChainExpr(outerLet.body)
        : _emitCppExpr(outerLet.body);
    final declLines = <String>[];
    for (var i = 0; i < vars.length; i++) {
      declLines.addAll(_gcLetDeclLines(types[i], vars[i], inits[i]));
    }

    // 清理变量名映射
    for (final origName in originalNames) {
      if (origName != _cleanName(origName)) {
        _variableNameMappings.remove(origName);
      }
    }

    // 提升模式：声明前置，主体直接返回（无 IIFE）
    if (savedHoistBuf != null) {
      for (final d in declLines) {
        savedHoistBuf.writeln(d);
      }
      return body;
    }
    return '([&]() { ${declLines.join(' ')} return $body; })()';
  }

  /// 处理嵌套的 Let 表达式（用于 ?. 操作符链）
  String _emitCppNestedLet(Let expr, String varName, String varType, String init) {
    // 收集所有嵌套的 Let 变量
    // 收集期间停用提升：收集循环自行发射声明，避免子 let 重复发射
    final savedHoistBuf = _letHoistBuf;
    _letHoistBuf = null;
    final vars = <String>[];
    final originalNames = <String>[];
    final types = <String>[];
    final inits = <String>[];

    Let? current = expr;
    while (current != null) {
      // 如果变量没有名称，分配一个（与 Dart restorer 保持一致）
      if (current.variable.name == null) {
        current.variable.name = '_let${_varCounter++}';
      }
      final originalName = current.variable.name!;
      final name = _cleanName(originalName);
      final type = _cppType(current.variable.type);
      final initVal = current.variable.initializer != null
          ? _emitCppExpr(current.variable.initializer!)
          : _cppDefaultValue(type);

      vars.add(name);
      originalNames.add(originalName);
      types.add(type);
      inits.add(initVal);

      // 设置变量名映射
      if (originalName != name) {
        _variableNameMappings[originalName] = name;
      }

      if (current.body is Let) {
        current = current.body as Let;
      } else {
        // 到达最内层，生成完整的 IIFE
        // 恢复提升状态后发射 body（链可继续提升）
        _letHoistBuf = savedHoistBuf;
        final body = savedHoistBuf != null
            ? _emitLetChainExpr(current.body)
            : _emitCppExpr(current.body);
        final declLines = <String>[];
        for (var i = 0; i < vars.length; i++) {
          declLines.addAll(_gcLetDeclLines(types[i], vars[i], inits[i]));
        }

        // 清理变量名映射
        for (final origName in originalNames) {
          if (origName != _cleanName(origName)) {
            _variableNameMappings.remove(origName);
          }
        }

        // 提升模式：声明前置，主体直接返回（无 IIFE）
        if (savedHoistBuf != null) {
          for (final d in declLines) {
            savedHoistBuf.writeln(d);
          }
          return body;
        }
        return '([&]() { ${declLines.join(' ')} return $body; })()';
      }
    }

    // 不应该到达这里
    return '/* error: nested let */';
  }

  /// 尝试识别 ?. 或 ?? 操作符的脱糖形式
  /// 返回 null 如果 expr 不是 null 操作符的脱糖
  String? _tryEmitNullSafeOperator(Let expr, String varName, String varType, String init) {
    if (expr.body is! ConditionalExpression) return null;
    final cond = expr.body as ConditionalExpression;
    if (cond.condition is! EqualsNull) return null;
    final eqNull = cond.condition as EqualsNull;
    if (eqNull.expression is! VariableGet) return null;
    final varGet = eqNull.expression as VariableGet;
    if (varGet.variable != expr.variable) return null;

    if (cond.then is NullLiteral) {
      // ?. 操作符的脱糖形式: Let _v = x in (_v == null) ? null : _v.something
      return _emitNullPropagation(varName, varType, init, cond);
    }

    // ?? 操作符的脱糖形式: Let _v = x in (_v == null) ? fallback : _v
    // 验证 otherwise 分支是对 Let 变量的引用，且 then 分支不是 Let 变量引用
    if (cond.otherwise is VariableGet) {
      final otherwiseVar = (cond.otherwise as VariableGet).variable;
      final thenReferencesLetVar = _expressionReferencesVariable(cond.then, expr.variable);
      if (otherwiseVar == expr.variable && !thenReferencesLetVar) {
        // 标准 ?? 模式：then 是 fallback（不引用 Let 变量），otherwise 是变量
        final fallbackExpr = _emitCppExpr(cond.then);
        return _emitNullCoalescing(varType, init, cond, fallbackExpr);
      }
    }

    // 不匹配任何已知的 null 操作符模式，返回 null 让调用方处理
    return null;
  }

  /// 检查表达式是否引用了指定的变量
  bool _expressionReferencesVariable(Expression expr, VariableDeclaration variable) {
    if (expr is VariableGet) {
      return expr.variable == variable;
    } else if (expr is AsExpression) {
      return _expressionReferencesVariable(expr.operand, variable);
    } else if (expr is NullCheck) {
      return _expressionReferencesVariable(expr.operand, variable);
    } else if (expr is InstanceGet) {
      return _expressionReferencesVariable(expr.receiver, variable);
    } else if (expr is InstanceInvocation) {
      return _expressionReferencesVariable(expr.receiver, variable);
    } else if (expr is Not) {
      return _expressionReferencesVariable(expr.operand, variable);
    } else if (expr is ConditionalExpression) {
      return _expressionReferencesVariable(expr.condition, variable) ||
          _expressionReferencesVariable(expr.then, variable) ||
          _expressionReferencesVariable(expr.otherwise, variable);
    }
    return false;
  }

  /// 发射 ?. 操作符的 C++ 代码
  /// 根据类型生成不同的 null 检查
  String _emitNullPropagation(String varName, String varType, String init, ConditionalExpression cond) {
    final otherwise = _emitCppExpr(cond.otherwise);

    // string 需要特殊处理嵌套的 ?. 链
    if (varType == 'string' && cond.otherwise is Let) {
      final nestedResult = _tryEmitNestedNullSafeChain(cond.otherwise as Let, varName, varType, init);
      if (nestedResult != null) return nestedResult;
    }

    return _cppNullCheck(varType, init, otherwise, otherwiseExpr: cond.otherwise, varName: varName);
  }

  /// 尝试发射嵌套的 ?. 链（string 特殊处理）
  String? _tryEmitNestedNullSafeChain(Let nestedLet, String varName, String varType, String init) {
    final nestedVarType = _cppType(nestedLet.variable.type);
    final nestedInit = nestedLet.variable.initializer != null
        ? _emitCppExpr(nestedLet.variable.initializer!)
        : _cppDefaultValue(nestedVarType);
    final nestedVarName = _cleanName(nestedLet.variable.name ?? 'v');

    if (nestedLet.body is! ConditionalExpression) return null;
    final nestedCond = nestedLet.body as ConditionalExpression;
    if (nestedCond.condition is! EqualsNull) return null;
    final nestedEqNull = nestedCond.condition as EqualsNull;
    if (nestedEqNull.expression is! VariableGet) return null;
    final nestedVarGet = nestedEqNull.expression as VariableGet;
    if (nestedVarGet.variable != nestedLet.variable) return null;

    if (nestedCond.then is NullLiteral) {
      // 嵌套 ?. 链
      final nestedOtherwise = _emitCppExpr(nestedCond.otherwise);
      final nullCheck1 = _emitNullCheck(varName, varType);
      final nullCheck2 = _emitNullCheck(nestedVarName, nestedVarType);
      return '([&]() { $varType $varName = $init; if ($nullCheck1) return $varType{}; $nestedVarType $nestedVarName = $nestedInit; if ($nullCheck2) return $nestedVarType{}; return $nestedOtherwise; })()';
    } else {
      // 嵌套 ?. 后跟 ??
      final nestedFallback = _emitCppExpr(nestedCond.otherwise);
      final nullCheck1 = _emitNullCheck(varName, varType);
      final nullCheck2 = _emitNullCheck(nestedVarName, nestedVarType);
      return '([&]() { $varType $varName = $init; if ($nullCheck1) return $varType{}; $nestedVarType $nestedVarName = $nestedInit; return ($nullCheck2 ? $nestedFallback : $nestedVarName); })()';
    }
  }

  /// 发射 ?? 操作符的 C++ 代码
  String _emitNullCoalescing(String varType, String init, ConditionalExpression cond, [String? fallbackOverride]) {
    final fallback = fallbackOverride ?? _emitCppExpr(cond.then);
    if (varType == 'AnyGC*') {
      // 当变量是 AnyGC* 时，需要确保三元表达式的两个分支类型一致
      // 如果 fallback 是原始类型，将其转换为 AnyGC*
      final fallbackWrapped = _wrapAsAnyGCPtrIfNeeded(fallback, cond.then);
      return '(dart_isNull($init) ? $fallbackWrapped : $init)';
    } else if (varType.endsWith('*')) {
      return '(dart_isNull($init) ? $fallback : $init)';
    } else if (varType == 'string') {
      // 可空字符串来自 Map 访问时，init 形如 (*(*map)[key])（已解引用的指针）。
      if (init.startsWith('(*(*') && init.endsWith(')')) {
        final ptrExpr = init.substring(2, init.length - 1);
        return '(dart_isNull($ptrExpr) ? $fallback : $init)';
      }
      if (emitC) return '(dstr_is_null($init) ? $fallback : $init)';
      // 可空字符串的 null 表示为空字符串
      return '($init.empty() ? $fallback : $init)';
    } else if (varType == 'int64_t' || varType == 'double' || varType == 'bool') {
      // 可空基本类型来自 Map 访问时，init 形如 (*(*map)[key])（已解引用的指针）。
      // 此时指针可能为 nullptr（key 不存在），需要生成空检查。
      if (init.startsWith('(*(*') && init.endsWith(')')) {
        final ptrExpr = init.substring(2, init.length - 1);
        return '(dart_isNull($ptrExpr) ? $fallback : $init)';
      }
      final probe = (cond.condition as EqualsNull).expression;
      final probeType = probe is VariableGet ? probe.variable.type : null;
      if (emitC && varType != 'bool' && probeType?.nullability == Nullability.nullable) {
        final isNull = varType == 'int64_t' ? 'd2c_isnull_i64' : 'd2c_isnull_f64';
        return '({ $varType _d2c_nc = $init; $isNull(_d2c_nc) ? ($varType)($fallback) : _d2c_nc; })';
      }
      // 非指针来源的基本类型确实不能为 null，直接返回初始化值
      return init;
    } else {
      // 其他类型（如用户自定义类）检查 nullptr
      return '(dart_isNull($init) ? $fallback : $init)';
    }
  }

  /// 生成 null 检查表达式
  /// 对于基本类型（int64_t, double, bool），不生成 null 检查
  /// 对于 string，检查 empty()（可空字符串的 null 表示为空字符串）
  /// 对于指针类型，生成 dart_isNull 检查
  String _emitNullCheck(String expr, String type) {
    if (type == 'int64_t' || type == 'double' || type == 'bool') {
      return 'false';
    } else if (type == 'string') {
      return emitC ? 'dstr_is_null($expr)' : '($expr.empty())';
    } else {
      return 'dart_isNull($expr)';
    }
  }

  /// 将表达式包装为 AnyGC*（如果需要）
  /// 用于确保三元表达式的两个分支类型一致
  String _wrapAsAnyGCPtrIfNeeded(String expr, Expression originalExpr) {
    // 如果已经是 AnyGC* 或 nullptr，不需要包装
    if (expr == 'nullptr' || expr.startsWith('static_cast<AnyGC*>')) {
      return expr;
    }
    // 检查是否是原始类型字面量
    if (originalExpr is IntLiteral) {
      return 'GC::allocateLocal(new IntBox($expr))';
    }
    if (originalExpr is DoubleLiteral) {
      return 'GC::allocateLocal(new DoubleBox($expr))';
    }
    if (originalExpr is BoolLiteral) {
      return 'GC::allocateLocal(new BoolBox($expr))';
    }
    if (originalExpr is StringLiteral) {
      return 'GC::allocateLocal(new StringBox($expr))';
    }
    // 默认返回表达式
    return expr;
  }

  /// 根据类型生成 null 检查表达式
  /// C 后端里 `T?` 的 null 表示：基本类型用哨兵，字符串用 entry == NULL。
  String _cNullValue(String cppType) => switch (cppType) {
        'int64_t' => 'D2C_NULL_I64',
        'double' => 'd2c_null_f64()',
        'string' => 'dstr_null()',
        'bool' => 'false',
        _ => _cppDefaultValue(cppType),
      };

  String _cppNullCheck(String varType, String init, String otherwise, {Expression? otherwiseExpr, String? varName}) {
    if (varType == 'AnyGC*') {
      // 确保 otherwise 也是 AnyGC* 类型
      String otherwiseWrapped = otherwise;
      if (otherwiseExpr != null) {
        otherwiseWrapped = _wrapAsAnyGCPtrIfNeeded(otherwise, otherwiseExpr);
      }
      // 如果 otherwise 引用了 Let 变量，需要包装在 lambda 中声明变量
      if (varName != null && otherwiseWrapped.contains(varName)) {
        return '([&]() { $varType $varName = $init; return (dart_isNull($varName) ? nullptr : $otherwiseWrapped); })()';
      }
      return '(dart_isNull($init) ? nullptr : $otherwiseWrapped)';
    } else if (varType.endsWith('*')) {
      // 检查 otherwise 的返回类型 — 如果是值类型（string 等），null 分支需要用对应的默认值
      final otherwiseResultType = otherwiseExpr != null ? _getExpressionType(otherwiseExpr) : null;
      final otherwiseCppType = otherwiseResultType != null ? _cppType(otherwiseResultType) : '';
      if (otherwiseCppType == 'string') {
        // ?. 链结果是 string，null 分支返回空字符串
        if (varName != null && otherwise.contains(varName)) {
          return '([&]() { $varType $varName = $init; return (dart_isNull($varName) ? string("") : $otherwise); })()';
        }
        return '(dart_isNull($init) ? string("") : $otherwise)';
      }
      if (otherwiseCppType == 'int64_t' || otherwiseCppType == 'double' || otherwiseCppType == 'bool') {
        final defVal = emitC ? _cNullValue(otherwiseCppType) : _cppDefaultValue(otherwiseCppType);
        if (varName != null && otherwise.contains(varName)) {
          return '([&]() { $varType $varName = $init; return (dart_isNull($varName) ? $defVal : $otherwise); })()';
        }
        return '(dart_isNull($init) ? $defVal : $otherwise)';
      }
      // 如果 otherwise 返回 AnyPtr，null 分支也需要是 AnyGC* 以避免三元表达式类型歧义
      if (_isAnyPtrResult(otherwise)) {
        // 从 AnyGC* 提取指针： 返回 AnyGC*，然后 static_cast 到目标指针类型
        // 使用 lambda 确保变量在作用域内
        if (varName != null && otherwise.contains(varName)) {
          return '([&]() -> AnyGC* { $varType $varName = $init; if (dart_isNull($varName)) return nullptr; return ($otherwise); })()';
        }
        return '(dart_isNull($init) ? static_cast<AnyGC*>(nullptr) : static_cast<AnyGC*>($otherwise))';
      }
      final nullValue = 'nullptr';
      // 如果 otherwise 引用了 Let 变量，需要包装在 lambda 中声明变量
      if (varName != null && otherwise.contains(varName)) {
        return '([&]() { $varType $varName = $init; return (dart_isNull($varName) ? $nullValue : $otherwise); })()';
      }
      return '(dart_isNull($init) ? $nullValue : $otherwise)';
    } else if (varType == 'string') {
      // string：可空字符串的 null 表示为空字符串
      final otherwiseResultType = otherwiseExpr != null ? _getExpressionType(otherwiseExpr) : null;
      final otherwiseCppType = otherwiseResultType != null ? _cppType(otherwiseResultType) : '';
      final resultType = otherwiseCppType.isNotEmpty ? otherwiseCppType : 'string';
      if (emitC) {
        final nullVal = _cNullValue(resultType);
        final v = varName ?? '_d2c_nv';
        final cast = const {'int64_t', 'double', 'bool'}.contains(resultType) ? '($resultType)' : '';
        return '({ string $v = $init; dstr_is_null($v) ? $cast($nullVal) : $cast($otherwise); })';
      }
      final nullVal = _cppDefaultValue(resultType);
      if (varName != null && otherwise.contains(varName)) {
        return '([&]() { $varType $varName = $init; return ($varName.empty() ? $nullVal : $otherwise); })()';
      }
      return '($init.empty() ? $nullVal : $otherwise)';
    } else if (varType == 'int64_t' || varType == 'double' || varType == 'bool') {
      // 基本类型：如果 otherwise 引用了 Let 变量，需要包装在 lambda 中声明变量
      if (varName != null && otherwise.contains(varName)) {
        return '([&]() { $varType $varName = $init; return $otherwise; })()';
      }
      // 基本类型不能为 null，直接返回 otherwise
      return otherwise;
    } else {
      // 其他类型检查 nullptr
      return '(dart_isNull($init) ? $varType{} : $otherwise)';
    }
  }

  // ==========================================================================
  // 语句生成
  // ==========================================================================

  void _emitCppStmt(Statement stmt, StringBuffer buf) {
    if (stmt is Block) {
      final stmts = stmt.statements;
      for (int i = 0; i < stmts.length; i++) {
        final next = i + 1 < stmts.length ? stmts[i + 1] : null;
        if (stmts[i] is VariableDeclaration &&
            next is ForStatement &&
            _tryEmitDesugaredForIn(
                stmts[i] as VariableDeclaration, next, buf)) {
          i++;
          continue;
        }
        _emitCppStmt(stmts[i], buf);
      }
    } else if (stmt is ExpressionStatement) {
      final expr = _emitExprWithLetHoisting(stmt.expression, buf);
      buf.writeln('$_pad$expr;');
    } else if (stmt is ReturnStatement) {
      _emitCppReturn(stmt, buf);
    } else if (stmt is IfStatement) {
      _emitCppIf(stmt, buf);
    } else if (stmt is ForStatement) {
      _emitCppFor(stmt, buf);
    } else if (stmt is ForInStatement) {
      _emitCppForIn(stmt, buf);
    } else if (stmt is WhileStatement) {
      _emitCppWhile(stmt, buf);
    } else if (stmt is DoStatement) {
      _emitCppDoWhile(stmt, buf);
    } else if (stmt is VariableDeclaration) {
      _emitCppVarDecl(stmt, buf);
    } else if (stmt is TryCatch) {
      _emitCppTryCatch(stmt, buf);
    } else if (stmt is TryFinally) {
      _emitCppTryFinally(stmt, buf);
    } else if (stmt is SwitchStatement) {
      _emitCppSwitch(stmt, buf);
    } else if (stmt is BreakStatement) {
      _emitCppCompletion(buf, target: _jumpTargets[stmt.target]!);
    } else if (stmt is ContinueSwitchStatement) {
      _emitCppCompletion(buf, target: _jumpTargets[stmt.target]!);
    } else if (stmt is LabeledStatement) {
      _emitCppLabeledStatement(stmt, buf);
    } else if (stmt is YieldStatement) {
      var value = _emitCppExpr(stmt.expression);
      // 当生成器元素类型为 AnyGC* 时，需要装箱原始值
      if (_currentGeneratorInnerType == 'AnyGC*') {
        value = '_box($value)';
      }
      buf.writeln('${_pad}_result->_data->_storage.push_back($value);');
    } else if (stmt is FunctionDeclaration) {
      _emitCppFunctionDeclaration(stmt, buf);
    } else if (stmt is EmptyStatement) {
      // 空语句，不生成任何代码
    } else if (stmt is AssertStatement) {
      final cond = _emitCppExpr(stmt.condition);
      // C++ assert 只接受一个 bool 参数，消息忽略（避免 string 与 bool 不兼容）
      // Wrap in extra parens to protect commas in template arguments from the macro
      buf.writeln('${_pad}assert(($cond));');
    } else {
      buf.writeln('${_pad}throw DartUnsupportedError("unsupported statement: ${stmt.runtimeType}");');
    }
  }

  /// Evaluate the return value before cleanup; complete a Promise only afterwards.
  void _emitCppReturn(ReturnStatement stmt, StringBuffer buf) {
    final expr = stmt.expression;
    if (expr == null) {
      _emitCppCompletion(buf, value: !_isAsyncFunction && _currentReturnType != 'void'
          ? _getDefaultValueForType(_currentReturnType) : null);
      return;
    }
    var value = _emitExprWithLetHoisting(expr, buf);
    if (value == 'throw' || value.startsWith('throw ')) {
      buf.writeln('$_pad$value;');
      return;
    }
    if (!_isAsyncFunction && _currentReturnType == 'void' ||
        _isAsyncFunction && _getExpressionType(expr) is VoidType) {
      if (value.isNotEmpty && value != 'void') buf.writeln('$_pad$value;');
      _emitCppCompletion(buf);
      return;
    }
    if (!_isAsyncFunction && value.isEmpty) {
      if (expr is InstanceGet && expr.receiver is VariableGet) {
        final recv = expr.receiver as VariableGet;
        if (recv.variable.name == 'this' || recv.variable.name == '#this') {
          value = 'this_->${_cleanName(expr.name.text)}';
        }
      }
      if (value.isEmpty) {
        value = '/* empty return expr: ${expr.runtimeType} */ this_->value';
      }
    }
    if (_isAsyncFunction) {
      value = _wrapValueForPromise(value, expr);
    } else if (_currentReturnType == 'AnyGC*') {
      value = _wrapIn_box(value, expr);
    } else if (value == 'nullptr') {
      value = emitC && _currentReturnType == 'string'
          ? 'dstr_null()'
          : _getDefaultValueForType(_currentReturnType);
    } else {
      final exprType = _getExpressionType(expr);
      final needsUnwrap = exprType != null && _cppType(exprType) == 'AnyGC*' &&
          !_looksLikeConcreteValue(value);
      if (needsUnwrap) {
        if (['int64_t', 'double', 'bool', 'string'].contains(_currentReturnType) ||
            _isCppTypeParameter(_currentReturnType)) {
          value = 'dynAs<$_currentReturnType>($value)';
        }
      } else if (_isAnyPtrResult(value)) {
        value = _unwrapFrom_box(value, _currentReturnType);
      }
    }
    _emitCppCompletion(buf, value: value);
  }

  /// Forward only through finalizers that this particular exit crosses.
  void _emitCppCompletion(StringBuffer buf,
      {String? value, _CppJumpTarget? target}) {
    if (_finallyStack.length > (target?.finallyDepth ?? 0)) {
      final context = _finallyStack.last;
      final action = context.completions.length + 1;
      final slot = value == null ? null : '${context.name}_value_$action';
      context.completions.add(_CppCompletion(slot, target));
      if (slot != null) buf.writeln('$_pad$slot = $value;');
      buf.writeln('$_pad${context.name}_action = $action;');
      buf.writeln('${_pad}goto ${context.name}_cleanup;');
    } else if (target != null) {
      buf.writeln('${_pad}goto ${target.label};');
    } else if (_isAsyncFunction) {
      if (value == null && _asyncInnerType == 'int') {
        buf.writeln('${_pad}promise_completeTyped(_promise, 0);');
      } else {
        buf.writeln('${_pad}promise_complete(_promise, ${value ?? 'nullptr'});');
      }
      buf.writeln('${_pad}return _promise;');
    } else {
      buf.writeln('${_pad}return${value == null ? '' : ' $value'};');
    }
  }

  void _emitCppAsyncStart(StringBuffer buf) {
    if (emitC) buf.writeln('${_pad}/*D2C_ASYNC*/');
    buf.writeln('${_pad}auto _promise = GC::allocateLocal(new Promise<$_asyncInnerType>());');
    _emitGcRootPin('_promise', buf);
    buf.writeln('${_pad}try {');
    _indent++;
  }

  void _emitCppAsyncEnd(StringBuffer buf) {
    // A return in one branch must not suppress completion on other paths.
    _emitCppCompletion(buf);
    _indent--;
    buf.writeln('$_pad} catch (const DartException& _async_error) {');
    _indent++;
    buf.writeln('${_pad}promise_completeException(_promise, _async_error);');
    buf.writeln('${_pad}return _promise;');
    _indent--;
    buf.writeln('$_pad}');
  }

  /// No C++ goto or return may leak across a Dart function boundary.
  T _withCppFunctionContext<T>(T Function() emit) {
    final savedFinally = _finallyStack;
    final savedTargets = _jumpTargets;
    final savedCatchVars = Set<String>.from(_catchExceptionVars);
    final savedHoist = _letHoistBuf;
    _finallyStack = [];
    _jumpTargets = {};
    _catchExceptionVars.clear();
    _letHoistBuf = null;
    try {
      return emit();
    } finally {
      _finallyStack = savedFinally;
      _jumpTargets = savedTargets;
      _catchExceptionVars
        ..clear()
        ..addAll(savedCatchVars);
      _letHoistBuf = savedHoist;
    }
  }

  void _emitCppNestedFunctionBody(
      FunctionNode func, String returnType, StringBuffer buf) {
    final savedReturnType = _currentReturnType;
    final savedAsync = _isAsyncFunction;
    final savedInnerType = _asyncInnerType;
    _currentReturnType = returnType;
    _isAsyncFunction = func.asyncMarker == AsyncMarker.Async;
    if (_isAsyncFunction) {
      _asyncInnerType = returnType.startsWith('Promise<')
          ? returnType.substring('Promise<'.length, returnType.length - 2)
          : _extractPromiseInnerType(func.returnType);
    }
    try {
      _withCppFunctionContext(() {
        if (_isAsyncFunction) _emitCppAsyncStart(buf);
        if (func.body != null) _emitCppStmtToBuffer(func.body!, buf);
        if (_isAsyncFunction) _emitCppAsyncEnd(buf);
      });
    } finally {
      _currentReturnType = savedReturnType;
      _isAsyncFunction = savedAsync;
      _asyncInnerType = savedInnerType;
    }
  }

  /// fnPtr 调用本身已返回 AnyGC*：剥离冗余的 dynAs<_box> 包装，无法识别时返回 null
  String? _unwrapFnPtrCall(String value) {
    if (value.startsWith('dynAs<') && value.contains('->fnPtr(')) {
      final firstParen = value.indexOf('(');
      if (firstParen > 0) {
        return value.substring(firstParen + 1, value.length - 1);
      }
    }
    if (value.contains('->fnPtr(') && !value.startsWith('_box(')) {
      final callStart = value.indexOf('->fnPtr(');
      final beforeCall = value.substring(0, callStart);
      if (beforeCall.isEmpty || beforeCall.endsWith(')') || beforeCall.endsWith(']') ||
          beforeCall.contains('static_cast<') || _isValidIdentifier(beforeCall)) {
        return value;
      }
    }
    return null;
  }

  /// 将值包装为 AnyGC* 以传递给 Promise::complete
  String _wrapValueForPromise(String value, Expression expr) {
    if (value.startsWith('_box(') || value == 'nullptr') {
      return value;
    }
    final unwrapped = _unwrapFnPtrCall(value);
    if (unwrapped != null) return unwrapped;
    return '_box($value)';
  }

  /// 根据类型获取默认值
  String _getDefaultValueForType(String cppType) {
    if (cppType == 'string') {
      return '""';
    } else if (cppType == 'int64_t') {
      return '0';
    } else if (cppType == 'double') {
      return '0.0';
    } else if (cppType == 'bool') {
      return 'false';
    } else if (cppType.endsWith('*')) {
      return 'nullptr';
    } else {
      return '{}';
    }
  }

  /// 将值包装为 AnyPtr，根据表达式类型选择合适的包装方法
  String _wrapIn_box(String value, Expression expr) {
    if (value.startsWith('_box(') || value.startsWith('GC::allocateLocal(')) return value;
    final unwrapped = _unwrapFnPtrCall(value);
    if (unwrapped != null) return unwrapped;
    if (expr is NullLiteral) return 'nullptr';
    if (expr is VariableGet) return _wrapValueByType(value, expr.variable.type);
    if (expr is StaticInvocation) return _wrapValueByType(value, expr.target.function.returnType);
    if (expr is InstanceInvocation) return _wrapValueByType(value, expr.interfaceTarget.function.returnType);
    if (expr is ConditionalExpression) return _wrapIn_box(value, expr.then);
    return '_box($value)';
  }

  bool _isValidIdentifier(String s) {
    if (s.isEmpty) return false;
    for (final c in s.runes) {
      final isAlpha = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;
      final isDigit = c >= 48 && c <= 57;
      if (!isAlpha && !isDigit) return false;
    }
    return true;
  }

  /// 根据 Dart 类型包装值为 AnyPtr
  String _wrapValueByType(String value, DartType type) {
    if (type is VoidType) return value;
    if (type is InterfaceType && type.classNode.name == 'Null') return 'nullptr';
    return '_box($value)';
  }

  /// 将 AnyGC* 值解包为目标 C++ 类型
  String _unwrapFrom_box(String value, String targetCppType) {
    if (targetCppType == 'int64_t') return 'dynAs<int64_t>($value)';
    if (targetCppType == 'double') return 'dynAs<double>($value)';
    if (targetCppType == 'bool') return 'dynAs<bool>($value)';
    if (targetCppType == 'string') return 'dynAs<string>($value)';
    if (targetCppType.endsWith('*')) {
      final baseType = targetCppType.substring(0, targetCppType.length - 1);
      // 裸类型参数（如 T*）：使用 toGC() 兼容所有 AnyGC 子类
      if (_isCppTypeParameter(baseType)) {
        return 'reinterpret_cast<AnyGC*>($value)';
      }
      return 'reinterpret_cast<$baseType*>($value)';
    }
    // 裸模板类型参数（如 T, TInput, TOutput）：使用 dynAs 运行时转换
    if (_isCppTypeParameter(targetCppType)) {
      return 'dynAs<$targetCppType>($value)';
    }
    return value;
  }

  /// 仅当值可能是 AnyPtr/AnyGC* 且目标类型是具体类型时才解包
  String _unwrapFromAnyPtrIfNeeded(String value, String targetCppType) {
    if (targetCppType.isEmpty || targetCppType == 'AnyGC*' || targetCppType == 'void') return value;

    // Handle Promise type casting: Promise<T>* → Promise<AnyGC*>*
    if (targetCppType.startsWith('Promise<') && targetCppType.endsWith('>*')) {
      final targetTypeParam = targetCppType.substring(8, targetCppType.length - 2);
      if (targetTypeParam == 'AnyGC*' && (value.startsWith('delayed(') || value.startsWith('delayed<'))) {
        // Cast delayed() result to Promise<AnyGC*>*
        return 'reinterpret_cast<Promise<AnyGC*>*>($value)';
      }
      // General Promise covariance cast: Promise<X>* → Promise<AnyGC*>*
      if (targetTypeParam == 'AnyGC*' && value.startsWith('Promise<') && !value.startsWith('Promise<AnyGC*>')) {
        return 'reinterpret_cast<Promise<AnyGC*>*>($value)';
      }
    }

    // 如果表达式已经是具体类型值，不解包
    if (_looksLikeConcreteValue(value)) return value;
    // 检查值是否可能是 AnyPtr/AnyGC*：模式匹配 或 变量类型查找
    final isAnyGCPtr = _isAnyGCPtrExpr(value);
    final isAnyGCVal = !isAnyGCPtr && (_isAnyPtrExpr(value) || _isAnyGCPtrExpr(value));
    if (!isAnyGCPtr && !isAnyGCVal) return value;
    if (isAnyGCPtr) return _unwrapFromAnyGCPtr(value, targetCppType);
    return _unwrapFrom_box(value, targetCppType);
  }

  /// 检查表达式是否是 AnyGC* 类型（简单变量名为 AnyGC* 类型）
  bool _isAnyGCPtrExpr(String expr) {
    // 检查复杂表达式是否返回 AnyGC*（ClassInfo dispatch 调用、_box、sm_await 等）
    if (_isAnyPtrResult(expr)) return true;
    final cleanName = expr.replaceAll(RegExp(r'^[&*]+'), '').trim();
    final type = _variableTypeMap[cleanName];
    return type == 'AnyGC*';
  }

  /// 将 AnyGC* 表达式拆箱为与 otherOperand 匹配的具体类型（用于比较运算）
  String? _unwrapAnyGCForComparison(String anyGCExpr, String otherOperand) {
    // 根据 otherOperand 的形式推断目标类型
    if (RegExp(r'^-?\d+(LL)?$').hasMatch(otherOperand) || otherOperand.endsWith('LL')) {
      return 'dynAs<int64_t>($anyGCExpr)';
    }
    if (RegExp(r'^-?\d+\.\d+$').hasMatch(otherOperand)) {
      return 'dynAs<double>($anyGCExpr)';
    }
    if (otherOperand.startsWith('string(') || otherOperand.startsWith('"')) {
      return 'dynAs<string>($anyGCExpr)';
    }
    if (otherOperand == 'true' || otherOperand == 'false') {
      return 'dynAs<bool>($anyGCExpr)';
    }
    // 检查 otherOperand 的变量类型
    final otherType = _variableTypeMap[otherOperand] ?? '';
    if (otherType == 'int64_t') return 'dynAs<int64_t>($anyGCExpr)';
    if (otherType == 'double') return 'dynAs<double>($anyGCExpr)';
    if (otherType == 'string') return 'dynAs<string>($anyGCExpr)';
    if (otherType == 'bool') return 'dynAs<bool>($anyGCExpr)';
    return null;
  }

  /// 当参数期望 AnyGC* 但实参是基本类型时，自动装箱
  String _cppMaybeBoxForAnyGC(String argExpr, Expression argNode) {
    final argType = _getExpressionType(argNode);
    final argCppType = argType != null ? _cppType(argType) : '';
    if (argCppType == 'int64_t' || RegExp(r'^-?\d+(LL)?$').hasMatch(argExpr)) {
      return 'GC::allocateLocal(new IntBox($argExpr))';
    }
    if (argCppType == 'double' || RegExp(r'^-?\d+\.\d+$').hasMatch(argExpr)) {
      return 'GC::allocateLocal(new DoubleBox($argExpr))';
    }
    if (argCppType == 'bool' || argExpr == 'true' || argExpr == 'false') {
      return 'GC::allocateLocal(new BoolBox($argExpr))';
    }
    if (argCppType == 'string' || (argExpr.startsWith('string(') && argExpr.endsWith(')'))) {
      return 'GC::allocateLocal(new StringBox($argExpr))';
    }
    if (argExpr == 'nullptr') return 'nullptr';
    if (argCppType.endsWith('*') || argCppType == 'AnyGC*') return argExpr;
    // If the expression already produces a pointer (GC::allocateLocal, new, etc.)
    if (_isPointerTypeExpr(argExpr)) return argExpr;
    return argExpr;
  }

  /// 从 Box 类型中提取字符串值（用于异常构造函数）
  /// 例如：GC::allocateLocal(new StringBox(string("msg"))) → string("msg")
  String _extractStringFromBox(String args) {
    // 匹配 StringBox
    final stringBoxMatch = RegExp(r'GC::allocateLocal\(new StringBox\((.+)\)\)$').firstMatch(args);
    if (stringBoxMatch != null) {
      return stringBoxMatch.group(1)!;
    }
    // 匹配 IntBox/DoubleBox/BoolBox - 转换为字符串
    final otherBoxMatch = RegExp(r'GC::allocateLocal\(new (Int|Double|Bool)Box\((.+)\)\)$').firstMatch(args);
    if (otherBoxMatch != null) {
      final innerValue = otherBoxMatch.group(2)!;
      return '_toStr($innerValue)';
    }
    // 不是 Box 类型，直接返回
    return args;
  }

  /// 检查 C++ 表达式是否产生指针类型值
  bool _isPointerTypeExpr(String expr) {
    if (expr == 'nullptr') return true;
    if (expr.startsWith('new ')) return true;
    if (expr.startsWith('GC::allocateLocal(')) return true;
    if (expr.startsWith('GC::allocate(')) return true;
    if (expr.startsWith('static_cast<') && expr.contains('*>')) return true;
    if (expr.startsWith('reinterpret_cast<') && expr.contains('*>')) return true;
    if (expr.startsWith('dynAs<') && expr.contains('*>')) return true;
    // 检查变量类型
    final type = _variableTypeMap[expr];
    if (type != null && type.endsWith('*')) return true;
    return false;
  }

  /// 从 AnyGC* 解包到目标 C++ 类型
  String _unwrapFromAnyGCPtr(String value, String targetCppType) {
    if (targetCppType == 'int64_t') return 'dynAs<int64_t>($value)';
    if (targetCppType == 'double') return 'dynAs<double>($value)';
    if (targetCppType == 'bool') return 'dynAs<bool>($value)';
    if (targetCppType == 'string') return 'dynAs<string>($value)';
    if (targetCppType.endsWith('*')) {
      // 对于包含模板参数的类型（如 LinkedNodeValue<T>*），仍然使用 static_cast
      // 因为目标类型与 AnyGC 有继承关系
      final baseType = targetCppType.substring(0, targetCppType.length - 1);
      if (_isCppTypeParameter(baseType)) {
        // 裸类型参数（如 T*）：不能直接 static_cast，使用 reinterpret_cast
        return 'static_cast<$targetCppType>(static_cast<void*>($value))';
      }
      // Skip wrapping if target type contains unresolved type parameters not in scope
      if (_containsUnresolvedTypeParam(targetCppType, _inScopeTypeParams)) {
        return value;
      }
      return 'static_cast<$targetCppType>($value)';
    }
    // 裸模板类型参数（如 T, TInput, TOutput）：使用 dynAs 运行时转换
    if (_isCppTypeParameter(targetCppType)) {
      return 'dynAs<$targetCppType>($value)';
    }
    return value;
  }

  /// 检查 C++ 表达式是否已经产生了具体类型值（非 AnyPtr）
  /// 例如：Map 解引用 `(*(*m)[k])`, 字面量, 已转换的表达式
  bool _looksLikeConcreteValue(String expr) {
    // 已经通过 dynAs<T>(...) 转换的
    if (expr.startsWith('dynAs<')) return true;
    // Map/List 解引用: (*(*map)[key]) 或 (*list)[i]
    if (expr.startsWith('(*(') && expr.endsWith('])')) return true;
    if (expr.startsWith('(*') && expr.endsWith(']')) return true;
    // 字面量
    if (RegExp(r'^-?\d+(\.\d+)?$').hasMatch(expr)) return true;
    if (expr == 'true' || expr == 'false') return true;
    if (expr.startsWith('"') && expr.endsWith('"')) return true;
    // 函数调用返回具体类型（如 static_cast<int64_t>(...)）
    if (expr.startsWith('static_cast<') && expr.contains('>')) return true;
    return false;
  }

  /// 检查表达式是否是直接的 ClassInfo 派发结果（返回 AnyGC*）
  /// 仅匹配 static_cast<const XxxClassInfo<...>*>(...->_classInfo)->method(args) 模式
  /// 排除已被 _unboxElem<> / dynAs<> 转换或被进一步 ->method()/->field 访问的表达式
  bool _isDirectClassInfoDispatchResult(String expr) {
    if (expr.startsWith('dynAs<') || expr.startsWith('_unboxElem<')) return false;
    if (!expr.contains('_classInfo')) return false;
    if (!expr.startsWith('static_cast<')) return false;
    int depth = 1;
    int closeIdx = -1;
    for (int i = 11; i < expr.length; i++) {
      if (expr[i] == '<') depth++;
      else if (expr[i] == '>') {
        depth--;
        if (depth == 0) { closeIdx = i; break; }
      }
    }
    if (closeIdx < 0) return false;
    final typeName = expr.substring(11, closeIdx);
    if (!typeName.contains('ClassInfo')) return false;
    final ciIdx = expr.lastIndexOf('_classInfo');
    if (ciIdx < 0) return false;
    final afterCi = expr.substring(ciIdx);
    int pdepth = 0;
    bool foundMethodStart = false;
    for (int i = 0; i < afterCi.length; i++) {
      if (afterCi[i] == '(') { pdepth++; foundMethodStart = true; }
      else if (afterCi[i] == ')') {
        pdepth--;
        if (pdepth == 0 && foundMethodStart) {
          if (i < afterCi.length - 1) {
            final rest = afterCi.substring(i + 1);
            if (rest.contains('->') || rest.contains('.')) return false;
          }
          break;
        }
      }
    }
    return true;
  }

  /// All ClassInfo field names that return raw types (not AnyGC*).
  /// Must match the struct definitions in dart2cpp_lowered.h.
  static const _rawReturnClassInfoFields = {
    // Base ClassInfo
    'eq', 'get_hashCode', 'compareTo', 'get_length',
    'contains', 'containsKey', 'setIndex',
    // ListClassInfo
    'get_isEmpty', 'get_isNotEmpty', 'remove', 'any_', 'every_',
    'indexOf', 'lastIndexOf', 'indexWhere', 'lastIndexWhere',
    'removeRange', 'fillRange',
    // SetClassInfo
    'add', // Set.add returns bool (List.add is void, handled separately)
    'containsValue', 'containsAll', 'removeWhere', 'retainWhere', 'clear',
    // IteratorClassInfo
    'moveNext',
    // PromiseBaseClassInfo
    'get_isCompleted', 'get_isError', 'get_isReady', 'get_isPending',
    // DateTimeClassInfo
    'get_isUtc', 'get_year', 'get_month', 'get_day', 'get_hour',
    'get_minute', 'get_second', 'get_millisecond', 'get_weekday',
    'get_millisecondsSinceEpoch', 'get_microsecondsSinceEpoch',
    // DurationClassInfo
    'get_inDays', 'get_inHours', 'get_inMinutes', 'get_inSeconds',
    'get_inMilliseconds',
    // AsyncStateMachineClassInfo
    'step',
  };

  /// Extract the ClassInfo field name from a dispatch expression.
  /// Returns null if the expression is not a ClassInfo dispatch.
  /// Tracks parenthesis depth to find the outermost dispatch in nested expressions.
  String? _extractClassInfoFieldName(String expr) {
    // 找最外层（括号深度最低）的派发字段：
    //   1) _classInfo)->field(  /  _classInfo->field(
    //   2) _slot(rcv, SEL_field)
    String? bestField;
    int bestDepth = 0x7FFFFFFF;

    void consider(int start, String field) {
      int depth = 0;
      for (int i = 0; i < start; i++) {
        if (expr[i] == '(') depth++;
        else if (expr[i] == ')') depth--;
      }
      if (depth < bestDepth) {
        bestDepth = depth;
        bestField = field;
      }
    }

    for (final match in RegExp(r'_classInfo\)?->(\w+)\(').allMatches(expr)) {
      consider(match.start, match.group(1)!);
    }
    for (final match in RegExp(r'_slot\s*\([^,]+,\s*SEL_(\w+)\s*\)').allMatches(expr)) {
      consider(match.start, match.group(1)!);
    }
    return bestField;
  }

  /// Check if a ClassInfo field returns a raw type (bool/int64_t/void) instead of AnyGC*.
  /// Uses the field name and optional Procedure to determine the return type,
  /// mirroring _vptrWrapReturnType logic. More reliable than _isRawReturnClassInfoDispatch.
  bool _isRawReturnField(String ciField, [Procedure? proc]) {
    // index always returns AnyGC* (returns boxed element)
    if (ciField == 'index') return false;
    // Base ClassInfo fields with fixed return types
    if (_baseClassInfoFieldTypes.containsKey(ciField)) {
      final t = _baseClassInfoFieldTypes[ciField]!;
      return t == 'bool' || t == 'int64_t' || t == 'void';
    }
    // Known collection raw return fields
    if (_rawReturnClassInfoFields.contains(ciField)) return true;
    // User-defined fields: check procedure return type
    if (proc != null) {
      final retType = _cppType(proc.function.returnType);
      if (retType == 'void') return true;
      // Return type is itself a class-level type parameter (method defined in template class)
      if (_isCppTypeParameter(retType)) {
        final enclosingClass = proc.enclosingClass;
        if (enclosingClass != null && enclosingClass.typeParameters.isNotEmpty) {
          final classTypeParamNames = enclosingClass.typeParameters.map((tp) => tp.name ?? 'T').toSet();
          if (classTypeParamNames.contains(retType)) return true;
        }
      }
      // Generic parent inheritance: field returns type parameter or resolved type, not AnyGC*
      if (_getParentTypeParamReturn(proc, proc.name.text) != null) {
        // For concrete classes inheriting from generic parent, resolved type is used
        if (retType == 'int64_t' || retType == 'bool' || retType == 'double' ||
            retType == 'string' || (retType.endsWith('*') && retType != 'AnyGC*')) {
          return true;
        }
      }
      if (retType == 'int64_t' || retType == 'bool') {
        return true;
      }
    }
    return false;
  }

  /// Try to resolve the Procedure for a ClassInfo dispatch expression.
  /// Handles patterns like `static_cast<const XxxClassInfo<TArgs>*>(...)->method(...)`.
  /// Returns null if the class or method cannot be determined from the expression.
  Procedure? _resolveClassInfoMethodProc(String expr, String fieldName) {
    // Pattern 1: static_cast<const XxxClassInfo<TArgs>*>(...)->field(
    final castMatch = RegExp(
            r'static_cast<(?:const\s+)?([A-Za-z_][A-Za-z0-9_]*ClassInfo)(?:<[^>]*>)?\*>\(')
        .firstMatch(expr);
    if (castMatch != null) {
      final ciClassName = castMatch.group(1)!;
      if (ciClassName == 'ClassInfo') return null;
      final dartClassName = ciClassName.substring(0, ciClassName.length - 'ClassInfo'.length);
      final cls = _classNodes[dartClassName];
      if (cls != null) {
        // Search class and its superclasses for the procedure.
        Class? current = cls;
        while (current != null) {
          for (final p in current.procedures) {
            if (_cleanMethodName(p.name.text) == fieldName) return p;
          }
          current = current.supertype?.classNode;
        }
      }
    }
    return null;
  }

  /// Check if a ClassInfo dispatch expression returns a raw type (bool/int64_t/void)
  /// instead of AnyGC*. Used to avoid unnecessary dynAs wrapping.
  /// Fallback for cases where ciField/proc are not available (uses string parsing).
  bool _isRawReturnClassInfoDispatch(String expr) {
    final fieldName = _extractClassInfoFieldName(expr);
    if (fieldName == null) return false;
    // slots 派发：用注册的 selector 签名判定原始返回类型
    if (_usesSelectorTable(fieldName)) {
      final ret = _selectorSigs[fieldName]?.retType;
      return ret == 'bool' || ret == 'int64_t' || ret == 'void';
    }
    if (!expr.contains('_classInfo') && !expr.contains('_slot')) return false;
    final proc = _resolveClassInfoMethodProc(expr, fieldName);
    if (proc != null) return _isRawReturnField(fieldName, proc);
    return _isRawReturnField(fieldName);
  }

  /// 检查 C++ 表达式是否返回 AnyGC* 类型（基于字符串模式）
  bool _isAnyPtrResult(String expr) {
    // 如果表达式已经通过 dynAs<T>(...) 转换为具体类型，不再是 AnyGC*
    if (expr.startsWith('dynAs<')) {
      return false;
    }
    // Raw-returning ClassInfo dispatch (get_length→int64_t, contains→bool, etc.)
    // returns raw types, not AnyGC*
    if (_isRawReturnClassInfoDispatch(expr)) return false;
    // slots 派发：仅当表达式本身就是一次 slots 调用时判定
    // 形如 ((Ret(*)(...))_slot(rcv, SEL_x))(...)
    {
      var core = expr;
      // 剥掉外层 dynAs / static_cast 包装后再判断
      final dynAsWrap = RegExp(r'^dynAs<[^>]+>\((.*)\)$').firstMatch(core);
      if (dynAsWrap != null) core = dynAsWrap.group(1)!;
      if (RegExp(r'^\(\([^)]*\)_slot\s*\([^)]+\)\)\(').hasMatch(core)) {
        final fieldName = _extractClassInfoFieldName(core);
        if (fieldName != null && _usesSelectorTable(fieldName)) {
          final ret = _selectorSigs[fieldName]?.retType;
          if (ret == 'bool' || ret == 'int64_t' || ret == 'void' || ret == 'double') {
            return false;
          }
          return ret == 'AnyGC*' || (ret != null && ret.endsWith('*'));
        }
        return true;
      }
    }
    if (expr.startsWith("static_cast<") && expr.contains("_classInfo)->")) return true;  // ClassInfo vptr dispatch (handles both ->_classInfo and AnyGC::_classInfo)
    if (expr.startsWith("(static_cast<const ClassInfo*>")) return true;  // ClassInfo dispatch
    // ClassInfo function-pointer dispatch via AnyGC*->_classInfo->method(...) returns AnyGC*
    if (expr.startsWith('static_cast<AnyGC*>(') && expr.contains('_classInfo->')) return true;
    // iterator_current / iterator_moveNext dispatch via ClassInfo returns AnyGC*
    if (expr.startsWith('iterator_current(')) return true;
    if (expr.startsWith('_box(')) return true;
    if (expr == 'nullptr') return true;
    // sm_await<AnyGC*> returns AnyGC*, but sm_await<T> returns T
    if (expr.startsWith('sm_await<AnyGC*>') || expr.startsWith('sm_await(')) return true;
    // Promise/CompleterState 的 .result 和 .error 字段是 AnyGC*
    if (expr.endsWith('->result') || expr.endsWith('.result')) return true;
    if (expr.endsWith('->error') || expr.endsWith('.error')) return true;
    // IIFE from null-check pattern: ([&]() { ... return (... dart_isNull ? nullptr : ...); })()
    if (expr.startsWith('([&]') && expr.contains('nullptr ? nullptr')) {
      return true;
    }
    // Map access 返回类型取决于值类型：
    // - 值类型 (int64_t, string): (*(*map)[key]) — 直接返回值，不是 AnyPtr
    // - 指针类型 (AnyGC*, List<...>*): _box(*(*map)[key]) — 被 AnyPtr::from 捕获
    // 不再需要 (*(* 模式检测
    return false;
  }

  /// 判断表达式是否是类型擦除的集合模板方法结果（map/expand/cast/whereType）。
  /// 这些方法通过 ClassInfo 派发返回 List/Set/Map<AnyGC*, ...>*，
  /// 不应该再 static_cast 到具体的 List<T>* 类型。
  bool _isTypeErasedCollectionResult(String expr) {
    // 匹配 ...ClassInfo<...>->map(...) / ->expand(...) / ->cast_(...) / ->whereType(...)
    final dispatchPattern = RegExp(r'_classInfo\)->(map|expand|cast_|whereType)\(');
    return dispatchPattern.hasMatch(expr);
  }

  /// 将 AnyPtr/AnyGC* 接收器转换为真实类型（仿照 Dart 的 dynamic dispatch）
  /// 如果接收器已经是真实类型，直接返回
  String _castReceiverToType(String receiver, DartType? expectedType) {
    if (expectedType == null) return receiver;
    if (!_isAnyPtrResult(receiver)) return receiver;

    final cppType = _cppType(expectedType);
    if (cppType == 'AnyGC*' || cppType.isEmpty) return receiver;

    // 基本类型 — 使用 dynAs<T>() 拆箱（支持 AnyGC* 接收器）
    if (cppType == 'int64_t') return 'dynAs<int64_t>($receiver)';
    if (cppType == 'double') return 'dynAs<double>($receiver)';
    if (cppType == 'bool') return 'dynAs<bool>($receiver)';
    if (cppType == 'string') return 'dynAs<string>($receiver)';

    // 指针类型（集合、用户类等）— 使用 static_cast 向下转型
    // 需要先将 AnyGC* 转换为 AnyGC*，再 static_cast 到目标类型
    if (cppType.endsWith('*')) {
      final baseType = cppType.substring(0, cppType.length - 1);
      // 裸类型参数（如 T*）：需要通过 void* 中间转换
      if (_isCppTypeParameter(baseType)) {
        return 'static_cast<$baseType*>(static_cast<void*>($receiver))';
      }
      // 模板类型包含未解析的类型参数（如 PipelineValue<TInput, TNewOutput>）：
      // 如果类型参数不在当前作用域内，无法使用该类型，回退到 AnyGC* 以保留派发能力
      if (_containsTypeParameter(cppType) && _hasOutOfScopeTypeParam(cppType)) {
        return 'static_cast<AnyGC*>($receiver)';
      }
      // Collection template methods (map/expand/cast/whereType) return type-erased
      // List<AnyGC*>* / Set<AnyGC*>* / Map<AnyGC*,AnyGC*>*.
      // Casting that to a specific List<T>* is invalid; leave as AnyGC*.
      if (_isTypeErasedCollectionResult(receiver)) {
        return 'static_cast<AnyGC*>($receiver)';
      }
      return 'static_cast<$baseType*>($receiver)';
    }

    return receiver;
  }

  void _emitCppIf(IfStatement stmt, StringBuffer buf) {
    // 检测 is 检查条件，添加类型提升
    final savedPromotions = Map<String, DartType>.from(_typePromotions);
    _extractTypePromotion(stmt.condition);

    final cond = _emitCppExpr(stmt.condition);
    buf.writeln('${_pad}if ($cond) {');
    _indent++;
    _emitCppStmt(stmt.then, buf);
    _indent--;
    // 恢复类型提升状态
    _typePromotions.clear();
    _typePromotions.addAll(savedPromotions);

    if (stmt.otherwise != null) {
      buf.writeln('${_pad}} else {');
      _indent++;
      _emitCppStmt(stmt.otherwise!, buf);
      _indent--;
    }
    buf.writeln('$_pad}');
  }

  /// 从 is 检查条件中提取类型提升信息
  void _extractTypePromotion(Expression cond) {
    if (cond is IsExpression) {
      final operand = cond.operand;
      if (operand is VariableGet) {
        final varName = _cleanName(operand.variable.name ?? 'v');
        _typePromotions[varName] = cond.type;
      }
    } else if (cond is LogicalExpression) {
      // 处理 && 连接的多个 is 检查
      _extractTypePromotion(cond.left);
      _extractTypePromotion(cond.right);
    }
  }

  void _emitCppFor(ForStatement stmt, StringBuffer buf) {
    for (final v in stmt.variables) {
      _emitCppVarDecl(v, buf);
    }
    final cond = stmt.condition != null ? _emitCppExpr(stmt.condition!) : 'true';
    final updates = stmt.updates.map((u) => _emitCppExpr(u)).join(', ');

    buf.writeln('${_pad}while ($cond) {');
    _indent++;
    _emitCppStmt(stmt.body, buf);
    if (updates.isNotEmpty) {
      buf.writeln('${_pad}$updates;');
    }
    _indent--;
    buf.writeln('$_pad}');
  }

  /// 前端把 for-in 降成 `it = xs.iterator; for (; it.moveNext();) { var v = it.current; ... }`。
  /// 具体 List/Set/Map 改成按下标读存储，不再分配迭代器、也不再把元素装箱。
  /// 长度变化抛 StateError。Iterable、自定义 iterator、continue 标签包住的循环保持原样。
  bool _tryEmitDesugaredForIn(
      VariableDeclaration iterDecl, ForStatement forStmt, StringBuffer buf) {
    final init = iterDecl.initializer;
    if (init is! InstanceGet || init.name.text != 'iterator') return false;
    if (forStmt.variables.isNotEmpty || forStmt.updates.isNotEmpty) return false;
    final cond = forStmt.condition;
    if (cond is! InstanceInvocation || cond.name.text != 'moveNext') return false;
    final condRecv = cond.receiver;
    if (condRecv is! VariableGet || condRecv.variable != iterDecl) return false;
    final body = forStmt.body;
    if (body is! Block || body.statements.isEmpty) return false;
    final currentDecl = body.statements.first;
    if (currentDecl is! VariableDeclaration) return false;
    final curInit = currentDecl.initializer;
    if (curInit is! InstanceGet || curInit.name.text != 'current') return false;
    final curRecv = curInit.receiver;
    if (curRecv is! VariableGet || curRecv.variable != iterDecl) return false;
    if (_boxedVars.contains(currentDecl) || _scopeBoxedVars.contains(currentDecl)) {
      return false;
    }
    final use = _ForInIterUse(iterDecl);
    for (final s in body.statements.skip(1)) {
      s.accept(use);
    }
    if (use.used) return false;

    final iterableExpr = init.receiver;
    final kind = _concreteCollectionKind(iterableExpr);
    if (kind == null) return false;
    final storage = kind == 'map' ? '->_keys->_storage' : '->_data->_storage';
    final varType = _cppType(currentDecl.type);
    final storageType = _storageElemCppType(iterableExpr, kind) ?? varType;
    final varName = _bindLocalName(currentDecl);
    _variableTypeMap[varName] = varType;

    final id = _varCounter++;
    final xs = '_for_xs$id';
    final n = '_for_n$id';
    final i = '_for_i$id';
    _declaredVariables.addAll([xs, n, i]);
    final iterable = _emitExprWithLetHoisting(iterableExpr, buf);
    final elem = _forInLoadExpr('$xs$storage[$i]', storageType, varType);

    buf.writeln('${_pad}{');
    _indent++;
    if (emitC) {
      buf.writeln('${_pad}DList* $xs = $iterable;');
      _emitGcRootPin(xs, buf);
      buf.writeln('${_pad}const int $n = dlist_length($xs);');
      buf.writeln('${_pad}for (int $i = 0;; ++$i) {');
      _indent++;
      buf.writeln(
          '${_pad}if (dlist_length($xs) != $n) dart_throw_state("Concurrent modification");');
      buf.writeln('${_pad}if ($i >= $n) break;');
      buf.writeln('${_pad}$varType $varName = ${_dlistLoad(varType, xs, i)};');
    } else {
    buf.writeln('${_pad}auto* $xs = $iterable;');
    _emitGcRootPin(xs, buf);
    buf.writeln('${_pad}const int $n = $xs$storage.size();');
    buf.writeln('${_pad}for (int $i = 0;; ++$i) {');
    _indent++;
    buf.writeln(
        '${_pad}if ($xs$storage.size() != $n) throw DartStateError("Concurrent modification");');
    buf.writeln('${_pad}if ($i >= $n) break;');
    buf.writeln('${_pad}$varType $varName = $elem;');
    }
    if (_isGcPointerType(varType)) {
      _emitGcRootPin(varName, buf);
    }
    for (final s in body.statements.skip(1)) {
      _emitCppStmt(s, buf);
    }
    _indent--;
    buf.writeln('$_pad}');
    _indent--;
    buf.writeln('$_pad}');
    return true;
  }

  String? _concreteCollectionKind(Expression expr) {
    if (expr is ListLiteral) return 'list';
    if (expr is SetLiteral) return 'set';
    if (expr is MapLiteral) return 'map';
    final type = _getExpressionType(expr);
    if (type is! InterfaceType) return null;
    final name = type.classNode.name;
    if (_isConcreteListName(name)) return 'list';
    if (name == 'Set' || name == '_Set') return 'set';
    if (name == 'Map' || name == '_Map') return 'map';
    return null;
  }

  String? _storageElemCppType(Expression expr, String kind) {
    DartType? elem;
    if (expr is ListLiteral || expr is SetLiteral) {
      elem = expr is ListLiteral ? expr.typeArgument : (expr as SetLiteral).typeArgument;
    } else if (expr is MapLiteral) {
      elem = expr.keyType;
    } else {
      final type = _getExpressionType(expr);
      if (type is InterfaceType && type.typeArguments.isNotEmpty) {
        elem = kind == 'map' ? type.typeArguments[0] : type.typeArguments.first;
      }
    }
    if (elem == null) return null;
    return _cppType(elem);
  }

  String _bindLocalName(VariableDeclaration stmt) {
    final name = stmt.name;
    if (name == null || name.isEmpty) {
      final varName = '_var${_varCounter++}';
      _nullNamedVarMap[stmt] = varName;
      _declaredVariables.add(varName);
      return varName;
    }
    var varName = _cleanName(name);
    if (_declaredVariables.contains(varName)) {
      varName = '${varName}_${_varCounter++}';
    }
    _declaredVariables.add(varName);
    _varDeclNameMap[stmt] = varName;
    if (name != varName) {
      _variableNameMappings[name] = varName;
    }
    return varName;
  }

  /// 具体 List/Set/Map 按下标遍历。未被前端降级的 ForInStatement 仍走这里。
  bool _tryEmitDirectForIn(ForInStatement stmt, StringBuffer buf, String varName,
      String iterable, InterfaceType iterableType) {
    final name = iterableType.classNode.name;
    final isList = _isConcreteListName(name);
    final isSet = name == 'Set' || name == '_Set';
    final isMap = name == 'Map' || name == '_Map';
    if (!isList && !isSet && !isMap) return false;
    if (_dartTypeHasUnresolvedTypeParam(iterableType)) return false;

    final cppType = _cppType(iterableType);
    final storageType = isMap
        ? (iterableType.typeArguments.isNotEmpty
            ? _cppType(iterableType.typeArguments[0])
            : 'AnyGC*')
        : (iterableType.typeArguments.isNotEmpty
            ? _cppType(iterableType.typeArguments.first)
            : 'AnyGC*');
    final storage = isMap ? '->_keys->_storage' : '->_data->_storage';
    final id = _varCounter++;
    final xs = '_for_xs$id';
    final n = '_for_n$id';
    final i = '_for_i$id';
    _declaredVariables.addAll([xs, n, i]);

    final varType = _cppType(stmt.variable.type);
    final elem = _forInLoadExpr('$xs$storage[$i]', storageType, varType);

    buf.writeln('${_pad}{');
    _indent++;
    buf.writeln('${_pad}$cppType $xs = static_cast<$cppType>($iterable);');
    if (_isGcPointerType(cppType)) {
      _emitGcRootPin(xs, buf);
    }
    buf.writeln('${_pad}const int $n = $xs$storage.size();');
    buf.writeln('${_pad}for (int $i = 0;; ++$i) {');
    _indent++;
    buf.writeln(
        '${_pad}if ($xs$storage.size() != $n) throw DartStateError("Concurrent modification");');
    buf.writeln('${_pad}if ($i >= $n) break;');
    buf.writeln('${_pad}$varType $varName = $elem;');
    if (_isGcPointerType(varType)) {
      _emitGcRootPin(varName, buf);
    }
    _emitCppStmt(stmt.body, buf);
    _indent--;
    buf.writeln('$_pad}');
    _indent--;
    buf.writeln('$_pad}');
    return true;
  }

  String _forInLoadExpr(String storageExpr, String storageType, String varType) {
    if (varType == storageType) return storageExpr;
    if (varType == 'AnyGC*') {
      if (storageType.endsWith('*')) {
        return 'static_cast<AnyGC*>($storageExpr)';
      }
      return '_box($storageExpr)';
    }
    if (varType == 'int64_t' ||
        varType == 'double' ||
        varType == 'bool' ||
        varType == 'string') {
      if (storageType == 'AnyGC*' || storageType.endsWith('*')) {
        return 'dynAs<$varType>(static_cast<AnyGC*>($storageExpr))';
      }
    }
    if (varType.endsWith('*') && storageType.endsWith('*')) {
      return 'static_cast<$varType>($storageExpr)';
    }
    return 'static_cast<$varType>($storageExpr)';
  }

  void _emitCppForIn(ForInStatement stmt, StringBuffer buf) {
    final varName = _cleanName(stmt.variable.name ?? 'item');
    final iterable = _emitCppExpr(stmt.iterable);
    final iterableType = _getExpressionType(stmt.iterable);
    if (iterableType is InterfaceType &&
        _tryEmitDirectForIn(stmt, buf, varName, iterable, iterableType)) {
      return;
    }

    // 使用固定的迭代器变量名，添加计数器以避免冲突
    final iterVarBase = 'sync_for_iterator';
    String iterVar = iterVarBase;
    int iterSuffix = 0;
    while (_declaredVariables.contains(iterVar)) {
      iterVar = '${iterVarBase}_${iterSuffix++}';
    }
    _declaredVariables.add(iterVar);

    // 获取迭代器类型
    String iteratorType = 'auto';
    if (iterableType is InterfaceType) {
      final typeName = iterableType.classNode.name;
      if (typeName == 'List') {
        final elemType = iterableType.typeArguments.isNotEmpty
            ? _cppType(iterableType.typeArguments.first)
            : 'AnyGC*';
        iteratorType = 'Iterator<$elemType>*';
      }
    }

    buf.writeln('${_pad}AnyGC* $iterVar = static_cast<AnyGC*>($iterable)->AnyGC::_classInfo->get_iterator(static_cast<AnyGC*>($iterable));');
    _emitGcRootPin(iterVar, buf);
    buf.writeln('${_pad}while (iterator_moveNext($iterVar)) {');
    _indent++;

    final varType = _cppType(stmt.variable.type);
    if (varType == 'AnyGC*') {
      buf.writeln('${_pad}$varType $varName = iterator_current($iterVar);');
    } else {
      buf.writeln('${_pad}$varType $varName = dynAs<$varType>(iterator_current($iterVar));');
    }
    if (_isGcPointerType(varType)) {
      _emitGcRootPin(varName, buf);
    }

    // 设置映射供体内使用
    final savedIterVarMapping = _variableNameMappings[iterVarBase];
    _variableNameMappings[iterVarBase] = iterVar;

    _emitCppStmt(stmt.body, buf);

    // 恢复映射
    if (savedIterVarMapping != null) {
      _variableNameMappings[iterVarBase] = savedIterVarMapping;
    } else {
      _variableNameMappings.remove(iterVarBase);
    }

    _indent--;
    buf.writeln('$_pad}');
  }

  void _emitCppWhile(WhileStatement stmt, StringBuffer buf) {
    final cond = _emitCppExpr(stmt.condition);
    buf.writeln('${_pad}while ($cond) {');
    _indent++;
    _emitCppStmt(stmt.body, buf);
    _indent--;
    buf.writeln('$_pad}');
  }

  void _emitCppDoWhile(DoStatement stmt, StringBuffer buf) {
    buf.writeln('${_pad}do {');
    _indent++;
    _emitCppStmt(stmt.body, buf);
    _indent--;
    final cond = _emitCppExpr(stmt.condition);
    buf.writeln('${_pad}} while ($cond);');
  }

  void _emitCppVarDecl(VariableDeclaration stmt, StringBuffer buf) {
    final name = stmt.name;
    String varName;
    String? originalName;
    if (name == null || name.isEmpty) {
      varName = '_var${_varCounter++}';
      // 为 null 命名的变量记录映射，以便后续引用可以找到它
      _nullNamedVarMap[stmt] = varName;
    } else {
      originalName = name;  // 保存原始名称（在清理之前）
      varName = _cleanName(name);
      // 检查变量名是否已经存在于当前作用域
      // 如果存在，添加后缀以避免冲突
      if (_declaredVariables.contains(varName)) {
        varName = '${varName}_${_varCounter++}';
      }
      _declaredVariables.add(varName);
      // 记录 VariableDeclaration 到实际名称的映射
      _varDeclNameMap[stmt] = varName;
      // 记录重命名映射（原始名 → 实际名）
      if (originalName != varName) {
        _variableNameMappings[originalName] = varName;
      }
    }
    final varType = _cppType(stmt.type);
    // 记录变量类型
    _variableTypeMap[varName] = varType;

    // Box 化变量：声明为 Box 指针（Box 构造函数内部已注册 GC）
    if (_boxedVars.contains(stmt)) {
      final boxType = _cppBoxTypeName(stmt.type)!;
      if (stmt.initializer != null) {
        final init = _emitCppExpr(stmt.initializer!);
        final wrappedInit = _wrapToType(init, varType, stmt.initializer!);
        buf.writeln('${_pad}$boxType* $varName = new $boxType($wrappedInit);');
      } else {
        final defVal = _cppDefaultValue(varType);
        buf.writeln('${_pad}$boxType* $varName = new $boxType($defVal);');
      }
      _emitGcRootPin(varName, buf);
      return;
    }

    if (stmt.initializer != null) {
      // 如果初始化器是 MapLiteral，设置期望的键值类型
      String? savedMapKeyType;
      String? savedMapValueType;
      if (stmt.initializer is MapLiteral && stmt.type is InterfaceType) {
        final mapType = stmt.type as InterfaceType;
        if (mapType.typeArguments.length >= 2) {
          savedMapKeyType = _expectedMapKeyType;
          savedMapValueType = _expectedMapValueType;
          _expectedMapKeyType = _cppType(mapType.typeArguments[0]);
          _expectedMapValueType = _cppType(mapType.typeArguments[1]);
        }
      }
      final init = _emitExprWithLetHoisting(stmt.initializer!, buf);
      final wrappedInit = _wrapToType(init, varType, stmt.initializer!);
      // 恢复期望的类型
      if (savedMapKeyType != null || savedMapValueType != null) {
        _expectedMapKeyType = savedMapKeyType;
        _expectedMapValueType = savedMapValueType;
      }
      buf.writeln('${_pad}$varType $varName = $wrappedInit;');
    } else {
      final defaultVal = _cppDefaultValue(varType);
      buf.writeln('${_pad}$varType $varName\{$defaultVal\};');
    }
    if (_isGcPointerType(varType)) {
      _emitGcRootPin(varName, buf);
    }
  }

  void _emitCppTryCatch(TryCatch stmt, StringBuffer buf) {
    buf.writeln('${_pad}try {');
    _indent++;
    _emitCppStmt(stmt.body, buf);
    _indent--;

    for (final c in stmt.catches) {
      final exName = c.exception != null ? _cleanName(c.exception!.name ?? 'e') : '_e';
      // Check if there's a guard type (typed catch)
      final guardType = c.guard;
      final cppCatchType = _cppCatchType(guardType);
      buf.writeln('${_pad}} catch (const $cppCatchType& $exName) {');
      _indent++;
      // 记录异常变量
      _catchExceptionVars.add(exName);
      // 生成 catch 体到临时缓冲区，然后将 exName-> 替换为 exName.
      // （catch by reference 使用 . 而非 ->）
      final catchBuf = StringBuffer();
      _emitCppStmt(c.body, catchBuf);
      _catchExceptionVars.remove(exName);
      var catchCode = catchBuf.toString();
      // 替换 exName-> 为 exName.（使用正则确保只匹配完整变量名，避免误替换 _promise-> 等）
      catchCode = catchCode.replaceAllMapped(
        RegExp('(?<![a-zA-Z0-9_])${RegExp.escape(exName)}->'),
        (m) => '$exName.',
      );
      // 也替换其他可能的异常变量名（使用正则确保只匹配完整变量名）
      for (final altName in ['e', '_e']) {
        if (altName != exName) {
          catchCode = catchCode.replaceAllMapped(
            RegExp('(?<![a-zA-Z0-9_])${RegExp.escape(altName)}->'),
            (m) => '$altName.',
          );
        }
      }
      // DartException 继承 std::exception（不是 AnyGC），无法 static_cast 到用户类型指针
      // 将 static_cast<UserType*>(exName) 替换为 nullptr（原始异常对象在字符串化时已丢失）
      for (final name in [exName, ...(['e', '_e']..remove(exName))]) {
        catchCode = catchCode.replaceAllMapped(
          RegExp(r'static_cast<(\w+Value\*|AnyGC\*)>\(' + RegExp.escape(name) + r'\)'),
          (m) => emitC ? '((${m[1]})d2c_ex_object_of($name))' : 'nullptr',
        );
        // 修复 nullptr->_classInfo 导致的编译错误：
        // 将 ClassInfo dispatch 的 toString 调用替换为 exName.message
        catchCode = catchCode.replaceAllMapped(
          RegExp(r'\(static_cast<\w+ClassInfo\*>\(nullptr->(?:AnyGC::)?_classInfo\)->toString\)\(' + RegExp.escape(name) + r'\)'),
          (m) => '$name.message',
        );
        // 也处理直接使用 nullptr-> 的其他情况（替换为异常对象的 message 访问）
        catchCode = catchCode.replaceAll('nullptr->AnyGC::_classInfo', '$name._classInfo');
        catchCode = catchCode.replaceAll('nullptr->_classInfo', '$name._classInfo');
      }
      buf.write(catchCode);
      _indent--;
    }
    buf.writeln('$_pad}');
  }

  /// 将 Dart 异常类型映射为 C++ catch 类型
  String _cppCatchType(DartType? type) {
    if (type == null) return 'DartException';
    if (type is DynamicType) return 'DartException';
    if (type is InterfaceType) {
      final name = type.classNode.name;
      const exceptionMap = {
        'ArgumentError': 'DartArgumentError',
        'StateError': 'DartStateError',
        'RangeError': 'DartRangeError',
        'FormatException': 'DartFormatException',
        'UnsupportedError': 'DartUnsupportedError',
        'UnimplementedError': 'DartUnimplementedError',
        'Exception': 'DartException',
        'Error': 'DartException',
        'Object': 'DartException',
      };
      if (exceptionMap.containsKey(name)) return exceptionMap[name]!;
      // 检查是否继承自 Exception 或 Error
      final superCls = type.classNode.superclass;
      if (superCls != null) {
        final superName = superCls.name;
        if (superName == 'Exception' || superName == 'Error' ||
            superName == 'DartException') {
          return 'DartException';
        }
      }
    }
    return 'DartException';
  }

  void _emitCppTryFinally(TryFinally stmt, StringBuffer buf) {
    final context = _CppFinallyContext('_finally_${_varCounter++}');
    final name = context.name;
    buf.writeln('$_pad{');
    _indent++;
    // Discover all return slots before emitting declarations outside the try.
    final bodyBuf = StringBuffer();
    _finallyStack.add(context);
    _indent++;
    _emitCppStmtToBuffer(stmt.body, bodyBuf);
    _indent--;
    _finallyStack.removeLast();

    buf.writeln('${_pad}std::exception_ptr ${name}_pending;');
    buf.writeln('${_pad}int ${name}_action = 0;');
    final valueType = _isAsyncFunction ? 'AnyGC*' : _currentReturnType;
    for (final completion in context.completions) {
      final slot = completion.value;
      if (slot == null) continue;
      buf.writeln('$_pad$valueType $slot{};');
      if (_isGcPointerType(valueType)) _emitGcRootPin(slot, buf);
    }
    buf.writeln('${_pad}try {');
    buf.write(bodyBuf);
    buf.writeln('$_pad} catch (...) {');
    buf.writeln('$_pad    ${name}_pending = std::current_exception();');
    buf.writeln('$_pad}');
    // Outside both body and catches: no jump enters an initialization scope,
    // and cleanup exceptions cannot be caught by the original typed catches.
    buf.writeln('$_pad${name}_cleanup:;');
    buf.writeln('$_pad{');
    _indent++;
    _emitCppStmt(stmt.finalizer, buf);
    _indent--;
    buf.writeln('$_pad}');
    buf.writeln('${_pad}if (${name}_pending) std::rethrow_exception(${name}_pending);');
    for (var i = 0; i < context.completions.length; i++) {
      final completion = context.completions[i];
      buf.writeln('${_pad}if (${name}_action == ${i + 1}) {');
      _indent++;
      _emitCppCompletion(buf, value: completion.value, target: completion.target);
      _indent--;
      buf.writeln('$_pad}');
    }
    _indent--;
    buf.writeln('$_pad}');
  }

  void _emitCppLabeledStatement(LabeledStatement stmt, StringBuffer buf) {
    final target = _CppJumpTarget('_L${_varCounter++}', _finallyStack.length);
    _jumpTargets[stmt] = target;
    buf.writeln('$_pad{');
    _indent++;
    _emitCppStmt(stmt.body, buf);
    _indent--;
    buf.writeln('$_pad}');
    // Kernel continues exit a label around the loop body, before for updates.
    buf.writeln('$_pad${target.label}:;');
    _jumpTargets.remove(stmt);
  }

  String _cppVarName(VariableDeclaration v) {
    if (_varDeclNameMap.containsKey(v)) return _varDeclNameMap[v]!;
    if (v.name == null && _nullNamedVarMap.containsKey(v)) {
      return _nullNamedVarMap[v]!;
    }
    final raw = v.name ?? 'v';
    if (raw.contains('#') && _currentClosureParamNames.isNotEmpty) {
      final base = _cleanName(raw.split('#').first);
      if (_currentClosureParamNames.contains(base)) return base;
    }
    final name = _cleanName(raw);
    if (name == 'this') return 'this_';
    return _variableNameMappings[name] ?? name;
  }

  void _collectAssignedVars(TreeNode node, Set<VariableDeclaration> out) {
    if (node is VariableSet) {
      out.add(node.variable);
      _collectAssignedVars(node.value, out);
    } else if (node is Block) {
      for (final s in node.statements) {
        _collectAssignedVars(s, out);
      }
    } else if (node is ExpressionStatement) {
      _collectAssignedVars(node.expression, out);
    } else if (node is ReturnStatement && node.expression != null) {
      _collectAssignedVars(node.expression!, out);
    } else if (node is VariableDeclaration && node.initializer != null) {
      _collectAssignedVars(node.initializer!, out);
    } else if (node is IfStatement) {
      _collectAssignedVars(node.condition, out);
      _collectAssignedVars(node.then, out);
      if (node.otherwise != null) _collectAssignedVars(node.otherwise!, out);
    } else if (node is WhileStatement) {
      _collectAssignedVars(node.condition, out);
      _collectAssignedVars(node.body, out);
    } else if (node is DoStatement) {
      _collectAssignedVars(node.body, out);
      _collectAssignedVars(node.condition, out);
    } else if (node is ForStatement) {
      for (final v in node.variables) {
        _collectAssignedVars(v, out);
      }
      if (node.condition != null) _collectAssignedVars(node.condition!, out);
      for (final u in node.updates) {
        _collectAssignedVars(u, out);
      }
      _collectAssignedVars(node.body, out);
    } else if (node is TryCatch) {
      _collectAssignedVars(node.body, out);
      for (final c in node.catches) {
        _collectAssignedVars(c.body, out);
      }
    } else if (node is TryFinally) {
      _collectAssignedVars(node.body, out);
      _collectAssignedVars(node.finalizer, out);
    } else if (node is FunctionDeclaration && node.function.body != null) {
      _collectAssignedVars(node.function.body!, out);
    } else if (node is FunctionExpression && node.function.body != null) {
      _collectAssignedVars(node.function.body!, out);
    } else if (node is Let) {
      if (node.variable.initializer != null) {
        _collectAssignedVars(node.variable.initializer!, out);
      }
      _collectAssignedVars(node.body, out);
    } else if (node is ConditionalExpression) {
      _collectAssignedVars(node.condition, out);
      _collectAssignedVars(node.then, out);
      _collectAssignedVars(node.otherwise, out);
    } else if (node is LogicalExpression) {
      _collectAssignedVars(node.left, out);
      _collectAssignedVars(node.right, out);
    } else if (node is Not) {
      _collectAssignedVars(node.operand, out);
    }
  }

  bool _cCanAddress(String ty) {
    return ty.isNotEmpty && ty != 'void' && !ty.contains('(') && ty != '{}';
  }

  /// 局部函数收成「环境结构 + 文件级函数」。调用是 `name_call(env, args)`，
  /// 递归时 env 就是 `_env`。会改写的外层变量按指针捕获。
  void _emitCLocalFunction(FunctionDeclaration stmt, StringBuffer buf) {
    final funcName = _cleanName(stmt.variable.name ?? '_localFunc');
    final func = stmt.function;
    final id = _closureCounter++;
    final envName = 'LocalFn_$id';
    final invoke = '${envName}_call';

    _preanalyzeCppBoxedVars(func);
    final localVars = <VariableDeclaration>{};
    _collectLocalVars(func.body ?? EmptyStatement(), localVars);
    final funcParams = <VariableDeclaration>{
      stmt.variable,
      ...func.positionalParameters,
      ...func.namedParameters,
    };
    final captured = <VariableDeclaration>[];
    _collectCapturedVars(func.body ?? EmptyStatement(), captured);
    captured.removeWhere((v) =>
        localVars.contains(v) ||
        funcParams.contains(v) ||
        v.name == null ||
        v.name!.isEmpty ||
        RegExp(r'^_let\d+$').hasMatch(v.name!));

    final assigned = <VariableDeclaration>{};
    if (func.body != null) _collectAssignedVars(func.body!, assigned);

    final retRaw = _cppType(func.returnType);
    final ret = retRaw.isEmpty ? 'void' : retRaw;
    final paramDecls = <String>[];
    final paramNames = <String>[];
    for (var i = 0; i < func.positionalParameters.length; i++) {
      final p = func.positionalParameters[i];
      final n = _cleanName(p.name ?? 'p$i');
      paramNames.add(n);
      paramDecls.add('${_cppType(p.type)} $n');
    }
    for (final p in func.namedParameters) {
      final n = _cleanName(p.name ?? 'n${paramNames.length}');
      paramNames.add(n);
      paramDecls.add('${_cppType(p.type)} $n');
    }

    final savedScope = Set<VariableDeclaration>.from(_scopeBoxedVars);
    final savedPtr = Set<VariableDeclaration>.from(_cPtrCaptures);
    final savedParams = Set<String>.from(_currentClosureParamNames);
    final savedMap = Map<String, String>.from(_variableNameMappings);
    final savedDecl = Set<String>.from(_declaredVariables);
    final savedIndent = _indent;
    _cLocalInvoke[funcName] = invoke;
    _cLocalFnStack.add(funcName);
    _currentClosureParamNames
      ..clear()
      ..addAll(paramNames);
    _variableNameMappings.clear();
    _declaredVariables.clear();
    _cPtrCaptures.clear();

    final fieldType = <VariableDeclaration, String>{};
    final fieldName = <VariableDeclaration, String>{};
    for (final v in captured) {
      final name = _cppVarName(v);
      fieldName[v] = name;
      if (_boxedVars.contains(v) || _scopeBoxedVars.contains(v)) {
        fieldType[v] = '${_cppBoxTypeName(v.type) ?? 'AnyGC'}*';
        _scopeBoxedVars.add(v);
      } else if (assigned.contains(v) && _cCanAddress(_cppType(v.type))) {
        fieldType[v] = '${_cppType(v.type)}*';
        _cPtrCaptures.add(v);
      } else {
        fieldType[v] = _cppType(v.type);
      }
    }

    _indent = 1;
    final bodyBuf = StringBuffer();
    if (func.body != null) {
      _emitCppNestedFunctionBody(func, ret, bodyBuf);
    }
    _indent = 0;

    _structBuf.writeln('struct $envName {');
    _structBuf.writeln('    AnyGC base;');
    for (final v in captured) {
      _structBuf.writeln('    ${fieldType[v]} ${fieldName[v]};');
    }
    _structBuf.writeln('};');
    final sig = ['$envName* _env', ...paramDecls].join(', ');
    _structBuf.writeln('static $ret $invoke($sig) {');
    for (final v in captured) {
      _structBuf.writeln(
          '    ${fieldType[v]} ${fieldName[v]} = _env->${fieldName[v]};');
    }
    _structBuf.write(bodyBuf);
    if (ret != 'void') {
      final fallback = ret == 'string'
          ? 'dstr_lit("")'
          : ret.endsWith('*')
              ? 'NULL'
              : _cppDefaultValue(ret);
      if (fallback.isNotEmpty && fallback != '{}') {
        _structBuf.writeln('    return $fallback;');
      }
    }
    _structBuf.writeln('}');
    _structBuf.writeln();

    _indent = savedIndent;
    buf.writeln(
        '${_pad}$envName* $funcName = ($envName*)gc_alloc(sizeof($envName), NULL);');
    for (final v in captured) {
      final name = fieldName[v]!;
      final init = _cLocalFnStack.contains(name)
          ? '_env'
          : _cPtrCaptures.contains(v)
              ? '&$name'
              : name;
      buf.writeln('${_pad}$funcName->$name = $init;');
    }
    _emitGcRootPin(funcName, buf);

    _cLocalFnStack.removeLast();
    _indent = savedIndent;
    _scopeBoxedVars
      ..clear()
      ..addAll(savedScope);
    _cPtrCaptures
      ..clear()
      ..addAll(savedPtr);
    _currentClosureParamNames
      ..clear()
      ..addAll(savedParams);
    _variableNameMappings
      ..clear()
      ..addAll(savedMap);
    _declaredVariables
      ..clear()
      ..addAll(savedDecl);
  }

  void _emitCppFunctionDeclaration(FunctionDeclaration stmt, StringBuffer buf) {
    if (emitC) {
      _emitCLocalFunction(stmt, buf);
      return;
    }
    final funcName = _cleanName(stmt.variable.name ?? '_localFunc');
    final func = stmt.function;

    // 预分析 Box 化变量
    _preanalyzeCppBoxedVars(func);

    // 生成参数列表
    final params = func.positionalParameters.map((p) {
      final pType = _cppType(p.type);
      final pName = _cleanName(p.name ?? 'p');
      return '$pType $pName';
    }).join(', ');

    final retType = _cppType(func.returnType);

    // 使用 std::function 以支持递归本地函数（auto 不支持自引用）
    final paramTypes = func.positionalParameters.map((p) => _cppType(p.type)).join(', ');
    final stdFuncType = paramTypes.isEmpty
        ? 'std::function<$retType()>'
        : 'std::function<$retType($paramTypes)>';

    buf.writeln('${_pad}$stdFuncType $funcName = [&]($params) -> $retType {');
    _indent++;
    _emitCppNestedFunctionBody(func, retType, buf);
    _indent--;
    buf.writeln('${_pad}};');
  }

  void _emitCppSwitch(SwitchStatement stmt, StringBuffer buf) {
    for (final c in stmt.cases) {
      _jumpTargets[c] = _CppJumpTarget('_sw_case_${_varCounter++}', _finallyStack.length);
    }
    _emitCppSwitchBody(stmt, buf);
    for (final c in stmt.cases) {
      _jumpTargets.remove(c);
    }
  }

  void _emitCppSwitchBody(SwitchStatement stmt, StringBuffer buf) {
    final expr = _emitCppExpr(stmt.expression);
    // 检测是否在枚举类型上 switch — C++ switch 需要整型表达式
    final isEnumSwitch = _isEnumExpression(stmt.expression);
    // 检测是否在字符串类型上 switch — C++ 不支持 switch on string
    final isStringSwitch = _isStringExpression(stmt.expression);

    if (isStringSwitch) {
      // 将 string switch 转换为 if-else 链
      final varName = '_sw${_varCounter++}';
      buf.writeln(emitC
          ? '${_pad}string $varName = dstr_as($expr);'
          : '${_pad}const string& $varName = $expr;');
      bool first = true;
      for (int i = 0; i < stmt.cases.length; i++) {
        final c = stmt.cases[i];
        buf.write(_pad);
        if (c.isDefault) {
          if (!first) buf.write('else ');
          buf.writeln('{');
        } else {
          if (!first) buf.write('else ');
          // 生成条件：varName == case1 || varName == case2 || ...
          final conditions = <String>[];
          for (final e in c.expressions) {
            final caseExpr = _emitCppExpr(e);
            conditions.add(emitC
                ? 'dstr_eq($varName, $caseExpr)'
                : '$varName == $caseExpr');
          }
          buf.writeln('if (${conditions.join(' || ')}) {');
        }
        _indent++;
        buf.writeln('$_pad${_jumpTargets[c]!.label}:;');
        _emitCppStmt(c.body, buf);
        _indent--;
        buf.writeln('${_pad}}');
        first = false;
      }
      return;
    }

    final switchExpr = isEnumSwitch ? '$expr->_index' : expr;
    buf.writeln('${_pad}switch ($switchExpr) {');
    _indent++;

    for (int i = 0; i < stmt.cases.length; i++) {
      final c = stmt.cases[i];
      // 为每个 case 生成标签，供 ContinueSwitchStatement 的 goto 跳转
      buf.writeln('$_pad${_jumpTargets[c]!.label}:;');
      if (c.isDefault) {
        buf.writeln('${_pad}default: {');
      } else {
        // 生成实际的 case 表达式
        for (final e in c.expressions) {
          final caseExpr = _emitCppExpr(e);
          // 枚举 case 标签：使用字面量索引值（C++ 需要编译期常量）
          String caseValue;
          if (isEnumSwitch) {
            final idx = _getEnumConstantIndex(e);
            caseValue = idx != null ? '$idx' : '$caseExpr->_index';
          } else {
            caseValue = caseExpr;
          }
          buf.writeln('${_pad}case $caseValue:');
        }
        buf.writeln('${_pad}{');
      }
      _indent++;
      _emitCppStmt(c.body, buf);
      buf.writeln('${_pad}break;');
      _indent--;
      buf.writeln('$_pad}');
    }

    _indent--;
    buf.writeln('$_pad}');
  }

  /// 检测表达式是否为枚举类型
  bool _isEnumExpression(Expression expr) {
    DartType? type;
    if (expr is VariableGet) {
      type = expr.variable.type;
    } else if (expr is InstanceGet) {
      type = expr.interfaceTarget.getterType;
    } else if (expr is ThisExpression) {
      // switch(this) in enum method — check current class context
      return _enumNames.contains(_currentClassName);
    }
    if (type is InterfaceType) {
      final name = type.classNode.name;
      if (_enumNames.contains(name)) return true;
      // 检查父类是否为 Enum
      final superCls = type.classNode.superclass;
      if (superCls != null && (superCls.name == '_Enum' || superCls.name == 'Enum')) {
        return true;
      }
    }
    return false;
  }

  /// 检测表达式是否为字符串类型（用于 switch 转 if-else）
  bool _isStringExpression(Expression expr) {
    DartType? type;
    if (expr is VariableGet) {
      type = expr.variable.type;
    } else if (expr is InstanceGet) {
      type = expr.interfaceTarget.getterType;
    }
    if (type is InterfaceType) {
      final name = type.classNode.name;
      return name == 'String';
    }
    return false;
  }

  /// 获取枚举常量的索引值（用于 switch case 标签）
  int? _getEnumConstantIndex(Expression expr) {
    if (expr is ConstantExpression) {
      final constant = expr.constant;
      if (constant is InstanceConstant) {
        // Enum constants are InstanceConstant with an index field
        // (field name is 'index' in kernel, not '_index')
        for (final entry in constant.fieldValues.entries) {
          final field = entry.key.node;
          if (field is Field && field.name.text == 'index' && entry.value is IntConstant) {
            return (entry.value as IntConstant).value;
          }
        }
      } else if (constant is IntConstant) {
        return constant.value;
      }
    }
    // StaticGet 访问枚举常量：Direction.north
    if (expr is StaticGet) {
      final target = expr.target;
      if (target is Field) {
        final cls = target.enclosingClass;
        final fieldName = target.name.text;
        if (cls != null) {
          final key = '${cls.name}.$fieldName';
          return _enumConstantIndices[key];
        }
      }
    }
    return null;
  }

  // ==========================================================================
  // 常量生成
  // ==========================================================================

  /// 将常量值装箱为 AnyGC*（用于 List<AnyGC*> / Set<AnyGC*> 的元素）
  String _boxConstantForAnyGC(String elemStr, Constant constant) {
    if (constant is IntConstant) return '_box(${constant.value}LL)';
    if (constant is DoubleConstant) return '_box($elemStr)';
    if (constant is BoolConstant) return '_box($elemStr)';
    if (constant is StringConstant) return '_box($elemStr)';
    if (constant is NullConstant) return 'nullptr';
    // 已经是指针类型的常量（ListConstant、InstanceConstant 等）不需要装箱
    return elemStr;
  }

  String _cConstDval(Constant c) {
    if (c is IntConstant) return 'dval_i64(${c.value}LL)';
    if (c is DoubleConstant) return 'dval_f64(${_emitCppConstant(c)})';
    if (c is BoolConstant) return 'dval_bool(${c.value})';
    if (c is StringConstant) return 'dval_str(${_emitCppConstant(c)})';
    if (c is NullConstant) return 'dval_null()';
    return 'dval_obj((AnyGC*)(${_emitCppConstant(c)}))';
  }

  String _emitCppConstant(Constant constant) {
    if (constant is IntConstant) return constant.value.toString();
    if (constant is DoubleConstant) {
      final val = constant.value.toString();
      return val.contains('.') ? val : '$val.0';
    }
    if (constant is BoolConstant) return constant.value ? 'true' : 'false';
    if (constant is StringConstant) return _cppStringLiteral(constant.value);
    if (constant is NullConstant) return 'nullptr';
    // GC::allocateLocal( 前缀是发射器判定"指针接收者"的约定，c_lower 会剥掉它。
    if (emitC && constant is ListConstant) {
      if (constant.entries.isEmpty) return 'GC::allocateLocal(dlist_new())';
      return 'GC::allocateLocal(dlist_of(${constant.entries.length}, (DVal[]){${constant.entries.map(_cConstDval).join(', ')}}))';
    }
    if (emitC && constant is SetConstant) {
      if (constant.entries.isEmpty) return 'GC::allocateLocal(dset_new())';
      return 'GC::allocateLocal(dset_of(${constant.entries.length}, (DVal[]){${constant.entries.map(_cConstDval).join(', ')}}))';
    }
    if (emitC && constant is MapConstant) {
      if (constant.entries.isEmpty) return 'GC::allocateLocal(dmap_new())';
      final kv = [
        for (final e in constant.entries) ...[_cConstDval(e.key), _cConstDval(e.value)],
      ];
      return 'GC::allocateLocal(dmap_of_kv(${constant.entries.length}, (DVal[]){${kv.join(', ')}}))';
    }
    if (constant is ListConstant) {
      final inner = constant.typeArgument != null ? _cppType(constant.typeArgument!) : 'AnyGC*';
      if (constant.entries.isEmpty) {
        return 'GC::allocateLocal(new List<$inner>())';
      }
      final elements = constant.entries.map((e) {
        var elemStr = _emitCppConstant(e);
        if (inner == 'AnyGC*') {
          elemStr = _boxConstantForAnyGC(elemStr, e);
        }
        return elemStr;
      }).join(', ');
      return 'GC::allocateLocal(new List<$inner>({$elements}))';
    }
    if (constant is MapConstant) {
      final keyType = constant.keyType != null ? _cppType(constant.keyType!) : 'AnyGC*';
      final valType = constant.valueType != null ? _cppType(constant.valueType!) : 'AnyGC*';
      return 'GC::allocateLocal(new Map<$keyType, $valType>())';
    }
    if (constant is SetConstant) {
      final inner = constant.typeArgument != null ? _cppType(constant.typeArgument!) : 'AnyGC*';
      if (constant.entries.isEmpty) return 'GC::allocateLocal(new Set<$inner>())';
      final elements = constant.entries.map((e) {
        var elemStr = _emitCppConstant(e);
        if (inner == 'AnyGC*') {
          elemStr = _boxConstantForAnyGC(elemStr, e);
        }
        return elemStr;
      }).join(', ');
      return 'GC::allocateLocal(new Set<$inner>({$elements}))';
    }
    if (constant is InstanceConstant) {
      final className = _cleanName(constant.classNode.name);
      // 检查是否是 enum 值（superclass 是 _Enum 或 Enum）
      final superClass = constant.classNode.superclass;
      if (superClass != null && (superClass.name == '_Enum' || superClass.name == 'Enum')) {
        // 枚举常量：EnumName::value
        // 查找 fieldValues 中的 _name 字段来获取枚举值名称
        String enumValueName = '';
        for (final entry in constant.fieldValues.entries) {
          final fieldName = entry.key.asField.name.text;
          if (fieldName == '_name' && entry.value is StringConstant) {
            enumValueName = (entry.value as StringConstant).value;
            break;
          }
        }
        if (enumValueName.isNotEmpty) {
          return '${className}::$enumValueName';
        }
        // fallback: 使用 fieldValues 中的 index
        for (final entry in constant.fieldValues.entries) {
          final fieldName = entry.key.asField.name.text;
          if (fieldName == '_index' && entry.value is IntConstant) {
            return '${className}::values[${(entry.value as IntConstant).value}]';
          }
        }
      }
      // 其他 InstanceConstant（如 Duration 等）
      if (className == 'Duration') {
        return 'GC::allocateLocal(new Duration())';
      }
      // 用户自定义类的 const 构造函数：生成 IIFE 初始化
      final structName = _isRuntimeClassName(className) ? className : '${className}Value';
      final typeParams = constant.classNode.typeParameters;
      String templateArgs = '';
      if (typeParams.isNotEmpty) {
        if (constant.typeArguments.isNotEmpty) {
          templateArgs = '<${constant.typeArguments.map((t) => _cppType(t)).join(', ')}>';
        } else {
          templateArgs = '<${typeParams.map((tp) => tp.name ?? 'T').join(', ')}>';
        }
      }
      // 收集字段赋值
      final fieldAssignments = <String>[];
      // 构建类型参数映射（用于泛型字段类型替换）
      final typeParamSubst = <String, String>{};
      if (typeParams.isNotEmpty && constant.typeArguments.isNotEmpty) {
        for (var ti = 0; ti < typeParams.length && ti < constant.typeArguments.length; ti++) {
          typeParamSubst[typeParams[ti].name ?? 'T'] = _cppType(constant.typeArguments[ti]);
        }
      }
      for (final entry in constant.fieldValues.entries) {
        final fieldName = _cleanName(entry.key.asField.name.text);
        var fieldValue = _emitCppConstant(entry.value);
        // 获取字段的 C++ 类型，用于 null 值转换
        var fieldCppType = _cppType(entry.key.asField.type);
        // 替换泛型类型参数
        for (final sub in typeParamSubst.entries) {
          fieldCppType = fieldCppType.replaceAll(RegExp('\\b${sub.key}\\b'), sub.value);
        }
        // 转换 null 值
        fieldValue = _convertNullToType(fieldValue, fieldCppType);
        fieldAssignments.add('_obj->$fieldName = $fieldValue');
      }
      final assignStmts = fieldAssignments.isNotEmpty ? ' ${fieldAssignments.join('; ')};' : '';
      final ciInit = ' _obj->AnyGC::_classInfo = &$structName$templateArgs::_classInfo;';
      // 语法糖展开：const 构造器初始化无外部捕获，提取为无参糖函数
      // 模板作用域内返回类型含未定类型参数，退回 IIFE
      if (_inScopeTypeParams.isNotEmpty) {
        return '([&]() { auto* _obj = GC::allocateLocal(new $structName$templateArgs());$ciInit$assignStmts return _obj; })()';
      }
      final funcName = '_sugar_const_${_sugarCounter++}';
      _sugarBuf.writeln(
          'static inline $structName$templateArgs* $funcName() {');
      _sugarBuf.writeln('    auto* _obj = GC::allocateLocal(new $structName$templateArgs());');
      _sugarBuf.writeln('   $ciInit$assignStmts');
      _sugarBuf.writeln('    return _obj;');
      _sugarBuf.writeln('}');
      _sugarBuf.writeln();
      return '$funcName()';
    }
    if (constant is StaticTearOffConstant) {
      final target = constant.target;
      final funcName = target.name.text;
      final function = target.function;

      // Generate a closure struct that inherits from TypeFunctionN
      final params = function.positionalParameters;
      final returnType = _cppType(function.returnType);
      final paramTypes = params.map((p) => _cppType(p.type)).toList();

      // Build TypeFunction base class
      String typeFunctionBase;
      if (paramTypes.isEmpty) {
        typeFunctionBase = 'TypeFunction0<$returnType>';
      } else {
        typeFunctionBase = 'TypeFunction${paramTypes.length}<$returnType, ${paramTypes.join(', ')}>';
      }

      // Build parameter list for call method
      final callParams = <String>[];
      final callArgs = <String>[];
      final trampParamNames = <String>[];
      for (var i = 0; i < params.length; i++) {
        final param = params[i];
        final paramName = _safeTrampParamName(param.name ?? 'arg$i');
        final paramType = paramTypes[i];
        callParams.add('$paramType $paramName');
        callArgs.add(paramName);
        trampParamNames.add(paramName);
      }

      // Determine the function to call
      String callTarget;
      if (funcName == 'print') {
        callTarget = 'dart_print';
      } else {
        callTarget = _cleanName(funcName);
      }

      // Generate closure struct with trampoline + fnPtr
      final closureId = _closureCounter++;
      final closureName = 'TearOff_$closureId';
      final argsStr = callArgs.join(', ');

      // Build _invoke params (concrete types with actual names)
      final typedTrampParams = <String>['AnyGC* _env'];
      for (var i = 0; i < params.length; i++) {
        typedTrampParams.add('${paramTypes[i]} ${trampParamNames[i]}');
      }

      // 擦除 trampoline 参数：统一 AnyGC*，与 TypeFunctionN::FnPtr 一致
      final erasedTrampParams = <String>['AnyGC* _env'];
      final erasedUnbox = StringBuffer();
      for (var i = 0; i < params.length; i++) {
        final paramName = trampParamNames[i];
        final paramType = paramTypes[i];
        erasedTrampParams.add('AnyGC* _arg$i');
        if (paramType == 'AnyGC*' || paramType.endsWith('*')) {
          erasedUnbox.writeln('        $paramType $paramName = static_cast<$paramType>(_arg$i);');
        } else {
          erasedUnbox.writeln('        $paramType $paramName = dynAs<$paramType>(_arg$i);');
        }
      }

      String typedCallBody;
      if (returnType == 'void') {
        typedCallBody = '$callTarget($argsStr);';
      } else {
        typedCallBody = 'return $callTarget($argsStr);';
      }

      // 擦除 trampoline 为转发：拆箱 → 委托 _invoke → 装箱
      final tearOffDelegateArgs = trampParamNames.isEmpty ? '' : ', ${trampParamNames.join(', ')}';
      final tearOffDelegate = '_invoke(_env$tearOffDelegateArgs)';
      String erasedCallBody;
      if (returnType == 'void') {
        erasedCallBody = '$tearOffDelegate; return nullptr;';
      } else {
        erasedCallBody = 'return _box($tearOffDelegate);';
      }

      // Emit the closure struct to _structBuf
      _structBuf.writeln('struct ${closureName}ClassInfo : ClassInfo {};');
      _structBuf.writeln('struct $closureName : $typeFunctionBase {');
      _structBuf.writeln('    static const ${closureName}ClassInfo _classInfo;');
      _structBuf.writeln('    $closureName() {');
      _structBuf.writeln('        this->fnPtr = &_trampoline;');
      _structBuf.writeln('        AnyGC::_classInfo = &_classInfo;');
      _structBuf.writeln('    }');
      _structBuf.writeln('    static AnyGC* _trampoline(${erasedTrampParams.join(', ')}) {');
      _structBuf.write(erasedUnbox.toString());
      _structBuf.writeln('        $erasedCallBody');
      _structBuf.writeln('    }');
      _structBuf.writeln('    static $returnType _invoke(${typedTrampParams.join(', ')}) {');
      _structBuf.writeln('        $typedCallBody');
      _structBuf.writeln('    }');
      _structBuf.writeln('    static void _gcMark_impl(AnyGC* self, int flag) {}');
      _structBuf.writeln('};');
      _structBuf.writeln(
          'constexpr ${closureName}ClassInfo make_${closureName}ClassInfo() {');
      _structBuf.writeln('    ${closureName}ClassInfo ci{};');
      _structBuf.writeln('    ci.typeId = dart2cpp_type_id("Closure");');
      _structBuf.writeln('    ci.typeName = "Closure";');
      _structBuf.writeln('    ci.destroy = &_gcDestroy<$closureName>;');
      _structBuf.writeln('    ci.gcMark = &$closureName::_gcMark_impl;');
      _structBuf.writeln('    return ci;');
      _structBuf.writeln('}');
      _structBuf.writeln(
          'inline constexpr ${closureName}ClassInfo $closureName::_classInfo = make_${closureName}ClassInfo();');
      _structBuf.writeln();

      // Return an instance of the closure with static_cast to base type
      return 'GC::allocateLocal(static_cast<$typeFunctionBase*>(new $closureName()))';
    }
    if (constant is TypeLiteralConstant) {
      final t = constant.type;
      if (emitC && t is TypeParameterType) return _cTypeParamLiteral(t);
      if (t is InterfaceType) {
        return _cppStringLiteral(t.classNode.name);
      }
      return _cppStringLiteral(t.toString());
    }
    return '/* TODO: constant ${constant.runtimeType} */';
  }

  // ==========================================================================
  // Type conversion helpers
  // ==========================================================================

  /// Wrap an expression to match the target C++ type.
  /// If the source expression is AnyGC* and target is a basic type,
  /// use AnyGC* conversion methods instead of static_cast.
  String _wrapToType(String expr, String targetType, Expression sourceExpr) {
    if (targetType.isEmpty) return expr;
    // AnyGC* 目标：nullptr → nullptr, 基本类型需要装箱
    if (targetType == 'AnyGC*') {
      if (expr == 'nullptr') return 'nullptr';
      if (_isAnyPtrResult(expr) || expr.startsWith('_box(') || expr.startsWith('GC::allocateLocal(')) {
        return expr;
      }
      final sourceType = _getExpressionType(sourceExpr);
      final sourceCppType = sourceType != null ? _cppType(sourceType) : '';
      if (sourceCppType == 'int64_t' || sourceCppType == 'int' ||
          sourceCppType == 'double' || sourceCppType == 'bool' ||
          sourceCppType == 'string' ||
          RegExp(r'^-?\d+LL$').hasMatch(expr) ||
          RegExp(r'^-?\d+\.\d+$').hasMatch(expr) ||
          expr == 'true' || expr == 'false' ||
          expr.startsWith('string(') || expr.startsWith('"')) {
        return '_box($expr)';
      }
      return expr;
    }

    final sourceType = _getExpressionType(sourceExpr);
    final sourceCppType = sourceType != null ? _cppType(sourceType) : '';

    // Type-erased collection dispatch (map/expand/cast_/whereType) returns AnyGC*
    // pointing to a collection whose element type is erased. When the target type
    // is a concrete List/Set/Map, copy the elements into a properly typed
    // collection instead of doing an unsafe static_cast.
    if (_isTypeErasedCollectionResult(expr)) {
      final listMatch = RegExp(r'^List<(.+)>\*$').firstMatch(targetType);
      if (listMatch != null) {
        return '_typedListFromAnyGC<${listMatch.group(1)}>($expr)';
      }
      final setMatch = RegExp(r'^Set<(.+)>\*$').firstMatch(targetType);
      if (setMatch != null) {
        return '_typedSetFromAnyGC<${setMatch.group(1)}>($expr)';
      }
      final mapMatch = RegExp(r'^Map<(.+)>\*$').firstMatch(targetType);
      if (mapMatch != null) {
        return '_typedMapFromAnyGC<${mapMatch.group(1)}>($expr)';
      }
    }

    // Wrap if source is explicitly AnyPtr
    if (sourceCppType == 'AnyGC*' || _isAnyPtrResult(expr)) {
      switch (targetType) {
        case 'int64_t': return 'dynAs<int64_t>($expr)';
        case 'int': return 'static_cast<int>(dynAs<int64_t>($expr))';
        case 'double': return 'dynAs<double>($expr)';
        case 'bool': return 'dynAs<bool>($expr)';
        case 'string': return 'dynAs<string>($expr)';
      }
      // For template type parameters (like TInput, TOutput), use dynAs<T>()
      if (_isCppTypeParameter(targetType)) {
        return 'dynAs<$targetType>($expr)';
      }
      // Skip wrapping if targetType contains unresolved type parameters not in scope
      if (_containsUnresolvedTypeParam(targetType, _inScopeTypeParams)) {
        return expr;
      }
      // For pointer types, use toGC() + static_cast
      if (targetType.endsWith('*')) {
        final baseType = targetType.substring(0, targetType.length - 1);
        // 裸类型参数（如 T*）：需要通过 void* 中间转换
        if (_isCppTypeParameter(baseType)) {
          return 'static_cast<$baseType*>(static_cast<void*>($expr))';
        }
        return 'static_cast<$baseType*>($expr)';
      }
      // 基础值类型（int64_t/double/bool/string）经 dynAs 拆箱；
      // 其余具体类型均为 AnyGC 指针语义，已在上面 endsWith('*') 分支处理
      return 'dynAs<$targetType>($expr)';
    }

    // Wrap if source is AnyGC* (use dynAs for basic types, static_cast for pointers)
    if (sourceCppType == 'AnyGC*' || _isAnyGCPtrExpr(expr)) {
      return _unwrapFromAnyGCPtr(expr, targetType);
    }

    // implements 接口上转型：两侧都是用户类/接口指针，但 C++ 不再通过结构体继承对齐，
    // 经 AnyGC* 做 static_cast（两者均为 AnyGC 子类，布局兼容）。
    if (sourceCppType.endsWith('*') &&
        targetType.endsWith('*') &&
        sourceCppType != targetType &&
        (_needsInterfacePtrCast(sourceType, targetType) ||
            _needsInterfacePtrCastByCppTypes(sourceCppType, targetType))) {
      if (emitC) return '($targetType)($expr)';
      final baseType = targetType.substring(0, targetType.length - 1);
      return 'static_cast<$baseType*>(static_cast<AnyGC*>($expr))';
    }
    // C 没有派生类到基类的隐式转换。两侧都是对象指针且类型不同时补一次转换。
    if (emitC &&
        sourceCppType.endsWith('*') &&
        targetType.endsWith('*') &&
        sourceCppType != targetType &&
        sourceCppType != 'char*' &&
        !sourceCppType.startsWith('const char')) {
      return '($targetType)($expr)';
    }

    // 源类型未知时，尝试从表达式形态推断（Xxx_new → XxxValue*）
    if ((sourceCppType.isEmpty || sourceType == null) && targetType.endsWith('*')) {
      final inferred = _inferCppPtrTypeFromExpr(expr);
      if (inferred != null &&
          inferred != targetType &&
          _needsInterfacePtrCastByCppTypes(inferred, targetType)) {
        final baseType = targetType.substring(0, targetType.length - 1);
        return 'static_cast<$baseType*>(static_cast<AnyGC*>($expr))';
      }
    }

    return expr;
  }

  /// 从已发出的 C++ 表达式推断指针类型（如 Circle_new(...) → CircleValue*）
  String? _inferCppPtrTypeFromExpr(String expr) {
    final m = RegExp(r'^([A-Za-z_][A-Za-z0-9_]*)_new\s*(?:<[^>]*>)?\s*\(').firstMatch(expr);
    if (m != null) {
      final name = m.group(1)!;
      if (_enumNames.contains(name)) return '$name*';
      if (_mixinNames.contains(name)) return '${name}Mixin*';
      if (_userClasses.contains(name)) return '${_cleanName(name)}Value*';
    }
    final alloc = RegExp(r'new\s+([A-Za-z_][A-Za-z0-9_]*(?:<[^>]*>)?)').firstMatch(expr);
    if (alloc != null) return '${alloc.group(1)}*';
    return null;
  }

  /// 仅凭 C++ 类型名判断是否需要经 AnyGC* 的接口转型
  bool _needsInterfacePtrCastByCppTypes(String sourceCppType, String targetCppType) {
    if (!sourceCppType.endsWith('*') || !targetCppType.endsWith('*')) return false;
    if (sourceCppType == targetCppType) return false;
    String dartName(String cpp) {
      final core = cpp.replaceAll('*', '').replaceAll(RegExp(r'<.*>'), '');
      if (core.endsWith('Value')) return core.substring(0, core.length - 5);
      if (core.endsWith('Mixin')) return core.substring(0, core.length - 5);
      return core;
    }
    final src = dartName(sourceCppType);
    final tgt = dartName(targetCppType);
    if (!_userClasses.contains(src) && !_mixinNames.contains(src) && !_enumNames.contains(src)) {
      return false;
    }
    if (!_userClasses.contains(tgt) && !_mixinNames.contains(tgt) && !_enumNames.contains(tgt)) {
      return false;
    }
    if (_cppInheritsFrom(src, tgt) || _cppInheritsFrom(tgt, src)) return false;
    return true;
  }

  /// 将指针表达式转型到 targetBase*。
  /// 若两侧无 C++ 继承关系（implements 接口），经 AnyGC* 中转。
  String _castPtrExpr(String expr, String targetBase, String sourceCppType) {
    if (sourceCppType == '$targetBase*') return expr;
    if (sourceCppType == 'AnyGC*' || sourceCppType.isEmpty) {
      return 'static_cast<$targetBase*>($expr)';
    }
    if (_needsInterfacePtrCast(
        null, // 用 C++ 类型名回退判定
        '$targetBase*')) {
      // 上面 null sourceType 会返回 false；改用名字推断
    }
    // 从 sourceCppType 提取 Dart 类名
    final srcCore = sourceCppType
        .replaceAll('*', '')
        .replaceAll(RegExp(r'<.*>'), '');
    final srcDart = srcCore.endsWith('Value')
        ? srcCore.substring(0, srcCore.length - 5)
        : (srcCore.endsWith('Mixin')
            ? srcCore.substring(0, srcCore.length - 5)
            : srcCore);
    final tgtCore = targetBase.replaceAll(RegExp(r'<.*>'), '');
    final tgtDart = tgtCore.endsWith('Value')
        ? tgtCore.substring(0, tgtCore.length - 5)
        : (tgtCore.endsWith('Mixin')
            ? tgtCore.substring(0, tgtCore.length - 5)
            : tgtCore);
    if (_cppInheritsFrom(srcDart, tgtDart) || _cppInheritsFrom(tgtDart, srcDart)) {
      return 'static_cast<$targetBase*>($expr)';
    }
    // implements / 无继承关系：经 AnyGC*
    return 'static_cast<$targetBase*>(static_cast<AnyGC*>($expr))';
  }

  /// 判断是否需要经 AnyGC* 的指针转型（implements 接口、无 C++ 继承关系的用户类之间）
  bool _needsInterfacePtrCast(DartType? sourceType, String targetCppType) {
    if (sourceType is! InterfaceType) return false;
    final srcName = sourceType.classNode.name;
    if (!_userClasses.contains(srcName) && !_mixinNames.contains(srcName) && !_enumNames.contains(srcName)) {
      return false;
    }
    // 目标必须是用户类 / mixin / enum 指针
    final targetBase = targetCppType.substring(0, targetCppType.length - 1);
    // 去掉模板实参: FooValue<T> → FooValue
    final targetCore = targetBase.replaceAll(RegExp(r'<.*>'), '');
    final targetDartName = targetCore.endsWith('Value')
        ? targetCore.substring(0, targetCore.length - 5)
        : (targetCore.endsWith('Mixin')
            ? targetCore.substring(0, targetCore.length - 5)
            : targetCore);
    if (!_userClasses.contains(targetDartName) &&
        !_mixinNames.contains(targetDartName) &&
        !_enumNames.contains(targetDartName)) {
      return false;
    }
    // 若 C++ 侧仍有继承关系（真正的 extends），不需要额外转型
    if (_cppInheritsFrom(srcName, targetDartName)) return false;
    return true;
  }

  /// 沿 _classHierarchy 判断 src 是否（在 C++ 生成侧）继承自 ancestor
  bool _cppInheritsFrom(String srcName, String ancestorName) {
    var cur = srcName;
    final seen = <String>{};
    while (seen.add(cur)) {
      if (cur == ancestorName) return true;
      final parent = _classHierarchy[cur];
      if (parent == null || parent == cur || parent == 'Object') break;
      // 跳过合成 mixin application 名
      var resolved = parent;
      while (resolved.isNotEmpty && _syntheticLoweredNames.contains(resolved)) {
        final next = _classHierarchy[resolved];
        if (next == null || next == resolved || next == 'Object') {
          resolved = '';
          break;
        }
        resolved = next;
      }
      if (resolved.isEmpty) break;
      cur = resolved;
    }
    return false;
  }

  // ==========================================================================
  // VPtr dispatch helpers
  // ==========================================================================

  /// Generate a typed ClassInfo field declaration.
  /// e.g. _classInfoFieldDecl('area', 0, retType: 'double') → 'double(*area)(AnyGC*) = nullptr'
  /// e.g. _classInfoFieldDecl('format', 1) → 'AnyGC*(*format)(AnyGC*, AnyGC*) = nullptr'
  String _classInfoFieldDecl(String fieldName, int argCount, {String retType = 'AnyGC*'}) {
    if (argCount == 0) return '$retType(*$fieldName)(AnyGC*) = nullptr';
    final restParams = List.filled(argCount, 'AnyGC*').join(', ');
    return '$retType(*$fieldName)(AnyGC*, $restParams) = nullptr';
  }

  /// Determine the C++ return type for a ClassInfo field based on a Procedure.
  String _procReturnType(Procedure proc, {bool isSetter = false}) {
    if (isSetter) return 'void';
    final retType = _cppType(proc.function.returnType);
    if (retType == 'void' || retType == 'int64_t' || retType == 'bool') return retType;
    return 'AnyGC*';
  }

  /// 根据目标方法的返回类型生成 vptr 函数指针类型
  /// 从前向声明中解析实际函数的参数类型
  /// 用于解析继承方法中未解析的类型参数（如 T → int64_t）
  List<String>? _resolveParamsFromForwardDecl(String funcName, int expectedParamCount) {
    List<String>? bestResult;
    for (final decl in _emittedForwardDecls) {
      if (!decl.contains('$funcName(')) continue;
      // 提取参数列表
      final parenStart = decl.indexOf('(', decl.indexOf(funcName));
      final parenEnd = decl.lastIndexOf(')');
      if (parenStart < 0 || parenEnd < 0) continue;
      final paramStr = decl.substring(parenStart + 1, parenEnd).trim();
      if (paramStr.isEmpty) continue;
      final paramParts = _splitTopLevel(paramStr);
      // 跳过 this__ 参数（第一个）
      if (paramParts.length < expectedParamCount + 1) continue;
      final result = <String>[];
      bool hasTypeParam = false;
      for (var i = 1; i <= expectedParamCount; i++) {
        final part = paramParts[i].trim();
        // 提取类型（去掉参数名）
        final lastSpace = part.lastIndexOf(' ');
        final type = lastSpace > 0 ? part.substring(0, lastSpace).trim() : part;
        result.add(type);
        if (_isCppTypeParameter(type)) hasTypeParam = true;
      }
      // 优先使用没有类型参数的声明（已解析的具体类型）
      if (!hasTypeParam) return result;
      bestResult ??= result;
    }
    return bestResult;
  }

  /// 从前向声明中解析实际函数的返回类型
  String? _resolveReturnTypeFromForwardDecl(String funcName) {
    String? bestResult;
    for (final decl in _emittedForwardDecls) {
      if (!decl.contains('$funcName(')) continue;
      // 返回类型在函数名之前
      final funcIdx = decl.indexOf(funcName);
      if (funcIdx <= 0) continue;
      final beforeFunc = decl.substring(0, funcIdx).trim();
      // 去掉可能的 template<...> 前缀
      String returnType;
      if (beforeFunc.contains('>')) {
        final gtIdx = beforeFunc.lastIndexOf('>');
        returnType = beforeFunc.substring(gtIdx + 1).trim();
      } else {
        returnType = beforeFunc;
      }
      // 优先使用没有类型参数的返回类型
      if (!_isCppTypeParameter(returnType)) return returnType;
      bestResult ??= returnType;
    }
    return bestResult;
  }

  /// 根据目标方法的返回类型生成 vptr 派发后的转换包装函数
  /// 返回包装函数名如 dynAs<int64_t>，空字符串表示无需转换
  String _vptrReturnSuffix(Member? target) {
    String? retType;
    if (target is Procedure) {
      retType = _cppType(target.function.returnType);
    } else if (target is Field) {
      retType = _cppType(target.type);
    }
    if (retType == null) return '';
    // int64_t and bool now return raw from ClassInfo — no dynAs needed
    if (retType == 'int64_t' || retType == 'bool') return '';
    if (retType == 'double') return emitC ? 'd2c_unbox_f64' : 'dynAs<double>';
    if (retType == 'string') return emitC ? 'dstr_unbox' : 'dynAs<string>';
    // 其余具体值类型（double/string 已在上面处理；指针类型无需解包后缀）
    if (_isConcreteCppReturnType(retType)) return 'dynAs<$retType>';
    return '';
  }

  /// 将参数列表中的每个参数包装为 _box(...)
  /// 用于 vptr 派发时的参数传递
  String _wrapVptrArgs(String args) {
    if (args.isEmpty) return '';
    final argList = _splitTopLevel(args);
    return argList.map((a) => '_box(${a.trim()})').join(', ');
  }

  /// 检查 C++ 类型是否是具体的（非模板参数、非 AnyPtr、非指针）
  /// 用于决定 vptr 函数指针的返回类型
  bool _isConcreteCppReturnType(String type) {
    if (type == 'AnyGC*' || type == 'void') return false;
    if (type.endsWith('*')) return false;
    // 排除单字母模板参数 (T, R, A, B, C, etc.)
    if (RegExp(r'^[A-Z]$').hasMatch(type)) return false;
    // 已知的具体值类型（其余具体类型一律为 AnyGC 指针语义，由 endsWith('*') 分支处理）
    const concreteTypes = {'int64_t', 'double', 'bool', 'string', 'int32_t', 'int16_t', 'int8_t', 'uint64_t', 'uint32_t', 'float'};
    return concreteTypes.contains(type);
  }

  /// 检查 DartType 是否包含不在作用域内的类型参数（递归检查嵌套类型参数）
  bool _dartTypeHasUnresolvedTypeParam(DartType type) {
    if (type is TypeParameterType) {
      return !_inScopeTypeParams.contains(type.parameter.name ?? 'T');
    }
    if (type is InterfaceType) {
      return type.typeArguments.any(_dartTypeHasUnresolvedTypeParam);
    }
    if (type is FunctionType) {
      if (_dartTypeHasUnresolvedTypeParam(type.returnType)) return true;
      if (type.positionalParameters.any(_dartTypeHasUnresolvedTypeParam)) return true;
      if (type.namedParameters.any((p) => _dartTypeHasUnresolvedTypeParam(p.type))) return true;
    }
    return false;
  }

  /// 尝试将返回类型中的类型参数替换为接收器类型的实际类型参数
  /// 通过遍历接收器的类层次结构（包括超类型）构建名称→类型映射
  DartType? _trySubstTypeParams(DartType type, InterfaceType recvType) {
    final nameMap = <String, DartType>{};
    final recvClass = recvType.classNode;
    for (int i = 0; i < recvClass.typeParameters.length && i < recvType.typeArguments.length; i++) {
      final name = recvClass.typeParameters[i].name;
      if (name != null) nameMap[name] = recvType.typeArguments[i];
    }
    void processSupertype(Supertype? st) {
      if (st == null) return;
      final superCls = st.classNode;
      final superArgs = st.typeArguments;
      for (int i = 0; i < superCls.typeParameters.length && i < superArgs.length; i++) {
        final name = superCls.typeParameters[i].name;
        if (name == null) continue;
        nameMap[name] = _substByName(superArgs[i], nameMap);
      }
      processSupertype(superCls.supertype);
      for (final impl in superCls.implementedTypes) {
        processSupertype(impl);
      }
    }
    processSupertype(recvClass.supertype);
    for (final impl in recvClass.implementedTypes) {
      processSupertype(impl);
    }
    return _substByName(type, nameMap);
  }

  DartType _substByName(DartType type, Map<String, DartType> nameMap) {
    if (type is TypeParameterType) {
      final name = type.parameter.name;
      if (name != null && nameMap.containsKey(name)) return nameMap[name]!;
      return type;
    }
    if (type is InterfaceType) {
      if (type.typeArguments.isEmpty) return type;
      final newArgs = type.typeArguments.map((t) => _substByName(t, nameMap)).toList();
      return InterfaceType(type.classNode, type.nullability, newArgs);
    }
    return type;
  }

  /// 根据 DartType 获取对应的 ClassInfo 类型名
  String _classInfoTypeName(DartType? type) {
    if (type is InterfaceType) {
      final name = type.classNode.name;
      // Object 使用基类 ClassInfo
      if (name == 'Object') return 'ClassInfo';
      // Dart 集合类型 → C++ StaticXxxClassInfo 映射
      const ciNameMap = {
        'List': 'ListClassInfo',
        '_List': 'ListClassInfo',
        '_GrowableList': 'ListClassInfo',
        'Iterable': 'ListClassInfo',
        '_Iterable': 'ListClassInfo',
        'Map': 'MapClassInfo',
        '_Map': 'MapClassInfo',
        'Set': 'SetClassInfo',
        '_Set': 'SetClassInfo',
        'StringBuffer': 'StringBufferClassInfo',
        'Duration': 'DurationClassInfo',
        'DateTime': 'DateTimeClassInfo',
      };
      final typeArgs = type.typeArguments;
      if (ciNameMap.containsKey(name)) {
        final ciName = ciNameMap[name]!;
        if (typeArgs.isNotEmpty) {
          final args = typeArgs.map((t) {
            if (_dartTypeHasUnresolvedTypeParam(t)) return 'AnyGC*';
            return _cppType(t);
          }).join(', ');
          return '$ciName<$args>';
        }
        return ciName;
      }
      final cleanName = _cleanName(name);
      if (typeArgs.isNotEmpty) {
        final args = typeArgs.map((t) {
          if (_dartTypeHasUnresolvedTypeParam(t)) return 'AnyGC*';
          return _cppType(t);
        }).join(', ');
        return '${cleanName}ClassInfo<$args>';
      }
      return '${cleanName}ClassInfo';
    }
    return 'ClassInfo';
  }

  /// 生成 ClassInfo 字段 / slots 访问表达式（结果是可调用的函数指针）。
  ///
  /// ready selector：((Ret(*)(AnyGC*,...))rcv->_classInfo->slots[SEL_x])
  ///   —— 槽位由全局 id 决定，与 ClassInfo 结构体继承布局无关，多接口安全。
  /// 其余：沿用 static_cast<const XxxClassInfo*>(...)->fieldName 字段路径。
  /// 运行时集合（List/Map/Set 等）始终走 ClassInfo 字段，避免与用户
  /// selector 同名（如 add）时误入空的 slots 表。
  bool _cLeafDirect(String className, String fieldName) {
    if (!emitC || !_userClasses.contains(className)) return false;
    for (final parent in _classHierarchy.values) {
      if (parent == className) return false;
    }
    final entries = _classVTableEntries[className];
    if (entries == null) return false;
    for (final e in entries) {
      if (e.declaringClassName == className && _classInfoFieldName(e) == fieldName) {
        return true;
      }
    }
    return false;
  }

  String _cListSlotRead(String receiver, String indexExpr, String elem) {
    final xs = '((DList*)($receiver))';
    final i = '((int)($indexExpr))';
    switch (elem) {
      case 'int64_t':
      case 'int':
        return 'dlist_at_i64($xs, $i)';
      case 'double':
        return 'dlist_at_f64($xs, $i)';
      case 'bool':
        return 'dlist_at_bool($xs, $i)';
      case 'string':
        return 'dlist_get_str($xs, $i)';
      case 'DVal':
        return 'dlist_at_val($xs, $i)';
      default:
        return '($elem)dlist_at_obj($xs, $i)';
    }
  }

  String _cListSlotWrite(
      String receiver, String indexExpr, String valueExpr, String elem) {
    final xs = '((DList*)($receiver))';
    final i = '((int64_t)($indexExpr))';
    switch (elem) {
      case 'int64_t':
      case 'int':
        return 'list_put($xs, $i, d2c_to_i64($valueExpr))';
      case 'double':
        return 'dlist_put_f64($xs, $i, d2c_to_f64($valueExpr))';
      case 'bool':
        return 'dlist_put_bool($xs, $i, d2c_to_bool($valueExpr))';
      case 'string':
        return 'dlist_put_str($xs, $i, dstr_as($valueExpr))';
      case 'DVal':
        return 'dlist_put_val($xs, $i, d2c_as_dval($valueExpr))';
      default:
        return 'dlist_put_obj($xs, $i, (AnyGC*)($valueExpr))';
    }
  }

  String _classInfoAccess(String receiver, DartType? receiverType, String fieldName) {
    // 检查类型提升：如果 receiver 是变量且有提升类型，使用提升类型
    if (_typePromotions.containsKey(receiver)) {
      receiverType = _typePromotions[receiver];
    }
    var ciType = _classInfoTypeName(receiverType);
    final cppType = receiverType != null ? _cppType(receiverType) : '';

    // ── 接口角色静态类型：经 _ifaceAdapter 取实现者适配表，再按接口 ClassInfo 字段调用 ──
    if (receiverType is InterfaceType) {
      final ifaceName = receiverType.classNode.name;
      if (_isInterfaceRole(ifaceName) &&
          !_isRuntimeCollectionReceiver(receiverType, cppType, receiver)) {
        final rcv = _anyGcReceiverExpr(receiver, cppType);
        final ifaceId = _ifaceIdentityRef(ifaceName, receiverType.typeArguments);
        final ifaceCi = _ifaceClassInfoType(ifaceName, receiverType.typeArguments);
        return 'static_cast<const $ifaceCi*>(_ifaceAdapter($rcv, &$ifaceId))->$fieldName';
      }
    }

    // ── ready selector：统一走对象 slots 表（集合/运行时类除外）──
    if (_usesSelectorTable(fieldName) && !_isRuntimeCollectionReceiver(receiverType, cppType, receiver)) {
      final rcv = _anyGcReceiverExpr(receiver, cppType);
      final fnType = _selectorFnPtrType(fieldName);
      final sel = _selectorEnumName(fieldName);
      return '(($fnType)_slot($rcv, $sel))';
    }

    // Mixin 类型：静态 ClassInfo 字段（仅非 ready selector 仍走此路径）
    if (receiverType is InterfaceType) {
      final className = receiverType.classNode.name;
      if (_mixinNames.contains(className)) {
        final mixinStructName = '${_cleanName(className)}Mixin';
        final mixinCls = _classNodes[className];
        final mixinTypeParams = mixinCls?.typeParameters ?? [];
        if (mixinTypeParams.isNotEmpty) {
          final args = mixinTypeParams.map((tp) => tp.name ?? 'T').join(', ');
          return '$mixinStructName<$args>::_classInfo.$fieldName';
        }
        return '$mixinStructName::_classInfo.$fieldName';
      }
    }
    if (cppType.endsWith('Mixin') || cppType.endsWith('Mixin*')) {
      final mixinStructName = cppType.replaceAll('*', '');
      return '$mixinStructName::_classInfo.$fieldName';
    }
    // 当前正在生成的类是 mixin 时（receiverType 为 null 的 self-call）
    if (_mixinNames.contains(_currentClassName) &&
        ciType == 'ClassInfo' &&
        !receiver.contains('->') && !receiver.contains('.')) {
      final mixinCls = _classNodes[_currentClassName];
      bool hasOwnMethod = false;
      if (mixinCls != null) {
        hasOwnMethod = mixinCls.procedures.any((p) {
          if (p.isStatic || p.isFactory || p.name.text.startsWith('_')) return false;
          final pn = _cleanMethodName(p.name.text);
          if (p.isGetter) return 'get_$pn' == fieldName;
          if (p.isSetter) return 'set_$pn' == fieldName;
          return pn == fieldName;
        });
      }
      if (hasOwnMethod) {
        // 非 ready：仍走 mixin 静态 ClassInfo（兼容旧字段路径）
        final mixinStructName = '${_cleanName(_currentClassName)}Mixin';
        final mixinTypeParams = mixinCls?.typeParameters ?? [];
        if (mixinTypeParams.isNotEmpty) {
          final args = mixinTypeParams.map((tp) => tp.name ?? 'T').join(', ');
          return '$mixinStructName<$args>::_classInfo.$fieldName';
        }
        return '$mixinStructName::_classInfo.$fieldName';
      }
      String mixinCiType = 'ClassInfo';
      if (mixinCls != null && mixinCls.supertype != null) {
        final superType = mixinCls.supertype!;
        final superName = superType.classNode.name;
        if (_userClasses.contains(superName) && !_mixinNames.contains(superName)) {
          final cleanName = _cleanName(superName);
          final superTypeArgs = superType.typeArguments;
          if (superTypeArgs.isNotEmpty) {
            final args = superTypeArgs.map((t) {
              if (t is TypeParameterType && !_inScopeTypeParams.contains(t.parameter.name ?? 'T')) {
                return 'AnyGC*';
              }
              return _cppType(t);
            }).join(', ');
            mixinCiType = '$cleanName' 'ClassInfo<$args>';
          } else {
            mixinCiType = '$cleanName' 'ClassInfo';
          }
        }
      }
      return 'static_cast<const $mixinCiType*>(static_cast<AnyGC*>($receiver)->_classInfo)->$fieldName';
    }
    // receiverType 为 null 时，使用当前类的 ClassInfo 类型
    if (ciType == 'ClassInfo' && _currentClassName.isNotEmpty && _userClasses.contains(_currentClassName)) {
      final cleanName = _cleanName(_currentClassName);
      final cls = _classNodes[_currentClassName];
      final typeParams = cls?.typeParameters ?? [];
      if (typeParams.isNotEmpty && typeParams.every((tp) => _inScopeTypeParams.contains(tp.name ?? 'T'))) {
        final args = typeParams.map((tp) => tp.name ?? 'T').join(', ');
        ciType = '$cleanName' 'ClassInfo<$args>';
      } else {
        ciType = '${cleanName}ClassInfo';
      }
    }

    final rcv = _anyGcReceiverExpr(receiver, cppType);
    if (emitC) {
      if (receiverType is InterfaceType &&
          _cLeafDirect(receiverType.classNode.name, fieldName)) {
        return '_vptr_wrap_${_cleanName(receiverType.classNode.name)}_$fieldName';
      }
      const core = {
        'toString', 'get_length', 'get_isEmpty', 'get_isNotEmpty',
        'contains', 'get_iterator',
      };
      final flat = ciType == 'ClassInfo' ||
          ciType.startsWith('ListClassInfo') ||
          ciType.startsWith('MapClassInfo') ||
          ciType.startsWith('SetClassInfo');
      final field = core.contains(fieldName) && !flat
          ? 'base.$fieldName'
          : fieldName;
      return '((const $ciType*)D2C_CI($rcv))->$field';
    }
    return 'static_cast<const $ciType*>($rcv->AnyGC::_classInfo)->$fieldName';
  }

  /// 将 receiver 表达式规范为可取 _classInfo 的 AnyGC* 形式
  String _anyGcReceiverExpr(String receiver, String cppType) {
    if (cppType == 'AnyGC*' || _isAnyGCPtrExpr(receiver) || receiver.contains('->_classInfo)->')) {
      return 'static_cast<AnyGC*>($receiver)';
    }
    return receiver;
  }

  /// 接收者是否是运行时集合 / 内置类型（其 ClassInfo 仍用结构体字段，无用户 slots）
  bool _isRuntimeCollectionReceiver(DartType? receiverType, String cppType, String receiver) {
    if (receiverType is InterfaceType) {
      final name = receiverType.classNode.name;
      if (_isRuntimeClassName(name)) return true;
      const coll = {
        'List', 'Set', 'Map', 'Iterable', 'Iterator',
        '_List', '_GrowableList', '_Map', '_Set', '_Iterable',
        'Array', 'StringBuffer',
        'Duration', 'DateTime',
        'RegExp', 'Promise', 'Future', '_Promise',
      };
      if (coll.contains(name)) return true;
    }
    if (cppType.startsWith('List') ||
        cppType.startsWith('Set') ||
        cppType.startsWith('Map') ||
        cppType.startsWith('Iterator') ||
        cppType.startsWith('Array') ||
        cppType.startsWith('Promise') ||
        cppType.startsWith('StringBuffer') ||
        cppType.startsWith('Duration') ||
        cppType.startsWith('DateTime') ||
        cppType.startsWith('RegExp')) {
      return true;
    }
    // 表达式形态回退
    if (receiver.contains('List') ||
        receiver.contains('Set') ||
        receiver.contains('Map')) {
      return true;
    }
    return false;
  }

  // ==========================================================================
  // 类型映射
  // ==========================================================================

  String _cppType(DartType type) {
    if (type is InterfaceType) {
      final name = type.classNode.name;
      final args = type.typeArguments;

      // 运行时类优先处理（这些类在 C++ 运行时头文件中定义，不需要 Value 后缀）
      if (_isRuntimeClassName(name)) {
        return _runtimeCppType(name, args);
      }

      // 用户定义类优先于内置类型（避免 Array/Promise 等名称冲突）
      if (_userClasses.contains(name)) {
        final cleanName = _cleanName(name);
        if (_enumNames.contains(name)) {
          return '$cleanName*';
        }
        if (args.isEmpty) {
          // 检查该类是否有类型参数，如果有则用 AnyGC* 作为默认参数
          final clsNode = _classNodes[name];
          if (clsNode != null && clsNode.typeParameters.isNotEmpty) {
            final defaultArgs = clsNode.typeParameters.map((_) => 'AnyGC*').join(', ');
            return '${cleanName}Value<$defaultArgs>*';
          }
          return '${cleanName}Value*';
        }
        final cppArgs = args.map(_cppType).join(', ');
        return '${cleanName}Value<$cppArgs>*';
      }

      switch (name) {
        case 'int':
          return 'int64_t';
        case 'double':
          return 'double';
        case 'bool':
          return 'bool';
        case 'String':
          return 'string';
        case 'void': return 'void';
        case 'Null':
        case 'Object':
        case 'dynamic': return 'AnyGC*';
        case 'num': return 'double';
        case 'List':
          if (emitC) return 'DList*';
          final inner = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
          return 'List<$inner>*';
        case 'Map':
          if (args.length >= 2) {
            return 'Map<${_cppType(args[0])}, ${_cppType(args[1])}>*';
          }
          return 'Map<AnyGC*, AnyGC*>*';
        case 'Set':
          final inner3 = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
          return 'Set<$inner3>*';
        case 'Future': {
          var inner = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
          if (inner == 'void') inner = 'int';
          return 'Promise<$inner>*';
        }
        case 'Promise': {
          var inner = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
          if (inner == 'void') inner = 'int';
          return 'Promise<$inner>*';
        }
        case 'Iterable':
          final inner = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
          return 'List<$inner>*';
        case 'Iterator':
          final inner = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
          return 'Iterator<$inner>*';
        case 'MapEntry':
          if (args.length >= 2) {
            return 'MapEntry<${_cppType(args[0])}, ${_cppType(args[1])}>*';
          }
          return 'MapEntry<AnyGC*, AnyGC*>*';
        case 'Array':
          final inner = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
          return 'Array<$inner>*';
        case 'Duration': return 'Duration*';
        case 'DateTime': return 'DateTime*';
        case 'RegExp': return 'RegExp*';
        case 'StringBuffer': return 'StringBuffer*';
        case 'Function': return 'TypeFunction*';
        case 'Invocation':
        case 'Symbol':
          return 'AnyGC*';
        case 'Comparable':
          // Comparable<T> 作为类型参数时，使用 AnyGC* 代替（C++ 没有接口约束）
          return 'AnyGC*';
        default:
          final cleanName = _cleanName(name);
          if (_enumNames.contains(name)) {
            return '$cleanName*';
          }
          if (args.isEmpty) {
            // 检查是否为模板类，如果是则需要提供默认模板参数
            final clsNode = _classNodes[name];
            if (clsNode != null && clsNode.typeParameters.isNotEmpty) {
              final defaultArgs = clsNode.typeParameters.map((_) => 'AnyGC*').join(', ');
              return '${cleanName}Value<$defaultArgs>*';
            }
            return '${cleanName}Value*';
          }
          final cppArgs = args.map(_cppType).join(', ');
          return '${cleanName}Value<$cppArgs>*';
      }
    }
    if (type is TypeParameterType) return emitC ? 'DVal' : (type.parameter.name ?? 'T');
    if (type is DynamicType) return 'AnyGC*';
    if (type is VoidType) return 'void';
    if (type is NeverType) return 'AnyGC*';
    if (type is FunctionType) {
      final returnType = _cppType(type.returnType);
      final paramTypes = type.positionalParameters.map(_cppType).toList();
      if (paramTypes.isEmpty) return 'TypeFunction0<$returnType>*';
      if (paramTypes.length <= 2) {
        return 'TypeFunction${paramTypes.length}<$returnType, ${paramTypes.join(', ')}>*';
      }
      return 'AnyGC*';
    }
    if (type is FutureOrType) {
      var inner = _cppType(type.typeArgument);
      if (inner == 'void') inner = 'int';
      return 'Promise<$inner>*';
    }
    // Record 类型映射为 std::tuple 指针
    if (type is RecordType) {
      final positionalTypes = type.positional.map(_cppType).toList();
      // 由于 std::tuple 不是 GC 类型，我们使用 AnyGC* 作为占位符
      // 实际使用时需要转换为正确的 tuple 类型
      return 'AnyGC*';
    }
    return 'AnyGC*';
  }

  /// 解析类型参数：将 TypeParameterType 替换为实际的类型实参
  String _resolveTypeParamInType(DartType type, List<TypeParameter> typeParams, List<DartType> typeArgs) {
    if (type is TypeParameterType) {
      final paramName = type.parameter.name;
      final idx = typeParams.indexWhere((tp) => tp.name == paramName);
      if (idx >= 0 && idx < typeArgs.length) {
        return _cppType(typeArgs[idx]);
      }
      return _cppType(type);
    }
    if (type is FunctionType) {
      final returnType = _resolveTypeParamInType(type.returnType, typeParams, typeArgs);
      final paramTypes = type.positionalParameters.map((p) => _resolveTypeParamInType(p, typeParams, typeArgs)).toList();
      if (paramTypes.isEmpty) return 'TypeFunction0<$returnType>*';
      if (paramTypes.length <= 2) {
        return 'TypeFunction${paramTypes.length}<$returnType, ${paramTypes.join(', ')}>*';
      }
      return 'AnyGC*';
    }
    if (type is InterfaceType) {
      final name = type.classNode.name;
      final args = type.typeArguments;
      if (args.isEmpty) return _cppType(type);
      final argList = args.map((a) => _resolveTypeParamInType(a, typeParams, typeArgs)).toList();
      final resolvedArgs = argList.join(', ');
      // 重建类型字符串
      if (name.startsWith('TypeFunction')) {
        final returnType = argList[0];
        final paramArgs = argList.skip(1).join(', ');
        if (paramArgs.isEmpty) return 'TypeFunction0<$returnType>*';
        if (argList.length - 1 <= 2) return 'TypeFunction${argList.length - 1}<$returnType, $paramArgs>*';
        return 'AnyGC*';
      }
      // Built-in collection types — map to runtime C++ types
      if (name == 'List' || name == 'List' || name == 'Iterable' ||
          name == '_Iterable' || name == '_List' || name == '_GrowableList') {
        return 'List<$resolvedArgs>*';
      }
      if (name == 'Map' || name == 'Map') {
        return 'Map<$resolvedArgs>*';
      }
      if (name == 'Set' || name == 'Set') {
        return 'Set<$resolvedArgs>*';
      }
      // MapEntry → MapEntry（AnyGC 指针语义）
      if (name == 'MapEntry' || name == 'MapEntry') {
        if (argList.length >= 2) {
          return 'MapEntry<$resolvedArgs>*';
        }
        return 'MapEntry<AnyGC*, AnyGC*>*';
      }
      // For user classes and known generic types, rebuild with resolved args
      final cppName = _isRuntimeClassName(name) ? _cleanName(name) : '${_cleanName(name)}Value';
      return '$cppName<$resolvedArgs>*';
    }
    return _cppType(type);
  }

  // ==========================================================================
  // 辅助方法
  // ==========================================================================

  void _addForwardDecl(String name) {
    if (_emittedForwardDecls.add(name)) {
      if (name.contains('(')) {
        // 函数前向声明 - 直接写入
        _fwdBuf.writeln('$name;');
      } else if (emitC && name.startsWith('struct ') && !name.contains('<')) {
        final ident = name.substring('struct '.length).trim();
        _fwdBuf.writeln('typedef struct $ident $ident;');
      } else if (name.startsWith('template<') || name.startsWith('struct ') || name.startsWith('extern ')) {
        // 已经是完整的前向声明（模板类、结构体、或外部变量）
        _fwdBuf.writeln('$name;');
      } else if (emitC && !name.contains('<')) {
        _fwdBuf.writeln('typedef struct $name $name;');
      } else {
        // 结构体前向声明 - 添加 struct 关键字
        _fwdBuf.writeln('struct $name;');
      }
    }
  }

  /// C++ 保留字和替代标记集合，用作标识符时需要追加 _ 后缀
  static const Set<String> _cppReservedWords = {
    // C++ 关键字
    'alignas', 'alignof', 'and', 'and_eq', 'asm', 'auto', 'bitand', 'bitor',
    'bool', 'break', 'case', 'catch', 'char', 'char8_t', 'char16_t', 'char32_t',
    'class', 'compl', 'concept', 'const', 'consteval', 'constexpr', 'constinit',
    'const_cast', 'continue', 'co_await', 'co_return', 'co_yield', 'decltype',
    'default', 'delete', 'do', 'double', 'dynamic_cast', 'else', 'enum',
    'explicit', 'export', 'extern', 'false', 'float', 'for', 'friend', 'goto',
    'if', 'inline', 'int', 'long', 'mutable', 'namespace', 'new', 'noexcept',
    'not', 'not_eq', 'nullptr', 'operator', 'or', 'or_eq', 'private', 'protected',
    'public', 'register', 'reinterpret_cast', 'requires', 'return', 'short',
    'signed', 'sizeof', 'static', 'static_assert', 'static_cast', 'struct',
    'switch', 'template', 'this', 'thread_local', 'throw', 'true', 'try',
    'typedef', 'typeid', 'typename', 'union', 'unsigned', 'using', 'virtual',
    'void', 'volatile', 'wchar_t', 'while', 'xor', 'xor_eq',
    // 常见宏/标识符冲突（注意：main 不在此列表中，因为 emitter 已特殊处理 main 函数）
    'stdin', 'stdout', 'stderr', 'log',
  };

  /// 运算符名称映射（用于生成唯一的函数名）
  static const Map<String, String> _operatorNameMap = {
    '+': 'add',
    '-': 'sub',
    '*': 'mul',
    '/': 'div',
    '%': 'mod',
    '~/': 'idiv',
    '<': 'lt',
    '>': 'gt',
    '<=': 'le',
    '>=': 'ge',
    '==': 'eq',
    '!=': 'ne',
    '&': 'band',
    '|': 'bor',
    '^': 'bxor',
    '~': 'bnot',
    '<<': 'shl',
    '>>': 'shr',
    '>>>': 'ushr',
    '[]': 'index',
    '[]=': 'setIndex',
    'unary-': 'neg',
    '_': 'call',
  };

  /// Method fields defined in the base ClassInfo struct.
  /// User class ClassInfo subclasses inherit these — must not redeclare (would shadow base fields).
  bool _onBaseClassInfo(String field) {
    if (emitC) {
      const core = {
        'toString', 'get_length', 'get_isEmpty', 'get_isNotEmpty',
        'contains', 'get_iterator',
      };
      return core.contains(field);
    }
    return _baseClassInfoFields.contains(field);
  }

  static const Set<String> _baseClassInfoFields = {
    'toString', 'get_runtimeType', 'eq', 'get_hashCode', 'compareTo',
    'get_length', 'get_isEmpty', 'get_isNotEmpty', 'get_iterator',
    'toUpperCase', 'toLowerCase', 'contains', 'trim', 'trimLeft', 'trimRight',
    'replaceFirst', 'replaceRange', 'padLeft', 'padRight',
    'lastIndexOf', 'codeUnitAt',
    'index', 'setIndex', 'containsKey',
  };

  /// 清理方法名，运算符使用可读名称
  String _cleanMethodName(String name) {
    if (_operatorNameMap.containsKey(name)) {
      return _operatorNameMap[name]!;
    }
    return _cleanName(name);
  }

  // ==========================================================================
  // 全局 selector 分配
  // ==========================================================================

  /// AsyncStateMachine 协议槽位于 AsyncStateMachineClassInfo，不进入 selector 表
  static const Set<String> _asyncSmProtocolFields = {
    'step', 'start', 'completeWith', 'completeWithError',
  };

  /// 类在继承链上的深度（找不到父类记 0）
  int _hierarchyDepth(String className) {
    var depth = 0;
    var cur = className;
    final seen = <String>{};
    while (seen.add(cur)) {
      final parent = _classHierarchy[cur];
      if (parent == null || parent == cur || parent == 'Object') break;
      depth++;
      cur = parent;
    }
    return depth;
  }

  /// 扫描全部用户类，为每个可覆盖方法分配稳定的全局 selector id。
  ///
  /// 只有满足以下条件的 selector 才进入 slots 表（_selectorTableReady）：
  ///   1. 不是 ClassInfo 基类固有槽，也不是 AsyncStateMachine 协议槽；
  ///   2. 所有声明类算出的签名（返回类型 + 形参个数）完全一致；
  ///   3. 签名不含模板参数——泛型类的 slots 需要按实例化分表，留待泛型单态化处理。
  /// 不满足的 selector 继续走原有的 ClassInfo 结构体字段路径，行为不变。
  void _buildSelectorRegistry() {
    // fieldName -> 各声明类算出的签名
    final declared = <String, List<_SelectorSig>>{};
    final genericDeclarer = <String>{};

    final classNames = _classVTableEntries.keys.toList()..sort();
    for (final className in classNames) {
      final cls = _classNodes[className];
      final entries = _classVTableEntries[className] ?? const [];
      for (final entry in entries) {
        final fieldName = _classInfoFieldName(entry);
        if (_onBaseClassInfo(fieldName)) continue;
        if (_asyncSmProtocolFields.contains(fieldName)) continue;
        final sig = _SelectorSig(
          _vptrWrapReturnType(entry, cls),
          _vtableEntryArgCount(entry),
        );
        (declared[fieldName] ??= []).add(sig);
        if (cls != null && cls.typeParameters.isNotEmpty) {
          genericDeclarer.add(fieldName);
        }
      }
    }

    // id 按字段名字典序分配，保证同一份输入每次生成结果一致
    final fieldNames = declared.keys.toList()..sort();
    for (final fieldName in fieldNames) {
      final sigs = declared[fieldName]!;
      _selectorIds[fieldName] = _selectorIds.length;
      _selectorSigs[fieldName] = sigs.first;

      final consistent = sigs.every((s) => s == sigs.first);
      final concrete = !_isCppTypeParameter(sigs.first.retType) &&
          !genericDeclarer.contains(fieldName);
      if (consistent && concrete) {
        _selectorTableReady.add(fieldName);
      }
    }
  }

  /// 识别接口角色类与「extends+implements」双角色拆分层。
  void _buildInterfaceRoles() {
    final extended = <String>{};
    for (final parent in _classHierarchy.values) {
      if (parent.isNotEmpty && parent != 'Object' && _userClasses.contains(parent)) {
        extended.add(parent);
      }
    }
    for (final cls in _classNodes.values) {
      final superCls = cls.superclass;
      if (superCls != null && _userClasses.contains(superCls.name)) {
        extended.add(superCls.name);
      }
      for (final impl in cls.implementedTypes) {
        final n = impl.classNode.name;
        if (_userClasses.contains(n) || _mixinNames.contains(n)) {
          _interfaceClasses.add(n);
        }
      }
    }
    for (final name in _userClasses) {
      final cls = _classNodes[name];
      if (cls == null) continue;
      if (_mixinNames.contains(name)) continue;
      if (cls.isAbstract && _isPureInterfaceClass(cls)) {
        _interfaceClasses.add(name);
      }
    }
    for (final name in extended) {
      if (_interfaceClasses.contains(name)) {
        _extendsSplitClasses.add(name);
      }
    }
  }

  /// 纯接口：抽象类且实例方法均无函数体、无实例字段。
  bool _isPureInterfaceClass(Class cls) {
    for (final f in cls.fields) {
      if (!f.isStatic) return false;
    }
    for (final p in cls.procedures) {
      if (p.isStatic || p.isFactory) continue;
      if (p.name.text.startsWith('_')) continue;
      if (!p.isAbstract && p.function.body != null) return false;
    }
    return cls.isAbstract;
  }

  bool _isInterfaceRole(String className) =>
      _interfaceClasses.contains(className) || _mixinNames.contains(className);

  /// 接口身份 ClassInfo 静态实例引用（&XxxValue::_classInfo / Mixin）
  String _ifaceIdentityRef(String ifaceName, [List<DartType>? typeArgs]) {
    final clean = _cleanName(ifaceName);
    if (_mixinNames.contains(ifaceName)) {
      final mixinCls = _classNodes[ifaceName];
      final tps = mixinCls?.typeParameters ?? [];
      if (tps.isNotEmpty) {
        final args = (typeArgs != null && typeArgs.isNotEmpty)
            ? typeArgs.map(_cppType).join(', ')
            : tps.map((_) => 'AnyGC*').join(', ');
        return '${clean}Mixin<$args>::_classInfo';
      }
      return '${clean}Mixin::_classInfo';
    }
    final ifaceCls = _classNodes[ifaceName];
    final tps = ifaceCls?.typeParameters ?? [];
    if (tps.isNotEmpty) {
      final args = (typeArgs != null && typeArgs.isNotEmpty)
          ? typeArgs.map(_cppType).join(', ')
          : tps.map((_) => 'AnyGC*').join(', ');
      return '${clean}Value<$args>::_classInfo';
    }
    return '${clean}Value::_classInfo';
  }

  /// 接口 ClassInfo 类型名（PrintableClassInfo / FooMixinClassInfo）
  String _ifaceClassInfoType(String ifaceName, [List<DartType>? typeArgs]) {
    final clean = _cleanName(ifaceName);
    if (_mixinNames.contains(ifaceName)) {
      final mixinCls = _classNodes[ifaceName];
      final tps = mixinCls?.typeParameters ?? [];
      if (tps.isNotEmpty) {
        final args = (typeArgs != null && typeArgs.isNotEmpty)
            ? typeArgs.map(_cppType).join(', ')
            : tps.map((_) => 'AnyGC*').join(', ');
        return '${clean}MixinClassInfo<$args>';
      }
      return '${clean}MixinClassInfo';
    }
    final ifaceCls = _classNodes[ifaceName];
    final tps = ifaceCls?.typeParameters ?? [];
    if (tps.isNotEmpty) {
      final args = (typeArgs != null && typeArgs.isNotEmpty)
          ? typeArgs.map(_cppType).join(', ')
          : tps.map((_) => 'AnyGC*').join(', ');
      return '${clean}ClassInfo<$args>';
    }
    return '${clean}ClassInfo';
  }

  /// selector 的 C++ 枚举名
  String _selectorEnumName(String fieldName) => 'SEL_$fieldName';

  /// 已去掉 slots；一律走 ClassInfo 命名字段 / inherits 接口适配。
  bool _usesSelectorTable(String fieldName) => false;

  /// 接口角色类：方法必须留在 ClassInfo 命名字段上（供适配表使用），即使也进了 slots。
  bool _ifaceForcesClassInfoField(String className, String fieldName) =>
      _isInterfaceRole(className) && !_onBaseClassInfo(fieldName);

  /// 本类需在 ClassInfo 上覆盖的字段：新增，或本类声明/重写的方法。
  /// 纯继承项保留父 ClassInfo 实例拷贝来的函数指针。
  bool _shouldOverrideClassInfoField(
      dynamic entry, Class cls, Set<String> parentEntryNames) {
    final fieldName = _classInfoFieldName(entry);
    if (!parentEntryNames.contains(fieldName)) return true;
    final proc = entry.proc;
    if (proc is Procedure) {
      return proc.enclosingClass?.name == cls.name;
    }
    for (final f in cls.fields) {
      if (f.isStatic) continue;
      final fn = f.name.text;
      if (fn == entry.name || 'get_$fn' == fieldName || 'set_$fn' == fieldName) {
        return true;
      }
    }
    for (final p in cls.procedures) {
      if (p.isStatic || p.isFactory) continue;
      final pn = _cleanMethodName(p.name.text);
      if (p.isGetter && 'get_$pn' == fieldName) return true;
      if (p.isSetter && 'set_$pn' == fieldName) return true;
      if (!p.isGetter && !p.isSetter && pn == fieldName) return true;
    }
    return false;
  }

  /// slots 表下标对应的函数指针类型，如 `string(*)(AnyGC*, AnyGC*)`
  String _selectorFnPtrType(String fieldName) {
    final sig = _selectorSigs[fieldName]!;
    final params = ['AnyGC*', ...List.filled(sig.argCount, 'AnyGC*')];
    return '${sig.retType}(*)(${params.join(', ')})';
  }

  /// 已去掉 slots，不再输出 selector 枚举。
  String _emitSelectorEnum() => '';

  /// 将 _VTableEntry 转换为 ClassInfo 字段名
  String _classInfoFieldName(dynamic entry) {
    final methodName = _cleanMethodName(entry.name as String);
    final kind = entry.kind as String;
    if (kind == 'getter') return 'get_$methodName';
    if (kind == 'setter') return 'set_$methodName';
    if (kind == 'operator') return _cleanMethodName(entry.name as String);
    return methodName;
  }

  /// Base ClassInfo fields with fixed return types (must match struct ClassInfo in header)
  static const _baseClassInfoFieldTypes = {
    'eq': 'bool',
    'get_hashCode': 'int64_t',
    'compareTo': 'int64_t',
    'get_length': 'int64_t',
    'contains': 'bool',
    'containsKey': 'bool',
    'setIndex': 'void',
  };

  /// Get the type parameter name from a generic parent's method return type.
  /// Returns the C++ type parameter name (e.g., 'TOutput') if the method is
  /// inherited from a generic parent where the return type was a type parameter.
  /// Returns null if not applicable.
  bool _slotReturnsTypeParam(Procedure proc) {
    if (proc.function.returnType is TypeParameterType) return true;
    var parent = proc.enclosingClass?.supertype;
    while (parent != null) {
      for (final p in parent.classNode.procedures) {
        if (p.name.text == proc.name.text && p.function.returnType is TypeParameterType) return true;
      }
      parent = parent.classNode.supertype;
    }
    return false;
  }

  String? _getParentTypeParamReturn(Procedure proc, String procName) {
    final enclosingClass = proc.enclosingClass;
    if (enclosingClass == null) return null;
    var parent = enclosingClass.supertype;
    while (parent != null) {
      final parentClass = parent.classNode;
      for (final p in parentClass.procedures) {
        if (p.name.text == procName) {
          final parentRetType = _cppType(p.function.returnType);
          if (_isCppTypeParameter(parentRetType)) return parentRetType;
        }
      }
      parent = parentClass.supertype;
    }
    return null;
  }

  /// 确定 _vptr_wrap_* 函数的返回类型
  /// 与 ClassInfo 结构体字段类型一致
  /// [currentClass] is the class whose ClassInfo is being generated (may differ
  /// from proc.enclosingClass when the method is inherited from a generic parent).
  String _vptrWrapReturnType(dynamic entry, [Class? currentClass]) {
    final fieldName = _classInfoFieldName(entry);
    if (fieldName == 'index') return 'AnyGC*';
    if (_baseClassInfoFieldTypes.containsKey(fieldName)) {
      return _baseClassInfoFieldTypes[fieldName]!;
    }
    final kind = entry.kind as String;
    if (kind == 'setter') return 'void';
    final proc = entry.proc;
    if (proc is Procedure) {
      final retType = _cppType(proc.function.returnType);
      if (retType == 'void') return 'void';
      final classIsTemplate = currentClass != null && currentClass.typeParameters.isNotEmpty;
      final classTypeParamNames = classIsTemplate
          ? currentClass!.typeParameters.map((tp) => tp.name ?? 'T').toSet()
          : <String>{};
      // Build type substitution map (resolves parent type params to current class's params or concrete types)
      final substitution = currentClass != null ? _buildTypeSubstitutionMap(currentClass) : <String, String>{};

      // Try to resolve a type parameter to a usable return type
      String? resolveTypeParam(String tp) {
        if (classTypeParamNames.contains(tp)) return tp;
        final resolved = _applyTypeSubstitution(tp, substitution);
        if (resolved != tp) {
          if (classTypeParamNames.contains(resolved)) return resolved;
          if (!_isCppTypeParameter(resolved) &&
              (resolved == 'int64_t' || resolved == 'bool' || resolved == 'double' ||
               resolved == 'string' || (resolved.endsWith('*') && resolved != 'AnyGC*'))) {
            return resolved;
          }
        }
        return null;
      }

      // C 里 ClassInfo 模板被擦除：槽位声明为类型参数的，签名一律是 AnyGC*，wrapper 必须装箱。
      final typeParam = _getParentTypeParamReturn(proc, proc.name.text);
      if (emitC && _slotReturnsTypeParam(proc)) return 'AnyGC*';
      // If return type is itself a type parameter
      if (_isCppTypeParameter(retType)) {
        final resolved = resolveTypeParam(retType);
        if (resolved != null) return resolved;
      }
      // Check if inherited from generic parent where return type was a type parameter
      if (typeParam != null) {
        final resolved = resolveTypeParam(typeParam);
        if (resolved != null) return resolved;
        // Fallback: use resolved retType if it's a concrete type
        if (retType == 'int64_t' || retType == 'bool' || retType == 'double' || retType == 'string') {
          return retType;
        }
        if (retType.endsWith('*') && retType != 'AnyGC*') {
          return retType;
        }
      }
      if (retType == 'int64_t' || retType == 'bool') {
        return retType;
      }
      return 'AnyGC*';
    }
    return 'AnyGC*';
  }

  /// 获取 _VTableEntry 的参数个数（不含 this）
  int _vtableEntryArgCount(dynamic entry) {
    final kind = entry.kind as String;
    if (kind == 'getter') return 0;
    if (kind == 'setter') return 1;
    final proc = entry.proc;
    if (proc is Procedure) {
      return proc.function.positionalParameters.length + proc.function.namedParameters.length;
    }
    // operator 默认按二元处理
    if (kind == 'operator') {
      final name = entry.name as String;
      if (name == 'unary-' || name == '~') return 0;
      if (name == '[]') return 1;
      if (name == '[]=') return 2;
      return 1;
    }
    return 0;
  }

  String _cleanName(String name) {
    if (_cleanedNames.containsKey(name)) return _cleanedNames[name]!;
    // 先将 & 替换为 _and_，避免与 C++ 语法冲突
    var cleaned = name.replaceAll('&', '_and_');
    // 再替换其他非法字符
    cleaned = cleaned.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
    if (cleaned.isNotEmpty && RegExp(r'^[0-9]').hasMatch(cleaned)) {
      cleaned = '_$cleaned';
    }
    if (cleaned.isEmpty) cleaned = '_unnamed';
    // C++ 保留字冲突时追加 _ 后缀
    if (_cppReservedWords.contains(cleaned)) {
      cleaned = '${cleaned}_';
    }
    _cleanedNames[name] = cleaned;
    return cleaned;
  }

  /// 闭包 trampoline 形参名：避让合成名 _env/_self/_arg$i，防止生成代码重定义冲突
  String _safeTrampParamName(String name) {
    var cleaned = _cleanName(name);
    if (cleaned == '_env' || cleaned == '_self' || RegExp(r'^_arg\d+$').hasMatch(cleaned)) {
      cleaned = '${cleaned}_p';
    }
    return cleaned;
  }

  /// Sanitize synthetic mixin class names (e.g., _Dog&Animal&Printable → Dog_Animal_Printable)
  String _sanitizeSyntheticName(String name) {
    var result = name;
    if (result.startsWith('_')) result = result.substring(1);
    return result.replaceAll('&', '_');
  }

  String _cppDefaultValue(String cppType) {
    if (cppType == 'int64_t') return '0';
    if (cppType == 'double') return '0.0';
    if (cppType == 'bool') return 'false';
    if (cppType == 'string') return '""';
    if (cppType.endsWith('*')) return 'nullptr';
    // 对于模板类型参数（如 A, B, T），返回空字符串以避免 {{}} 歧义
    // 使用 A field{}; 而非 A field{{}};
    if (_isTemplateTypeParam(cppType)) return '';
    return '{}';
  }

  /// 检查类型名是否看起来像模板类型参数（单一大写名称）
  bool _isTemplateTypeParam(String type) {
    // 模板参数通常是单个大写字母或短名称如 T, ID, V, R 等
    return RegExp(r'^[A-Z][A-Za-z0-9_]*$').hasMatch(type) &&
           !_userClasses.contains(type) &&
           !_enumNames.contains(type) &&
           type != 'string' &&
           type != 'AnyGC*' && type != 'AnyGC' && type != 'Promise';
  }

  bool _isGcPointerType(String cppType) {
    return cppType.endsWith('*') && cppType != 'void*';
  }

  /// 为 GC 指针局部/参数发射精确根 pin（栈上链表，析构自动摘除）
  void _emitGcRootPin(String varName, StringBuffer buf) {
    if (emitC) {
      buf.writeln('${_pad}D2C_PIN($varName);');
      return;
    }
    buf.writeln('${_pad}GC::RootPin _gc_pin_$varName($varName);');
  }

  /// Let / 提升声明：非 void 时写出 `T x = init;`，GC 指针再跟 RootPin
  List<String> _gcLetDeclLines(String type, String name, String init) {
    if (type == 'void') return ['$init;'];
    final lines = <String>['$type $name = $init;'];
    if (_isGcPointerType(type)) {
      lines.add(emitC ? 'D2C_PIN($name);' : 'GC::RootPin _gc_pin_$name($name);');
    }
    return lines;
  }

  /// 对当前 _variableTypeMap 中已登记的 GC 指针参数/this_ 发射 pin
  void _emitGcRootPinsForParams(StringBuffer buf) {
    for (final e in _variableTypeMap.entries) {
      if (_isGcPointerType(e.value)) {
        _emitGcRootPin(e.key, buf);
      }
    }
  }

  /// 按名称去重类型参数列表，避免 template<typename T, typename T>
  List<TypeParameter> _deduplicateTypeParams(List<TypeParameter> params) {
    final seen = <String>{};
    final result = <TypeParameter>[];
    for (final tp in params) {
      final name = tp.name ?? 'T';
      if (seen.add(name)) {
        result.add(tp);
      }
    }
    return result;
  }

  bool _isEnumClass(Class cls) {
    return cls.superclass?.name == '_Enum' ||
        cls.superclass?.name == 'Enum' ||
        _enumNames.contains(cls.name);
  }

  /// 检查是否是运行时类（已在 C++ 运行时头文件中定义，不应重新生成）
  static const Set<String> _runtimeClassNames = {
    'Promise', '_Promise',
    'List', 'Set', 'Map',
    'Array', 'Duration', 'StringBuffer',
    'DateTime',
    'GlobalScheduler', 'CompleterState',
    'Iterator', 'MapEntry',
    'AsyncStateMachine',
    'RegExp', 'RegExpMatch',
  };

  /// C 里类型参数 / dynamic 字段擦除成 DVal，可能持有对象，必须由 gcMark 追踪。
  bool _cFieldIsDval(DartType type) {
    if (!emitC) return false;
    if (type is TypeParameterType || type is StructuralParameterType) return true;
    return _cppType(type) == 'DVal';
  }

  /// 运行时导出的顶层函数；用户同名顶层函数会被改名。
  static const Set<String> _runtimeFunctionNames = {'sm_await'};

  bool _isRuntimeClass(Class cls) {
    // 运行时头文件已提供这些类的 C++ 实现，即使用户在 Dart 侧重新定义了同名类，
    // 也应映射到运行时类型，避免生成重复的 struct 定义导致编译冲突。
    return _runtimeClassNames.contains(cls.name) && !_enumNames.contains(cls.name);
  }

  /// 按名称检查是否为运行时类（用户自定义同名枚举优先，其余同名类映射到运行时类型）
  bool _isRuntimeClassName(String name) {
    return _runtimeClassNames.contains(name) && !_enumNames.contains(name);
  }

  /// 运行时类的 C++ 类型映射（不加 Value 后缀，因为这些类在运行时头文件中已定义）
  String _runtimeCppType(String name, List<DartType> args) {
    switch (name) {
      case 'Promise':
      case '_Promise':
        var inner = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
        if (inner == 'void') inner = 'int';
        return 'Promise<$inner>*';
      case 'List':
        if (emitC) return 'DList*';
        final inner = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
        return 'List<$inner>*';
      case 'Set':
        final inner = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
        return 'Set<$inner>*';
      case 'Map':
        if (args.length >= 2) {
          return 'Map<${_cppType(args[0])}, ${_cppType(args[1])}>*';
        }
        return 'Map<AnyGC*, AnyGC*>*';
      case 'Array':
        final inner = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
        return 'Array<$inner>*';
      case 'Duration':
        return 'Duration*';
      case 'DateTime':
        return 'DateTime*';
      case 'StringBuffer':
        return 'StringBuffer*';
      case 'GlobalScheduler':
        return 'GlobalScheduler';
      case 'CompleterState':
        return 'CompleterState';
      case 'Iterator':
        final inner = args.isNotEmpty ? _cppType(args[0]) : 'AnyGC*';
        return 'Iterator<$inner>*';
      case 'MapEntry':
        if (args.length >= 2) {
          return 'MapEntry<${_cppType(args[0])}, ${_cppType(args[1])}>*';
        }
        return 'MapEntry<AnyGC*, AnyGC*>*';
      default:
        // 未知运行时类，直接使用名称
        if (args.isEmpty) return name;
        final cppArgs = args.map(_cppType).join(', ');
        return '$name<$cppArgs>';
    }
  }
}

/// 语法糖提取辅助：收集 BlockExpression 的局部声明与外部变量捕获。
/// - locals：块内声明的变量（其引用不算捕获）
/// - captured：块外声明、块内被引用的变量（将作为糖函数参数传入）
/// - usesThis：块内是否出现 this/super 访问（糖函数需接收 this_）
/// - hasForbidden：出现无法跨越函数边界的控制流时置位，放弃提取
class _SugarCaptureCollector extends RecursiveVisitor {
  final Set<VariableDeclaration> locals = {};
  final Set<VariableDeclaration> captured = {};
  final Set<Node> boundaryNodes = {};
  bool usesThis = false;
  bool hasForbidden = false;
  // 嵌套函数深度：嵌套函数体（如排序比较器）有独立控制流作用域，
  // 其中的 return/break/yield 不跨越糖函数边界，不构成禁止项
  int _fnDepth = 0;

  @override
  void visitFunctionNode(FunctionNode node) {
    // 嵌套函数的参数属于其内部作用域，不算外部捕获
    for (final p in node.positionalParameters) {
      locals.add(p);
    }
    for (final p in node.namedParameters) {
      locals.add(p);
    }
    _fnDepth++;
    defaultNode(node);
    _fnDepth--;
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    locals.add(node);
    node.initializer?.accept(this);
  }

  @override
  void visitVariableGet(VariableGet node) {
    if (!locals.contains(node.variable)) captured.add(node.variable);
  }

  @override
  void visitVariableSet(VariableSet node) {
    if (!locals.contains(node.variable)) captured.add(node.variable);
    node.value.accept(this);
  }

  @override
  void visitThisExpression(ThisExpression node) {
    usesThis = true;
  }

  @override
  void visitSuperMethodInvocation(SuperMethodInvocation node) {
    usesThis = true;
    defaultNode(node);
  }

  @override
  void visitSuperPropertyGet(SuperPropertyGet node) {
    usesThis = true;
    defaultNode(node);
  }

  @override
  void visitSuperPropertySet(SuperPropertySet node) {
    usesThis = true;
    defaultNode(node);
  }

  @override
  void visitLabeledStatement(LabeledStatement node) {
    boundaryNodes.add(node);
    defaultNode(node);
  }

  @override
  void visitSwitchStatement(SwitchStatement node) {
    boundaryNodes.add(node);
    defaultNode(node);
  }

  @override
  void visitBreakStatement(BreakStatement node) {
    // 跳出块外标签的 break 无法跨越函数边界
    // （该 kernel 中 loop continue 已脱糖为 BreakStatement，同样受此检查）
    if (_fnDepth == 0 && !boundaryNodes.contains(node.target)) {
      hasForbidden = true;
    }
  }

  @override
  void visitContinueSwitchStatement(ContinueSwitchStatement node) {
    // goto _sw_case_N：所属 switch 必须在块内
    if (_fnDepth == 0 && !boundaryNodes.contains(node.target.parent)) {
      hasForbidden = true;
    }
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    if (_fnDepth == 0) hasForbidden = true;
  }

  @override
  void visitYieldStatement(YieldStatement node) {
    if (_fnDepth == 0) hasForbidden = true;
  }
}

/// selector 的规范签名：返回类型 + 形参个数（不含 this）
class _ForInIterUse extends RecursiveVisitor {
  _ForInIterUse(this.variable);
  final VariableDeclaration variable;
  bool used = false;

  @override
  void visitVariableGet(VariableGet node) {
    if (node.variable == variable) used = true;
  }

  @override
  void visitVariableSet(VariableSet node) {
    if (node.variable == variable) used = true;
    super.visitVariableSet(node);
  }
}

/// 收集闭包 / 局部函数体内访问到的成员所属类。
class _ClosureMemberRefs extends RecursiveVisitor {
  final Set<Class> classes = {};
  int _depth = 0;

  void _add(Member? target) {
    final owner = target?.enclosingClass;
    if (_depth > 0 && owner != null) classes.add(owner);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    _depth++;
    super.visitFunctionExpression(node);
    _depth--;
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _depth++;
    super.visitFunctionDeclaration(node);
    _depth--;
  }

  @override
  void visitInstanceGet(InstanceGet node) {
    _add(node.interfaceTarget);
    super.visitInstanceGet(node);
  }

  @override
  void visitInstanceSet(InstanceSet node) {
    _add(node.interfaceTarget);
    super.visitInstanceSet(node);
  }

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    _add(node.interfaceTarget);
    super.visitInstanceInvocation(node);
  }
}

class _SelectorSig {
  final String retType;
  final int argCount;
  const _SelectorSig(this.retType, this.argCount);

  @override
  bool operator ==(Object other) =>
      other is _SelectorSig &&
      other.retType == retType &&
      other.argCount == argCount;

  @override
  int get hashCode => Object.hash(retType, argCount);
}
