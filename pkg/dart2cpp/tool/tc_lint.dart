#!/usr/bin/env dart

/// tc 的代码检查。语法和类型交给 Dart 分析器，再映射回 `.tc` 路径。
///
/// 用法: dart tool/tc_lint.dart <file.tc> ...
/// 每条问题一行，格式与 `dart analyze --format machine` 相同，
/// 文件路径是用户写的 `.tc`。有 ERROR 时退出码为 1。

import 'dart:convert';
import 'dart:io';

import 'tc.dart';

void main(List<String> args) {
  if (args.isEmpty || args.contains('--help')) {
    stderr.writeln('用法: dart tool/tc_lint.dart <file.tc> ...');
    exit(args.isEmpty ? 2 : 0);
  }
  final pkgRoot = File(Platform.script.toFilePath()).parent.parent.path;
  final dartExe =
      Platform.environment['DART_SDK_BIN'] ?? Platform.resolvedExecutable;
  var errors = false;

  for (final src in args) {
    final file = File(src);
    if (!file.existsSync()) {
      stderr.writeln('源文件不存在: $src');
      errors = true;
      continue;
    }
    if (!src.endsWith('.tc') && !src.endsWith('.dart')) {
      stderr.writeln('只能检查 .tc 或 .dart: $src');
      errors = true;
      continue;
    }
    final stageRoot = Directory.systemTemp.createTempSync('tc_lint_');
    final staged = stageTcSource(src, stageRoot);
    final packages = _writePackages(stageRoot, pkgRoot);
    final result = Process.runSync(dartExe, [
      'analyze',
      '--format',
      'machine',
      '--packages=$packages',
      staged.compilePath,
    ]);
    final stdoutText = result.stdout is String
        ? result.stdout as String
        : utf8.decode(result.stdout as List<int>, allowMalformed: true);
    for (final line in stdoutText.split('\n')) {
      if (line.trim().isEmpty) continue;
      final mapped = _remap(line, staged.sourcePaths);
      stdout.writeln(mapped);
      if (mapped.startsWith('ERROR|')) errors = true;
    }
    if (result.exitCode != 0 && stdoutText.trim().isEmpty) {
      final err = result.stderr is String
          ? result.stderr as String
          : utf8.decode(result.stderr as List<int>, allowMalformed: true);
      stderr.write(err);
      errors = true;
    }
    _style(file.absolute.path, file.readAsStringSync());
  }
  exit(errors ? 1 : 0);
}

String _writePackages(Directory stageRoot, String pkgRoot) {
  final file = File('${stageRoot.path}/package_config.json');
  final rootUri = Directory(pkgRoot).absolute.uri.toString();
  file.writeAsStringSync(jsonEncode({
    'configVersion': 2,
    'packages': [
      {
        'name': 'dart2cpp',
        'rootUri': rootUri,
        'packageUri': 'lib/',
      }
    ]
  }));
  return file.path;
}

String _remap(String line, Map<String, String> sourcePaths) {
  final parts = line.split('|');
  if (parts.length < 8) return line;
  parts[3] = _mapFile(parts[3], sourcePaths);
  return parts.join('|');
}

String _mapFile(String file, Map<String, String> sourcePaths) {
  final direct = sourcePaths[file];
  if (direct != null) return direct;
  final abs = File(file).absolute.path;
  final byAbs = sourcePaths[abs];
  if (byAbs != null) return byAbs;
  try {
    final real = File(file).resolveSymbolicLinksSync();
    final byReal = sourcePaths[real];
    if (byReal != null) return byReal;
  } catch (_) {}
  return file;
}

/// 和语法无关的书写约定。分析器不管这些。
void _style(String path, String text) {
  final lines = text.split('\n');
  final last = text.endsWith('\n') ? lines.length - 1 : lines.length;
  for (var i = 0; i < last; i++) {
    final line = lines[i];
    final n = i + 1;
    if (line.startsWith('\t')) {
      stdout.writeln(
          'WARNING|LINT|TAB_INDENT|$path|$n|1|1|缩进用空格，不用 Tab。');
    }
    if (line.endsWith(' ') || line.endsWith('\t')) {
      stdout.writeln(
          'WARNING|LINT|TRAILING_WHITESPACE|$path|$n|${line.length}|1|行尾有空白。');
    }
  }
  if (text.isNotEmpty && !text.endsWith('\n')) {
    stdout.writeln(
        'WARNING|LINT|MISSING_NEWLINE|$path|$last|1|1|文件末尾补一个换行。');
  }
}
