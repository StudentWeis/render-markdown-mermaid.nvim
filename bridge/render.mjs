import { readFileSync } from 'node:fs';
import { render } from 'lovely-mermaid';

// stdout is one JSON value; failures use stderr and a nonzero exit status.
try {
  const diagram = render(readFileSync(0, 'utf8'));
  if (!diagram) throw new Error('Unsupported Mermaid diagram');
  process.stdout.write(
    JSON.stringify({
      lines: diagram.plain,
      warnings: diagram.warnings,
    }),
  );
} catch (error) {
  process.stderr.write(error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
}
