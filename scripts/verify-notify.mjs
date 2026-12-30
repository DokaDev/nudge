// Live macOS smoke test: starts a separate app/port and shows clearly labelled alerts.
// Run after swift build -c release. No dependencies beyond Node.js.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { copyFile, mkdtemp, rm } from 'node:fs/promises';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const reservation = createServer();
reservation.listen(0, '127.0.0.1');
await once(reservation, 'listening');
const port = reservation.address().port;
await new Promise(resolve => reservation.close(resolve));
const root = new URL('../', import.meta.url);
// A throwaway icon folder, so the check does not depend on the icons installed on this Mac.
const icons = await mkdtemp(join(tmpdir(), 'nudge-verify-icons-'));
await copyFile(new URL('Support/AppIcon-1024.png', root), join(icons, 'verify-icon.png'));
const app = spawn(fileURLToPath(new URL('.build/release/Nudge', root)), [], {
  env: { ...process.env, NUDGE_PORT: String(port), NUDGE_ICONS_DIR: icons },
  stdio: ['ignore', 'pipe', 'pipe'],
});
let output = '';
app.stdout.on('data', chunk => { output = (output + chunk).slice(-12000); });
app.stderr.on('data', chunk => { output = (output + chunk).slice(-12000); });
const base = `http://127.0.0.1:${port}`;
async function post(body, expectedStatus = 200) {
  const response = await fetch(`${base}/notify`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ title: 'Nudge · behaviour check', source: 'Nudge API test', ...body }),
    signal: AbortSignal.timeout(5000),
  });
  const result = await response.json();
  assert.equal(response.status, expectedStatus, JSON.stringify(result));
  return result;
}
const both = { styles: ['banner', 'cursor'], durationMs: 650, key: 'verify:both' };

try {
  let health;
  for (let i = 0; i < 100; i++) {
    if (app.exitCode !== null || app.signalCode !== null) throw new Error('Test app exited');
    try {
      health = await (await fetch(`${base}/health`, { signal: AbortSignal.timeout(500) })).json();
      break;
    } catch { await delay(100); }
  }
  assert.equal(health?.version, '0.3.0');
  assert.deepEqual(health?.capabilities, ['questions', 'order', 'group', 'missed']);
  const first = await post(both);
  assert.deepEqual(first.results.map(x => [x.style, x.status]), [['banner', 'shown'], ['cursor', 'shown']]);
  await delay(1000);
  const second = await post(both);
  assert(second.results.every((x, i) => x.status === 'shown' && x.id !== first.results[i].id));
  await delay(1000);
  console.log('PASS: one request shows both; custom duration expires both');

  const custom = await post({ ...both, icon: 'verify-icon', key: 'verify:icon', body: 'User icon check' });
  assert.deepEqual(custom.results.map(x => [x.style, x.status]), [['banner', 'shown'], ['cursor', 'shown']]);
  assert.equal(custom.warning, undefined);
  await delay(1000);
  console.log('PASS: user icon accepted for banner and cursor');

  const missing = await post({ ...both, icon: 'verify-missing', key: 'verify:missing', body: 'Fallback icon check' });
  assert.deepEqual(missing.results.map(x => [x.style, x.status]), [['banner', 'shown'], ['cursor', 'shown']]);
  assert.equal(missing.warning, "unknown icon 'verify-missing', used 'nudge'");
  await delay(1000);
  console.log('PASS: unknown icon falls back to nudge with a warning');

  await post({ styles: ['banner', 'cursor'], durationMs: 0 }, 400);
  await post({ styles: ['banner', 'cursor'], durationMs: true }, 400);
  await post({ style: 'banner', styles: ['cursor'] }, 400);
  const legacy = await post({ style: 'banner', durationMs: 100 });
  assert.equal(legacy.status, 'shown');
  assert.equal(legacy.style, 'banner');
  assert.equal(legacy.results, undefined);
  await delay(400);
  console.log('PASS: rejected requests have no partial delivery; legacy response retained');

  const sticky = { title: 'Nudge · persistent banner check', body: 'Cleared automatically when the test finishes.',
    styles: ['banner'], durationMs: 0, key: 'verify:sticky' };
  const initial = (await post(sticky)).results[0];
  assert.equal(initial.status, 'shown');
  assert.equal(initial.placement, 'decide');
  await delay(10_500); // Longer than the default info banner's 10 seconds.
  const manualClose = output.includes(`Banner closed: ${initial.id.toUpperCase()} (`);
  assert(!output.includes(`Banner left: ${initial.id.toUpperCase()} (timeout)`), 'Persistent banner must never expire');
  const updated = (await post(sticky)).results[0];
  if (manualClose) {
    // A person can close the visible smoke-test banner. This verifies manual dismissal;
    // a new request with the same key must then start a new lifetime.
    assert.equal(updated.status, 'shown');
    assert.notEqual(updated.id, initial.id);
    console.log('PASS: persistent banner manually dismissed without a timeout; same key can show again');
  } else {
    assert.equal(updated.status, 'merged');
    assert.equal(updated.id, initial.id);
    console.log('PASS: persistent banner survives beyond default timeout');
  }
  // 2026-12-23: persistent banners stand in the top area, so a timed banner goes straight to the front of the feed without waiting.
  const next = { style: 'banner', durationMs: 2000, key: 'verify:queued' };
  const queued = await post(next);
  assert.equal(queued.status, 'shown');
  assert.equal(queued.placement, 'feed');
  assert.equal((await post({ style: 'cursor', durationMs: 100 })).status, 'shown');
  assert.equal((await post({ ...sticky, durationMs: 100 })).results[0].status, 'merged');
  await delay(500);
  const advanced = await post({ ...next, durationMs: 100 });
  assert.equal(advanced.status, 'merged');
  assert.equal(advanced.id, queued.id);
  assert.equal(advanced.pending, 0); // The 100ms card moved from the top area to the feed has finished; only this card is left.
  await delay(500);
  assert((await post({ ...both, durationMs: 100 })).results.every(x => x.status === 'shown'));
  await delay(500);
  console.log('PASS: persistent banner does not block the feed; finite update moves it to the feed');
} catch (error) {
  console.error(output);
  throw error;
} finally {
  if (app.exitCode === null && app.signalCode === null) {
    const exited = once(app, 'exit');
    app.kill('SIGTERM');
    await exited;
  }
  await rm(icons, { recursive: true, force: true });
}
