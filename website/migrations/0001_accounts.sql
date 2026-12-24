-- Sign-in tables. Better Auth reads and writes these, so their names and columns are its own.

CREATE TABLE user (
  id TEXT NOT NULL PRIMARY KEY,
  name TEXT NOT NULL,
  email TEXT NOT NULL UNIQUE,
  emailVerified INTEGER NOT NULL,
  image TEXT,
  createdAt DATE NOT NULL,
  updatedAt DATE NOT NULL
);

CREATE TABLE session (
  id TEXT NOT NULL PRIMARY KEY,
  expiresAt DATE NOT NULL,
  token TEXT NOT NULL UNIQUE,
  createdAt DATE NOT NULL,
  updatedAt DATE NOT NULL,
  ipAddress TEXT,               -- always empty: see server/lib/auth.js
  userAgent TEXT,               -- always empty
  userId TEXT NOT NULL REFERENCES user (id) ON DELETE CASCADE
);
CREATE INDEX session_userId ON session (userId);

-- Ways in from other services. Empty until "Continue with EXP [design]" is added.
CREATE TABLE account (
  id TEXT NOT NULL PRIMARY KEY,
  accountId TEXT NOT NULL,
  providerId TEXT NOT NULL,
  userId TEXT NOT NULL REFERENCES user (id) ON DELETE CASCADE,
  accessToken TEXT,
  refreshToken TEXT,
  idToken TEXT,
  accessTokenExpiresAt DATE,
  refreshTokenExpiresAt DATE,
  scope TEXT,
  password TEXT,
  createdAt DATE NOT NULL,
  updatedAt DATE NOT NULL
);
CREATE INDEX account_userId ON account (userId);

-- Email codes waiting to be used, stored scrambled.
CREATE TABLE verification (
  id TEXT NOT NULL PRIMARY KEY,
  identifier TEXT NOT NULL,
  value TEXT NOT NULL,
  expiresAt DATE NOT NULL,
  createdAt DATE NOT NULL,
  updatedAt DATE NOT NULL
);
CREATE INDEX verification_identifier ON verification (identifier);


-- demo it's own tables. Times are milliseconds since 1970.

CREATE TABLE profile (
  user_id TEXT NOT NULL PRIMARY KEY REFERENCES user (id) ON DELETE CASCADE,
  username TEXT NOT NULL UNIQUE CHECK (username = lower(username)),
  display_name TEXT NOT NULL,
  bio TEXT NOT NULL DEFAULT '',
  links TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(links)),   -- [{ "label", "url" }]
  avatar_key TEXT,                                              -- where the picture is in R2
  header_key TEXT,
  header_alt TEXT NOT NULL DEFAULT '',
  is_public INTEGER NOT NULL DEFAULT 0 CHECK (is_public IN (0, 1)),
  default_visibility TEXT NOT NULL DEFAULT 'private' CHECK (default_visibility IN ('public', 'unlisted', 'private')),
  terms_version TEXT NOT NULL,
  terms_agreed_at INTEGER NOT NULL,
  held INTEGER NOT NULL DEFAULT 0 CHECK (held IN (0, 1)),       -- 1 hides everything this person published
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

-- Usernames someone used before. They keep sending visitors to the new one.
CREATE TABLE old_username (
  username TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES user (id) ON DELETE CASCADE
);
CREATE INDEX old_username_user ON old_username (user_id);

CREATE TABLE post (
  id TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES user (id) ON DELETE CASCADE,
  slug TEXT NOT NULL,                        -- the end of its public address
  link_key TEXT NOT NULL UNIQUE,             -- the end of its unlisted address
  title TEXT NOT NULL,
  content TEXT NOT NULL CHECK (json_valid(content)),
  visibility TEXT NOT NULL CHECK (visibility IN ('public', 'unlisted', 'private')),
  ready INTEGER NOT NULL DEFAULT 0 CHECK (ready IN (0, 1)),     -- 0 while the app is still uploading
  held INTEGER NOT NULL DEFAULT 0 CHECK (held IN (0, 1)),       -- 1 hides it from everyone but its owner
  revision INTEGER NOT NULL DEFAULT 1,       -- goes up with each change, so the app and the web can't overwrite each other
  published_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  UNIQUE (user_id, slug)
);

CREATE TABLE post_file (
  post_id TEXT NOT NULL REFERENCES post (id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  r2_key TEXT NOT NULL,
  size INTEGER NOT NULL,
  PRIMARY KEY (post_id, name)
);

-- Videos still arriving, in parts.
CREATE TABLE post_upload (
  id TEXT NOT NULL PRIMARY KEY,
  post_id TEXT NOT NULL REFERENCES post (id) ON DELETE CASCADE,
  r2_key TEXT NOT NULL,
  r2_upload_id TEXT NOT NULL,
  size INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX post_upload_post ON post_upload (post_id);

-- Macs signed in to the app. Only a fingerprint of each key is kept.
CREATE TABLE app_token (
  id TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES user (id) ON DELETE CASCADE,
  token_hash TEXT NOT NULL UNIQUE,
  device TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  last_used_at INTEGER NOT NULL
);
CREATE INDEX app_token_user ON app_token (user_id);

-- Hands a new key to the app. Each works once, for five minutes.
CREATE TABLE app_code (
  code_hash TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES user (id) ON DELETE CASCADE,
  challenge TEXT NOT NULL,
  device TEXT NOT NULL,
  expires_at INTEGER NOT NULL
);
CREATE INDEX app_code_user ON app_code (user_id);

CREATE TABLE report (
  id TEXT NOT NULL PRIMARY KEY,
  page TEXT NOT NULL,
  reason TEXT NOT NULL,
  details TEXT NOT NULL,
  reply_to TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL
);

-- Counts for "please wait before trying again". Addresses are scrambled.
CREATE TABLE rate_limit (
  key TEXT NOT NULL PRIMARY KEY,
  window_start INTEGER NOT NULL,
  window_ms INTEGER NOT NULL,
  count INTEGER NOT NULL
);
