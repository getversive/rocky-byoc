// Prepare a private, account-bound Terraform root. No login, network calls or infrastructure changes.
import { copyFileSync, existsSync, mkdirSync, readdirSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;

export function prepareCloud(env, home = homedir()) {
  const required = (name, pattern) => {
    if (!pattern.test(env[name] ?? '')) throw new Error('Set a valid ' + name);
    return env[name];
  };
  const cloud = required('ROCKY_CLOUD', /^(aws|azure|gcp)$/);
  const id = required('ROCKY_WORKSPACE_ID', /^[a-zA-Z0-9_-]{3,48}$/);
  if (id === 't_your_workspace_id') throw new Error('Copy your Workspace ID from Rocky Setup');
  const vars = { workspace_id: id };
  let provider;
  if (cloud === 'aws') {
    const account = required('AWS_ACCOUNT_ID', /^\d{12}$/);
    provider = { aws: { region: 'us-west-2', allowed_account_ids: [account] } };
    vars.create_iam_access_key = true;
  } else if (cloud === 'gcp') {
    const project = required('GCP_PROJECT', /^[a-z][a-z0-9-]{4,28}[a-z0-9]$/);
    const options = { project, region: 'us-west1' };
    provider = { google: options, 'google-beta': options };
    Object.assign(vars, { project_id: project, default_machine_type: 'n2-standard-4', create_service_account_key: true });
  } else {
    const subscription = required('ARM_SUBSCRIPTION_ID', uuid);
    provider = { azurerm: { features: [{}], subscription_id: subscription, resource_provider_registrations: 'none' } };
    vars.rocky_controller_principal_id = required('AZURE_PRINCIPAL_ID', uuid);
  }

  const dir = join(home, '.rocky-tests', id, cloud);
  const root = join(import.meta.dirname, '..');
  const src = join(existsSync(join(root, 'terraform')) ? root : join(root, 'infra'), 'terraform', cloud);
  mkdirSync(join(home, '.rocky-tests', id), { recursive: true, mode: 0o700 });
  // Fail on an existing directory, even if only part of a previous attempt succeeded.
  mkdirSync(dir, { mode: 0o700 });
  for (const name of readdirSync(src).filter(name => name.endsWith('.tf'))) {
    copyFileSync(join(src, name), join(dir, name));
  }
  const write = (name, data) => writeFileSync(join(dir, name), JSON.stringify(data, null, 2) + '\n', { mode: 0o600, flag: 'wx' });
  write('provider.tf.json', { provider });
  write('terraform.tfvars.json', vars);
  return dir;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    console.log('PASS  Prepared Terraform in ' + prepareCloud(process.env));
  } catch (error) {
    console.error('FAIL  ' + (error.code === 'EEXIST' ? 'Directory already exists. Check the saved Terraform state before resuming.' : error.message));
    process.exitCode = 2;
  }
}
