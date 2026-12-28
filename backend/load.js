// Load test against a running server on this computer. Use a test database, not real data.
// Usage: npm run load -- 1000      (number of idle connections to hold open)
import pg from 'pg';
import { io } from 'socket.io-client';

const BASE = process.env.LOAD_URL || `http://localhost:${process.env.PORT || 5000}`;
if (!['localhost', '127.0.0.1'].includes(new URL(BASE).hostname)) throw new Error('Local server only: cleanup uses your local database');
const TOTAL = Number(process.argv[2]) || 100, MESSAGES = 200;

const call = async (user, path, body) => {
  const r = await fetch(BASE + path, { method: 'POST', body: JSON.stringify(body),
    headers: { 'content-type': 'application/json', authorization: `Bearer ${user?.token}` } });
  if (!r.ok) throw new Error(`${path} ${r.status}`);
  return r.json();
};
const ids = [], sockets = [];
const make = async (name) => {
  const u = await call(null, '/register', { username: name + (Date.now() % 1e8), password: 'Load@12345', publicKey: 'A'.repeat(43) + '=' });
  ids.push(u.user.id);
  return u;
};
const connect = (user) => new Promise((ok, fail) => {
  const s = io(BASE, { auth: { token: user.token }, transports: ['websocket'], reconnection: false, forceNew: true });
  sockets.push(s);
  s.once('connect', () => ok(s));
  s.once('connect_error', fail);
});
const p95 = (list) => [...list].sort((a, b) => a - b)[Math.ceil(list.length * 0.95) - 1];

try {
  const a = await make('lta'), b = await make('ltb'), idle = await make('lti');
  await call(a, `/friends/${b.user.id}`, { action: 'add' });
  await call(b, `/friends/${a.user.id}`, { action: 'accept' });

  let failed = 0, dropped = 0;
  const start = Date.now();
  for (let i = 0; i < TOTAL; i += 50) {
    await Promise.all(Array.from({ length: Math.min(50, TOTAL - i) },
      () => connect(idle).then((s) => s.on('disconnect', () => dropped++), () => failed++)));
  }
  console.log(`Connected ${TOTAL - failed} of ${TOTAL} in ${Date.now() - start} ms`);

  const listener = await connect(b);
  const save = [], deliver = [];
  let lost = 0;
  for (let i = 0; i < MESSAGES; i++) {
    let timer;
    const t = performance.now();
    const arrived = new Promise((ok) => {
      const done = () => { clearTimeout(timer); ok(performance.now() - t); };
      listener.once('changed', done);
      timer = setTimeout(() => { listener.off('changed', done); ok(null); }, 5000);
    });
    await call(a, '/messages', { to: b.user.id, box: 'x'.repeat(1000), clientId: `load-${i}`, ttl: 0 });
    save.push(performance.now() - t);
    const ms = await arrived;
    if (ms === null) lost++; else deliver.push(ms);
  }
  console.log(`Save p95: ${p95(save).toFixed(0)} ms`);
  console.log(`Delivery notice p95: ${deliver.length ? p95(deliver).toFixed(0) : '-'} ms, missed: ${lost}`);
  console.log(`Idle connections dropped: ${dropped}`);
} finally {
  sockets.forEach((s) => { s.off('disconnect'); s.close(); });
  await new Promise((r) => setTimeout(r, 2000));
  const db = new pg.Client({ connectionString: process.env.DATABASE_URL });
  await db.connect();
  await db.query('DELETE FROM messages WHERE sender_id = ANY($1) OR receiver_id = ANY($1)', [ids]);
  await db.query('DELETE FROM friends WHERE from_id = ANY($1) OR to_id = ANY($1)', [ids]);
  await db.query('DELETE FROM sessions WHERE user_id = ANY($1)', [ids]);
  await db.query('DELETE FROM events WHERE user_id = ANY($1)', [ids]);
  await db.query('DELETE FROM users WHERE id = ANY($1)', [ids]);
  await db.end();
}
