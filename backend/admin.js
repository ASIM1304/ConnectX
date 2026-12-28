// Admin sign-in is separate from user accounts; its details come only from .env
import crypto from 'node:crypto';
import express from 'express';
import jwt from 'jsonwebtoken';
import { fileURLToPath } from 'node:url';
import { totp } from './totp.js';

export default function admin(app, db, io, auth, secret) {
  const email = String(process.env.ADMIN_EMAIL ?? '').toLowerCase();
  const password = process.env.ADMIN_PASSWORD ?? '';
  const digest = (v) => crypto.createHash('sha256').update(v).digest();
  let fails = [], usedStep = 0;
  const twofa = process.env.ADMIN_TOTP_SECRET ?? '';
  // Accepts one step of clock drift, and each code only once
  const codeOk = (code) => {
    if (!twofa) return true;
    const now = Math.floor(Date.now() / 30000);
    const step = [now - 1, now, now + 1].find((s) => s > usedStep && totp(twofa, s) === String(code ?? '').trim());
    if (step) usedStep = step;
    return !!step;
  };
  const only = (req, res, next) => {
    try {
      if (jwt.verify((req.headers.authorization ?? '').replace('Bearer ', ''), secret).admin !== true) throw new Error();
      next();
    } catch { res.status(401).json({ error: 'Admin login required' }); }
  };

  const log = (action, target = null, reason = null) =>
    db.query('INSERT INTO audit (action, target, reason) VALUES ($1,$2,$3)', [action, target, reason]);
  const mask = (v) => !v ? '' : v.includes('@') ? v : /^\+?\d+$/.test(v) ? `***${v.slice(-3)}` : v;

  app.get('/admin', (req, res) => res.sendFile(fileURLToPath(new URL('./admin.html', import.meta.url))));

  app.post('/admin/check', express.json(), (req, res) =>
    res.json({ admin: !!email && String(req.body?.email ?? '').trim().toLowerCase() === email, twofa: !!twofa }));

  app.post('/admin/login', express.json(), async (req, res) => {
    fails = fails.filter((t) => Date.now() - t < 900000);
    if (fails.length >= 5) return res.status(429).json({ error: 'Too many tries. Wait 15 minutes.' });
    const ok = email && password && crypto.timingSafeEqual(
      digest(`${String(req.body?.email ?? '').trim().toLowerCase()}\n${req.body?.password ?? ''}`), digest(`${email}\n${password}`)) && codeOk(req.body?.code);
    if (!ok) {
      fails.push(Date.now());
      await log('failed admin sign-in');
      return res.status(401).json({ error: twofa ? 'Wrong email, password or 6-digit code' : 'Wrong admin email or password' });
    }
    await log('admin sign-in');
    res.json({ token: jwt.sign({ admin: true }, secret, { expiresIn: '30m' }) });
  });

  app.get('/admin/data', only, async (req, res) => res.json({
    users: (await db.query(`SELECT u.id, u.username, u.login, u.suspended, u.created_at, u.last_seen,
      (SELECT count(DISTINCT reporter)::int FROM reports WHERE reported=u.id) AS reporters FROM users u ORDER BY u.id`))
      .rows.map((u) => ({ ...u, login: mask(u.login) })),
    reports: (await db.query(`SELECT r.id, r.reported, r.text, r.done, r.outcome, r.category, r.created_at, a.username AS by, b.username AS against
      FROM reports r JOIN users a ON a.id=r.reporter JOIN users b ON b.id=r.reported ORDER BY r.done, r.id DESC LIMIT 200`)).rows,
    audit: (await db.query('SELECT * FROM audit ORDER BY id DESC LIMIT 200')).rows,
  }));

  app.get('/admin/users/:id', only, async (req, res) => {
    const id = Number(req.params.id) || 0;
    res.json({
      events: (await db.query('SELECT action, created_at FROM events WHERE user_id=$1 ORDER BY id DESC LIMIT 30', [id])).rows,
      // md5 is only a label here, so the real session id never reaches the browser
      sessions: (await db.query('SELECT md5(sid) AS ref, agent, last_seen, revoked FROM sessions WHERE user_id=$1 ORDER BY last_seen DESC LIMIT 20', [id])).rows,
    });
  });

  app.post('/admin/users/:id/revoke', only, express.json(), async (req, res) => {
    const id = Number(req.params.id) || 0;
    const r = await db.query('UPDATE sessions SET revoked=true WHERE user_id=$1 AND md5(sid)=$2 RETURNING sid', [id, String(req.body?.ref ?? '')]);
    if (!r.rows[0]) return res.status(404).json({ error: 'Session not found' });
    io.in(`sid:${r.rows[0].sid}`).disconnectSockets(true);
    await log('session revoked', id, String(req.body?.reason ?? '').slice(0, 300));
    res.json({ ok: true });
  });

  app.get('/admin/health', only, async (req, res) => {
    const start = Date.now();
    const size = (await db.query('SELECT pg_size_pretty(pg_database_size(current_database())) AS s')).rows[0].s;
    res.json({ 'Database reply': `${Date.now() - start} ms`, 'Database size': size, 'Live connections': io.engine.clientsCount,
      'Server running': `${Math.floor(process.uptime() / 60)} min`, 'Server memory': `${Math.round(process.memoryUsage().rss / 1048576)} MB`,
      'Admin 2FA': twofa ? 'On' : 'Off' });
  });

  app.post('/admin/users/:id', only, async (req, res) => {
    const id = Number(req.params.id) || 0, action = req.body?.action;
    if (action === 'delete') {
      for (const sql of ['DELETE FROM messages WHERE sender_id=$1 OR receiver_id=$1', 'DELETE FROM friends WHERE from_id=$1 OR to_id=$1',
        'DELETE FROM blocks WHERE blocker=$1 OR blocked=$1', 'DELETE FROM sessions WHERE user_id=$1', 'DELETE FROM events WHERE user_id=$1', 'DELETE FROM users WHERE id=$1'])
        await db.query(sql, [id]);
    } else if (action === 'suspend' || action === 'restore') {
      await db.query('UPDATE users SET suspended=$2 WHERE id=$1', [id, action === 'suspend']);
    } else return res.status(400).json({ error: 'Unknown action' });
    await log(action, id, String(req.body?.reason ?? '').slice(0, 300));
    if (action !== 'restore') io.in(`user:${id}`).disconnectSockets(true);
    res.json({ ok: true });
  });

  app.post('/admin/reports/:id', only, async (req, res) => {
    const id = Number(req.params.id) || 0, outcome = req.body?.outcome === 'dismissed' ? 'dismissed' : 'resolved';
    const r = await db.query('UPDATE reports SET done=true, outcome=$2 WHERE id=$1 AND NOT done', [id, outcome]);
    if (!r.rowCount) return res.status(409).json({ error: 'Report already handled' });
    await log(`report ${outcome}`, id);
    res.json({ ok: true });
  });

  app.post('/report/:id', auth, async (req, res) => {
    const id = Number(req.params.id) || 0, text = String(req.body?.text ?? '').trim();
    if (!text || text.length > 1000 || id === req.userId) return res.status(400).json({ error: 'Write your complaint (up to 1000 characters)' });
    const category = ['Spam', 'Harassment', 'Impersonation', 'Fake account', 'Scam or suspicious link', 'Abusive profile'].find((c) => c === req.body?.category) ?? 'Other';
    const r = await db.query('INSERT INTO reports (reporter, reported, text, category) SELECT $1, id, $3, $4 FROM users WHERE id=$2', [req.userId, id, text, category]);
    res.status(r.rowCount ? 200 : 404).json(r.rowCount ? { ok: true } : { error: 'User not found' });
  });

  app.post('/username', auth, async (req, res) => {
    const name = String(req.body?.username ?? '').trim().toLowerCase();
    if (!/^[a-z][a-z0-9_]{2,19}$/.test(name) || name.startsWith('user_')) return res.status(400).json({ error: 'Start with a letter; 3-20 letters, numbers or _' });
    try {
      // Keeps what this person signs in with, even after the public name changes
      await db.query('UPDATE users SET login=COALESCE(login, username), username=$2 WHERE id=$1', [req.userId, name]);
    } catch { return res.status(409).json({ error: 'Username taken' }); }
    await db.query('DELETE FROM aliases WHERE user_id=$1', [req.userId]);
    res.json({ ok: true });
  });
}
