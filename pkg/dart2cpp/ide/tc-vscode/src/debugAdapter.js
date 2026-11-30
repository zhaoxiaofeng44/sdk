#!/usr/bin/env node
// tc 调试适配器。先把 .tc 编成带 #line 的 C 并 clang -g，再把 DAP 转给 lldb-dap。
// 断点打在 .tc 上，lldb 按 DWARF 里的源文件行号停下。

const { spawn, execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');
const { findDart } = require('./bins');

function send(stream, msg) {
  const json = JSON.stringify(msg);
  stream.write(`Content-Length: ${Buffer.byteLength(json)}\r\n\r\n${json}`);
}

function readStream(stream, onMessage) {
  let buf = Buffer.alloc(0);
  stream.on('data', (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    for (;;) {
      const headerEnd = buf.indexOf('\r\n\r\n');
      if (headerEnd < 0) return;
      const header = buf.slice(0, headerEnd).toString('utf8');
      const match = /Content-Length:\s*(\d+)/i.exec(header);
      if (!match) {
        buf = buf.slice(headerEnd + 4);
        continue;
      }
      const length = Number(match[1]);
      const start = headerEnd + 4;
      if (buf.length < start + length) return;
      const body = buf.slice(start, start + length).toString('utf8');
      buf = buf.slice(start + length);
      onMessage(JSON.parse(body));
    }
  });
}

function findUp(start, marker) {
  let dir = path.resolve(start);
  if (fs.existsSync(dir) && fs.statSync(dir).isFile()) dir = path.dirname(dir);
  for (let i = 0; i < 24; i++) {
    if (fs.existsSync(path.join(dir, marker))) return dir;
    const parent = path.dirname(dir);
    if (parent === dir) return null;
    dir = parent;
  }
  return null;
}

function findLldbDap(explicit) {
  if (explicit && fs.existsSync(explicit)) return explicit;
  if (process.env.LLDB_DAP && fs.existsSync(process.env.LLDB_DAP)) return process.env.LLDB_DAP;
  try {
    const found = execFileSync('xcrun', ['--find', 'lldb-dap'], { encoding: 'utf8' }).trim();
    if (found && fs.existsSync(found)) return found;
  } catch (_) {}
  return 'lldb-dap';
}

function compile(tcFile, compilerRoot) {
  const dart = findDart(process.env.DART_SDK_BIN);
  const base = path.basename(tcFile).replace(/\.tc$/, '');
  const out = path.join(compilerRoot, '.tc_debug', base);
  fs.mkdirSync(out, { recursive: true });
  execFileSync(dart, [path.join(compilerRoot, 'tool', 'tc.dart'), tcFile, out], {
    cwd: compilerRoot,
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  execFileSync('bash', ['build.sh'], {
    cwd: out,
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  const bin = path.join(out, base);
  if (!fs.existsSync(bin)) {
    throw new Error(`编译完成但没有可执行文件 ${bin}`);
  }
  return bin;
}

let lldb = null;
let lldbSeq = 1;
const pending = new Map();
const queue = [];
let lldbReady = false;

function startLldb(lldbPath) {
  lldb = spawn(lldbPath, [], { stdio: ['pipe', 'pipe', 'pipe'] });
  lldb.on('error', (err) => {
    send(process.stdout, {
      type: 'event',
      event: 'output',
      seq: 0,
      body: { category: 'stderr', output: `无法启动 lldb-dap: ${err.message}\n` },
    });
  });
  lldb.stderr.on('data', (d) => {
    process.stderr.write(d);
  });
  readStream(lldb.stdout, (msg) => {
    if (msg.type === 'response' && pending.has(msg.request_seq)) {
      msg.request_seq = pending.get(msg.request_seq);
      pending.delete(msg.request_seq);
    }
    send(process.stdout, msg);
  });
  lldbReady = true;
  while (queue.length) forward(queue.shift());
}

function forward(msg) {
  if (!lldbReady) {
    queue.push(msg);
    return;
  }
  const clientSeq = msg.seq;
  const copy = Object.assign({}, msg);
  copy.seq = lldbSeq++;
  if (clientSeq != null) pending.set(copy.seq, clientSeq);
  send(lldb.stdin, copy);
}

function fail(request, message) {
  send(process.stdout, {
    type: 'response',
    request_seq: request.seq,
    success: false,
    command: request.command,
    message,
  });
}

readStream(process.stdin, (msg) => {
  if (msg.type !== 'request') {
    forward(msg);
    return;
  }
  if (msg.command === 'initialize') {
    const args = msg.arguments || {};
    const lldbPath = findLldbDap(args.lldbDap || process.env.LLDB_DAP);
    try {
      startLldb(lldbPath);
    } catch (err) {
      fail(msg, err.message);
      return;
    }
    forward(msg);
    return;
  }
  if (msg.command === 'launch') {
    const args = Object.assign({}, msg.arguments || {});
    const tcFile = path.resolve(args.program || '');
    if (!tcFile.endsWith('.tc')) {
      fail(msg, `program 必须是 .tc 文件: ${args.program || ''}`);
      return;
    }
    const root = (args.compilerRoot && fs.existsSync(path.join(args.compilerRoot, 'tool', 'tc.dart')))
      ? args.compilerRoot
      : findUp(tcFile, path.join('tool', 'tc.dart'));
    if (!root) {
      fail(msg, '找不到 tool/tc.dart。在 launch.json 里设置 compilerRoot。');
      return;
    }
    let bin;
    try {
      bin = compile(tcFile, root);
    } catch (err) {
      const text = `${err.stderr || ''}${err.stdout || ''}${err.message || err}`;
      fail(msg, text.toString().slice(-4000));
      return;
    }
    args.program = bin;
    if (!args.cwd) args.cwd = path.dirname(tcFile);
    msg.arguments = args;
    forward(msg);
    return;
  }
  forward(msg);
});
