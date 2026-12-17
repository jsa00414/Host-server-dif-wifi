// SQLite persistence for Interchat. Migrates legacy data.json once.
const fs = require('fs');
const path = require('path');
const Database = require('better-sqlite3');

function openStore(dbPath, legacyJsonPath) {
  fs.mkdirSync(path.dirname(dbPath), { recursive: true });
  const sql = new Database(dbPath);
  sql.pragma('journal_mode = WAL');
  sql.pragma('foreign_keys = ON');
  try { fs.chmodSync(dbPath, 0o600); } catch {}
  sql.exec(`
    CREATE TABLE IF NOT EXISTS users (
      username TEXT PRIMARY KEY,
      public_key TEXT NOT NULL,
      profile TEXT NOT NULL,
      role TEXT NOT NULL,
      disabled INTEGER NOT NULL DEFAULT 0,
      invited_by TEXT,
      token_hash TEXT NOT NULL,
      created_at INTEGER,
      last_seen INTEGER
    );
    CREATE TABLE IF NOT EXISTS inbox (
      id TEXT PRIMARY KEY,
      from_user TEXT NOT NULL,
      to_user TEXT NOT NULL,
      type TEXT NOT NULL,
      group_id TEXT,
      iv TEXT NOT NULL,
      ciphertext TEXT NOT NULL,
      ts INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS inbox_to_ts ON inbox(to_user, ts);
    CREATE TABLE IF NOT EXISTS invites (
      id TEXT PRIMARY KEY,
      code_hash TEXT NOT NULL,
      created_by TEXT NOT NULL,
      created_at INTEGER,
      expires_at INTEGER,
      used_by TEXT,
      used_at INTEGER,
      revoked_at INTEGER
    );
    CREATE TABLE IF NOT EXISTS audit (
      id TEXT PRIMARY KEY,
      actor TEXT,
      action TEXT,
      target TEXT,
      ts INTEGER
    );
    CREATE TABLE IF NOT EXISTS push_subs (
      endpoint TEXT PRIMARY KEY,
      username TEXT NOT NULL,
      p256dh TEXT NOT NULL,
      auth TEXT NOT NULL,
      created_at INTEGER
    );
    CREATE TABLE IF NOT EXISTS meta (
      key TEXT PRIMARY KEY,
      value TEXT
    );
  `);

  const migrated = sql.prepare("SELECT value FROM meta WHERE key='migrated_json'").get();
  if (!migrated && legacyJsonPath && fs.existsSync(legacyJsonPath)) {
    let legacy = { users: {}, inbox: [], invites: [], audit: [] };
    try { legacy = JSON.parse(fs.readFileSync(legacyJsonPath, 'utf8')); } catch {}
    const insertAll = sql.transaction(() => {
      for (const [username, u] of Object.entries(legacy.users || {})) {
        sql.prepare(`INSERT OR REPLACE INTO users
          (username, public_key, profile, role, disabled, invited_by, token_hash, created_at, last_seen)
          VALUES (@username, @public_key, @profile, @role, @disabled, @invited_by, @token_hash, @created_at, @last_seen)`).run({
          username,
          public_key: JSON.stringify(u.publicKey || null),
          profile: JSON.stringify(u.profile || { displayName: username, avatar: '💬' }),
          role: u.role || 'member',
          disabled: u.disabled ? 1 : 0,
          invited_by: u.invitedBy || null,
          token_hash: u.tokenHash || '',
          created_at: u.createdAt || Date.now(),
          last_seen: u.lastSeen || 0,
        });
      }
      for (const m of legacy.inbox || []) {
        sql.prepare(`INSERT OR REPLACE INTO inbox
          (id, from_user, to_user, type, group_id, iv, ciphertext, ts)
          VALUES (@id, @from_user, @to_user, @type, @group_id, @iv, @ciphertext, @ts)`).run({
          id: m.id,
          from_user: m.from,
          to_user: m.to,
          type: m.type || 'message',
          group_id: m.groupId || null,
          iv: m.iv,
          ciphertext: m.ciphertext,
          ts: m.ts || Date.now(),
        });
      }
      for (const i of legacy.invites || []) {
        sql.prepare(`INSERT OR REPLACE INTO invites
          (id, code_hash, created_by, created_at, expires_at, used_by, used_at, revoked_at)
          VALUES (@id, @code_hash, @created_by, @created_at, @expires_at, @used_by, @used_at, @revoked_at)`).run({
          id: i.id,
          code_hash: i.codeHash,
          created_by: i.createdBy,
          created_at: i.createdAt || null,
          expires_at: i.expiresAt || null,
          used_by: i.usedBy || null,
          used_at: i.usedAt || null,
          revoked_at: i.revokedAt || null,
        });
      }
      for (const a of legacy.audit || []) {
        sql.prepare(`INSERT OR REPLACE INTO audit (id, actor, action, target, ts)
          VALUES (@id, @actor, @action, @target, @ts)`).run(a);
      }
      sql.prepare("INSERT OR REPLACE INTO meta (key, value) VALUES ('migrated_json', ?)").run(String(Date.now()));
    });
    insertAll();
    try { fs.renameSync(legacyJsonPath, legacyJsonPath + '.migrated'); } catch {}
  }

  function load() {
    const users = {};
    for (const row of sql.prepare('SELECT * FROM users').all()) {
      users[row.username] = {
        publicKey: JSON.parse(row.public_key),
        profile: JSON.parse(row.profile),
        role: row.role,
        disabled: !!row.disabled,
        invitedBy: row.invited_by,
        tokenHash: row.token_hash,
        createdAt: row.created_at,
        lastSeen: row.last_seen,
      };
    }
    const inbox = sql.prepare('SELECT * FROM inbox').all().map(m => ({
      id: m.id, from: m.from_user, to: m.to_user, type: m.type,
      groupId: m.group_id, iv: m.iv, ciphertext: m.ciphertext, ts: m.ts,
    }));
    const invites = sql.prepare('SELECT * FROM invites').all().map(i => ({
      id: i.id, codeHash: i.code_hash, createdBy: i.created_by,
      createdAt: i.created_at, expiresAt: i.expires_at,
      usedBy: i.used_by, usedAt: i.used_at, revokedAt: i.revoked_at,
    }));
    const audit = sql.prepare('SELECT * FROM audit ORDER BY ts').all();
    return { users, inbox, invites, audit };
  }

  const saveUsers = sql.prepare(`INSERT OR REPLACE INTO users
    (username, public_key, profile, role, disabled, invited_by, token_hash, created_at, last_seen)
    VALUES (@username, @public_key, @profile, @role, @disabled, @invited_by, @token_hash, @created_at, @last_seen)`);
  const saveInbox = sql.prepare(`INSERT OR REPLACE INTO inbox
    (id, from_user, to_user, type, group_id, iv, ciphertext, ts)
    VALUES (@id, @from_user, @to_user, @type, @group_id, @iv, @ciphertext, @ts)`);
  const saveInvite = sql.prepare(`INSERT OR REPLACE INTO invites
    (id, code_hash, created_by, created_at, expires_at, used_by, used_at, revoked_at)
    VALUES (@id, @code_hash, @created_by, @created_at, @expires_at, @used_by, @used_at, @revoked_at)`);
  const saveAudit = sql.prepare(`INSERT OR REPLACE INTO audit (id, actor, action, target, ts)
    VALUES (@id, @actor, @action, @target, @ts)`);

  function save(db) {
    const tx = sql.transaction(() => {
      sql.prepare('DELETE FROM users').run();
      sql.prepare('DELETE FROM inbox').run();
      sql.prepare('DELETE FROM invites').run();
      sql.prepare('DELETE FROM audit').run();
      for (const [username, u] of Object.entries(db.users || {})) {
        saveUsers.run({
          username,
          public_key: JSON.stringify(u.publicKey || null),
          profile: JSON.stringify(u.profile || { displayName: username, avatar: '💬' }),
          role: u.role || 'member',
          disabled: u.disabled ? 1 : 0,
          invited_by: u.invitedBy || null,
          token_hash: u.tokenHash || '',
          created_at: u.createdAt || Date.now(),
          last_seen: u.lastSeen || 0,
        });
      }
      for (const m of db.inbox || []) {
        saveInbox.run({
          id: m.id, from_user: m.from, to_user: m.to, type: m.type || 'message',
          group_id: m.groupId || null, iv: m.iv, ciphertext: m.ciphertext, ts: m.ts || Date.now(),
        });
      }
      for (const i of db.invites || []) {
        saveInvite.run({
          id: i.id, code_hash: i.codeHash, created_by: i.createdBy,
          created_at: i.createdAt || null, expires_at: i.expiresAt || null,
          used_by: i.usedBy || null, used_at: i.usedAt || null, revoked_at: i.revokedAt || null,
        });
      }
      for (const a of db.audit || []) {
        saveAudit.run({
          id: a.id, actor: a.actor || null, action: a.action || null,
          target: a.target || null, ts: a.ts || Date.now(),
        });
      }
    });
    tx();
  }

  function listPush(username) {
    return sql.prepare('SELECT * FROM push_subs WHERE username=?').all(username);
  }
  function upsertPush(username, sub) {
    sql.prepare(`INSERT OR REPLACE INTO push_subs (endpoint, username, p256dh, auth, created_at)
      VALUES (?, ?, ?, ?, ?)`).run(sub.endpoint, username, sub.keys.p256dh, sub.keys.auth, Date.now());
  }
  function deletePush(endpoint) {
    sql.prepare('DELETE FROM push_subs WHERE endpoint=?').run(endpoint);
  }
  function deletePushForUser(username, endpoint) {
    if (endpoint) sql.prepare('DELETE FROM push_subs WHERE username=? AND endpoint=?').run(username, endpoint);
    else sql.prepare('DELETE FROM push_subs WHERE username=?').run(username);
  }

  async function backup(backupDir, keep = 48) {
    fs.mkdirSync(backupDir, { recursive: true, mode: 0o700 });
    try { fs.chmodSync(backupDir, 0o700); } catch {}
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    const dest = path.join(backupDir, `interchat-${stamp}.db`);
    await sql.backup(dest);
    try { fs.chmodSync(dest, 0o600); } catch {}
    const files = fs.readdirSync(backupDir).filter(f => f.startsWith('interchat-') && f.endsWith('.db')).sort();
    while (files.length > keep) {
      const old = files.shift();
      try { fs.unlinkSync(path.join(backupDir, old)); } catch {}
    }
    return dest;
  }

  return { sql, load, save, listPush, upsertPush, deletePush, deletePushForUser, backup };
}

module.exports = { openStore };
