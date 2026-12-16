import { cpSync, existsSync } from 'node:fs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));

const root = resolve(here, '..');
const dist = resolve(root, 'dist');

if (!existsSync(dist)) {
  console.error('dist/ does not exist — run vite build first');
  process.exit(1);
}

cpSync(resolve(root, 'remote.html'), resolve(dist, 'remote.html'));
cpSync(resolve(root, 'js'), resolve(dist, 'js'), { recursive: true });
// The standalone remote.html must work on isolated local networks.
for (const name of ['curves', 'hashes']) {
  const source = resolve(root, 'node_modules/@noble', name);
  const destination = resolve(dist, 'js/vendor', name);
  cpSync(resolve(source, 'esm'), destination, { recursive: true });
  cpSync(resolve(source, 'LICENSE'), resolve(destination, 'LICENSE'));
}

cpSync(resolve(root, 'licenses'), resolve(dist, 'licenses'), { recursive: true });
cpSync(resolve(root, 'THIRD_PARTY_NOTICES.md'), resolve(dist, 'THIRD_PARTY_NOTICES.md'));
console.log('Copied remote.html + js/ and third-party notices to dist/');
