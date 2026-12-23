import { readFileSync } from 'node:fs';
import { relative, resolve } from 'node:path';

const files = new Map();
let lines;

for (const record of readFileSync(0, 'utf8').split(/\r?\n/)) {
  if (record.startsWith('SF:')) {
    lines = undefined;
    const path = relative(process.cwd(), resolve(record.slice(3)));
    if (path.startsWith('Sources/') && path.endsWith('.swift')) {
      if (!files.has(path)) {
        files.set(path, new Map());
      }
      lines = files.get(path);
    }
  } else if (record === 'end_of_record') {
    lines = undefined;
  } else if (lines && record.startsWith('DA:')) {
    const [, line, hits] = /^DA:([1-9]\d*),(\d+)(?:,.*)?$/.exec(record) ?? [];
    if (line === undefined) {
      throw new Error(`Invalid llvm-cov line record: ${record}`);
    }
    lines.set(line, Boolean(lines.get(line) || Number(hits) > 0));
  }
}

const sourceFiles = [...files].filter(([, lines]) => lines.size > 0);
if (sourceFiles.length === 0) {
  throw new Error('llvm-cov did not report coverage for any Swift files in Sources/');
}

const xml = ['<coverage version="1">'];
for (const [path, lines] of sourceFiles) {
  const escapedPath = path.replaceAll('&', '&amp;').replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  xml.push(`  <file path="${escapedPath}">`);
  for (const [line, covered] of lines) {
    xml.push(`    <lineToCover lineNumber="${line}" covered="${covered}"/>`);
  }
  xml.push('  </file>');
}
xml.push('</coverage>');
console.log(xml.join('\n'));
