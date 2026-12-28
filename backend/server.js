import groups from './groups.js';
import messaging from './messaging.js';
import admin from './admin.js';
import express from 'express';
import cors from 'cors';
import http from 'node:http';
import os from 'node:os';
import { fileURLToPath } from 'node:url';
import fs from 'node:fs';
import crypto from 'node:crypto';
import { promisify } from 'node:util';
import jwt from 'jsonwebtoken';
import pg from 'pg';
import { Server } from 'socket.io';

const SECRET = process.env.JWT_SECRET;
if (!SECRET) throw new Error('Set JWT_SECRET in .env');
const db = new pg.Pool({ connectionString: process.env.DATABASE_URL });
await db.query(fs.readFileSync(new URL('./schema.sql', import.meta.url), 'utf8'));

const scrypt = promisify(crypto.scrypt);
const hash = async (pw, salt = crypto.randomBytes(16).toString('hex')) =>
  `${salt}:${(await scrypt(pw, salt, 64)).toString('hex')}`;
const session = (u) => ({
  token: jwt.sign({ id: u.id, sid: crypto.randomUUID() }, SECRET, { expiresIn: '7d' }),
  user: { id: u.id, username: u.username },
});

const app = express();
app.use(cors(), express.json({ limit: '50mb' }));
// For load balancers and Docker: healthy only if the database answers
app.get('/health', (req, res) => db.query('SELECT 1').then(
  () => res.json({ ok: true }), () => res.status(503).json({ ok: false })));
// The built web app, so phones only need a browser
app.use(express.static(fileURLToPath(new URL('../mobile/build/web', import.meta.url))));

const creds = (req) => {
  const username = String(req.body?.username ?? '').trim().toLowerCase();
  const password = String(req.body?.password ?? '');
  return /^([a-z0-9_]{3,20}|\+?[0-9]{7,15}|[^\s@]+@[^\s@]+\.[a-z]{2,})$/.test(username) && username.length <= 100 && password.length >= 8 && password.length <= 100
    ? { username, password } : null;
};

const event = (id, action) => db.query('INSERT INTO events (user_id, action) VALUES ($1,$2)', [id, action]);

app.post('/register', async (req, res) => {
  const c = creds(req);
  const key = String(req.body?.publicKey ?? '');
  if (!c || !/^[A-Za-z0-9+/]{43}=$/.test(key)) return res.status(400).json({ error: 'Username 3-20 letters/numbers, password 8+ characters' });
  if (c.username === process.env.ADMIN_EMAIL?.toLowerCase()) return res.status(409).json({ error: 'This email cannot be used' });
  // An email or phone number is private, so it never becomes the public name
  const contact = !/^[a-z][a-z0-9_]*$/.test(c.username);
  if ((await db.query('SELECT 1 FROM users WHERE COALESCE(login, username)=$1', [c.username])).rowCount)
    return res.status(409).json({ error: 'Account already exists' });
  const r = await db.query(
    'INSERT INTO users (username, password_hash, public_key, login) VALUES ($1,$2,$3,$4) ON CONFLICT DO NOTHING RETURNING *',
    [contact ? `user_${crypto.randomBytes(5).toString('hex')}` : c.username, await hash(c.password), key, contact ? c.username : null]);
  if (!r.rows[0]) return res.status(409).json({ error: 'Username or account already taken' });
  await event(r.rows[0].id, 'registered');
  res.status(201).json(session(r.rows[0]));
});

// Ten wrong passwords for one name from one address means a 15 minute wait
const wrong = new Map();
const same = async (pw, stored) => (await hash(pw, stored.split(':')[0])) === stored;

app.post('/login', async (req, res) => {
  const c = creds(req);
  const slot = `${req.ip}|${c?.username}`;
  const tries = (wrong.get(slot) ?? []).filter((t) => Date.now() - t < 900000);
  if (tries.length >= 10) return res.status(429).json({ error: 'Too many tries. Wait 15 minutes.' });
  let u = c && (await db.query('SELECT * FROM users WHERE COALESCE(login, username)=$1', [c.username])).rows[0];
  let wrapped;
  if (c && !(u && await same(c.password, u.password_hash))) {
    // Not the email, phone or first name: try the current username
    const other = (await db.query(`SELECT u.*, a.password_hash AS alias_hash, a.wrapped FROM users u
      JOIN aliases a ON a.user_id=u.id AND a.name=u.username WHERE u.username=$1`, [c.username])).rows[0];
    if (other && await same(c.password, other.alias_hash)) ({ wrapped } = u = other);
    else {
      if (u ?? other) await event((u ?? other).id, 'failed login');
      u = null;
    }
  }
  if (!u) {
    wrong.set(slot, [...tries, Date.now()]);
    return res.status(401).json({ error: 'Wrong username or password' });
  }
  wrong.delete(slot);
  if (u.suspended) return res.status(403).json({ error: 'This account is suspended' });
  await event(u.id, 'login');
  res.json({ ...session(u), wrapped });
});

// One row per login, so a device can be seen and signed out
const live = async (t, agent) => (await db.query(`INSERT INTO sessions (sid, user_id, agent) VALUES ($1,$2,$3)
  ON CONFLICT (sid) DO UPDATE SET last_seen=now() RETURNING revoked OR (SELECT suspended FROM users WHERE id=sessions.user_id) AS revoked`,
  [t.sid ?? `old-${t.id}`, t.id, String(agent ?? '').slice(0, 200)])).rows[0].revoked === false;

const auth = async (req, res, next) => {
  try {
    const t = jwt.verify((req.headers.authorization ?? '').replace('Bearer ', ''), SECRET);
    if (!(await live(t, req.headers['user-agent']))) throw new Error('signed out');
    req.userId = t.id;
    req.sid = t.sid;
    next();
  } catch { res.status(401).json({ error: 'Please log in again' }); }
};

// Username sign-in for accounts made with an email or phone number. Needs the account password again.
app.post('/alias', auth, async (req, res) => {
  const { current, password, wrapped } = req.body ?? {};
  if ([current, password, wrapped].some((x) => typeof x !== 'string' || x.length < 8 || x.length > 500))
    return res.status(400).json({ error: 'Bad request' });
  const u = (await db.query('SELECT username, password_hash FROM users WHERE id=$1', [req.userId])).rows[0];
  if (!(await same(current, u.password_hash))) return res.status(401).json({ error: 'Wrong password' });
  await db.query(`INSERT INTO aliases VALUES ($1,$2,$3,$4)
    ON CONFLICT (user_id) DO UPDATE SET name=$2, password_hash=$3, wrapped=$4`,
    [req.userId, u.username, await hash(password), wrapped]);
  res.json({ ok: true });
});

app.get('/devices', auth, async (req, res) => res.json((await db.query(
  'SELECT sid, agent, last_seen FROM sessions WHERE user_id=$1 AND NOT revoked ORDER BY last_seen DESC LIMIT 20', [req.userId]))
  .rows.map((d) => ({ ...d, current: d.sid === req.sid }))));

app.delete('/devices/:sid', auth, async (req, res) => {
  const r = await db.query('UPDATE sessions SET revoked=true WHERE sid=$1 AND user_id=$2', [req.params.sid, req.userId]);
  if (r.rowCount) io.in(`sid:${req.params.sid}`).disconnectSockets(true);
  res.json({ ok: true });
});

// Bio and photo are sent only to accepted friends
// Fetching the chat list means messages have reached this device
app.get('/users', auth, async (req, res, next) => {
  const r = await db.query(
    'UPDATE messages SET delivered_at=now() WHERE receiver_id=$1 AND delivered_at IS NULL RETURNING sender_id', [req.userId]);
  if (r.rowCount) changed(...new Set(r.rows.map((x) => x.sender_id)));
  next();
});

app.get('/users', auth, async (req, res) => res.json((await db.query(
  `SELECT u.id, u.username, u.public_key,
     CASE WHEN EXISTS (SELECT 1 FROM blocks WHERE blocker=$1 AND blocked=u.id) THEN 'blocked' WHEN f.accepted THEN 'friends' WHEN f.from_id=$1 THEN 'sent'
          WHEN f.to_id=$1 THEN 'received' ELSE 'none' END AS status,
     CASE WHEN (u.about_vis='everyone' AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker=u.id AND blocked=$1)) OR (u.about_vis='contacts' AND f.accepted) THEN u.bio END AS bio, p.pinned, p.archived,
     (SELECT c.hide AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.id > c.upto AND ((m.sender_id=u.id AND m.receiver_id=$1)
       OR (m.sender_id=$1 AND m.receiver_id=u.id))) FROM cleared c WHERE c.user_id=$1 AND c.friend_id=u.id) AS hidden,
     (SELECT count(*)::int FROM messages m WHERE m.sender_id=u.id AND m.receiver_id=$1 AND m.seen_at IS NULL) AS unread, u.show_online, CASE WHEN ((u.seen_vis='everyone' AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker=u.id AND blocked=$1)) OR (u.seen_vis='contacts' AND f.accepted)) AND u.show_online THEN u.last_seen END AS last_seen, CASE WHEN (u.photo_vis='everyone' AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker=u.id AND blocked=$1)) OR (u.photo_vis='contacts' AND f.accepted) THEN u.avatar END AS avatar, CASE WHEN (u.photo_vis='everyone' AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker=u.id AND blocked=$1)) OR (u.photo_vis='contacts' AND f.accepted) THEN u.banner END AS banner
   FROM users u LEFT JOIN chat_prefs p ON p.user_id=$1 AND p.friend_id=u.id LEFT JOIN friends f ON (f.from_id=$1 AND f.to_id=u.id) OR (f.to_id=$1 AND f.from_id=u.id)
   WHERE u.id<>$1 AND u.username NOT LIKE 'user\\_%' ORDER BY u.username`, [req.userId])).rows.map((u) =>
  ({ ...u, online: u.status === 'friends' && u.show_online !== false && io.sockets.adapter.rooms.has(`user:${u.id}`) }))));

// Clear chat or delete chat: only for the person who asks
app.post('/clear/:id', auth, async (req, res) => {
  const other = Number(req.params.id) || 0;
  await db.query('UPDATE messages SET seen_at=now() WHERE receiver_id=$1 AND sender_id=$2 AND seen_at IS NULL', [req.userId, other]);
  await db.query(`INSERT INTO cleared VALUES ($1,$2, (SELECT COALESCE(max(id),0) FROM messages), $3)
    ON CONFLICT (user_id, friend_id) DO UPDATE SET upto=EXCLUDED.upto, hide=$3`, [req.userId, other, req.body?.hide === true]);
  changed(req.userId);
  res.json({ ok: true });
});

// Newest visible message of each chat, for previews
app.get('/last', auth, async (req, res) => res.json((await db.query(`SELECT DISTINCT ON (friend) * FROM (
    SELECT CASE WHEN sender_id=$1 THEN receiver_id ELSE sender_id END AS friend, id, sender_id, view_once, created_at,
      deleted_at IS NOT NULL AS deleted,
      CASE WHEN NOT view_once AND length(box) < 20000 THEN box END AS box
    FROM messages WHERE (sender_id=$1 OR receiver_id=$1) AND (expires_at IS NULL OR expires_at > now())
      AND id NOT IN (SELECT message_id FROM hidden WHERE user_id=$1)) m
  WHERE id > COALESCE((SELECT upto FROM cleared c WHERE c.user_id=$1 AND c.friend_id=m.friend), 0)
  ORDER BY friend, id DESC`, [req.userId])).rows));

app.post('/react/:id', auth, async (req, res) => {
  const emoji = String(req.body?.emoji ?? '');
  if (!['👍', '❤️', '😂', '😮', '😢', '🙏'].includes(emoji)) return res.status(400).json({ error: 'Bad reaction' });
  const m = (await db.query('SELECT id, sender_id, receiver_id FROM messages WHERE id=$1 AND (sender_id=$2 OR receiver_id=$2) AND deleted_at IS NULL',
    [Number(req.params.id) || 0, req.userId])).rows[0];
  if (!m) return res.status(404).json({ error: 'Not found' });
  // The same emoji again takes the reaction off
  const off = await db.query('DELETE FROM reactions WHERE message_id=$1 AND user_id=$2 AND emoji=$3', [m.id, req.userId, emoji]);
  if (!off.rowCount) await db.query('INSERT INTO reactions VALUES ($1,$2,$3) ON CONFLICT (message_id, user_id) DO UPDATE SET emoji=$3', [m.id, req.userId, emoji]);
  io.to([`user:${m.sender_id}`, `user:${m.receiver_id}`]).emit('changed');
  res.json({ ok: true });
});

app.post('/hide/:id', auth, async (req, res) => {
  await db.query(`INSERT INTO hidden SELECT $1, id FROM messages WHERE id=$2 AND (sender_id=$1 OR receiver_id=$1)
    ON CONFLICT DO NOTHING`, [req.userId, Number(req.params.id) || 0]);
  res.json({ ok: true });
});

app.post('/privacy', auth, async (req, res) => {
  const { key, value } = req.body ?? {};
  if (!['photo_vis', 'about_vis', 'seen_vis'].includes(key) || !['everyone', 'contacts', 'nobody'].includes(value))
    return res.status(400).json({ error: 'Bad setting' });
  await db.query(`UPDATE users SET ${key}=$2 WHERE id=$1`, [req.userId, value]);
  res.json({ ok: true });
});

app.post('/prefs/:id', auth, async (req, res) => {
  const { pinned = false, archived = false } = req.body ?? {};
  await db.query(`INSERT INTO chat_prefs VALUES ($1,$2,$3,$4)
    ON CONFLICT (user_id, friend_id) DO UPDATE SET pinned=$3, archived=$4`,
    [req.userId, Number(req.params.id) || 0, pinned === true, archived === true]);
  res.json({ ok: true });
});

app.post('/friends/:id', auth, async (req, res) => {
  const other = Number(req.params.id) || 0, { action } = req.body ?? {};
  const pair = [req.userId, other];
  if (action === 'add') await db.query(
    'INSERT INTO friends (from_id, to_id) SELECT $1, id FROM users WHERE id=$2 AND id<>$1 AND NOT EXISTS (SELECT 1 FROM blocks WHERE (blocker=$1 AND blocked=$2) OR (blocker=$2 AND blocked=$1)) ON CONFLICT DO NOTHING', pair);
  else if (action === 'accept') await db.query('UPDATE friends SET accepted=true WHERE from_id=$2 AND to_id=$1', pair);
  else if (action === 'remove') await db.query(
    'DELETE FROM friends WHERE (from_id=$1 AND to_id=$2) OR (from_id=$2 AND to_id=$1)', pair);
  else if (action === 'block') {
    await db.query('INSERT INTO blocks VALUES ($1,$2) ON CONFLICT DO NOTHING', pair);
    await db.query('DELETE FROM friends WHERE (from_id=$1 AND to_id=$2) OR (from_id=$2 AND to_id=$1)', pair);
  } else if (action === 'unblock') await db.query('DELETE FROM blocks WHERE blocker=$1 AND blocked=$2', pair);
  else return res.status(400).json({ error: 'Unknown action' });
  changed(...pair);
  res.json({ ok: true });
});

app.get('/me', auth, async (req, res) => {
  const me = (await db.query('SELECT username, public_key, bio, avatar, banner, receipts, show_online, photo_vis, about_vis, seen_vis, auto_self FROM users WHERE id=$1', [req.userId])).rows[0];
  if (me && me.username === process.env.OWNER?.toLowerCase()) {
    me.stats = (await db.query(`SELECT count(*)::int AS created,
      count(*) FILTER (WHERE last_seen > now() - interval '1 day')::int AS active FROM users`)).rows[0];
  }
  res.json(me);
});

app.post('/me', auth, async (req, res) => {
  const { bio = '', avatar = null, banner = null, receipts = true, show_online = true } = req.body ?? {};
  const bad = (x) => x !== null && (typeof x !== 'string' || x.length > 400000);
  if (typeof bio !== 'string' || bio.length > 160 || bad(avatar) || bad(banner))
    return res.status(400).json({ error: 'Bio max 160 characters, or picture too large' });
  await db.query('UPDATE users SET bio=$2, avatar=$3, banner=$4, receipts=$5, show_online=$6 WHERE id=$1',
    [req.userId, bio, avatar, banner, receipts === true, show_online !== false]);
  res.json({ ok: true });
});

app.post('/auto', auth, async (req, res) => {
  const { self = null, boxes = {} } = req.body ?? {};
  const list = self ? Object.entries(boxes) : [];
  await db.query('UPDATE users SET auto_self=$2 WHERE id=$1', [req.userId, self]);
  await db.query('DELETE FROM auto_replies WHERE user_id=$1 AND NOT (friend_id = ANY($2::int[]))',
    [req.userId, list.map(([id]) => Number(id))]);
  for (const [id, box] of list) await db.query(
    `INSERT INTO auto_replies (user_id, friend_id, box) VALUES ($1,$2,$3)
     ON CONFLICT (user_id, friend_id) DO UPDATE SET box=$3`, [req.userId, Number(id), String(box).slice(0, 5000)]);
  res.json({ ok: true });
});

const server = http.createServer(app);
const io = new Server(server, { cors: { origin: '*' } });
const changed = (...ids) => io.to(ids.map((i) => `user:${i}`)).emit('changed');
groups(app, db, auth, changed);
messaging(app, db, auth, changed);
// 0 = the sender can delete for everyone at any time
const DELETE_HOURS = Number(process.env.DELETE_HOURS) || 0;
admin(app, db, io, auth, SECRET);
const LIVE = '(expires_at IS NULL OR expires_at > now())';
const TTLS = [-1, 0, 30, 60, 300, 3600, 86400, 604800]; // seconds, 0 = keep

app.post('/messages', auth, async (req, res) => {
  const { to, box, clientId, ttl = 0, viewOnce = false } = req.body ?? {};
  // 9.4M characters is roughly a 5 MB file after encryption and encoding
  if (!Number.isInteger(to) || typeof box !== 'string' || !box || box.length > 47_000_000 ||
      typeof clientId !== 'string' || !TTLS.includes(ttl))
    return res.status(400).json({ error: 'Invalid message or file too large' });
  const friend = await db.query(
    'SELECT 1 FROM friends WHERE accepted AND ((from_id=$1 AND to_id=$2) OR (from_id=$2 AND to_id=$1))', [req.userId, to]);
  if (!friend.rowCount) return res.status(403).json({ error: 'You can only message friends' });
  await db.query(
    `INSERT INTO messages (sender_id, receiver_id, client_id, box, view_once, vanish, expires_at)
     VALUES ($1,$2,$3,$4,$5, $6::int = -1, CASE WHEN $6::int > 0 THEN now() + make_interval(secs => $6::int) END)
     ON CONFLICT (sender_id, client_id) DO NOTHING`,
    [req.userId, to, clientId, box, viewOnce === true, ttl]);
  // Auto reply: encrypted in advance by the receiver, sent at most once in 12 hours
  const auto = await db.query(`UPDATE auto_replies SET last_sent=now() WHERE user_id=$1 AND friend_id=$2
    AND (last_sent IS NULL OR last_sent < now() - interval '12 hours') RETURNING box`, [to, req.userId]);
  if (auto.rows[0]) await db.query(`INSERT INTO messages (sender_id, receiver_id, client_id, box, vanish, expires_at)
    VALUES ($1,$2,$3,$4, $5::int = -1, CASE WHEN $5::int > 0 THEN now() + make_interval(secs => $5::int) END)`,
    [to, req.userId, `auto-${crypto.randomUUID()}`, auto.rows[0].box, ttl]);
  changed(req.userId, to);
  res.status(201).json({ ok: true });
});

app.get('/messages/:other', auth, async (req, res) => {
  const other = Number(req.params.other);
  if (!Number.isInteger(other)) return res.status(400).json({ error: 'Bad user' });
  // deep=1 loads further back, to jump to an older message
  const r = await db.query(
    `SELECT * FROM (SELECT id, sender_id, receiver_id, view_once, deleted_at IS NOT NULL AS deleted, pinned,
        EXISTS (SELECT 1 FROM stars s WHERE s.user_id=$1 AND s.message_id=messages.id) AS starred, expires_at, created_at,
        view_once AND box IS NULL AS opened, delivered_at IS NOT NULL AS delivered,
        edited_at IS NOT NULL AS edited, seen_at IS NOT NULL AND (SELECT bool_and(receipts) FROM users WHERE id IN ($1,$2)) AS read,
        CASE WHEN NOT view_once AND length(box) < 20000 THEN box END AS box,
        (SELECT string_agg(emoji, '') FROM reactions r WHERE r.message_id = messages.id) AS reaction
      FROM messages WHERE ((sender_id=$1 AND receiver_id=$2) OR (sender_id=$2 AND receiver_id=$1))
        AND id > COALESCE((SELECT upto FROM cleared WHERE user_id=$1 AND friend_id=$2), 0)
        AND id NOT IN (SELECT message_id FROM hidden WHERE user_id=$1)
        AND ${LIVE} ORDER BY id DESC LIMIT $3) t ORDER BY id`, [req.userId, other, req.query.deep ? 1000 : 100]);
  const seen = await db.query('UPDATE messages SET seen_at=now() WHERE receiver_id=$1 AND sender_id=$2 AND seen_at IS NULL',
    [req.userId, other]);
  if (seen.rowCount) changed(req.userId, other);
  res.json(r.rows);
});

// Leaving a chat erases what you have seen, but keeps unopened view-once media
// Erases "when chat is closed" messages that have been seen. Unopened view-once media stays.
const pair = (a, b) => [Math.min(a, b), Math.max(a, b)];
const purge = async (me, other) => {
  const t = await db.query('SELECT ttl FROM timers WHERE low=$1 AND high=$2', pair(me, other));
  const all = (t.rows[0]?.ttl ?? -1) === -1;
  const r = await db.query(`DELETE FROM messages WHERE (vanish OR $3) AND seen_at IS NOT NULL AND (NOT view_once OR box IS NULL)
    AND receiver_id=$1 AND sender_id=$2`, [me, other, all]);
  if (r.rowCount) changed(me, other);
};
app.post('/leave/:other', auth, async (req, res) => {
  await purge(req.userId, Number(req.params.other) || 0);
  res.json({ ok: true });
});
app.get('/timer/:other', auth, async (req, res) => {
  const r = await db.query('SELECT ttl FROM timers WHERE low=$1 AND high=$2', pair(req.userId, Number(req.params.other) || 0));
  res.json({ ttl: r.rows[0]?.ttl ?? -1 });
});
app.post('/timer/:other', auth, async (req, res) => {
  const other = Number(req.params.other) || 0;
  if (!TTLS.includes(req.body?.ttl)) return res.status(400).json({ error: 'Bad timer' });
  await db.query('INSERT INTO timers VALUES ($1,$2,$3) ON CONFLICT (low, high) DO UPDATE SET ttl=$3',
    [...pair(req.userId, other), req.body.ttl]);
  changed(req.userId, other);
  res.json({ ok: true });
});

const sha = (t) => crypto.createHash('sha256').update(t).digest('hex');
app.post('/recovery', auth, async (req, res) => {
  const code = crypto.randomBytes(12).toString('hex');
  await db.query('UPDATE users SET recovery_hash=$2 WHERE id=$1', [req.userId, sha(code)]);
  res.json({ code });
});

// New password means a new encryption key, so the old messages are erased
app.post('/reset', async (req, res) => {
  const c = creds(req), key = String(req.body?.publicKey ?? '');
  if (!c || !/^[A-Za-z0-9+/]{43}=$/.test(key)) return res.status(400).json({ error: 'Check the username and new password' });
  const r = await db.query(
    `UPDATE users SET password_hash=$2, public_key=$3, recovery_hash=NULL
     WHERE COALESCE(login, username)=$1 AND recovery_hash=$4 RETURNING *`,
    [c.username, await hash(c.password), key, sha(String(req.body.code ?? '').trim().toLowerCase())]);
  if (!r.rows[0]) return res.status(401).json({ error: 'Wrong username or recovery code' });
  await db.query('DELETE FROM messages WHERE sender_id=$1 OR receiver_id=$1', [r.rows[0].id]);
  await db.query('DELETE FROM scheduled WHERE sender_id=$1 OR receiver_id=$1', [r.rows[0].id]);
  await db.query('DELETE FROM aliases WHERE user_id=$1', [r.rows[0].id]);
  await event(r.rows[0].id, 'password reset');
  res.json(session(r.rows[0]));
});

// Large files are fetched only when tapped
app.get('/files/:id', auth, async (req, res) => {
  const r = await db.query(
    `SELECT box FROM messages WHERE id=$1 AND $2 IN (sender_id, receiver_id) AND box IS NOT NULL AND NOT view_once AND ${LIVE}`,
    [Number(req.params.id) || 0, req.userId]);
  if (!r.rows[0]) return res.status(404).json({ error: 'No longer available' });
  res.json(r.rows[0]);
});

// View once: the row is locked, returned one time, then erased
app.post('/open/:id', auth, async (req, res) => {
  const r = await db.query(
    `WITH old AS (SELECT id, box, sender_id FROM messages
       WHERE id=$1 AND receiver_id=$2 AND view_once AND box IS NOT NULL AND ${LIVE} FOR UPDATE)
     UPDATE messages m SET box=NULL FROM old WHERE m.id=old.id RETURNING old.box, old.sender_id`,
    [Number(req.params.id) || 0, req.userId]);
  if (!r.rows[0]) return res.status(410).json({ error: 'Already viewed or expired' });
  changed(req.userId, r.rows[0].sender_id);
  res.json({ box: r.rows[0].box });
});

setInterval(() => db.query('DELETE FROM messages WHERE expires_at <= now()').catch(console.error), 5000);

io.use(async (socket, next) => {
  try {
    const t = jwt.verify(socket.handshake.auth.token, SECRET);
    if (!(await live(t, socket.handshake.headers['user-agent']))) throw new Error('signed out');
    socket.userId = t.id;
    socket.sid = t.sid;
    next();
  }
  catch { next(new Error('unauthorized')); }
});
io.on('connection', (socket) => {
  socket.join(`user:${socket.userId}`);
  socket.join(`sid:${socket.sid}`);
  socket.on('chat', (id) => { socket.data.chat = Number(id); });
  socket.on('disconnect', () => socket.data.chat && purge(socket.userId, socket.data.chat).catch(console.error));
  socket.on('typing', (to) => Number.isInteger(to) && io.to(`user:${to}`).emit('typing', socket.userId));
  socket.on('disconnect', () => db.query('UPDATE users SET last_seen=now() WHERE id=$1', [socket.userId]).catch(console.error));
  db.query('UPDATE users SET last_seen=now() WHERE id=$1', [socket.userId]).catch(console.error);
});

app.put('/messages/:id', auth, async (req, res) => {
  const { box } = req.body ?? {};
  if (typeof box !== 'string' || !box || box.length >= 20000) return res.status(400).json({ error: 'Message too long' });
  const r = await db.query(
    'UPDATE messages SET box=$3, edited_at=now() WHERE id=$1 AND sender_id=$2 AND NOT view_once AND deleted_at IS NULL RETURNING receiver_id',
    [Number(req.params.id) || 0, req.userId, box]);
  if (!r.rows[0]) return res.status(404).json({ error: 'Message not found' });
  changed(req.userId, r.rows[0].receiver_id);
  res.json({ ok: true });
});

// Delete for everyone leaves a placeholder; the content itself is erased
app.delete('/messages/:id', auth, async (req, res) => {
  const id = Number(req.params.id) || 0;
  const r = await db.query(`UPDATE messages SET box=NULL, view_once=false, pinned=false, deleted_at=now()
    WHERE id=$1 AND sender_id=$2 AND deleted_at IS NULL
      AND ($3::int = 0 OR created_at > now() - make_interval(hours => $3::int)) RETURNING receiver_id`,
    [id, req.userId, DELETE_HOURS]);
  if (!r.rows[0]) {
    const own = await db.query('SELECT 1 FROM messages WHERE id=$1 AND sender_id=$2 AND deleted_at IS NULL', [id, req.userId]);
    return own.rowCount ? res.status(403).json({ error: 'Too old to delete for everyone' })
      : res.status(404).json({ error: 'Message not found' });
  }
  await db.query('DELETE FROM reactions WHERE message_id=$1', [id]);
  await db.query('DELETE FROM stars WHERE message_id=$1', [id]);
  changed(req.userId, r.rows[0].receiver_id);
  res.json({ ok: true });
});

// Always answer with JSON, never an HTML error page
app.use((req, res) => res.status(404).json({ error: 'Not found. Restart the server with the latest code.' }));
app.use((err, req, res, next) => {
  console.error(err);
  res.status(err.status || 500).json({ error: err.status === 413 ? 'File too large' : 'Server error. See the server window.' });
});

// Stop cleanly on restart or deploy: phones reconnect, and disconnect work finishes first
let stopping = false;
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => {
  if (stopping) return;
  stopping = true;
  setTimeout(() => process.exit(1), 10000).unref(); // never hang
  io.close(() => setTimeout(() => db.end().finally(() => process.exit(0)), 1000));
});

server.listen(process.env.PORT || 5000, '0.0.0.0', () => {
  console.log('ConnectX server running');
  for (const n of Object.values(os.networkInterfaces()).flat())
    if (n.family === 'IPv4' && !n.internal) console.log(`Phone address: http://${n.address}:${process.env.PORT || 5000}`);
});
