import { readFileSync } from 'node:fs';

export const fixture = readFileSync(new URL('./fixture/index.html', import.meta.url), 'utf8');
export const broken = fixture.replace(' * 10)', ' + 10)');
// Leave a real diff for GitHub to review on the corrected commit.
export const fixed = fixture.replace(' * 10)', ' * 10.00)');
