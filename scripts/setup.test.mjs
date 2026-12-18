import { test } from 'node:test';
import { strict as assert } from 'node:assert';
import { spawnSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

function harness(t, cloud) {
  const root = mkdtempSync(join(tmpdir(), 'rocky-wrappers-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const bin = join(root, 'scripts');
  mkdirSync(bin);
  const name = 'setup-' + cloud + '.sh';
  copyFileSync(join(import.meta.dirname, name), join(bin, name));
  const stub = (tool, code) => writeFileSync(join(bin, tool), '#!/bin/bash\nset -eu\n' + code, { mode: 0o700 });
  stub('fly', 'case "$1" in apps) exit "$CREATE_STATUS";; tokens) touch token-issued; echo fake-private-value;; esac');
  stub('terraform', 'case "$*" in *output*controller*|*output*access_key_secret*) echo fake-private-value;; *output*) echo \'{"subscription_id":"example","resource_group":"test","identity":{"role_definition_id":"test"}}\';; *apply*) touch applied;; esac');
  stub('az', 'if [[ "$1" == ad ]]; then echo fake-private-value; else echo example; fi');
  for (const tool of ['aws', 'gcloud', 'jq']) stub(tool, 'echo example');
  const args = cloud === 'fly' ? ['--app', 'rocky-test'] : ['--workspace', 't_test'];
  if (cloud === 'gcp') args.push('--project', 'rocky-test');
  const run = (flags = [], create = 0) => spawnSync('/bin/bash', [join(bin, name), '--skip-image', ...args, ...flags], {
    cwd: root, encoding: 'utf8', env: { PATH: bin + ':/bin:/usr/bin', HOME: root, CREATE_STATUS: String(create) },
  });
  return { root, run };
}

test('Fly stops before issuing credentials if app creation fails', t => {
  const { root, run } = harness(t, 'fly');
  assert.notEqual(run([], 1).status, 0);
  assert.equal(existsSync(join(root, 'token-issued')), false);
});

for (const [cloud, file] of Object.entries({ aws: 'controller.secret', gcp: 'controller.base64', azure: 'controller.json', fly: 'fly.token' })) {
  test(cloud + ' keeps credentials in private files and out of the terminal', t => {
    const { run, root } = harness(t, cloud);
    if (cloud !== 'fly') {
      const preview = run(['--plan-only']);
      assert.equal(preview.status, 0, preview.stderr);
      assert.equal(existsSync(join(root, 'applied')), false);
    }
    const result = run();
    assert.equal(result.status, 0, result.stderr);
    assert.doesNotMatch(result.stdout + result.stderr, /fake-private-value/);
    const path = join(root, 'deployments', cloud + (cloud === 'fly' ? '-rocky-test' : '-t_test'), file);
    assert.equal(statSync(path).mode & 0o077, 0);
    assert.equal(readFileSync(path, 'utf8').trim(), 'fake-private-value');
  });
}
