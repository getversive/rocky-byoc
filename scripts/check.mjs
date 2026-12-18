// Standalone commands shipped in the public setup kit. No production adapters or application imports.
import { lstatSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

const [mode, arg, ...extra] = process.argv.slice(2);
const env = process.env;
const clouds = ['aws', 'gcp', 'azure', 'fly'];
function stop(message, code = 2) {
  console.error('FAIL  ' + message);
  process.exit(code);
}
function required(key) {
  if (!env[key]?.trim()) stop('Set ' + key + ' in this terminal');
  return env[key].trim();
}
function privateFile(file, label) {
  let info;
  try { info = lstatSync(file); } catch { stop('Missing ' + label); }
  if (!info.isFile() || !info.size) stop('Missing or empty ' + label);
  if (info.mode & 0o077) stop('Make ' + label + ' private with chmod 600 before retrying');
}
function selection() {
  const id = required('ROCKY_WORKSPACE_ID');
  if (!/^t_[a-zA-Z0-9_-]+$/.test(id) || id === 't_your_workspace_id') stop('Copy the actual Workspace ID from Setup');
  const provider = required('ROCKY_CLOUD');
  if (!clouds.includes(provider)) stop('Set ROCKY_CLOUD to aws, gcp, azure or fly');
  return { ROCKY_WORKSPACE_ID: id, ROCKY_CLOUD: provider };
}
function files() {
  const { ROCKY_WORKSPACE_ID: id, ROCKY_CLOUD: cloud } = selection();
  if (arg !== cloud) stop('The selected cloud does not match ROCKY_CLOUD');
  if (cloud === 'fly') {
    const app = required('FLY_APP');
    if (!/^[a-z0-9-]+$/.test(app) || app === 'your-unique-rocky-app') stop('Set FLY_APP to your dedicated app');
    privateFile(join(required('LAB'), 'fly.token'), 'fly.token');
  } else {
    const file = required('ROCKY_PROVIDER_CONFIG');
    privateFile(file, 'provider.json');
    let config;
    try { config = JSON.parse(readFileSync(file, 'utf8')); } catch { stop('Invalid provider.json'); }
    if (config?.workspace_id !== id || config.provider !== cloud || config.schema_version !== 1) stop('Wrong provider, workspace or config version');
    const targets = { aws: ['account_id', 'AWS_ACCOUNT_ID'], gcp: ['project_id', 'GCP_PROJECT'], azure: ['subscription_id', 'ARM_SUBSCRIPTION_ID'] };
    const [field, variable] = targets[cloud];
    if (config[field] !== required(variable)) stop('Check ' + variable + ' against provider.json');
    const image = { aws: 'ecr_repository', gcp: 'artifact_repository', azure: 'acr_login_server' }[cloud];
    if (!config.storage?.[image]) stop('Missing container registry in provider.json');
    if (cloud === 'aws' && !config.identity?.access_key_id) stop('Expected a controller key ID for this walkthrough');
    const credential = cloud.toUpperCase() + '_CREDENTIALS_FILE';
    privateFile(required(credential), credential);
  }
  console.log('PASS  ' + cloud + ' setup files found. Rocky will verify access when you save in Setup.');
}
async function run() {
  if (extra.length) stop('Unexpected arguments');
  if (mode === 'files') return files();
  const sandbox = mode === 'sandbox' && arg === '--run';
  if (!(mode === 'browser' && !arg) && !sandbox) stop('Use browser, files <cloud>, or sandbox --run');
  const inputs = sandbox ? { ...selection(), ROCKY_TEST_REPO: required('ROCKY_TEST_REPO') } : {};
  if (sandbox && (!/^[\w.-]+\/[\w.-]+$/.test(inputs.ROCKY_TEST_REPO) || inputs.ROCKY_TEST_REPO.startsWith('OWNER/'))) {
    stop('Set ROCKY_TEST_REPO to your actual GitHub owner and repository');
  }
  if (sandbox && env.ROCKY_URL && env.ROCKY_URL !== 'https://rocky.getversive.com') stop('This kit targets hosted Rocky. Check ROCKY_URL.');
  let browserAudit;
  try { ({ browserAudit } = await import('./audit-browser.mjs')); }
  catch { stop('Run npm ci --ignore-scripts at the root of the rocky-byoc clone'); }
  const result = await browserAudit(mode, inputs);
  console.log('PASS  ' + mode + '  ' + result);
}
run().catch(e => stop(e.message, 1));
