import { chromium } from 'playwright-core';
import { setTimeout as pause } from 'node:timers/promises';
import { fixture, broken, fixed } from './demo-versions.mjs';

export function checkTarget(target, inputs) {
  if (!target.workspace) throw new Error('Deploy the updated Rocky console first. Missing workspace marker.');
  if (target.workspace !== inputs.ROCKY_WORKSPACE_ID || target.provider !== inputs.ROCKY_CLOUD ||
      target.repo !== inputs.ROCKY_TEST_REPO) throw new Error('Workspace, cloud or repository differs from the selected test settings');
  if (target.managed !== 'false' || target.filter !== 'true') throw new Error('Select your own cloud and require outbound filtering first');
  if (target.imageReady !== 'true') throw new Error('Wait for a ready image under Setup → Sandboxes');
  if (!/^-?\d+$/.test(target.credits)) throw new Error('Missing starting balance');
}

export function verdict(result, id) {
  if (result.run !== id) throw new Error('Unexpected check ID. Inspect the new run in Rocky.');
  if (result.verdict === 'running') return false;
  if (result.verdict !== 'passed' || result.stack !== 'passed' || result.appOk !== 'true' || !(Number(result.checks) > 0)) {
    throw new Error('Sandbox did not pass both stack_up and app checks. Inspect the run link above.');
  }
  return true;
}

async function sandbox(page, origin, inputs) {
  const panel = page.locator('#sandboxes');
  const read = locator => locator.evaluate(element => ({ ...element.dataset }));
  const start = await read(panel);
  checkTarget(start, inputs);
  const block = page.locator('#sandbox-check');
  const previous = await read(block);
  if (previous.verdict === 'running') throw new Error('A sandbox check is already running. Wait for completion.');
  const profile = block.locator('input[name=profile]');
  if (await profile.count() !== 1 || await profile.inputValue() !== 'smoke') throw new Error('Use the smoke profile as default and sign in as an owner or admin');
  const button = block.getByRole('button', { name: 'Check the sandbox', exact: true });
  await button.click();
  const id = new URL(page.url()).searchParams.get('checkRun');
  if (!id || id === previous.run) throw new Error('No new check ID. Inspect Setup before retrying.');
  console.log('RUN   ' + origin + '/console/runs/' + encodeURIComponent(id));
  for (let i = 0; i < 120; i++) {
    const current = await read(panel);
    checkTarget(current, inputs);
    const done = verdict(await read(block), id);
    if (done) {
      if (current.credits !== start.credits) throw new Error('Rocky credit balance changed during this check. Inspect the ledger.');
      console.log('SKIP  Verify cloud cleanup and actual filter state in the provider and run log.');
      return id;
    }
    await pause(10_000);
    await page.reload({ waitUntil: 'domcontentloaded' });
  }
  throw new Error('Timed out after 20 minutes. The run may still be active.');
}

async function checkChecklist(browser) {
  const page = await browser.newPage({ viewport: { width: 390, height: 844 } });
  page.setDefaultTimeout(5000);
  // Intercept copy inside this temporary page to leave the user's clipboard alone.
  await page.addInitScript(() => {
    Object.defineProperty(navigator, 'clipboard', { value: { writeText: async text => { window.copied = text; } } });
  });
  await page.goto(new URL('../docs/BYOC-TESTING-GUIDE.html', import.meta.url).href);
  await page.locator('#varWorkspace').fill('t_checklist');
  for (const provider of ['aws', 'gcp', 'azure', 'fly', 'byok']) {
    await page.locator('[data-filter=' + provider + ']').click();
    const code = (await page.locator('pre').allTextContents()).join('\n');
    const cloud = provider !== 'byok';
    if (cloud !== code.includes('t_checklist') || cloud !== code.includes('node scripts/check.mjs sandbox --run') ||
        (cloud ? !code.includes('node scripts/check.mjs files ' + provider) : !(await page.locator('body').innerText()).includes('Test and add'))) {
      throw new Error('Incorrect checklist instructions for ' + provider);
    }
    if (await page.evaluate(() => document.documentElement.scrollWidth > innerWidth)) throw new Error('Mobile checklist layout overflow');
  }
  await page.locator('[data-filter=fly]').click();
  const first = page.locator('.code-wrap').first();
  await first.locator('button').click();
  if (await page.evaluate(() => window.copied) !== await first.locator('pre').textContent()) throw new Error('Checklist copy mismatch');
  await page.locator('.card-check').first().check();
  await page.reload();
  await page.locator('[data-filter=fly]').click();
  if (!await page.locator('.card-check').first().isChecked()) throw new Error('Checklist progress was lost');
}

export async function browserAudit(mode, inputs, address = 'https://rocky.getversive.com') {
  let browser;
  try {
    const allowed = ['PATH', 'HOME', 'USER', 'TMPDIR', 'TEMP', 'LANG', 'DISPLAY', 'XAUTHORITY', 'SystemRoot', 'LOCALAPPDATA', 'PROGRAMFILES'];
    const env = Object.fromEntries(allowed.filter(key => process.env[key]).map(key => [key, process.env[key]]));
    browser = await chromium.launch({ channel: 'chrome', headless: mode === 'browser', env });
  } catch {
    throw new Error('Unable to launch Google Chrome. Install Chrome and allow local browser automation.');
  }
  try {
    if (mode === 'browser') {
      for (const [html, total] of [[fixture, '$30'], [broken, '$13'], [fixed, '$30']]) {
        const page = await browser.newPage();
        await page.setContent(html);
        await page.locator('#count').fill('3');
        await page.locator('#quote').click();
        if (await page.locator('#total').textContent() !== total) throw new Error('Incorrect fixture result, expected ' + total);
        await page.close();
      }
      await checkChecklist(browser);
      return '$30 → $13 → $30 and provider checklist';
    }
    const { origin, protocol, hostname } = new URL(address);
    if (protocol !== 'https:' && !['localhost', '127.0.0.1'].includes(hostname)) throw new Error('Use an HTTPS Rocky origin');
    const page = await browser.newPage();
    console.log('Sign in to ' + origin + ' in the temporary Chrome window. Open the test workspace and its Setup page within five minutes.');
    await page.goto(origin + '/console/setup', { waitUntil: 'domcontentloaded' });
    await page.locator('#sandboxes').waitFor({ state: 'attached', timeout: 300_000 });
    if (new URL(page.url()).origin !== origin) throw new Error('Unexpected sign-in destination');
    if (mode === 'sandbox') return await sandbox(page, origin, inputs);
    await page.goto(origin + '/console/setup/agent');
    const target = page.locator('#test-credentials');
    if (await target.count() !== 1 || await target.getAttribute('data-workspace') !== inputs.ROCKY_WORKSPACE_ID) {
      throw new Error('Check the workspace ID, admin role and console deployment.');
    }
    await page.getByRole('button', { name: 'Test stored credentials', exact: true }).click();
    const ok = new URL(page.url()).searchParams.get('ok');
    if (!ok?.startsWith('Verified:')) throw new Error('Stored key check failed or no eligible credentials. Inspect Models & engine.');
    return ok;
  } finally {
    await browser.close();
  }
}
