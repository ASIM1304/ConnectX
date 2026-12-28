// The server only stores ciphertext and each member's sealed copy of the group key
export default function groups(app, db, auth, changed) {
  const q = async (sql, args) => (await db.query(sql, args)).rows;
  const num = (v) => Number(v) || 0;
  const member = async (g, u) => (await q('SELECT since FROM group_members WHERE group_id=$1 AND user_id=$2', [g, u]))[0];
  const owns = async (g, u) => (await q('SELECT 1 FROM groups WHERE id=$1 AND owner=$2', [g, u])).length > 0;
  const friend = async (a, b) => (await q(`SELECT 1 FROM friends WHERE accepted AND ((from_id=$1 AND to_id=$2) OR (from_id=$2 AND to_id=$1))
    AND NOT EXISTS (SELECT 1 FROM blocks WHERE (blocker=$1 AND blocked=$2) OR (blocker=$2 AND blocked=$1))`, [a, b])).length > 0;
  const tell = async (g, extra = []) => {
    const ids = [...(await q('SELECT user_id FROM group_members WHERE group_id=$1', [g])).map((r) => r.user_id), ...extra];
    if (ids.length) changed(...ids);
  };
  const add = (g, user, box) => db.query(`INSERT INTO group_members SELECT $1, $2, $3, COALESCE(max(id),0) FROM group_messages
    ON CONFLICT DO NOTHING`, [g, user, box]);
  const no = (res) => res.status(403).json({ error: 'Not allowed' });

  app.get('/groups', auth, async (req, res) => res.json(await q(`SELECT g.id, g.name, g.owner, g.photo, m.key_box,
      (SELECT max(id) FROM group_messages WHERE group_id=g.id) AS last_id,
      (SELECT sender_id FROM group_messages WHERE group_id=g.id ORDER BY id DESC LIMIT 1) AS last_sender, u.public_key AS owner_key,
      (SELECT json_agg(user_id) FROM group_members WHERE group_id=g.id) AS members
    FROM group_members m JOIN groups g ON g.id=m.group_id JOIN users u ON u.id=g.owner WHERE m.user_id=$1 ORDER BY g.name`, [req.userId])));

  app.post('/groups', auth, async (req, res) => {
    const name = String(req.body?.name ?? '').trim();
    const list = Object.entries(req.body?.keys ?? {});
    if (!name || name.length > 40 || list.length > 50 || !req.body.keys?.[req.userId]) return res.status(400).json({ error: 'Bad group' });
    for (const [id] of list) if (num(id) !== req.userId && !(await friend(req.userId, num(id)))) return no(res);
    const { id } = (await q('INSERT INTO groups (name, owner) VALUES ($1,$2) RETURNING id', [name, req.userId]))[0];
    for (const [user, box] of list) await add(id, num(user), String(box));
    await tell(id);
    res.json({ id });
  });

  app.post('/groups/:id/photo', auth, async (req, res) => {
    const g = num(req.params.id), photo = String(req.body?.photo ?? '');
    if (!(await owns(g, req.userId))) return no(res);
    if (!photo || photo.length > 300000) return res.status(400).json({ error: 'Photo too large' });
    await db.query('UPDATE groups SET photo=$2 WHERE id=$1', [g, photo]);
    await tell(g);
    res.json({ ok: true });
  });

  app.post('/groups/:id/members', auth, async (req, res) => {
    const g = num(req.params.id), user = num(req.body?.user);
    if (!(await owns(g, req.userId)) || !(await friend(req.userId, user))) return no(res);
    await add(g, user, String(req.body.box));
    await tell(g);
    res.json({ ok: true });
  });

  // The owner removes anyone; a member removes themselves. If the owner leaves, the group is deleted.
  app.delete('/groups/:id/members/:user', auth, async (req, res) => {
    const g = num(req.params.id), user = num(req.params.user), owner = await owns(g, req.userId);
    if (!owner && user !== req.userId) return no(res);
    await tell(g);
    if (owner && user === req.userId) await db.query('DELETE FROM groups WHERE id=$1', [g]);
    else await db.query('DELETE FROM group_members WHERE group_id=$1 AND user_id=$2', [g, user]);
    res.json({ ok: true });
  });

  app.get('/groups/:id/messages', auth, async (req, res) => {
    const g = num(req.params.id), m = await member(g, req.userId);
    if (!m) return no(res);
    res.json(await q(`SELECT * FROM (SELECT x.id, x.sender_id, u.username, x.box, x.created_at FROM group_messages x
      JOIN users u ON u.id=x.sender_id WHERE x.group_id=$1 AND x.id>$2 ORDER BY x.id DESC LIMIT 200) t ORDER BY id`, [g, m.since]));
  });

  app.post('/groups/:id/messages', auth, async (req, res) => {
    const g = num(req.params.id), box = String(req.body?.box ?? '');
    if (!(await member(g, req.userId))) return no(res);
    if (!box || box.length > 20000) return res.status(400).json({ error: 'Message too long' });
    await db.query('INSERT INTO group_messages (group_id, sender_id, box) VALUES ($1,$2,$3)', [g, req.userId, box]);
    await tell(g);
    res.json({ ok: true });
  });

  app.delete('/groups/:id/messages/:message', auth, async (req, res) => {
    const g = num(req.params.id);
    await db.query('DELETE FROM group_messages WHERE id=$1 AND group_id=$2 AND sender_id=$3', [num(req.params.message), g, req.userId]);
    await tell(g);
    res.json({ ok: true });
  });
}
