#!/usr/bin/env dart

/// 多文件 / 多 package C++ 发射测试驱动。
///
/// 每个用例是一个目录，内含入口 entry.dart（可 import 本地文件或 package:）。
/// 流程：
///   1. `dart run` 入口，记录 Dart VM 期望输出；
///   2. `dart compile kernel` 生成 dill；
///   3. emitCppFilesFromComponent 逐库生成 .cpp + 共享头 + build.sh；
///   4. 在项目内的 .dart_tool/dart2cpp_tests/ 中执行生成的 build.sh；
///   5. 运行二进制，过滤运行时诊断行后与期望输出逐行比对。
import 'dart:io';
import 'package:kernel/kernel.dart';

import '../lib/dart_to_cpp.dart';

/// 运行时诊断行（退出时 GC 统计），比对前过滤
bool _isRuntimeDiag(String line) =>
    line.startsWith('[GC:exit]') || line.contains('MallocStackLogging');

/// 过滤诊断行并去掉尾部空行
List<String> _normalize(String out) {
  final lines = out.split('\n').where((l) => !_isRuntimeDiag(l)).toList();
  while (lines.isNotEmpty && lines.last.trim().isEmpty) {
    lines.removeLast();
  }
  return lines;
}

class _Case {
  final String name;
  final String dir; // 相对 pkg/dart2cpp 的用例目录
  final String entry; // 入口文件名
  final String? packagesFile; // 可选 package_config.json 路径（相对用例目录）
  _Case(this.name, this.dir, this.entry, {this.packagesFile});
}

final List<_Case> _cases = [
  _Case('multifile_basic', 'test/multifile/basic', 'entry.dart'),
  _Case('multifile_pkgcase', 'test/multifile/pkgcase', 'entry.dart',
      packagesFile: 'package_config.json'),
  _Case('multifile_linkage', 'test/multifile/linkage', 'entry.dart'),
];

Future<bool> _runCase(_Case c, String pkgRoot, String dartExe) async {
  print('\n${'─' * 60}');
  print('📦 多文件用例: ${c.name}');

  final caseDir = '${pkgRoot}/${c.dir}';
  final entryPath = '$caseDir/${c.entry}';
  final artifactDir =
      Directory('$pkgRoot/.dart_tool/dart2cpp_tests/multifile/${c.name}');
  if (artifactDir.existsSync()) artifactDir.deleteSync(recursive: true);
  artifactDir.createSync(recursive: true);
  final dillPath = '${artifactDir.path}/${c.name}.dill';
  final outDir = '${artifactDir.path}/out';
  print('  📁 测试产物: ${artifactDir.path}');

  // 期望输出（Dart VM）
  final runArgs = <String>[];
  if (c.packagesFile != null) {
    runArgs.add('--packages=$caseDir/${c.packagesFile}');
  }
  final vmRun = await Process.run(dartExe, [...runArgs, entryPath]);
  if (vmRun.exitCode != 0) {
    print('  ❌ Dart VM 运行失败: ${vmRun.stderr}');
    return false;
  }
  final expected = _normalize(vmRun.stdout as String);

  // 1. Kernel 编译
  final kernelArgs = ['compile', 'kernel'];
  if (c.packagesFile != null) {
    kernelArgs.add('--packages=$caseDir/${c.packagesFile}');
  }
  kernelArgs.addAll([entryPath, '-o', dillPath]);
  final kc = await Process.run(dartExe, kernelArgs);
  if (kc.exitCode != 0) {
    print('  ❌ Kernel 编译失败: ${kc.stderr}');
    return false;
  }
  print('  ✅ Kernel 编译成功');

  // 2. 多文件 C++ 生成
  Component component;
  try {
    component = loadComponentFromBinary(dillPath);
  } catch (e) {
    print('  ❌ Kernel 加载失败: $e');
    return false;
  }
  CppEmissionResult emitted;
  try {
    emitted = emitCppFilesFromComponent(component, outDir,
        runtimeIncludeDir: '$pkgRoot/lib/platform/cpp', programName: c.name);
  } catch (e, st) {
    print('  ❌ C++ 生成异常: $e\n$st');
    return false;
  }
  print('  ✅ 生成 ${emitted.cppPaths.length} 个 .cpp + 头文件');
  print('     header: ${emitted.headerPath}');
  for (final p in emitted.cppPaths) {
    print('     cpp:    $p');
  }

  // 3. 使用交付产物 build.sh 编译 + 链接
  final buildScript = emitted.buildScriptPath;
  if (buildScript == null) {
    print('  ❌ 未生成 build.sh');
    return false;
  }
  final build = await Process.run(
    'bash',
    [buildScript],
    workingDirectory: outDir,
  );
  if (build.exitCode != 0) {
    print('  ❌ build.sh 编译/链接失败:\n${build.stdout}\n${build.stderr}');
    return false;
  }
  print('  ✅ build.sh 编译链接成功');

  // 4. 运行
  final binPath = '$outDir/${c.name}';
  final run = await Process.run(binPath, [], workingDirectory: outDir);
  if (run.exitCode != 0) {
    print('  ❌ 运行失败 (exit ${run.exitCode}):\n${run.stdout}\n${run.stderr}');
    return false;
  }
  final actual = _normalize(run.stdout as String);

  // 5. 比对
  if (expected.length == actual.length &&
      List.generate(expected.length, (i) => expected[i] == actual[i])
          .every((e) => e)) {
    print('  ✅ 输出一致 (${actual.length} 行)');
    return true;
  }
  print('  ❌ 输出不一致');
  print('  --- 期望 (${expected.length} 行) ---');
  expected.forEach((l) => print('    $l'));
  print('  --- 实际 (${actual.length} 行) ---');
  actual.forEach((l) => print('    $l'));
  return false;
}

Future<bool> _runCliModeSwitch(String pkgRoot, String dartExe) async {
  print('\n${'─' * 60}');
  print('📦 CLI 用例: multi-file → --single');

  final artifactDir =
      Directory('$pkgRoot/.dart_tool/dart2cpp_tests/cli_mode_switch');
  if (artifactDir.existsSync()) artifactDir.deleteSync(recursive: true);
  artifactDir.createSync(recursive: true);
  final outDir = Directory('${artifactDir.path}/out')..createSync();
  final source = '$pkgRoot/test/multifile/basic/entry.dart';
  final tool = '$pkgRoot/tool/convert_dual.dart';

  final multi = await Process.run(dartExe, [tool, source, outDir.path]);
  if (multi.exitCode != 0) {
    print('  ❌ 多文件 CLI 生成失败:\n${multi.stdout}\n${multi.stderr}');
    return false;
  }
  if (!File('${outDir.path}/build.sh').existsSync()) {
    print('  ❌ 多文件 CLI 未生成 build.sh');
    return false;
  }

  final single =
      await Process.run(dartExe, [tool, source, outDir.path, '--single']);
  if (single.exitCode != 0) {
    print('  ❌ 单文件 CLI 生成失败:\n${single.stdout}\n${single.stderr}');
    return false;
  }

  final stale = outDir.listSync().whereType<File>().where((file) {
    final name = file.uri.pathSegments.last;
    return name == 'build.sh' ||
        name.endsWith('.h') ||
        (name.endsWith('.cpp') && name != 'entry.cpp');
  }).toList();
  if (stale.isNotEmpty) {
    print('  ❌ --single 后残留多文件产物: ${stale.map((f) => f.path).join(', ')}');
    return false;
  }
  print('  ✅ --single 已清理旧多文件产物');
  return true;
}

Future<void> main() async {
  // pkg/dart2cpp 根目录（本脚本位于 test/ 下），规范化路径
  final scriptDir = File(Platform.script.toFilePath()).parent.path;
  final pkgRoot = Directory('$scriptDir/..').resolveSymbolicLinksSync();
  final dartExe =
      Platform.environment['DART_SDK_BIN'] ?? Platform.resolvedExecutable;

  var pass = 0;
  final results = <String, bool>{};
  for (final c in _cases) {
    final ok = await _runCase(c, pkgRoot, dartExe);
    results[c.name] = ok;
    if (ok) pass++;
  }
  final cliOk = await _runCliModeSwitch(pkgRoot, dartExe);
  results['cli_mode_switch'] = cliOk;
  if (cliOk) pass++;

  print('\n${'=' * 60}');
  print('多文件测试汇总: $pass / ${results.length} 通过');
  results.forEach((name, ok) {
    print('  ${ok ? '✅' : '❌'} $name');
  });
  if (pass != results.length) exitCode = 1;
}
