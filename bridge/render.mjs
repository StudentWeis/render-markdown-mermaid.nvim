import { readFileSync } from 'node:fs';
import { createInterface } from 'node:readline';
import { render } from 'lovely-mermaid';

function trimStyledRow(row) {
  const spans = [];
  for (const span of row) {
    spans.push([span.text, span.role]);
  }
  while (spans.length > 0) {
    const last = spans[spans.length - 1];
    last[0] = last[0].replace(/\s+$/, '');
    if (last[0] === '') {
      spans.pop();
    } else {
      break;
    }
  }
  return spans;
}

function convert(source) {
  const diagram = render(source);
  if (!diagram) throw new Error('Unsupported Mermaid diagram');
  return {
    lines: diagram.plain,
    spans: diagram.styled.map(trimStyledRow),
    warnings: diagram.warnings,
  };
}

if (process.argv.includes('--worker')) {
  process.stdout.on('error', () => {
    process.exit(0);
  });
  const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
  rl.on('line', (line) => {
    if (line.trim() === '') return;
    let id = null;
    try {
      const request = JSON.parse(line);
      id = request?.id ?? null;
      if (typeof request?.source !== 'string') {
        throw new Error('Invalid worker request: expected string source');
      }
      process.stdout.write(`${JSON.stringify({ id, ok: true, ...convert(request.source) })}\n`);
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      process.stdout.write(`${JSON.stringify({ id, ok: false, error: message })}\n`);
    }
  });
} else {
  // stdout is one JSON value; failures use stderr and a nonzero exit status.
  try {
    process.stdout.write(JSON.stringify(convert(readFileSync(0, 'utf8'))));
  } catch (error) {
    process.stderr.write(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
