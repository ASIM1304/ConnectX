CREATE TABLE IF NOT EXISTS users (
  id SERIAL PRIMARY KEY, username TEXT UNIQUE NOT NULL, password_hash TEXT NOT NULL, public_key TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS messages (
  id SERIAL PRIMARY KEY,
  sender_id INT NOT NULL REFERENCES users(id),
  receiver_id INT NOT NULL REFERENCES users(id),
  client_id TEXT NOT NULL,
  box TEXT,
  view_once BOOLEAN NOT NULL DEFAULT false,
  expires_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (sender_id, client_id));

ALTER TABLE users ADD COLUMN IF NOT EXISTS bio TEXT NOT NULL DEFAULT '';
ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar TEXT;
ALTER TABLE users ADD COLUMN IF NOT EXISTS last_seen TIMESTAMPTZ;
CREATE TABLE IF NOT EXISTS friends (
  from_id INT NOT NULL REFERENCES users(id), to_id INT NOT NULL REFERENCES users(id),
  accepted BOOLEAN NOT NULL DEFAULT false, created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (from_id <> to_id));
CREATE UNIQUE INDEX IF NOT EXISTS friends_pair ON friends (LEAST(from_id,to_id), GREATEST(from_id,to_id));
ALTER TABLE users ADD COLUMN IF NOT EXISTS recovery_hash TEXT;
ALTER TABLE messages ADD COLUMN IF NOT EXISTS vanish BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE messages ADD COLUMN IF NOT EXISTS seen_at TIMESTAMPTZ;
ALTER TABLE users ADD COLUMN IF NOT EXISTS banner TEXT;
ALTER TABLE users ADD COLUMN IF NOT EXISTS receipts BOOLEAN NOT NULL DEFAULT true;
ALTER TABLE users ADD COLUMN IF NOT EXISTS auto_self TEXT;
CREATE TABLE IF NOT EXISTS auto_replies (
  user_id INT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  friend_id INT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  box TEXT NOT NULL, last_sent TIMESTAMPTZ, PRIMARY KEY (user_id, friend_id));
ALTER TABLE messages ADD COLUMN IF NOT EXISTS delivered_at TIMESTAMPTZ;
CREATE TABLE IF NOT EXISTS chat_prefs (
  user_id INT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  friend_id INT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  pinned BOOLEAN NOT NULL DEFAULT false, archived BOOLEAN NOT NULL DEFAULT false,
  PRIMARY KEY (user_id, friend_id));
CREATE TABLE IF NOT EXISTS timers (low INT, high INT, ttl INT NOT NULL, PRIMARY KEY (low, high));
CREATE TABLE IF NOT EXISTS blocks (blocker INT, blocked INT, PRIMARY KEY (blocker, blocked));
CREATE TABLE IF NOT EXISTS cleared (user_id INT, friend_id INT, upto BIGINT NOT NULL, hide BOOLEAN NOT NULL, PRIMARY KEY (user_id, friend_id));

CREATE TABLE IF NOT EXISTS hidden (user_id INT NOT NULL, message_id BIGINT NOT NULL, PRIMARY KEY (user_id, message_id));
ALTER TABLE users ADD COLUMN IF NOT EXISTS show_online BOOLEAN NOT NULL DEFAULT true;
ALTER TABLE users ADD COLUMN IF NOT EXISTS photo_vis TEXT NOT NULL DEFAULT 'contacts';
ALTER TABLE users ADD COLUMN IF NOT EXISTS about_vis TEXT NOT NULL DEFAULT 'contacts';
ALTER TABLE users ADD COLUMN IF NOT EXISTS seen_vis TEXT NOT NULL DEFAULT 'contacts';
CREATE TABLE IF NOT EXISTS groups (id SERIAL PRIMARY KEY, name TEXT NOT NULL, owner INT NOT NULL REFERENCES users(id) ON DELETE CASCADE);
CREATE TABLE IF NOT EXISTS group_messages (id SERIAL PRIMARY KEY, group_id INT NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
  sender_id INT NOT NULL REFERENCES users(id) ON DELETE CASCADE, box TEXT NOT NULL, created_at TIMESTAMPTZ NOT NULL DEFAULT now());
CREATE TABLE IF NOT EXISTS group_members (group_id INT REFERENCES groups(id) ON DELETE CASCADE,
  user_id INT REFERENCES users(id) ON DELETE CASCADE, key_box TEXT NOT NULL, since INT NOT NULL DEFAULT 0, PRIMARY KEY (group_id, user_id));
CREATE TABLE IF NOT EXISTS reactions (message_id INT REFERENCES messages(id) ON DELETE CASCADE, user_id INT, emoji TEXT NOT NULL, PRIMARY KEY (message_id, user_id));
ALTER TABLE groups ADD COLUMN IF NOT EXISTS photo TEXT;
CREATE TABLE IF NOT EXISTS sessions (sid TEXT PRIMARY KEY, user_id INT NOT NULL, agent TEXT, revoked BOOLEAN NOT NULL DEFAULT false,
  last_seen TIMESTAMPTZ NOT NULL DEFAULT now());
ALTER TABLE users ADD COLUMN IF NOT EXISTS login TEXT UNIQUE;
ALTER TABLE users ADD COLUMN IF NOT EXISTS suspended BOOLEAN NOT NULL DEFAULT false;
CREATE TABLE IF NOT EXISTS reports (id SERIAL PRIMARY KEY, reporter INT REFERENCES users(id) ON DELETE CASCADE,
  reported INT REFERENCES users(id) ON DELETE CASCADE, text TEXT NOT NULL, done BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now());
-- v23: additions only. Accounts made earlier keep an unknown (empty) sign-up date.
ALTER TABLE users ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ;
ALTER TABLE users ALTER COLUMN created_at SET DEFAULT now();
ALTER TABLE reports ADD COLUMN IF NOT EXISTS outcome TEXT;
CREATE TABLE IF NOT EXISTS audit (id SERIAL PRIMARY KEY, action TEXT NOT NULL, target INT, reason TEXT, created_at TIMESTAMPTZ NOT NULL DEFAULT now());
-- v24
CREATE TABLE IF NOT EXISTS events (id SERIAL PRIMARY KEY, user_id INT NOT NULL, action TEXT NOT NULL, created_at TIMESTAMPTZ NOT NULL DEFAULT now());
CREATE INDEX IF NOT EXISTS events_user ON events (user_id, id DESC);
ALTER TABLE reports ADD COLUMN IF NOT EXISTS category TEXT NOT NULL DEFAULT 'Other';
-- v27
ALTER TABLE messages ADD COLUMN IF NOT EXISTS edited_at TIMESTAMPTZ;
-- v26: indexes for the queries that run most often
CREATE INDEX IF NOT EXISTS messages_pair ON messages (sender_id, receiver_id, id DESC);
CREATE INDEX IF NOT EXISTS messages_inbox ON messages (receiver_id, sender_id, id DESC);
CREATE INDEX IF NOT EXISTS messages_unread ON messages (receiver_id, sender_id) WHERE seen_at IS NULL;
CREATE INDEX IF NOT EXISTS messages_undelivered ON messages (receiver_id) WHERE delivered_at IS NULL;
CREATE INDEX IF NOT EXISTS messages_expiry ON messages (expires_at) WHERE expires_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS group_messages_group ON group_messages (group_id, id DESC);
CREATE INDEX IF NOT EXISTS group_members_user ON group_members (user_id);
CREATE INDEX IF NOT EXISTS friends_from ON friends (from_id);
CREATE INDEX IF NOT EXISTS friends_to ON friends (to_id);
CREATE INDEX IF NOT EXISTS sessions_user ON sessions (user_id, last_seen DESC);
-- v28: finish V13
ALTER TABLE messages ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;
ALTER TABLE messages ADD COLUMN IF NOT EXISTS pinned BOOLEAN NOT NULL DEFAULT false;
CREATE TABLE IF NOT EXISTS stars (user_id INT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  message_id INT NOT NULL REFERENCES messages(id) ON DELETE CASCADE, PRIMARY KEY (user_id, message_id));
CREATE TABLE IF NOT EXISTS scheduled (id SERIAL PRIMARY KEY,
  sender_id INT NOT NULL REFERENCES users(id) ON DELETE CASCADE, receiver_id INT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  client_id TEXT NOT NULL, box TEXT NOT NULL, ttl INT NOT NULL DEFAULT 0, send_at TIMESTAMPTZ NOT NULL,
  UNIQUE (sender_id, client_id));
CREATE INDEX IF NOT EXISTS scheduled_due ON scheduled (send_at);
-- v30: sign in with the username too
CREATE TABLE IF NOT EXISTS aliases (user_id INT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  name TEXT NOT NULL, password_hash TEXT NOT NULL, wrapped TEXT NOT NULL);
