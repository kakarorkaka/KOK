// Offline only. Never change the source snapshot; export to a new file if requested.
import fs from 'node:fs';
import path from 'node:path';

function check() {
  const [accountsPath, codesPath, output, ...extra] = process.argv.slice(2);
  if (!accountsPath || !codesPath || extra.length) {
    throw new Error('用法: node check-rollback.mjs 账户快照 码表快照 [新码表路径]');
  }
  const read = file => {
    try { return JSON.parse(fs.readFileSync(file, 'utf8')); }
    catch { throw new Error('无法读取或解析快照'); }
  };
  const state = read(accountsPath);
  const table = read(codesPath);
  const object = value => value && typeof value === 'object' && !Array.isArray(value);
  const hash = value => typeof value === 'string' && /^[a-f0-9]{32}$/.test(value);
  if (!object(state?.accounts) || !object(state.redeemed) || !Array.isArray(table?.codes)) {
    throw new Error('需要新版账户快照（含 redeemed）与完整码表');
  }
  const byHash = new Map();
  for (const entry of table.codes) {
    if (!hash(entry?.hash) || byHash.has(entry.hash)) throw new Error('码表记录无效或重复');
    if (entry.usedBy != null && !hash(entry.usedBy)) throw new Error('码表归属无效');
    byHash.set(entry.hash, entry);
  }
  let missing = 0;
  for (const [key, receipt] of Object.entries(state.redeemed)) {
    const entry = byHash.get(key);
    if (!entry || !hash(receipt?.usedBy) || !object(state.accounts[receipt.usedBy]) ||
        typeof receipt.usedAt !== 'string' || !Number.isFinite(Date.parse(receipt.usedAt))) {
      throw new Error('缺少兑换码或账户，或收据无效；请核对完整备份');
    }
    if (entry.usedBy != null && entry.usedBy !== receipt.usedBy) throw new Error('码表与账本归属冲突');
    if (!entry.usedBy) {
      entry.usedBy = receipt.usedBy;
      entry.usedAt = receipt.usedAt;
      missing++;
    }
  }
  console.log(`收据 ${Object.keys(state.redeemed).length}，待补记 ${missing}`);
  if (output) {
    fs.writeFileSync(path.resolve(output), JSON.stringify(table, null, 2), { flag: 'wx', mode: 0o600, flush: true });
    console.log('已导出独立码表，请复检副本；未修改源文件。');
  } else if (missing) process.exitCode = 2;
}

try { check(); } catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
