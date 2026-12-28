import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import pg from 'pg';

const URL_ = 'http://localhost:5055';
const call = async (user, method, path, body) => {
  const r = await fetch(URL_ + path, { method, body: body && JSON.stringify(body),
    headers: { 'content-type': 'application/json', authorization: `Bearer ${user?.token}` } });
  return { status: r.status, data: await r.json() };
};

test('ConnectX server', async (t) => {
  const server = spawn(process.execPath, ['server.js'], { env: { ...process.env, PORT: '5055', ADMIN_EMAIL: 'admin@test.local', ADMIN_PASSWORD: 'Test-only-123!' } });
  const ids = [];
  t.after(async () => {
    server.kill();
    const db = new pg.Client({ connectionString: process.env.DATABASE_URL });
    await db.connect();
    await db.query('DELETE FROM messages WHERE sender_id = ANY($1) OR receiver_id = ANY($1)', [ids]);
    await db.query('DELETE FROM friends WHERE from_id = ANY($1) OR to_id = ANY($1)', [ids]);
    await db.query('DELETE FROM users WHERE id = ANY($1)', [ids]);
    await db.end();
  });
  await new Promise((ok, fail) => {
    server.stdout.on('data', (d) => String(d).includes('running') && ok());
    server.stderr.on('data', (d) => process.stderr.write(d));
    server.on('exit', () => fail(new Error('Server did not start')));
  });

  const n = Date.now() % 1e8, publicKey = 'A'.repeat(43) + '=';
  const make = async (name) => {
    const r = await call(null, 'POST', '/register', { username: name + n, password: 'Test@12345', publicKey });
    assert.equal(r.status, 201);
    ids.push(r.data.user.id);
    return r.data;
  };
  const a = await make('zta'), b = await make('ztb');
  const msg = { to: b.user.id, box: 'sealed', clientId: '1' };

  await t.test('duplicate username is refused', async () =>
    assert.equal((await call(null, 'POST', '/register', { username: a.user.username, password: 'Test@12345', publicKey })).status, 409));
  await t.test('strangers cannot message', async () =>
    assert.equal((await call(a, 'POST', '/messages', msg)).status, 403));
  await t.test('request then accept', async () => {
    await call(a, 'POST', `/friends/${b.user.id}`, { action: 'add' });
    await call(a, 'POST', `/friends/${b.user.id}`, { action: 'accept' }); // sender cannot accept
    assert.equal((await call(a, 'GET', '/users')).data.find((u) => u.id === b.user.id).status, 'sent');
    await call(b, 'POST', `/friends/${a.user.id}`, { action: 'accept' });
    assert.equal((await call(a, 'GET', '/users')).data.find((u) => u.id === b.user.id).status, 'friends');
  });
  await t.test('send once, only sender deletes', async () => {
    await call(a, 'POST', '/messages', msg);
    await call(a, 'POST', '/messages', msg);
    const list = (await call(b, 'GET', `/messages/${a.user.id}`)).data;
    assert.equal(list.length, 1);
    assert.equal((await call(b, 'DELETE', `/messages/${list[0].id}`)).status, 404);
    assert.equal((await call(a, 'DELETE', `/messages/${list[0].id}`)).status, 200);
  });
  await t.test('view once opens one time', async () => {
    await call(a, 'POST', '/messages', { ...msg, clientId: '2', viewOnce: true });
    const m = (await call(b, 'GET', `/messages/${a.user.id}`)).data.at(-1);
    assert.equal((await call(b, 'POST', `/open/${m.id}`, {})).status, 200);
    assert.equal((await call(b, 'POST', `/open/${m.id}`, {})).status, 410);
  });
  await t.test('vanish on leaving chat', async () => {
    await call(a, 'POST', '/messages', { ...msg, clientId: '3', ttl: -1 });
    await call(b, 'GET', `/messages/${a.user.id}`);
    await call(b, 'POST', `/leave/${a.user.id}`, {});
    const left = (await call(b, 'GET', `/messages/${a.user.id}`)).data;
    assert.ok(left.every((m) => m.view_once || m.sender_id === b.user.id));
  });
  await t.test('sender leaving keeps the message; delete for me is one-sided', async () => {
    await call(a, 'POST', '/messages', { ...msg, clientId: 'keep', ttl: -1 });
    await call(b, 'GET', `/messages/${a.user.id}`);
    await call(a, 'POST', `/leave/${b.user.id}`, {});
    const got = (await call(b, 'GET', `/messages/${a.user.id}`)).data.at(-1);
    assert.ok(got && !got.view_once);
    await call(b, 'POST', `/hide/${got.id}`, {});
    assert.ok((await call(b, 'GET', `/messages/${a.user.id}`)).data.every((m) => m.id !== got.id));
    assert.ok((await call(a, 'GET', `/messages/${b.user.id}`)).data.some((m) => m.id === got.id));
    await call(b, 'POST', `/leave/${a.user.id}`, {});
  });
  await t.test('privacy hides bio from contacts', async () => {
    const bio = async () => (await call(b, 'GET', '/users')).data.find((u) => u.id === a.user.id).bio;
    await call(a, 'POST', '/privacy', { key: 'about_vis', value: 'nobody' });
    assert.equal(await bio(), null);
    await call(a, 'POST', '/privacy', { key: 'about_vis', value: 'contacts' });
    assert.notEqual(await bio(), null);
    assert.equal((await call(a, 'POST', '/privacy', { key: 'password', value: 'x' })).status, 400);
  });
  await t.test('groups: only members can read and write', async () => {
    const c = await make('c');
    const { id } = (await call(a, 'POST', '/groups', { name: 'g', keys: { [a.user.id]: 'k1', [b.user.id]: 'k2' } })).data;
    assert.equal((await call(a, 'POST', `/groups/${id}/messages`, { box: 'x' })).status, 200);
    assert.equal((await call(b, 'GET', `/groups/${id}/messages`)).data.length, 1);
    assert.equal((await call(c, 'GET', `/groups/${id}/messages`)).status, 403);
    assert.equal((await call(b, 'POST', `/groups/${id}/members`, { user: c.user.id, box: 'k' })).status, 403);
    await call(a, 'DELETE', `/groups/${id}/members/${b.user.id}`);
    assert.equal((await call(b, 'GET', `/groups/${id}/messages`)).status, 403);
  });
  await t.test('previews and reactions', async () => {
    await call(a, 'POST', '/messages', { ...msg, clientId: 'last', ttl: 0 });
    const last = (await call(b, 'GET', '/last')).data.find((m) => m.friend === a.user.id);
    assert.ok(last);
    assert.equal((await call(b, 'POST', `/react/${last.id}`, { emoji: '👍' })).status, 200);
    assert.equal((await call(a, 'GET', `/messages/${b.user.id}`)).data.at(-1).reaction, '👍');
    await call(b, 'POST', `/react/${last.id}`, { emoji: '👍' });
    assert.equal((await call(a, 'GET', `/messages/${b.user.id}`)).data.at(-1).reaction, null);
  });
  await t.test('group photo and device sign-out', async () => {
    const { id } = (await call(a, 'POST', '/groups', { name: 'p', keys: { [a.user.id]: 'k', [b.user.id]: 'k' } })).data;
    assert.equal((await call(b, 'POST', `/groups/${id}/photo`, { photo: 'x' })).status, 403);
    assert.equal((await call(a, 'POST', `/groups/${id}/photo`, { photo: 'x' })).status, 200);
    const list = (await call(a, 'GET', '/devices')).data;
    assert.ok(list.some((d) => d.current));
    assert.equal((await call(b, 'DELETE', `/devices/${list[0].sid}`)).status, 200);
    assert.equal((await call(a, 'GET', '/devices')).status, 200);
  });
  await t.test('admin, complaints, email login and username', async () => {
    const bad = await call(a, 'GET', '/admin/data');
    assert.equal(bad.status, 401);
    assert.equal((await call(a, 'POST', `/report/${b.user.id}`, { text: 'spam' })).status, 200);
    const d = await make('d');
    const name = `n${Date.now() % 1e8}`;
    assert.equal((await call(d, 'POST', '/username', { username: name.toUpperCase() })).status, 200);
    assert.equal((await call(a, 'POST', '/username', { username: name })).status, 409);
    const boss = { token: (await call(a, 'POST', '/admin/login', { email: 'admin@test.local', password: 'Test-only-123!' })).data.token };
    assert.ok((await call(boss, 'GET', '/admin/data')).data.reports.some((r) => r.text === 'spam'));
    assert.equal((await call(boss, 'GET', '/users')).status, 401);
    await call(boss, 'POST', `/admin/users/${d.user.id}`, { action: 'suspend' });
    assert.equal((await call(d, 'GET', '/users')).status, 401);
    await call(boss, 'POST', `/admin/users/${d.user.id}`, { action: 'delete' });
    const after = (await call(boss, 'GET', '/admin/data')).data;
    assert.ok(after.audit.some((x) => x.action === 'delete' && x.target === d.user.id));
    assert.ok(after.users.every((u) => !('password_hash' in u)));
  });
  await t.test('email sign-up gets a temporary name until one is chosen', async () => {
    const body = { username: `u${Date.now()}@test.local`, password: 'x'.repeat(20), publicKey: 'A'.repeat(43) + '=' };
    const r = await call(a, 'POST', '/register', body);
    assert.equal(r.status, 201);
    ids.push(r.data.user.id);
    assert.match(r.data.user.username, /^user_/);
    assert.ok((await call(a, 'GET', '/users')).data.every((u) => u.id !== r.data.user.id));
    assert.equal((await call(a, 'POST', '/admin/check', { email: 'admin@test.local' })).data.admin, true);
  });
  await t.test('recovery code resets password once', async () => {
    const { code } = (await call(a, 'POST', '/recovery', {})).data;
    const body = { username: a.user.username, password: 'New@12345', publicKey, code };
    assert.equal((await call(null, 'POST', '/reset', body)).status, 200);
    assert.equal((await call(null, 'POST', '/reset', body)).status, 401);
  });
  await t.test('only the sender edits', async () => {
    await call(a, 'POST', `/friends/${b.user.id}`, { action: 'add' });
    await call(a, 'POST', '/messages', { ...msg, clientId: '4', ttl: 60 });
    const m = (await call(a, 'GET', `/messages/${b.user.id}`)).data.at(-1);
    assert.equal((await call(b, 'PUT', `/messages/${m.id}`, { box: 'x' })).status, 404);
    assert.equal((await call(a, 'PUT', `/messages/${m.id}`, { box: 'edited' })).status, 200);
    assert.equal((await call(a, 'GET', `/messages/${b.user.id}`)).data.at(-1).edited, true);
  });
  await t.test('auto reply is sent once, read receipts can be off', async () => {
    await call(b, 'POST', '/auto', { self: 's', boxes: { [a.user.id]: 'thanks' } });
    await call(a, 'POST', '/messages', { ...msg, clientId: '5' });
    await call(a, 'POST', '/messages', { ...msg, clientId: '6' });
    await call(b, 'POST', '/me', { receipts: false });
    await call(b, 'GET', `/messages/${a.user.id}`);
    const list = (await call(a, 'GET', `/messages/${b.user.id}`)).data;
    assert.equal(list.filter((m) => m.box === 'thanks').length, 1);
    assert.ok(list.every((m) => !m.read));
  });
  await t.test('delivered and unread', async () => {
    await call(a, 'POST', '/messages', { ...msg, clientId: '7' });
    const u = (await call(b, 'GET', '/users')).data.find((x) => x.id === a.user.id);
    assert.ok(u.unread >= 1);
    assert.equal((await call(a, 'GET', `/messages/${b.user.id}`)).data.at(-1).delivered, true);
  });
  await t.test('chats erase on close by default; clear hides for me only', async () => {
    assert.equal((await call(a, 'GET', `/timer/${b.user.id}`)).data.ttl, -1);
    await call(a, 'POST', '/messages', { ...msg, clientId: '8' });
    await call(a, 'POST', `/clear/${b.user.id}`, {});
    assert.equal((await call(a, 'GET', `/messages/${b.user.id}`)).data.length, 0);
    assert.ok((await call(b, 'GET', `/messages/${a.user.id}`)).data.length > 0);
    await call(b, 'POST', `/leave/${a.user.id}`, {});
    assert.ok((await call(b, 'GET', `/messages/${a.user.id}`)).data.every((m) => m.view_once || m.sender_id === b.user.id));
  });
  await t.test('deleted placeholder, pin, bookmark, history, schedule', async () => {
    const x = await make('x'), y = await make('y');
    await call(x, 'POST', `/friends/${y.user.id}`, { action: 'add' });
    await call(y, 'POST', `/friends/${x.user.id}`, { action: 'accept' });
    const list = async () => (await call(y, 'GET', `/messages/${x.user.id}`)).data;
    await call(x, 'POST', '/messages', { to: y.user.id, box: 'one', clientId: 'v1' });
    const { id } = (await list()).at(-1);
    assert.equal((await call(a, 'POST', `/pin/${id}`, { on: true })).status, 404);
    assert.equal((await call(y, 'POST', `/pin/${id}`, { on: true })).status, 200);
    await call(y, 'POST', `/star/${id}`, { on: true });
    const marked = (await call(y, 'GET', `/marked/${x.user.id}`)).data;
    assert.ok(marked[0].pinned && marked[0].starred);
    assert.equal((await call(x, 'GET', `/marked/${y.user.id}`)).data[0].starred, false);
    assert.ok((await call(y, 'GET', '/history')).data.some((m) => m.id === id));
    assert.ok((await call(a, 'GET', '/history')).data.every((m) => m.id !== id));
    assert.equal((await call(x, 'DELETE', `/messages/${id}`)).status, 200);
    const gone = (await list()).find((m) => m.id === id);
    assert.ok(gone.deleted && gone.box === null);
    assert.equal((await call(x, 'PUT', `/messages/${id}`, { box: 'z' })).status, 404);

    const plan = { to: y.user.id, box: 'later', clientId: 's1', at: new Date(Date.now() + 2000).toISOString() };
    assert.equal((await call(x, 'POST', '/scheduled', { ...plan, at: new Date(0).toISOString() })).status, 400);
    assert.equal((await call(x, 'POST', '/scheduled', plan)).status, 201);
    const [waiting] = (await call(x, 'GET', `/scheduled/${y.user.id}`)).data;
    assert.equal((await call(y, 'DELETE', `/scheduled/${waiting.id}`)).status, 404);
    await new Promise((ok) => setTimeout(ok, 8000));
    assert.equal((await list()).filter((m) => m.box === 'later').length, 1);
  });
  await t.test('email account signs in with its username; admin sees the email', async () => {
    const email = `w${Date.now()}@test.local`, main = 'm'.repeat(20), alias = 'n'.repeat(20), name = `w${Date.now() % 1e8}`;
    const r = await call(null, 'POST', '/register', { username: email, password: main, publicKey });
    ids.push(r.data.user.id);
    assert.equal((await call(r.data, 'POST', '/username', { username: name })).status, 200);
    const link = { current: main, password: alias, wrapped: 'sealed-seed' };
    assert.equal((await call(r.data, 'POST', '/alias', { ...link, current: 'x'.repeat(20) })).status, 401);
    assert.equal((await call(r.data, 'POST', '/alias', link)).status, 200);
    const byName = await call(null, 'POST', '/login', { username: name, password: alias });
    assert.equal(byName.data.wrapped, 'sealed-seed');
    assert.equal((await call(null, 'POST', '/login', { username: email, password: main })).status, 200);
    assert.equal((await call(null, 'POST', '/login', { username: name, password: 'z'.repeat(20) })).status, 401);
    const boss = { token: (await call(null, 'POST', '/admin/login', { email: 'admin@test.local', password: 'Test-only-123!' })).data.token };
    assert.ok((await call(boss, 'GET', '/admin/data')).data.users.some((u) => u.login === email));
    await call(r.data, 'POST', '/username', { username: `${name}b` });
    assert.equal((await call(null, 'POST', '/login', { username: name, password: alias })).status, 401);
  });
  await t.test('health check', async () =>
    assert.equal((await call(null, 'GET', '/health')).status, 200));
  await t.test('unknown route returns JSON', async () =>
    assert.equal((await call(a, 'GET', '/nothing')).status, 404));
});
