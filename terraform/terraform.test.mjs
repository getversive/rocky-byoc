/**
 * Structural, security-invariant, and shell-syntax validation for Rocky's BYOC Terraform modules
 * (terraform/{aws,gcp,azure,shared}). Runs under `node --test` with zero external dependencies.
 */
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { describe, it } from 'node:test';

const ROOT = import.meta.dirname;
const CLOUDS = ['aws', 'gcp', 'azure'];
const REQUIRED_FILES = ['versions.tf', 'variables.tf', 'network.tf', 'storage.tf', 'iam.tf', 'outputs.tf', 'examples/basic/main.tf'];

function listTfFiles(dir) {
  const out = [];
  for (const entry of readdirSync(dir)) {
    const full = join(dir, entry);
    const st = statSync(full);
    if (st.isDirectory()) out.push(...listTfFiles(full));
    else if (entry.endsWith('.tf')) out.push(full);
  }
  return out.sort();
}

/** Verify balanced `{}` and `[]` in an HCL file (respecting `#` / `//` comments and quoted strings). */
function assertBalancedHcl(file, src) {
  let brace = 0;
  let bracket = 0;
  let inStr = false;
  let inLineComment = false;
  let inBlockComment = false;

  for (let i = 0; i < src.length; i++) {
    const ch = src[i];
    const next = src[i + 1];

    if (inLineComment) {
      if (ch === '\n') inLineComment = false;
      continue;
    }
    if (inBlockComment) {
      if (ch === '*' && next === '/') {
        inBlockComment = false;
        i++;
      }
      continue;
    }
    if (inStr) {
      if (ch === '\\') {
        i++;
        continue;
      }
      if (ch === '"') inStr = false;
      continue;
    }

    if (ch === '#' || (ch === '/' && next === '/')) {
      inLineComment = true;
      continue;
    }
    if (ch === '/' && next === '*') {
      inBlockComment = true;
      i++;
      continue;
    }
    if (ch === '"') {
      inStr = true;
      continue;
    }
    if (ch === '{') brace++;
    else if (ch === '}') brace--;
    else if (ch === '[') bracket++;
    else if (ch === ']') bracket--;

    assert.ok(brace >= 0, `${file}: unmatched closing brace '}'`);
    assert.ok(bracket >= 0, `${file}: unmatched closing bracket ']'`);
  }

  assert.equal(inStr, false, `${file}: unterminated string literal`);
  assert.equal(brace, 0, `${file}: unbalanced braces ({} delta = ${brace})`);
  assert.equal(bracket, 0, `${file}: unbalanced brackets ([] delta = ${bracket})`);
}

describe('Rocky BYOC Terraform modules', () => {
  for (const cloud of CLOUDS) {
    describe(`${cloud} module`, () => {
      const dir = join(ROOT, cloud);

      it('contains all required Terraform files with balanced HCL syntax', () => {
        for (const rel of REQUIRED_FILES) {
          const full = join(dir, rel);
          const content = readFileSync(full, 'utf8');
          assert.ok(content.trim().length > 0, `${cloud}/${rel} must not be empty`);
          assertBalancedHcl(`${cloud}/${rel}`, content);
        }
        for (const tf of listTfFiles(dir)) {
          assertBalancedHcl(tf, readFileSync(tf, 'utf8'));
        }
      });

      it('declares Terraform >= 1.6, workspace_id variable, and standardized rocky_provider_config output', () => {
        const versions = readFileSync(join(dir, 'versions.tf'), 'utf8');
        assert.match(versions, /required_version\s*=\s*">=\s*1\.6/);

        const variables = readFileSync(join(dir, 'variables.tf'), 'utf8');
        assert.match(variables, /variable\s+"workspace_id"/);

        const outputs = readFileSync(join(dir, 'outputs.tf'), 'utf8');
        assert.match(outputs, /output\s+"rocky_provider_config"/);
        assert.match(outputs, new RegExp(`provider\\s*=\\s*"${cloud}"`));
        for (const key of ['schema_version', 'workspace_id', 'network', 'compute', 'storage', 'identity', 'tags']) {
          assert.match(outputs, new RegExp(`\\b${key}\\s*=`), `${cloud}/outputs.tf missing '${key}'`);
        }
      });

      it('never opens public SSH port 22 inbound', () => {
        const net = readFileSync(join(dir, 'network.tf'), 'utf8');
        assert.doesNotMatch(net, /from_port\s*=\s*22\b/);
        assert.doesNotMatch(net, /destination_port_range\s*=\s*"22"/);
        assert.doesNotMatch(net, /ports\s*=\s*\[[^\]]*"22"/);
      });
    });
  }

  it('enforces AWS IMDSv2 hop-limit 1, KMS rotation, ExternalId trust, and resource-tag IAM scoping', () => {
    const storage = readFileSync(join(ROOT, 'aws/storage.tf'), 'utf8');
    const iam = readFileSync(join(ROOT, 'aws/iam.tf'), 'utf8');
    assert.match(storage, /http_tokens\s*=\s*"required"/);
    assert.match(storage, /http_put_response_hop_limit\s*=\s*1/);
    assert.match(storage, /associate_public_ip_address\s*=\s*false/);
    assert.match(storage, /enable_key_rotation\s*=\s*true/);
    assert.match(iam, /sts:ExternalId"\s+values\s*=\s*\[var.workspace_id\]/);
    assert.equal(iam.match(/ec2:CreateTags/g)?.length, 1);
    assert.match(iam.split('ec2:CreateTags')[1].split('statement {')[0], /ec2:CreateAction/);
    assert.match(iam, /aws:ResourceTag\/rocky:managed/);
    assert.match(iam, /ssm:resourceTag\/rocky:managed/);
  });

  it('enforces GCP zero-ingress firewall, private Google access, KMS rotation, and dedicated VM service account', () => {
    const net = readFileSync(join(ROOT, 'gcp/network.tf'), 'utf8');
    const storage = readFileSync(join(ROOT, 'gcp/storage.tf'), 'utf8');
    const outputs = readFileSync(join(ROOT, 'gcp/outputs.tf'), 'utf8');
    const iam = readFileSync(join(ROOT, 'gcp/iam.tf'), 'utf8');
    assert.doesNotMatch(iam.split('resource "google_project_iam_custom_role" "rocky_lifecycle"')[0], /compute\.\w+\.delete/);
    for (const prefix of ['instances/rocky-vm-', 'disks/rocky-d-', 'snapshots/rocky-snap-']) assert.ok(iam.includes(prefix));
    assert.match(storage, /google_project_service_identity.registry.email/);
    assert.match(storage, /depends_on\s*=\s*\[google_kms_crypto_key_iam_member.registry_service_agent\]/);
    assert.match(net, /deny_all_ingress/);
    assert.match(net, /private_ip_google_access\s*=\s*true/);
    assert.match(storage, /rotation_period\s*=/);
    assert.match(outputs, /shielded_vm_required\s*=\s*true/);
    assert.match(outputs, /block_project_ssh_keys\s*=\s*true/);
  });

  it('enforces Azure dedicated Resource Group scope, DenyAllInbound, DenyVnetLateralOutbound, and ACR admin disabled', () => {
    const net = readFileSync(join(ROOT, 'azure/network.tf'), 'utf8');
    const storage = readFileSync(join(ROOT, 'azure/storage.tf'), 'utf8');
    const iam = readFileSync(join(ROOT, 'azure/iam.tf'), 'utf8');
    assert.match(net, /DenyAllInbound/);
    assert.match(net, /DenyVnetLateralOutbound/);
    assert.match(storage, /admin_enabled\s*=\s*false/);
    assert.match(iam, /scope\s*=\s*azurerm_resource_group\.sandbox\.id/);
    assert.match(iam, /runCommand\/action/);
  });

  it('renders shared cloud-init template into valid bash that blocks cloud IMDS endpoints', () => {
    const tpl = readFileSync(join(ROOT, 'shared/cloud-init.sh.tftpl'), 'utf8');
    assert.match(tpl, /169\.254\.169\.254\/32 -j DROP/);
    assert.match(tpl, /169\.254\.170\.2\/32 -j DROP/);
    assert.match(tpl, /fd00:ec2::254\/128 -j DROP/);
    assert.match(tpl, /DOCKER-USER/);

    // Substitute Terraform template placeholders and verify rendered shell syntax via `bash -n`.
    const rendered = tpl
      .replace(/%\{ for [^}]*\}[\s\S]*?%\{ endfor ~\}/g, "printf '%s' 'dGVzdA==' | base64 -d > '/etc/rocky/runner.env'\nchmod 0600 '/etc/rocky/runner.env'\n")
      .replace(/\$\$\{/g, '${')
      .replace(/\$\{rocky_mode\}/g, 'run')
      .replace(/\$\{sandbox_image\}/g, 'registry.example.com/rocky:latest')
      .replace(/\$\{data_device\}/g, '/dev/nvme1n1')
      .replace(/\$\{worker_url\}/g, 'https://rocky.getversive.com')
      .replace(/\$\{egress_required\}/g, '1');

    execFileSync('bash', ['-n'], { input: rendered, stdio: ['pipe', 'pipe', 'pipe'] });
  });
});
