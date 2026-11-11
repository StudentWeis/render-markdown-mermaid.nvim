import { spawnSync } from 'node:child_process';

for (const debounce of ['0', '450']) {
  const result = spawnSync(
    process.env.NVIM || 'nvim',
    ['--headless', '-u', 'NONE', '-l', 'tests/integration.lua'],
    {
      stdio: 'inherit',
      env: { ...process.env, NVIM_TEST_DEBOUNCE: debounce },
      timeout: 20000,
    },
  );
  if (result.error) throw result.error;
  if (result.status !== 0) process.exit(result.status || 1);
}
