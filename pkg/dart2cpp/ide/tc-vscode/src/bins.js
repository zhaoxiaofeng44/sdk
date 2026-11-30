const fs = require('fs');
const path = require('path');

function firstExisting(candidates) {
  for (const candidate of candidates) {
    if (candidate && fs.existsSync(candidate)) return candidate;
  }
  return null;
}

function which(name) {
  const dirs = (process.env.PATH || '').split(path.delimiter);
  for (const dir of dirs) {
    if (!dir) continue;
    const full = path.join(dir, name);
    if (fs.existsSync(full)) return full;
  }
  return null;
}

function findDart(explicit) {
  return firstExisting([
    explicit,
    process.env.DART_SDK_BIN,
    which('dart'),
    '/opt/homebrew/bin/dart',
    '/usr/local/bin/dart',
  ]) || 'dart';
}

function findNode() {
  return firstExisting([
    which('node'),
    '/opt/homebrew/bin/node',
    '/usr/local/bin/node',
    '/Applications/Cursor.app/Contents/Resources/app/resources/helpers/node',
  ]);
}

module.exports = { findDart, findNode };
