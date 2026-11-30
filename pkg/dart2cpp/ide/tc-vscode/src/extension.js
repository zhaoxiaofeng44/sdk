const vscode = require('vscode');
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');
const { findDart, findNode } = require('./bins');

const collection = vscode.languages.createDiagnosticCollection('tc');
const timers = new Map();

function compilerRoot(fromFile) {
  const configured = vscode.workspace.getConfiguration('tc').get('compilerRoot');
  if (configured && fs.existsSync(path.join(configured, 'tool', 'tc.dart'))) {
    return configured;
  }
  let dir = path.dirname(fromFile);
  for (let i = 0; i < 24; i++) {
    if (fs.existsSync(path.join(dir, 'tool', 'tc.dart'))) return dir;
    const parent = path.dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  const folder = vscode.workspace.workspaceFolders && vscode.workspace.workspaceFolders[0];
  if (folder && fs.existsSync(path.join(folder.uri.fsPath, 'tool', 'tc.dart'))) {
    return folder.uri.fsPath;
  }
  return null;
}

function lint(document) {
  if (document.languageId !== 'tc' && !document.fileName.endsWith('.tc')) return;
  const root = compilerRoot(document.fileName);
  if (!root) {
    const diag = new vscode.Diagnostic(
      new vscode.Range(0, 0, 0, 1),
      '找不到 tc 编译器（tool/tc.dart）。设置 tc.compilerRoot。',
      vscode.DiagnosticSeverity.Warning
    );
    collection.set(document.uri, [diag]);
    return;
  }
  const dart = findDart(vscode.workspace.getConfiguration('tc').get('dart'));
  const child = spawn(dart, [path.join(root, 'tool', 'tc_lint.dart'), document.fileName], {
    cwd: root,
    env: Object.assign({}, process.env, {
      PATH: `/opt/homebrew/bin:/usr/local/bin:${process.env.PATH || ''}`,
    }),
  });
  let out = '';
  let err = '';
  child.stdout.on('data', (d) => { out += d.toString(); });
  child.stderr.on('data', (d) => { err += d.toString(); });
  child.on('close', () => {
    const byFile = new Map();
    for (const line of out.split('\n')) {
      if (!line.trim()) continue;
      const parts = line.split('|');
      if (parts.length < 8) continue;
      const severity = parts[0];
      const file = parts[3];
      const lineNo = Math.max(0, Number(parts[4]) - 1);
      const col = Math.max(0, Number(parts[5]) - 1);
      const len = Math.max(1, Number(parts[6]) || 1);
      const message = parts.slice(7).join('|');
      const uri = vscode.Uri.file(file);
      const list = byFile.get(uri.toString()) || [];
      let sev = vscode.DiagnosticSeverity.Information;
      if (severity === 'ERROR') sev = vscode.DiagnosticSeverity.Error;
      else if (severity === 'WARNING') sev = vscode.DiagnosticSeverity.Warning;
      const range = new vscode.Range(lineNo, col, lineNo, col + len);
      const diag = new vscode.Diagnostic(range, message, sev);
      diag.source = 'tc';
      diag.code = parts[2];
      list.push(diag);
      byFile.set(uri.toString(), list);
    }
    const seen = new Set();
    for (const [key, diags] of byFile) {
      const uri = vscode.Uri.parse(key);
      collection.set(uri, diags);
      seen.add(key);
    }
    if (!seen.has(document.uri.toString())) {
      collection.set(document.uri, []);
    }
    if (!out.trim() && err.trim()) {
      const diag = new vscode.Diagnostic(
        new vscode.Range(0, 0, 0, 1),
        err.trim().split('\n').slice(0, 4).join('\n'),
        vscode.DiagnosticSeverity.Warning
      );
      collection.set(document.uri, [diag]);
    }
  });
}

function schedule(document) {
  const key = document.uri.toString();
  const prev = timers.get(key);
  if (prev) clearTimeout(prev);
  timers.set(key, setTimeout(() => lint(document), 400));
}

function activate(context) {
  context.subscriptions.push(vscode.debug.registerDebugAdapterDescriptorFactory('tc', {
    createDebugAdapterDescriptor() {
      const dart = findDart(vscode.workspace.getConfiguration('tc').get('dart'));
      const node = findNode() || process.execPath;
      const env = Object.assign({}, process.env, {
        DART_SDK_BIN: dart,
        PATH: `/opt/homebrew/bin:/usr/local/bin:${process.env.PATH || ''}`,
      });
      if (node === process.execPath) env.ELECTRON_RUN_AS_NODE = '1';
      return new vscode.DebugAdapterExecutable(
        node,
        [path.join(context.extensionPath, 'src', 'debugAdapter.js')],
        { env }
      );
    },
  }));
  context.subscriptions.push(collection);
  context.subscriptions.push(vscode.workspace.onDidOpenTextDocument(schedule));
  context.subscriptions.push(vscode.workspace.onDidSaveTextDocument(schedule));
  context.subscriptions.push(vscode.workspace.onDidChangeTextDocument((e) => schedule(e.document)));
  for (const doc of vscode.workspace.textDocuments) schedule(doc);
  context.subscriptions.push(vscode.commands.registerCommand('tc.lint', () => {
    const doc = vscode.window.activeTextEditor && vscode.window.activeTextEditor.document;
    if (doc) lint(doc);
  }));
}

function deactivate() {}

module.exports = { activate, deactivate };
