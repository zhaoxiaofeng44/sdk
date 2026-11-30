/// tc 的 Kernel AST → C11 源码生成器。
///
/// tc 语法与 Dart 相同，程序只通过生成的 C 运行。
///
/// 用法（单文件模式）:
///   import 'package:dart2cpp/dart_to_cpp.dart';
///   final cSource = emitCppFromComponent(component);
///
/// 用法（多文件模式，支持多文件 / 多 package）:
///   final result = emitCppFilesFromComponent(component, outDir,
///       runtimeIncludeDir: '<dart2cpp>/lib/platform/c');
///   // 生成：<outDir>/<program>.h        共享声明头文件
///   //       <outDir>/<lib>.c ...        每个用户库一个 .c
///   //       <outDir>/build.sh           编译链接脚本
export 'restorer/dart_restorer.dart'
    show
        emitCppFromComponent,
        emitCFromComponent,
        emitCppFilesFromComponent,
        CppEmitter,
        CppEmissionResult;
