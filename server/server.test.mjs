//
// server.test.mjs
// node --test server/server.test.mjs
//
// 内置服务「额度 / 兑换码 / 失败退还」的端到端测试。
//
// 起一个假的上游 + 一个真的 server.mjs 子进程（随机端口、临时数据目录），
// 用真实的 HTTP 请求验证：
//   1. 免费用户的三层日限额照旧
//   2. 兑换码把账号切成 Pro，额度按「本月 credits」扣，不再占日限额
//   3. 兑换码只能用一次；无效码明确报错
//   4. 上游失败 / 超时 / 没返回内容时，预扣的那一次要退回去
//
// 不会连外网，也不会碰真实的数据目录。
//

import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const SERVER = path.join(__dirname, 'server.mjs');
const SALT = 'test-salt-for-kok-relay';
const CODE = 'KOK-PRO-TEST-0001';

const hash = (value) =>
  crypto.createHash('sha256').update(`${SALT}:${value}`).digest('hex').slice(0, 32);

let tempDir;
let upstream;
let upstreamMode = 'ok';
let upstreamHits = 0;
let upstreamPort;
let port;
let child;

function listen(server) {
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve(server.address().port));
  });
}

async function waitForServer(url, timeoutMs = 8000) {
  const started = Date.now();
  while (Date.now() - started < timeoutMs) {
    try {
      const response = await fetch(url);
      if (response.ok) return;
    } catch {
      // 还没起来
    }
    await new Promise((r) => setTimeout(r, 60));
  }
  throw new Error('server did not start in time');
}

const base = () => `http://127.0.0.1:${port}`;
const INSTALL_A = '11111111-1111-4111-8111-111111111111';
const INSTALL_B = '22222222-2222-4222-8222-222222222222';

async function chat(installId) {
  return fetch(`${base()}/v1/chat/completions`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${installId}` },
    body: JSON.stringify({
      model: 'kok-flash',
      stream: false,
      messages: [{ role: 'user', content: 'ping' }],
    }),
  });
}

async function usage(installId) {
  const response = await fetch(`${base()}/v1/usage`, {
    headers: { Authorization: `Bearer ${installId}` },
  });
  assert.equal(response.status, 200);
  return response.json();
}

async function redeem(installId, code) {
  return fetch(`${base()}/v1/redeem`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${installId}` },
    body: JSON.stringify({ code }),
  });
}

function writeCodesFile(codes) {
  fs.writeFileSync(path.join(tempDir, 'redeem-codes.json'), JSON.stringify({ codes }), 'utf8');
}

before(async () => {
  tempDir = fs.mkdtempSync(path.join(os.tmpdir(), 'kok-server-test-'));

  upstream = http.createServer((req, res) => {
    upstreamHits += 1;
    req.resume();
    req.on('end', () => {
      if (upstreamMode === 'fail') {
        res.writeHead(500, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: { message: 'boom' } }));
        return;
      }
      if (upstreamMode === 'empty') {
        res.writeHead(200, { 'Content-Type': 'text/event-stream' });
        res.end();
        return;
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({
        id: 'chatcmpl-test',
        object: 'chat.completion',
        choices: [{ index: 0, message: { role: 'assistant', content: 'pong' }, finish_reason: 'stop' }],
        usage: { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 },
      }));
    });
  });
  upstreamPort = await listen(upstream);

  const env = {
    ...process.env,
    PORT: '0',
    HOST: '127.0.0.1',
    UPSTREAM_URL: `http://127.0.0.1:${upstreamPort}/v1/chat/completions`,
    UPSTREAM_API_KEY: 'test-upstream-key',
    UPSTREAM_MODEL: 'test-model',
    USAGE_FILE: path.join(tempDir, 'usage.json'),
    ACCOUNTS_FILE: path.join(tempDir, 'accounts.json'),
    REDEEM_CODES_FILE: path.join(tempDir, 'redeem-codes.json'),
    KOK_HASH_SALT: SALT,
    DAILY_LIMIT_INSTALL: '2',
    DAILY_LIMIT_IP: '0',
    DAILY_LIMIT_GLOBAL: '0',
    ASR_DAILY_LIMIT_INSTALL: '1',
    ASR_DAILY_LIMIT_IP: '0',
    ASR_DAILY_LIMIT_GLOBAL: '0',
    MONTHLY_PRO_CHAT_CREDITS: '5',
    MONTHLY_PRO_ASR_CREDITS: '2',
    TENCENT_ASR_APPID: 'test-appid',
    TENCENT_ASR_SECRET_ID: 'test-secret-id',
    TENCENT_ASR_SECRET_KEY: 'test-secret-key',
  };

  // PORT=0 让系统挑端口；从子进程的启动日志里读出来
  child = spawn(process.execPath, [SERVER], { env, stdio: ['ignore', 'pipe', 'pipe'] });
  const listeningPort = await new Promise((resolve, reject) => {
    let buffer = '';
    const timer = setTimeout(() => reject(new Error(`server did not print a port:\n${buffer}`)), 8000);
    child.stdout.on('data', (chunk) => {
      buffer += chunk.toString();
      const match = buffer.match(/listening on http:\/\/[^:]+:(\d+)/);
      if (match) {
        clearTimeout(timer);
        resolve(Number(match[1]));
      }
    });
    child.stderr.on('data', (chunk) => { buffer += chunk.toString(); });
  });
  port = listeningPort;
  await waitForServer(`${base()}/healthz`);
});

after(() => {
  child?.kill('SIGTERM');
  upstream?.close();
  try { fs.rmSync(tempDir, { recursive: true, force: true }); } catch {}
});

test('usage 能读到 free 计划和每日限额', async () => {
  const body = await usage(INSTALL_A);
  assert.equal(body.plan, 'free');
  assert.equal(body.install.limit, 2);
  assert.ok(body.credits);
});

test('免费用户：用完每日限额后返回 429', async () => {
  upstreamMode = 'ok';
  assert.equal((await chat(INSTALL_A)).status, 200);
  assert.equal((await chat(INSTALL_A)).status, 200);
  const blocked = await chat(INSTALL_A);
  assert.equal(blocked.status, 429);
  const body = await blocked.json();
  assert.match(body.error.message, /额度|quota|用完/i);
});

test('上游失败时把预扣的一次退回来', async () => {
  // 换一个全新的安装 ID，这样每天 2 次的限额是满的
  const id = '33333333-3333-4333-8333-333333333333';
  upstreamMode = 'fail';
  const failed = await chat(id);
  assert.ok(failed.status >= 500 && failed.status < 600, `unexpected status ${failed.status}`);

  const afterFail = await usage(id);
  assert.equal(afterFail.install.used, 0, '失败不该扣额度');

  // 退回来的这次应该还能用
  upstreamMode = 'ok';
  assert.equal((await chat(id)).status, 200);
});

test('兑换码：开通 Pro、扣本月 credits、不再占日限额', async () => {
  const id = INSTALL_B;
  const codeHash = hash(CODE);
  writeCodesFile([
    { hash: codeHash, label: '内测 01', chatCredits: 10, asrCredits: 3, proDays: 30, usedBy: null, usedAt: null },
  ]);

  const response = await redeem(id, CODE.toLowerCase());
  assert.equal(response.status, 200, '兑换码应该大小写不敏感');
  const body = await response.json();
  assert.equal(body.ok, true);
  assert.equal(body.plan, 'pro');
  assert.equal(body.credits.chat.remaining, 10);

  const afterRedeem = await usage(id);
  assert.equal(afterRedeem.plan, 'pro');
  assert.equal(afterRedeem.credits.chat.remaining, 10);

  // 连续发 3 次：免费用户每天只能 2 次，Pro 不受这个限制
  for (let i = 0; i < 3; i++) {
    assert.equal((await chat(id)).status, 200, `第 ${i + 1} 次不该被限额拦住`);
  }
  assert.equal((await usage(id)).credits.chat.remaining, 7);
});

test('兑换码只能用一次；无效码明确报错', async () => {
  const reused = await redeem(INSTALL_A, CODE);
  assert.equal(reused.status, 409);
  assert.match((await reused.json()).error.message, /已经|used|使用过/i);

  const invalid = await redeem(INSTALL_A, 'NOT-A-REAL-CODE-9999');
  assert.equal(invalid.status, 404);
  assert.match((await invalid.json()).error.message, /无效|invalid/i);
});

test('Pro 的 credits 用完后返回 429，且说清是本月额度', async () => {
  const id = '44444444-4444-4444-8444-444444444444';
  const code = 'KOK-PRO-TEST-0002';
  writeCodesFile([
    { hash: hash(CODE), label: '内测 01', chatCredits: 10, asrCredits: 3, proDays: 30, usedBy: hash(INSTALL_B), usedAt: new Date().toISOString() },
    { hash: hash(code), label: '内测 02', chatCredits: 1, asrCredits: 1, proDays: 30, usedBy: null, usedAt: null },
  ]);
  assert.equal((await redeem(id, code)).status, 200);

  assert.equal((await chat(id)).status, 200);
  const blocked = await chat(id);
  assert.equal(blocked.status, 429);
  assert.match((await blocked.json()).error.message, /本月|额度/);
});

test('Pro 的请求失败也会退还 credits', async () => {
  const id = '55555555-5555-4555-8555-555555555555';
  const code = 'KOK-PRO-TEST-0003';
  writeCodesFile([
    { hash: hash(code), label: '内测 03', chatCredits: 2, asrCredits: 1, proDays: 30, usedBy: null, usedAt: null },
  ]);
  assert.equal((await redeem(id, code)).status, 200);

  upstreamMode = 'fail';
  const failed = await chat(id);
  assert.ok(failed.status >= 500);
  assert.equal((await usage(id)).credits.chat.remaining, 2, '上游失败不该扣 credits');

  upstreamMode = 'ok';
  assert.equal((await chat(id)).status, 200);
  assert.equal((await usage(id)).credits.chat.remaining, 1);
});

test('Pro 的语音识别额度：签一次名扣一次', async () => {
  const id = '66666666-6666-4666-8666-666666666666';
  const code = 'KOK-PRO-TEST-0004';
  writeCodesFile([
    { hash: hash(code), label: '内测 04', chatCredits: 2, asrCredits: 2, proDays: 30, usedBy: null, usedAt: null },
  ]);
  assert.equal((await redeem(id, code)).status, 200);

  const sign = () => fetch(`${base()}/v1/asr/hy/sign`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${id}` },
    body: JSON.stringify({ voice_id: id }),
  });

  assert.equal((await sign()).status, 200);
  assert.equal((await sign()).status, 200);
  assert.equal((await sign()).status, 429);
});
