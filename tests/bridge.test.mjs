import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';
import { readFileSync, mkdtempSync, copyFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

function runBridge(args, input) {
  const directory = mkdtempSync(join(tmpdir(), 'mermaid-bridge-'));
  try {
    copyFileSync('dist/render.mjs', join(directory, 'render.mjs'));
    return spawnSync(process.execPath, ['render.mjs', ...args], {
      cwd: directory,
      input,
      encoding: 'utf8',
      timeout: 3000,
    });
  } finally {
    rmSync(directory, { recursive: true });
  }
}

function convert(source) {
  return runBridge([], source);
}

test('prebuilt bridge works with no module lookup and preserves Chinese sequence footer and spans', () => {
  const result = convert(
    'sequenceDiagram\n participant A as 用户\n participant B as 服务\n A->>B: 请求\n B-->>A: 返回',
  );
  assert.equal(result.status, 0, result.stderr);
  const diagram = JSON.parse(result.stdout);
  assert.deepEqual(diagram.warnings, []);
  assert.equal(diagram.spans.length, diagram.lines.length);
  const reconstructed = diagram.spans.map((row) => row.map(([text]) => text).join(''));
  assert.deepEqual(reconstructed, diagram.lines);
  const roles = new Set(diagram.spans.flat().map(([, role]) => role));
  assert.ok(roles.has('border') && roles.has('text') && roles.has('edge'));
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

test('worker mode serves sequential valid and invalid requests and exits cleanly on EOF', () => {
  const requests = [
    { id: 1, source: 'graph LR\n A[One] --> B[Two]' },
    { id: 2, source: 'invalid diagram' },
    { id: 3, source: 'graph LR\n C[Three] --> D[Four]' },
  ];
  const input = `${requests.map((item) => JSON.stringify(item)).join('\n')}\n`;
  const result = runBridge(['--worker'], input);
  assert.equal(result.status, 0, result.stderr);
  const responses = result.stdout
    .trim()
    .split('\n')
    .map((line) => JSON.parse(line));
  assert.equal(responses.length, 3);
  assert.equal(responses[0].id, 1);
  assert.equal(responses[0].ok, true);
  assert.ok(responses[0].lines.join('\n').includes('One'));
  assert.equal(responses[0].spans.length, responses[0].lines.length);
  assert.equal(responses[1].id, 2);
  assert.equal(responses[1].ok, false);
  assert.match(responses[1].error, /.+/);
  assert.equal(responses[2].id, 3);
  assert.equal(responses[2].ok, true);
  assert.ok(responses[2].lines.join('\n').includes('Three'));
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
