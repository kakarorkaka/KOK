#!/usr/bin/env node
//
// 手动发兑换码（现阶段不接支付，用它换 30 个真实付费的用户）。
//
// 用法（在 server/ 目录下，或从仓库根目录写 server/make-redeem-codes.mjs）：
//
//   node server/make-redeem-codes.mjs --count 10 --label 内测第一批
//        --chat 3000 --asr 600 --days 30
//
// 做的事：
// - 生成 N 个随机码（KOK-XXXX-XXXX-XXXX-XXXX），**只在终端打印一次**；
// - 把它们的哈希追加进 redeem-codes.json（和 server.mjs 用同一把 salt、同一种哈希）；
// - 明文码不会写进任何文件——发出去之后就没人能再找回，丢了只能重新生成。
//
// 需要和服务端相同的 salt：
//   KOK_HASH_SALT 环境变量，或使用中的 USAGE_FILE 同目录下的 ip_hash_salt 文件。
// 找不到 salt 就直接退出——绝不能自己造一把新 salt，那样生成的哈希永远对不上。
//

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';

const USAGE_FILE = process.env.USAGE_FILE || path.join(process.cwd(), 'data', 'usage.json');
const REDEEM_CODES_FILE =
  process.env.REDEEM_CODES_FILE || path.join(path.dirname(USAGE_FILE), 'redeem-codes.json');

function arg(name, fallback) {
  const index = process.argv.indexOf(`--${name}`);
  if (index === -1) return fallback;
  const value = process.argv[index + 1];
  return value === undefined ? fallback : value;
}

function intArg(name, fallback) {
  const value = Number(arg(name, ''));
  return Number.isFinite(value) && value > 0 ? Math.trunc(value) : fallback;
}

const count = Math.min(200, intArg('count', 10));
const label = arg('label', '内测');
const chatCredits = intArg('chat', 3000);
const asrCredits = intArg('asr', 600);
const proDays = intArg('days', 30);

function loadSalt() {
  if (process.env.KOK_HASH_SALT) return process.env.KOK_HASH_SALT;
  const saltFile = path.join(path.dirname(USAGE_FILE), 'ip_hash_salt');
  try {
    const existing = fs.readFileSync(saltFile, 'utf8').trim();
    if (existing) return existing;
  } catch {
    // 落到下面的报错
  }
  console.error('找不到哈希用的 salt。');
  console.error(`请确认服务端至少启动过一次（会生成 ${saltFile}），或者设置 KOK_HASH_SALT。`);
  process.exit(1);
}

const salt = loadSalt();

const hash = (value) =>
  crypto.createHash('sha256').update(`${salt}:${value}`).digest('hex').slice(0, 32);

function makeCode() {
  const raw = crypto.randomBytes(8).toString('hex').toUpperCase();
  return `KOK-${raw.slice(0, 4)}-${raw.slice(4, 8)}-${raw.slice(8, 12)}-${raw.slice(12, 16)}`;
}

let data = { codes: [] };
try {
  const parsed = JSON.parse(fs.readFileSync(REDEEM_CODES_FILE, 'utf8'));
  if (parsed && Array.isArray(parsed.codes)) data = parsed;
} catch (error) {
  if (error.code !== 'ENOENT') {
    console.error(`读取 ${REDEEM_CODES_FILE} 失败：${error.message}`);
    process.exit(1);
  }
}

const created = [];
for (let index = 0; index < count; index += 1) {
  const code = makeCode();
  const entry = {
    hash: hash(code),
    label: `${label} ${String(index + 1).padStart(2, '0')}`,
    chatCredits,
    asrCredits,
    proDays,
    usedBy: null,
    usedAt: null,
  };
  data.codes.push(entry);
  created.push({ code, entry });
}

fs.mkdirSync(path.dirname(REDEEM_CODES_FILE), { recursive: true, mode: 0o700 });
const temporary = `${REDEEM_CODES_FILE}.${process.pid}.tmp`;
fs.writeFileSync(temporary, JSON.stringify(data, null, 2), { mode: 0o600 });
fs.renameSync(temporary, REDEEM_CODES_FILE);

console.log(`\n已写入 ${REDEEM_CODES_FILE}（只存哈希）。下面这些明文码只显示这一次：\n`);
for (const { code, entry } of created) {
  console.log(`${code}    ${entry.label}   chat=${chatCredits} asr=${asrCredits} 有效 ${proDays} 天`);
}
console.log('\n把码发给用户，让他在「设置 ▸ 模型配置 ▸ KoK 内置 ▸ 兑换码」里输入。');
console.log('不要把这些明文码写进仓库、群聊记录或工单里。');
