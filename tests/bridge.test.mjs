import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';
import { readFileSync, mkdtempSync, copyFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

function convert(source) {
  const directory = mkdtempSync(join(tmpdir(), 'mermaid-bridge-'));
  try {
    copyFileSync('dist/render.mjs', join(directory, 'render.mjs'));
    return spawnSync(process.execPath, ['render.mjs'], {
      cwd: directory,
      input: source,
      encoding: 'utf8',
      timeout: 3000,
    });
  } finally {
    rmSync(directory, { recursive: true });
  }
}

test('prebuilt bridge works with no module lookup and preserves Chinese sequence footer', () => {
  const result = convert(
    'sequenceDiagram\n participant A as 用户\n participant B as 服务\n A->>B: 请求\n B-->>A: 返回',
  );
  assert.equal(result.status, 0, result.stderr);
  const diagram = JSON.parse(result.stdout);
  assert.deepEqual(diagram.warnings, []);
  const text = diagram.lines.join('\n');
  assert.equal(text.split('用户').length - 1, 2);
  assert.equal(text.split('服务').length - 1, 2);
  assert.ok(text.includes('请求'));
  assert.ok(text.includes('返回'));
  assert.deepEqual(diagram.lines.slice(-3), [
    '┌───┴──┐ ┌───┴──┐',
    '│ 用户 │ │ 服务 │',
    '└──────┘ └──────┘',
  ]);
});

test('invalid input exits unsuccessfully without a success payload', () => {
  const result = convert('invalid diagram');
  assert.notEqual(result.status, 0);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /.+/);
});

test('subgraphs and bidirectional links survive the bridge', () => {
  const result = convert(readFileSync('tests/fixtures/mcp.mmd', 'utf8'));
  assert.equal(result.status, 0, result.stderr);
  const diagram = JSON.parse(result.stdout);
  assert.deepEqual(diagram.warnings, []);
  for (const label of [
    'Server 1',
    'Server 2',
    'Server 3',
    'Resource A',
    'Resource B',
    'Resource C',
    'Host',
    'Local machine',
    'Internet',
  ]) {
    assert.ok(diagram.lines.join('\n').includes(label), label);
  }
});
