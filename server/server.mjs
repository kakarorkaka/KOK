#!/usr/bin/env node
//
// KoK 内置服务中转。
//
// 只用 Node 自带模块，不依赖数据库或第三方包；一个进程负责：
// - 把 OpenAI 兼容的 /v1/chat/completions 转发到上游（默认 DeepSeek）
// - 用「安装 UUID + IP」做每日次数限额
// - 流式响应原样转发，不缓存请求正文、不记录正文
//
// 部署在 Nginx 后面时，只监听 127.0.0.1；Nginx 负责 HTTPS、请求体上限和访问日志。
//

import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { once } from 'node:events';

const PORT = intEnv('PORT', 8787);
const HOST = process.env.HOST || '127.0.0.1';

const UPSTREAM_URL = process.env.UPSTREAM_URL || 'https://api.deepseek.com/v1/chat/completions';
const UPSTREAM_API_KEY = process.env.UPSTREAM_API_KEY || '';
const UPSTREAM_MODEL = process.env.UPSTREAM_MODEL || 'deepseek-flash';

const PUBLIC_MODEL_ID = process.env.PUBLIC_MODEL_ID || 'kok-flash';
const DAILY_LIMIT_INSTALL = intEnv('DAILY_LIMIT_INSTALL', 50);
const DAILY_LIMIT_IP = intEnv('DAILY_LIMIT_IP', 150);
const DAILY_LIMIT_GLOBAL = intEnv('DAILY_LIMIT_GLOBAL', 2000);

// 混元 ASR：服务器只负责给客户端签一个短时有效的 WebSocket URL，
// 音频仍由客户端直连腾讯云，不经过这台服务器。
const TENCENT_ASR_APPID = process.env.TENCENT_ASR_APPID || '';
const TENCENT_ASR_SECRET_ID = process.env.TENCENT_ASR_SECRET_ID || '';
const TENCENT_ASR_SECRET_KEY = process.env.TENCENT_ASR_SECRET_KEY || '';
const ASR_ENGINE = 'Hy-ASR';
// 腾讯云在 2026-12-14 把混元引擎从 Hy-ASR-3.0-preview 改名为 Hy-ASR。
// 迁移期间账号可能只认其中一个名字，所以允许客户端在白名单里指定引擎名重试。
const ASR_ENGINE_ALLOWLIST = new Set(['Hy-ASR', 'Hy-ASR-3.0-preview']);
const ASR_HOST = 'asr.cloud.tencent.com';
const ASR_CONFIGURED = Boolean(TENCENT_ASR_APPID && TENCENT_ASR_SECRET_ID && TENCENT_ASR_SECRET_KEY);
const ASR_DAILY_LIMIT_INSTALL = intEnv('ASR_DAILY_LIMIT_INSTALL', 30);
const ASR_DAILY_LIMIT_IP = intEnv('ASR_DAILY_LIMIT_IP', 60);
const ASR_DAILY_LIMIT_GLOBAL = intEnv('ASR_DAILY_LIMIT_GLOBAL', 500);
const ASR_URL_TTL_SECONDS = Math.max(60, intEnv('ASR_URL_TTL_SECONDS', 300));

const MAX_BODY_BYTES = intEnv('MAX_BODY_BYTES', 2 * 1024 * 1024);
const MAX_OUTPUT_TOKENS = intEnv('MAX_OUTPUT_TOKENS', 2048);
const UPSTREAM_TIMEOUT_MS = intEnv('UPSTREAM_TIMEOUT_MS', 300_000);

const QUOTA_TIMEZONE = process.env.QUOTA_TIMEZONE || 'Asia/Shanghai';
const USAGE_FILE = process.env.USAGE_FILE || path.join(process.cwd(), 'data', 'usage.json');
const TRUST_PROXY = process.env.TRUST_PROXY !== '0';
const LOG_REQUESTS = process.env.LOG_REQUESTS === '1';

const INSTALL_ID_PATTERN =
  /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/;

// MARK: - 额度（credits）
//
// 免费用户仍然走上面的「三层日限额」。
// 拿到兑换码的 Pro 用户改走「本月额度」：不占日限额，扣完为止，下个月自动重置。
// 账号只按「哈希后的安装 ID」记，文件里没有任何明文标识，更没有任何正文。

const MONTHLY_PRO_CHAT_CREDITS = intEnv('MONTHLY_PRO_CHAT_CREDITS', 3000);
const MONTHLY_PRO_ASR_CREDITS = intEnv('MONTHLY_PRO_ASR_CREDITS', 600);
const ACCOUNTS_FILE =
  process.env.ACCOUNTS_FILE || path.join(path.dirname(USAGE_FILE), 'accounts.json');
const REDEEM_CODES_FILE =
  process.env.REDEEM_CODES_FILE || path.join(path.dirname(USAGE_FILE), 'redeem-codes.json');

if (!UPSTREAM_API_KEY) {
  console.error('UPSTREAM_API_KEY is required');
  process.exit(1);
}

const dayFormatter = new Intl.DateTimeFormat('en-CA', {
  timeZone: QUOTA_TIMEZONE,
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
});

// MARK: - 配置

function intEnv(name, fallback) {
  const raw = process.env[name];
  if (raw === undefined || raw === '') return fallback;
  const value = Number(raw);
  return Number.isFinite(value) ? Math.max(0, Math.trunc(value)) : fallback;
}

// MARK: - 用量与限额

function quotaDay(date = new Date()) {
  return dayFormatter.format(date);
}

function sanitizeCount(value) {
  const number = Number(value);
  return Number.isFinite(number) && number > 0 ? Math.trunc(number) : 0;
}

function readCountMap(value) {
  const map = Object.create(null);
  if (!value || typeof value !== 'object' || Array.isArray(value)) return map;
  for (const [key, count] of Object.entries(value)) {
    if (typeof key === 'string' && key.length <= 128) {
      const normalized = sanitizeCount(count);
      if (normalized > 0) map[key] = normalized;
    }
  }
  return map;
}

function emptyUsage(day = quotaDay()) {
  return {
    day,
    global: 0,
    installs: Object.create(null),
    ips: Object.create(null),
    asrGlobal: 0,
    asrInstalls: Object.create(null),
    asrIps: Object.create(null),
  };
}

function loadUsage() {
  const day = quotaDay();
  try {
    const parsed = JSON.parse(fs.readFileSync(USAGE_FILE, 'utf8'));
    if (parsed && parsed.day === day) {
      return {
        day,
        global: sanitizeCount(parsed.global),
        installs: readCountMap(parsed.installs),
        ips: readCountMap(parsed.ips),
        asrGlobal: sanitizeCount(parsed.asrGlobal),
        asrInstalls: readCountMap(parsed.asrInstalls),
        asrIps: readCountMap(parsed.asrIps),
      };
    }
  } catch (error) {
    if (error.code !== 'ENOENT') {
      console.error(`[usage] 读取失败：${error.message}`);
    }
  }
  return emptyUsage(day);
}

let usage = loadUsage();
let usageSaveTimer = null;

function persistUsage() {
  try {
    const directory = path.dirname(USAGE_FILE);
    fs.mkdirSync(directory, { recursive: true, mode: 0o700 });
    const temporary = `${USAGE_FILE}.${process.pid}.tmp`;
    fs.writeFileSync(temporary, JSON.stringify(usage), { mode: 0o600 });
    fs.renameSync(temporary, USAGE_FILE);
  } catch (error) {
    console.error(`[usage] 写入失败：${error.message}`);
  }
}

function scheduleUsageSave() {
  if (usageSaveTimer) return;
  usageSaveTimer = setTimeout(() => {
    usageSaveTimer = null;
    persistUsage();
  }, 500);
  usageSaveTimer.unref?.();
}

function currentUsage() {
  const today = quotaDay();
  if (usage.day !== today) {
    usage = emptyUsage(today);
    persistUsage();
  }
  return usage;
}

// 不要持久化原始 IP / 安装 UUID：用量文件里只放哈希后的键。
const hashSalt = loadHashSalt();

function loadHashSalt() {
  if (process.env.KOK_HASH_SALT) return process.env.KOK_HASH_SALT;
  const saltFile = path.join(path.dirname(USAGE_FILE), 'ip_hash_salt');
  try {
    const existing = fs.readFileSync(saltFile, 'utf8').trim();
    if (existing) return existing;
    throw new Error('empty salt file');
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
  }
  // 已有状态时生成新盐会使原账户失联。仅允许全新目录初始化。
  if ([USAGE_FILE, ACCOUNTS_FILE, REDEEM_CODES_FILE].some(file => fs.existsSync(file))) {
    throw new Error('已有状态但缺少原始 salt，请从同一份备份恢复或配置原 KOK_HASH_SALT');
  }
  const salt = crypto.randomBytes(32).toString('hex');
  fs.mkdirSync(path.dirname(saltFile), { recursive: true, mode: 0o700 });
  fs.writeFileSync(saltFile, salt, { flag: 'wx', mode: 0o600, flush: true });
  return salt;
}

function hashed(value) {
  return crypto
    .createHash('sha256')
    .update(`${hashSalt}:${value}`)
    .digest('hex')
    .slice(0, 32);
}

function reserveQuota(installId, ip) {
  const account = accountFor(installId);
  if (account.plan === 'pro') {
    if (sanitizeCount(account.chatLeft) <= 0) {
      return {
        ok: false,
        reason: 'credits',
        message: '本月的内置额度已用完！下个月 1 日会重置；也可以添加自己的服务商继续使用。',
      };
    }
    account.chatLeft = sanitizeCount(account.chatLeft) - 1;
    scheduleAccountsSave();
    return {
      ok: true,
      mode: 'credits',
      creditsRemaining: account.chatLeft,
      creditsLimit: account.chatLimit,
    };
  }

  const today = currentUsage();
  const installKey = hashed(installId);
  const ipKey = hashed(ip);
  const installUsed = today.installs[installKey] || 0;
  const ipUsed = today.ips[ipKey] || 0;

  if (DAILY_LIMIT_INSTALL > 0 && installUsed >= DAILY_LIMIT_INSTALL) {
    return {
      ok: false,
      reason: 'install',
      message: '今日内置额度已用完，明天会自动恢复；也可以添加自己的服务商继续使用。',
    };
  }
  if (DAILY_LIMIT_IP > 0 && ipUsed >= DAILY_LIMIT_IP) {
    return {
      ok: false,
      reason: 'ip',
      message: '当前网络的今日内置额度已用完，请明天再试或添加自己的服务商。',
    };
  }
  if (DAILY_LIMIT_GLOBAL > 0 && today.global >= DAILY_LIMIT_GLOBAL) {
    return {
      ok: false,
      reason: 'global',
      message: '内置服务今日总用量已用完，明天会自动恢复。',
    };
  }

  today.installs[installKey] = installUsed + 1;
  today.ips[ipKey] = ipUsed + 1;
  today.global += 1;
  scheduleUsageSave();

  return {
    ok: true,
    mode: 'daily',
    installRemaining: DAILY_LIMIT_INSTALL > 0
      ? Math.max(0, DAILY_LIMIT_INSTALL - today.installs[installKey])
      : null,
    installLimit: DAILY_LIMIT_INSTALL,
    ipRemaining: DAILY_LIMIT_IP > 0
      ? Math.max(0, DAILY_LIMIT_IP - today.ips[ipKey])
      : null,
  };
}

function reserveASRQuota(installId, ip) {
  const account = accountFor(installId);
  if (account.plan === 'pro') {
    if (sanitizeCount(account.asrLeft) <= 0) {
      return {
        ok: false,
        reason: 'credits',
        message: '本月的内置语音识别额度已用完；下个月会自动重置，也可以在「设置 ▸ 语音」里切回系统识别。',
      };
    }
    account.asrLeft = sanitizeCount(account.asrLeft) - 1;
    scheduleAccountsSave();
    return {
      ok: true,
      mode: 'credits',
      creditsRemaining: account.asrLeft,
      creditsLimit: account.asrLimit,
    };
  }

  const today = currentUsage();
  const installKey = hashed(installId);
  const ipKey = hashed(ip);
  const installUsed = today.asrInstalls[installKey] || 0;
  const ipUsed = today.asrIps[ipKey] || 0;

  if (ASR_DAILY_LIMIT_INSTALL > 0 && installUsed >= ASR_DAILY_LIMIT_INSTALL) {
    return {
      ok: false,
      reason: 'install',
      message: '今日内置语音识别额度已用完，明天会自动恢复；也可以在「设置 ▸ 语音」里切回系统识别。',
    };
  }
  if (ASR_DAILY_LIMIT_IP > 0 && ipUsed >= ASR_DAILY_LIMIT_IP) {
    return {
      ok: false,
      reason: 'ip',
      message: '当前网络的内置语音识别额度已用完，明天再试或切回系统识别。',
    };
  }
  if (ASR_DAILY_LIMIT_GLOBAL > 0 && today.asrGlobal >= ASR_DAILY_LIMIT_GLOBAL) {
    return {
      ok: false,
      reason: 'global',
      message: '内置语音识别今日总用量已用完，明天会自动恢复。',
    };
  }

  today.asrInstalls[installKey] = installUsed + 1;
  today.asrIps[ipKey] = ipUsed + 1;
  today.asrGlobal += 1;
  scheduleUsageSave();

  return {
    ok: true,
    mode: 'daily',
    installRemaining: ASR_DAILY_LIMIT_INSTALL > 0
      ? Math.max(0, ASR_DAILY_LIMIT_INSTALL - today.asrInstalls[installKey])
      : null,
    installLimit: ASR_DAILY_LIMIT_INSTALL,
  };
}

function usageForRequest(installId, ip) {
  const today = currentUsage();
  const installUsed = today.installs[hashed(installId)] || 0;
  const asrUsed = today.asrInstalls[hashed(installId)] || 0;
  const ipUsed = today.ips[hashed(ip)] || 0;
  const account = accountFor(installId);
  return {
    day: today.day,
    model: PUBLIC_MODEL_ID,
    month: accountsState.month,
    plan: account.plan,
    proUntil: account.proUntil,
    credits: {
      chat: creditAmount(account.chatLeft, account.chatLimit),
      asr: creditAmount(account.asrLeft, account.asrLimit),
    },
    asrInstall: {
      limit: ASR_DAILY_LIMIT_INSTALL,
      used: asrUsed,
      remaining: ASR_DAILY_LIMIT_INSTALL > 0
        ? Math.max(0, ASR_DAILY_LIMIT_INSTALL - asrUsed)
        : null,
    },
    install: {
      limit: DAILY_LIMIT_INSTALL,
      used: installUsed,
      remaining: DAILY_LIMIT_INSTALL > 0
        ? Math.max(0, DAILY_LIMIT_INSTALL - installUsed)
        : null,
    },
    ip: {
      limit: DAILY_LIMIT_IP,
      used: ipUsed,
      remaining: DAILY_LIMIT_IP > 0 ? Math.max(0, DAILY_LIMIT_IP - ipUsed) : null,
    },
    global: {
      limit: DAILY_LIMIT_GLOBAL,
      used: today.global,
      remaining: DAILY_LIMIT_GLOBAL > 0
        ? Math.max(0, DAILY_LIMIT_GLOBAL - today.global)
        : null,
    },
  };
}

function creditAmount(remaining, limit) {
  return {
    limit: sanitizeCount(limit),
    remaining: sanitizeCount(remaining),
  };
}

// MARK: - 账号额度（credits）与兑换码
//
// 两种额度模式：
// - 免费：继续走上面的「三层日限额」，不需要账号文件；
// - Pro（兑换码开通）：走「本月额度」——不占日限额，扣完为止，每月 1 日重置。
//
// 账号只按哈希后的安装 ID 记；兑换码只存哈希，明文码只在发码的人和用户手里。
// 文件夹里没有任何明文标识，更没有请求正文。
//
// accounts.json:
//   { "month": "2026-12", "accounts": { "<hash>": { plan, chatLeft, chatLimit,
//     asrLeft, asrLimit, proUntil } } }
//
// redeem-codes.json:
//   { "codes": [ { "hash": "<hash>", "label": "内测 01", "chatCredits": 3000,
//     "asrCredits": 600, "proDays": 30, "usedBy": null, "usedAt": null } ] }

function monthKey(date = new Date()) {
  return quotaDay(date).slice(0, 7);
}

let accountsState = loadAccounts();
let accountsSaveTimer = null;

function loadAccounts() {
  try {
    const parsed = JSON.parse(fs.readFileSync(ACCOUNTS_FILE, 'utf8'));
    if (parsed && parsed.accounts && typeof parsed.accounts === 'object' && !Array.isArray(parsed.accounts)) {
      const redeemed = parsed.redeemed === undefined ? {} : parsed.redeemed;
      if (!redeemed || typeof redeemed !== 'object' || Array.isArray(redeemed)) {
        throw new Error('invalid redemption ledger');
      }
      return { month: typeof parsed.month === 'string' ? parsed.month : monthKey(), accounts: parsed.accounts, redeemed };
    }
    throw new Error('invalid accounts file');
  } catch (error) {
    // 不以空账本覆盖损坏或不可读的权益数据。
    if (error.code !== 'ENOENT') throw error;
  }
  return { month: monthKey(), accounts: Object.create(null), redeemed: {} };
}

function persistAccounts(snapshot = accountsState) {
  try {
    const directory = path.dirname(ACCOUNTS_FILE);
    fs.mkdirSync(directory, { recursive: true, mode: 0o700 });
    const temporary = `${ACCOUNTS_FILE}.${process.pid}.tmp`;
    fs.writeFileSync(temporary, JSON.stringify(snapshot), { mode: 0o600, flush: true });
    fs.renameSync(temporary, ACCOUNTS_FILE);
    return true;
  } catch (error) {
    console.error(`[accounts] 写入失败：${error.message}`);
    return false;
  }
}

function scheduleAccountsSave() {
  if (accountsSaveTimer) return;
  accountsSaveTimer = setTimeout(() => {
    accountsSaveTimer = null;
    persistAccounts();
  }, 500);
  accountsSaveTimer.unref?.();
}

function newAccount(plan) {
  return {
    plan,
    chatLeft: 0,
    chatLimit: 0,
    asrLeft: 0,
    asrLimit: 0,
    proUntil: null,
  };
}

/** Pro 到期自动降级成免费；月度切换时把额度重置成当月额度。 */
function refreshAccounts() {
  const today = quotaDay();
  const nowMonth = monthKey();
  let changed = false;

  for (const [key, account] of Object.entries(accountsState.accounts)) {
    if (!account || typeof account !== 'object') {
      delete accountsState.accounts[key];
      changed = true;
      continue;
    }
    if (account.plan === 'pro' && (!account.proUntil || account.proUntil < today)) {
      account.plan = 'free';
      account.proUntil = null;
      changed = true;
    }
    if (accountsState.month !== nowMonth) {
      if (account.plan === 'pro') {
        account.chatLeft = account.chatLimit = MONTHLY_PRO_CHAT_CREDITS;
        account.asrLeft = account.asrLimit = MONTHLY_PRO_ASR_CREDITS;
      }
      changed = true;
    }
  }
  if (accountsState.month !== nowMonth) {
    accountsState.month = nowMonth;
    changed = true;
  }
  if (changed) scheduleAccountsSave();
}

function accountFor(installId) {
  refreshAccounts();
  const key = hashed(installId);
  let account = accountsState.accounts[key];
  if (!account) {
    account = newAccount('free');
    accountsState.accounts[key] = account;
    scheduleAccountsSave();
  }
  return account;
}

/** 写回额度：上游失败 / 超时 / 没开始返回就把预扣的那一次退回去。 */
function refundQuota(installId, ip, quota, kind) {
  if (!quota || quota.ok !== true) return;
  if (quota.mode === 'credits') {
    const account = accountsState.accounts[hashed(installId)];
    if (!account) return;
    if (kind === 'chat') {
      account.chatLeft = Math.min(account.chatLimit, sanitizeCount(account.chatLeft) + 1);
    } else {
      account.asrLeft = Math.min(account.asrLimit, sanitizeCount(account.asrLeft) + 1);
    }
    scheduleAccountsSave();
    return;
  }
  const today = currentUsage();
  const installKey = hashed(installId);
  const ipKey = hashed(ip);
  if (kind === 'chat') {
    today.installs[installKey] = Math.max(0, (today.installs[installKey] || 0) - 1);
    today.ips[ipKey] = Math.max(0, (today.ips[ipKey] || 0) - 1);
    today.global = Math.max(0, today.global - 1);
  } else {
    today.asrInstalls[installKey] = Math.max(0, (today.asrInstalls[installKey] || 0) - 1);
    today.asrIps[ipKey] = Math.max(0, (today.asrIps[ipKey] || 0) - 1);
    today.asrGlobal = Math.max(0, today.asrGlobal - 1);
  }
  scheduleUsageSave();
}

function loadRedeemCodes() {
  try {
    const parsed = JSON.parse(fs.readFileSync(REDEEM_CODES_FILE, 'utf8'));
    if (parsed && Array.isArray(parsed.codes)) return parsed;
  } catch (error) {
    if (error.code !== 'ENOENT') {
      console.error(`[redeem] 读取兑换码文件失败：${error.message}`);
    }
  }
  return { codes: [] };
}

function persistRedeemCodes(data) {
  const directory = path.dirname(REDEEM_CODES_FILE);
  fs.mkdirSync(directory, { recursive: true, mode: 0o700 });
  const temporary = `${REDEEM_CODES_FILE}.${process.pid}.tmp`;
  fs.writeFileSync(temporary, JSON.stringify(data, null, 2), { mode: 0o600 });
  fs.renameSync(temporary, REDEEM_CODES_FILE);
}

function addDays(day, days) {
  const base = new Date(`${day}T00:00:00Z`);
  if (Number.isNaN(base.getTime())) return quotaDay();
  base.setUTCDate(base.getUTCDate() + Math.max(0, days));
  return base.toISOString().slice(0, 10);
}

async function handleRedeem(req, res) {
  if (req.method !== 'POST') {
    return sendError(res, 405, 'kok_method_not_allowed', '只支持 POST 请求。');
  }
  const id = installId(req);
  if (!id) {
    return sendError(res, 401, 'kok_install_required', '缺少设备标识，请更新 KoK 后重试。');
  }

  let body;
  try {
    body = await readJsonBody(req);
  } catch (error) {
    return sendError(res, 400, 'kok_invalid_request', '请求格式不正确。');
  }
  if (!body || typeof body !== 'object' || typeof body.code !== 'string') {
    return sendError(res, 400, 'kok_invalid_request', '请填写兑换码。');
  }

  const code = body.code.trim().toUpperCase();
  if (code.length < 8 || code.length > 128) {
    return sendError(res, 400, 'kok_invalid_code', '兑换码格式不正确。');
  }

  const data = loadRedeemCodes();
  const codeHash = hashed(code);
  const entry = data.codes.find((item) => item && item.hash === codeHash);
  if (!entry) {
    return sendError(res, 404, 'kok_invalid_code', '兑换码无效，请检查是否输入完整。');
  }
  if (entry.usedBy || accountsState.redeemed[codeHash]) {
    return sendError(res, 409, 'kok_code_used', '这个兑换码已经被使用过了。');
  }

  refreshAccounts();
  const key = hashed(id);
  const account = { ...(accountsState.accounts[key] ?? newAccount('free')) };
  const days = sanitizeCount(entry.proDays) || 30;
  const chatCredits = sanitizeCount(entry.chatCredits);
  const asrCredits = sanitizeCount(entry.asrCredits);
  const today = quotaDay();
  const baseDay = account.plan === 'pro' && account.proUntil && account.proUntil >= today
    ? account.proUntil
    : today;

  account.plan = 'pro';
  account.proUntil = addDays(baseDay, days);
  account.chatLeft = sanitizeCount(account.chatLeft) + chatCredits;
  account.chatLimit = sanitizeCount(account.chatLimit) + chatCredits;
  account.asrLeft = sanitizeCount(account.asrLeft) + asrCredits;
  account.asrLimit = sanitizeCount(account.asrLimit) + asrCredits;

  // 单进程内此段无 await。权益和消费凭据以同一次 rename 提交，失败不发布内存变更。
  const receipt = { usedBy: key, usedAt: new Date().toISOString() };
  const next = {
    month: accountsState.month,
    accounts: { ...accountsState.accounts, [key]: account },
    redeemed: { ...accountsState.redeemed, [codeHash]: receipt },
  };
  if (!persistAccounts(next)) {
    return sendError(res, 503, 'kok_redemption_unavailable', '暂时无法保存兑换结果，请稍后重试。');
  }
  accountsState = next;
  // 旧发码工具的兼容镜像，不作为唯一的已消费凭据。
  Object.assign(entry, receipt);
  try { persistRedeemCodes(data); } catch (error) {
    console.error(`[redeem] 已入账，兑换码镜像更新失败：${error.code}`);
  }

  return sendJson(res, 200, {
    ok: true,
    plan: account.plan,
    proUntil: account.proUntil,
    label: typeof entry.label === 'string' ? entry.label : '',
    credits: {
      chat: creditAmount(account.chatLeft, account.chatLimit),
      asr: creditAmount(account.asrLeft, account.asrLimit),
    },
  });
}

// MARK: - HTTP 小工具

function sendJson(res, status, payload, extraHeaders = {}) {
  if (res.writableEnded || res.destroyed) return;
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
    'Content-Length': Buffer.byteLength(body),
    ...extraHeaders,
  });
  res.end(body);
}

function sendError(res, status, code, message) {
  sendJson(res, status, {
    error: {
      message,
      type: code,
      code,
    },
  });
}

function clientIP(req) {
  if (TRUST_PROXY) {
    const forwarded = req.headers['x-forwarded-for'];
    if (typeof forwarded === 'string' && forwarded.trim()) {
      const first = forwarded.split(',')[0]?.trim();
      if (first) return first;
    }
    const realIP = req.headers['x-real-ip'];
    if (typeof realIP === 'string' && realIP.trim()) return realIP.trim();
  }
  return req.socket.remoteAddress || 'unknown';
}

function installId(req) {
  const header = req.headers.authorization;
  if (typeof header !== 'string') return null;
  const match = header.match(/^Bearer\s+(.+)$/i);
  if (!match) return null;
  const id = match[1].trim();
  return INSTALL_ID_PATTERN.test(id) ? id : null;
}

async function readJsonBody(req) {
  const declaredLength = Number(req.headers['content-length'] || 0);
  if (Number.isFinite(declaredLength) && declaredLength > MAX_BODY_BYTES) {
    const error = new Error('request body too large');
    error.code = 'too_large';
    throw error;
  }

  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    let tooLarge = false;

    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {
        tooLarge = true;
        chunks.length = 0;
        return;
      }
      if (!tooLarge) chunks.push(chunk);
    });

    req.on('end', () => {
      if (tooLarge) {
        const error = new Error('request body too large');
        error.code = 'too_large';
        reject(error);
        return;
      }
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString('utf8')));
      } catch {
        const error = new Error('invalid json');
        error.code = 'invalid_json';
        reject(error);
      }
    });

    req.on('error', reject);
  });
}

// MARK: - 请求转换

const ALLOWED_ROLES = new Set(['system', 'user', 'assistant']);

function normalizeMessages(messages) {
  if (!Array.isArray(messages) || messages.length === 0) return null;
  const normalized = [];

  for (const message of messages) {
    if (!message || typeof message !== 'object' || !ALLOWED_ROLES.has(message.role)) {
      return null;
    }

    const content = message.content;
    if (typeof content === 'string') {
      normalized.push({ role: message.role, content });
      continue;
    }

    if (!Array.isArray(content)) return null;
    const parts = [];
    for (const part of content) {
      if (!part || typeof part !== 'object') return null;
      if (part.type === 'text' && typeof part.text === 'string') {
        parts.push({ type: 'text', text: part.text });
      } else if (part.type === 'image_url') {
        const url = part.image_url?.url;
        if (typeof url !== 'string') return null;
        parts.push({ type: 'image_url', image_url: { url } });
      } else {
        return null;
      }
    }
    if (parts.length === 0) return null;
    normalized.push({ role: message.role, content: parts });
  }

  return normalized;
}

function clampMaxTokens(value) {
  if (typeof value !== 'number' || !Number.isFinite(value) || value <= 0) {
    return MAX_OUTPUT_TOKENS;
  }
  return Math.max(1, Math.min(MAX_OUTPUT_TOKENS, Math.trunc(value)));
}

function buildUpstreamBody(body) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) return null;
  if (body.model !== undefined && body.model !== PUBLIC_MODEL_ID) return null;

  const messages = normalizeMessages(body.messages);
  if (!messages) return null;

  const upstream = {
    model: UPSTREAM_MODEL,
    messages,
    max_tokens: clampMaxTokens(body.max_tokens),
  };

  if (body.stream === true) upstream.stream = true;

  if (typeof body.temperature === 'number' && Number.isFinite(body.temperature)) {
    upstream.temperature = Math.min(2, Math.max(0, body.temperature));
  }
  if (typeof body.top_p === 'number' && Number.isFinite(body.top_p)) {
    upstream.top_p = Math.min(1, Math.max(0, body.top_p));
  }
  if (
    body.thinking &&
    typeof body.thinking === 'object' &&
    !Array.isArray(body.thinking) &&
    typeof body.thinking.type === 'string'
  ) {
    upstream.thinking = { type: body.thinking.type };
  }

  return upstream;
}

function upstreamError(status, detail) {
  const lower = detail.toLowerCase();

  if (status === 408 || status === 504) {
    return { status: 504, code: 'kok_upstream_timeout', message: '等待内置服务响应超时，请重试。' };
  }

  if (status === 400 || status === 413) {
    if (
      lower.includes('context') &&
      (lower.includes('length') || lower.includes('maximum') || lower.includes('exceed'))
    ) {
      return {
        status: 400,
        code: 'kok_context_too_long',
        message: '内容太长超出了模型上下文，试试选中更少的内容。',
      };
    }
    return {
      status: 400,
      code: 'kok_bad_request',
      message: '内置服务拒绝了这次请求，可能是内容格式或模型不支持这种输入。',
    };
  }

  if (status === 429 && !/insufficient_quota|insufficient balance|余额不足/.test(lower)) {
    return {
      status: 503,
      code: 'kok_upstream_busy',
      message: '内置服务繁忙，请稍后再试。',
    };
  }

  return {
    status: 503,
    code: 'kok_upstream_unavailable',
    message: '内置服务暂时不可用，请稍后再试或添加自己的引擎。',
  };
}

// 上游可能返回 HTTP 200 + 空体、空白译文，甚至把错误塞在 SSE 里。
// 第一段可用正文出现前不提交响应头；后续按事件转发，不积累完整对话。
async function* chatEvents(body) {
  let pending = '';
  for await (const chunk of body.pipeThrough(new TextDecoderStream())) {
    pending += chunk;
    const lines = pending.split('\n');
    pending = lines.pop();
    for (const line of lines) {
      if (line.startsWith('data:')) yield line.slice(5).trim();
    }
    if (pending.length > 1024 * 1024) throw new Error('invalid event');
  }
  if (pending.startsWith('data:')) yield pending.slice(5).trim();
}

// MARK: - 路由

async function handleChat(req, res) {
  if (req.method !== 'POST') {
    return sendError(res, 405, 'kok_method_not_allowed', '只支持 POST 请求。');
  }

  const id = installId(req);
  if (!id) {
    return sendError(res, 401, 'kok_install_required', '缺少设备标识，请更新 KoK 后重试。');
  }

  let body;
  try {
    body = await readJsonBody(req);
  } catch (error) {
    if (error.code === 'too_large') {
      return sendError(res, 413, 'kok_request_too_large', '请求内容太大。');
    }
    return sendError(res, 400, 'kok_invalid_request', '请求格式不正确。');
  }

  const upstreamBody = buildUpstreamBody(body);
  if (!upstreamBody) {
    return sendError(res, 400, 'kok_invalid_request', '请求格式不正确或模型不受支持。');
  }

  const ip = clientIP(req);
  const quota = reserveQuota(id, ip);
  if (!quota.ok) {
    return sendError(res, 429, quota.reason === 'credits' ? 'kok_credits_exceeded' : 'kok_quota_exceeded', quota.message);
  }

  const isStream = upstreamBody.stream === true;
  const controller = new AbortController();
  let timedOut = false;
  const timeout = setTimeout(() => {
    timedOut = true;
    controller.abort();
  }, UPSTREAM_TIMEOUT_MS);
  timeout.unref?.();

  res.on('close', () => {
    if (!res.writableEnded) controller.abort();
  });

  let upstreamResponse;
  try {
    upstreamResponse = await fetch(UPSTREAM_URL, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Accept: isStream ? 'text/event-stream' : 'application/json',
        Authorization: `Bearer ${UPSTREAM_API_KEY}`,
      },
      body: JSON.stringify(upstreamBody),
      signal: controller.signal,
    });
  } catch (error) {
    clearTimeout(timeout);
    if (timedOut) {
      // 超时：上游没有正常返回，预扣的这一次退回去
      refundQuota(id, ip, quota, 'chat');
      return sendError(res, 504, 'kok_upstream_timeout', '内置服务响应超时，请稍后重试。');
    }
    // 用户自己关掉/取消了请求：上游可能已经开始处理，不退
    if (res.writableEnded || res.destroyed) return;
    console.error(`[upstream] 请求失败：${error.message}`);
    refundQuota(id, ip, quota, 'chat');
    return sendError(res, 503, 'kok_upstream_unavailable', '内置服务暂时不可用，请稍后重试。');
  }

  if (!upstreamResponse.ok) {
    const detail = await upstreamResponse.text().catch(() => '');
    clearTimeout(timeout);
    console.error(`[upstream] HTTP ${upstreamResponse.status}`);
    const mapped = upstreamError(upstreamResponse.status, detail);
    // 上游明确报错：这次不算用户用的，退回去
    refundQuota(id, ip, quota, 'chat');
    return sendError(res, mapped.status, mapped.code, mapped.message);
  }

  const headers = {
    'Cache-Control': 'no-cache',
    'X-Accel-Buffering': 'no',
  };
  if (quota.installLimit > 0) {
    headers['X-KoK-Quota-Limit'] = String(quota.installLimit);
    headers['X-KoK-Quota-Remaining'] = String(quota.installRemaining);
  }
  if (quota.mode === 'credits') {
    headers['X-KoK-Credits-Limit'] = String(quota.creditsLimit);
    headers['X-KoK-Credits-Remaining'] = String(quota.creditsRemaining);
  }

  const failResponse = (empty = false) => {
    if (res.writableEnded || res.destroyed) return;
    const problem = empty
      ? { status: 502, code: 'kok_empty_response', message: '没有返回有效内容，请重试。' }
      : upstreamError(timedOut ? 504 : 503, '');
    if (!res.headersSent) {
      refundQuota(id, ip, quota, 'chat');
      return sendError(res, problem.status, problem.code, problem.message);
    }
    // 已经交付部分结果：用稳定的 SSE 错误通知客户端，不把半截内容当成完整结果。
    const { code, message } = problem;
    res.end(`data: ${JSON.stringify({ error: { code, message } })}\n\n`);
  };
  try {
    if (!upstreamResponse.body) return failResponse(true);
    if (!isStream) {
      const text = await upstreamResponse.text();
      if (!text.trim()) return failResponse(true);
      const result = JSON.parse(text);
      if (result?.error) return failResponse();
      const answer = result?.choices?.[0]?.message?.content;
      if (typeof answer !== 'string' || !answer.trim()) return failResponse(true);
      return sendJson(res, 200, result, headers);
    }

    let finished = false;
    let prefix = '';
    for await (const data of chatEvents(upstreamResponse.body)) {
      if (res.destroyed || res.writableEnded) return;
      if (!data) continue;
      if (data === '[DONE]') { finished = true; break; }
      const event = JSON.parse(data);
      if (event?.error) return failResponse();
      const choice = event?.choices?.[0];
      if (choice?.finish_reason) finished = true;
      if (!res.headersSent) {
        const piece = choice?.delta?.content;
        if (typeof piece !== 'string') continue;
        if (!piece.trim()) { prefix = (prefix + piece).slice(-4096); continue; }
        if (prefix) choice.delta.content = prefix + piece;
        res.writeHead(200, { ...headers, 'Content-Type': 'text/event-stream; charset=utf-8' });
      }
      if (!res.write(`data: ${JSON.stringify(event)}\n\n`)) {
        await once(res, 'drain', { signal: controller.signal });
      }
    }
    if (!res.headersSent) return failResponse(true);
    if (!finished) return failResponse();
    res.end('data: [DONE]\n\n');
  } catch {
    failResponse();
  } finally {
    clearTimeout(timeout);
  }
}

// MARK: - 混元 ASR 签名

// 和客户端原来的本地签名算法保持一致：除 signature 外的参数按名字典序排序，
// 用原始参数值拼出签名原文做 HMAC-SHA1；实际发出的 query 再做 URL 编码。
function buildTencentASRSignedURL(voiceID, hotwordList, timestampSeconds, engineModel = ASR_ENGINE) {
  const timestamp = Number.isFinite(timestampSeconds)
    ? Math.trunc(timestampSeconds)
    : Math.floor(Date.now() / 1000);
  const expired = timestamp + ASR_URL_TTL_SECONDS;
  const nonce = String(crypto.randomInt(100_000_000, 1_000_000_000));
  const params = [
    ['engine_model_type', engineModel],
    ['expired', String(expired)],
    ['needvad', '1'],
    ['nonce', nonce],
    ['secretid', TENCENT_ASR_SECRET_ID],
    ['timestamp', String(timestamp)],
    ['voice_format', '1'],
    ['voice_id', voiceID],
  ];
  if (hotwordList) params.push(['hotword_list', hotwordList]);
  params.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));

  const canonicalQuery = params.map(([key, value]) => `${key}=${value}`).join('&');
  const signingText = `${ASR_HOST}/asr/v2/${TENCENT_ASR_APPID}?${canonicalQuery}`;
  const signature = crypto
    .createHmac('sha1', TENCENT_ASR_SECRET_KEY)
    .update(signingText)
    .digest('base64');
  const query = params
    .map(([key, value]) => `${encodeURIComponent(key)}=${encodeURIComponent(value)}`)
    .join('&');
  return {
    url: `wss://${ASR_HOST}/asr/v2/${TENCENT_ASR_APPID}?${query}&signature=${encodeURIComponent(signature)}`,
    expiresAt: expired,
  };
}

function normalizeASRHotwords(value) {
  if (value === undefined || value === null) return '';
  if (typeof value !== 'string' || value.length > 4096 || /[\r\n]/.test(value)) return null;
  return value;
}

async function handleASRSign(req, res) {
  if (req.method !== 'POST') {
    return sendError(res, 405, 'kok_method_not_allowed', '只支持 POST 请求。');
  }
  const id = installId(req);
  if (!id) {
    return sendError(res, 401, 'kok_install_required', '缺少设备标识，请更新 KoK 后重试。');
  }
  if (!ASR_CONFIGURED) {
    return sendError(res, 503, 'kok_asr_not_configured', '内置混元语音识别还没有配置，请先在设置里填写自己的腾讯云凭证。');
  }

  let body;
  try {
    body = await readJsonBody(req);
  } catch (error) {
    if (error.code === 'too_large') {
      return sendError(res, 413, 'kok_request_too_large', '请求内容太大。');
    }
    return sendError(res, 400, 'kok_invalid_request', '请求格式不正确。');
  }
  if (!body || typeof body !== 'object' || Array.isArray(body)) {
    return sendError(res, 400, 'kok_invalid_request', '请求格式不正确。');
  }

  let voiceID = body.voice_id;
  if (voiceID === undefined) voiceID = crypto.randomUUID();
  if (typeof voiceID !== 'string' || !INSTALL_ID_PATTERN.test(voiceID)) {
    return sendError(res, 400, 'kok_invalid_request', 'voice_id 格式不正确。');
  }
  const hotwordList = normalizeASRHotwords(body.hotword_list);
  if (hotwordList === null) {
    return sendError(res, 400, 'kok_invalid_request', 'hotword_list 格式不正确。');
  }

  let engineModel = ASR_ENGINE;
  if (body.engine !== undefined) {
    if (typeof body.engine !== 'string' || !ASR_ENGINE_ALLOWLIST.has(body.engine)) {
      return sendError(res, 400, 'kok_invalid_request', 'engine 不在允许列表里。');
    }
    engineModel = body.engine;
  }

  const quota = reserveASRQuota(id, clientIP(req));
  if (!quota.ok) {
    return sendError(res, 429, 'kok_quota_exceeded', quota.message);
  }

  const signed = buildTencentASRSignedURL(voiceID, hotwordList, undefined, engineModel);
  const headers = {};
  if (quota.installLimit > 0) {
    headers['X-KoK-ASR-Quota-Limit'] = String(quota.installLimit);
    headers['X-KoK-ASR-Quota-Remaining'] = String(quota.installRemaining);
  }
  return sendJson(res, 200, {
    url: signed.url,
    voice_id: voiceID,
    expires_at: signed.expiresAt,
    engine_model_type: engineModel,
  }, headers);
}

async function handleRequest(req, res) {
  const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
  const pathname = url.pathname.replace(/\/+$/, '') || '/';
  const started = Date.now();

  let statusForLog = 500;
  res.on('finish', () => {
    statusForLog = res.statusCode;
    if (LOG_REQUESTS) {
      console.log(
        JSON.stringify({
          ts: new Date().toISOString(),
          method: req.method,
          path: pathname,
          status: statusForLog,
          ms: Date.now() - started,
        })
      );
    }
  });

  try {
    if (pathname === '/healthz' && req.method === 'GET') {
      return sendJson(res, 200, { ok: true, model: PUBLIC_MODEL_ID });
    }

    if (
      (pathname === '/v1/models' || pathname === '/kok/v1/models') &&
      req.method === 'GET'
    ) {
      return sendJson(res, 200, {
        object: 'list',
        data: [
          {
            id: PUBLIC_MODEL_ID,
            object: 'model',
            owned_by: 'kok',
          },
        ],
      });
    }

    if (
      pathname === '/v1/chat/completions' ||
      pathname === '/kok/v1/chat/completions'
    ) {
      return await handleChat(req, res);
    }

    if (
      (pathname === '/v1/usage' || pathname === '/kok/v1/usage') &&
      req.method === 'GET'
    ) {
      const id = installId(req);
      if (!id) {
        return sendError(res, 401, 'kok_install_required', '缺少设备标识。');
      }
      return sendJson(res, 200, usageForRequest(id, clientIP(req)));
    }

    if (pathname === '/v1/asr/hy/sign' || pathname === '/kok/v1/asr/hy/sign') {
      return await handleASRSign(req, res);
    }

    if (pathname === '/v1/redeem' || pathname === '/kok/v1/redeem') {
      return await handleRedeem(req, res);
    }

    return sendError(res, 404, 'kok_not_found', '接口不存在。');
  } catch (error) {
    console.error(`[relay] 未处理错误：${error.stack || error.message}`);
    if (!res.headersSent) {
      sendError(res, 500, 'kok_internal_error', '内置服务内部错误。');
    } else if (!res.writableEnded) {
      res.destroy();
    }
  }
}

const server = http.createServer(handleRequest);

server.listen(PORT, HOST, () => {
  // PORT=0 时由系统挑端口：日志里必须写真实端口，部署脚本和测试都靠它
  const address = server.address();
  const actualPort = address && typeof address === 'object' ? address.port : PORT;
  console.log(`KoK relay listening on http://${HOST}:${actualPort}`);
  console.log(`public model: ${PUBLIC_MODEL_ID} -> upstream: ${UPSTREAM_MODEL}`);
  console.log(
    `limits/day: install=${DAILY_LIMIT_INSTALL} ip=${DAILY_LIMIT_IP} global=${DAILY_LIMIT_GLOBAL}`
  );
  console.log(
    ASR_CONFIGURED
      ? `asr hy: configured, limits/day: install=${ASR_DAILY_LIMIT_INSTALL} ip=${ASR_DAILY_LIMIT_IP} global=${ASR_DAILY_LIMIT_GLOBAL}, url ttl=${ASR_URL_TTL_SECONDS}s`
      : 'asr hy: not configured (TENCENT_ASR_* missing)'
  );
});

function shutdown() {
  if (usageSaveTimer) {
    clearTimeout(usageSaveTimer);
    usageSaveTimer = null;
  }
  if (accountsSaveTimer) {
    clearTimeout(accountsSaveTimer);
    accountsSaveTimer = null;
  }
  persistUsage();
  persistAccounts();
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 1500).unref();
}

process.on('SIGTERM', shutdown);
process.on('SIGINT', shutdown);
