-- Account and authentication schema.
-- Safe to run repeatedly: tables and indexes are only created if missing.
-- Timestamps are UTC, stored as ISO-8601 text ('YYYY-MM-DD HH:MM:SS').

PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS users (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    email         TEXT    NOT NULL UNIQUE COLLATE NOCASE
                          CHECK (length(email) BETWEEN 3 AND 254 AND email LIKE '%_@_%'),
    password_hash TEXT    NOT NULL,
    display_name  TEXT    NOT NULL CHECK (length(display_name) BETWEEN 1 AND 100),
    created_at    TEXT    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at    TEXT    NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- One row per logged-in device. The raw bearer token is only ever returned to
-- the client; the server stores its SHA-256 hex digest so a leaked database
-- cannot be used to impersonate users.
CREATE TABLE IF NOT EXISTS sessions (
    token_hash   TEXT    PRIMARY KEY CHECK (length(token_hash) = 64),
    user_id      INTEGER NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    created_at   TEXT    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    last_used_at TEXT    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    expires_at   TEXT    NOT NULL
);

-- Revoke all of a user's sessions (password change, logout everywhere).
CREATE INDEX IF NOT EXISTS idx_sessions_user_id ON sessions (user_id);

-- Purge expired sessions.
CREATE INDEX IF NOT EXISTS idx_sessions_expires_at ON sessions (expires_at);

CREATE TRIGGER IF NOT EXISTS trg_users_updated_at
AFTER UPDATE ON users
FOR EACH ROW
WHEN NEW.updated_at = OLD.updated_at
BEGIN
    UPDATE users SET updated_at = CURRENT_TIMESTAMP WHERE id = NEW.id;
END;
