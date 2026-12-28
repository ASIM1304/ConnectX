// V13: pin, bookmark, search history and scheduled messages.
// The server only holds ciphertext, so text search happens on the device.
const TTLS = [-1, 0, 30, 60, 300, 3600, 86400, 604800];

export default function messaging(app, db, auth, changed) {
  const q = async (sql, args) => (await db.query(sql, args)).rows;
  const num = (v) => Number(v) || 0;
  // What this person can still see
  const SEEN = `(m.sender_id=$1 OR m.receiver_id=$1) AND m.deleted_at IS NULL AND NOT m.view_once AND m.box IS NOT NULL
    AND (m.expires_at IS NULL OR m.expires_at > now())
    AND m.id NOT IN (SELECT message_id FROM hidden WHERE user_id=$1)
    AND m.id > COALESCE((SELECT upto FROM cleared c WHERE c.user_id=$1
      AND c.friend_id = CASE WHEN m.sender_id=$1 THEN m.receiver_id ELSE m.sender_id END), 0)`;
  const COLS = `m.id, m.sender_id, CASE WHEN m.sender_id=$1 THEN m.receiver_id ELSE m.sender_id END AS friend,
    m.created_at, CASE WHEN length(m.box) < 20000 THEN m.box END AS box`;

  app.post('/pin/:id', auth, async (req, res) => {
    const r = await q(`UPDATE messages SET pinned=$3 WHERE id=$2 AND (sender_id=$1 OR receiver_id=$1) AND deleted_at IS NULL
      AND NOT view_once RETURNING sender_id, receiver_id`, [req.userId, num(req.params.id), req.body?.on === true]);
    if (!r[0]) return res.status(404).json({ error: 'Message not found' });
    changed(r[0].sender_id, r[0].receiver_id);
    res.json({ ok: true });
  });

  app.post('/star/:id', auth, async (req, res) => {
    const args = [req.userId, num(req.params.id)];
    if (req.body?.on === true) await db.query(`INSERT INTO stars SELECT $1, id FROM messages
      WHERE id=$2 AND (sender_id=$1 OR receiver_id=$1) AND deleted_at IS NULL ON CONFLICT DO NOTHING`, args);
    else await db.query('DELETE FROM stars WHERE user_id=$1 AND message_id=$2', args);
    changed(req.userId);
    res.json({ ok: true });
  });

  // Pinned and bookmarked messages of one chat
  app.get('/marked/:other', auth, async (req, res) => res.json(await q(`SELECT ${COLS}, m.pinned,
      EXISTS (SELECT 1 FROM stars s WHERE s.user_id=$1 AND s.message_id=m.id) AS starred
    FROM messages m WHERE ${SEEN} AND (m.sender_id=$2 OR m.receiver_id=$2)
      AND (m.pinned OR m.id IN (SELECT message_id FROM stars WHERE user_id=$1))
    ORDER BY m.id DESC LIMIT 200`, [req.userId, num(req.params.other)])));

  // Text messages across all chats, newest first, in pages. Reading this marks nothing as seen.
  app.get('/history', auth, async (req, res) => res.json(await q(`SELECT ${COLS} FROM messages m
    WHERE ${SEEN} AND length(m.box) < 20000 AND ($2::int = 0 OR m.id < $2::int)
    ORDER BY m.id DESC LIMIT 200`, [req.userId, num(req.query.before)])));

  const when = (v) => {
    const t = Date.parse(v);
    return t > Date.now() && t < Date.now() + 366 * 86400000 ? new Date(t) : null;
  };
  const boxOk = (b) => typeof b === 'string' && b.length > 0 && b.length < 20000;

  app.post('/scheduled', auth, async (req, res) => {
    const { to, box, clientId, ttl = 0, at } = req.body ?? {};
    const time = when(at);
    if (!Number.isInteger(to) || !boxOk(box) || typeof clientId !== 'string' || !TTLS.includes(ttl) || !time)
      return res.status(400).json({ error: 'Pick a time in the future' });
    const friend = await q('SELECT 1 FROM friends WHERE accepted AND ((from_id=$1 AND to_id=$2) OR (from_id=$2 AND to_id=$1))', [req.userId, to]);
    if (!friend.length) return res.status(403).json({ error: 'You can only message friends' });
    if ((await q('SELECT count(*)::int AS n FROM scheduled WHERE sender_id=$1', [req.userId]))[0].n >= 100)
      return res.status(400).json({ error: 'You can schedule up to 100 messages' });
    await db.query(`INSERT INTO scheduled (sender_id, receiver_id, client_id, box, ttl, send_at) VALUES ($1,$2,$3,$4,$5,$6)
      ON CONFLICT (sender_id, client_id) DO NOTHING`, [req.userId, to, clientId, box, ttl, time]);
    res.status(201).json({ ok: true });
  });

  app.get('/scheduled/:other', auth, async (req, res) => res.json(await q(
    'SELECT id, box, send_at FROM scheduled WHERE sender_id=$1 AND receiver_id=$2 ORDER BY send_at', [req.userId, num(req.params.other)])));

  app.put('/scheduled/:id', auth, async (req, res) => {
    const { box, at } = req.body ?? {};
    const time = when(at);
    if (!boxOk(box) || !time) return res.status(400).json({ error: 'Pick a time in the future' });
    const r = await db.query('UPDATE scheduled SET box=$3, send_at=$4 WHERE id=$2 AND sender_id=$1',
      [req.userId, num(req.params.id), box, time]);
    if (!r.rowCount) return res.status(404).json({ error: 'Already sent or cancelled' });
    res.json({ ok: true });
  });

  app.delete('/scheduled/:id', auth, async (req, res) => {
    const r = await db.query('DELETE FROM scheduled WHERE id=$2 AND sender_id=$1', [req.userId, num(req.params.id)]);
    if (!r.rowCount) return res.status(404).json({ error: 'Already sent or cancelled' });
    res.json({ ok: true });
  });

  // The server sends due messages, so the phone can be off. One statement, so none is sent twice.
  // Dropped if the friendship ended (or was blocked); waits while the sender is suspended.
  const deliver = async () => {
    const sent = await q(`WITH due AS (DELETE FROM scheduled WHERE send_at <= now()
        AND sender_id NOT IN (SELECT id FROM users WHERE suspended) RETURNING *)
      INSERT INTO messages (sender_id, receiver_id, client_id, box, vanish, expires_at)
      SELECT sender_id, receiver_id, client_id, box, ttl = -1, CASE WHEN ttl > 0 THEN now() + make_interval(secs => ttl) END
      FROM due WHERE EXISTS (SELECT 1 FROM friends f WHERE f.accepted AND
        ((f.from_id=due.sender_id AND f.to_id=due.receiver_id) OR (f.from_id=due.receiver_id AND f.to_id=due.sender_id)))
      ON CONFLICT (sender_id, client_id) DO NOTHING RETURNING sender_id, receiver_id`);
    for (const m of sent) changed(m.sender_id, m.receiver_id);
  };
  setInterval(() => deliver().catch(console.error), 5000).unref();
}
