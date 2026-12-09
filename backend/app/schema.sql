-- Accounts, sessions, and workouts.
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

-- One row per recorded run or walk. Summary columns serve the history list; the
-- rest of the summary is the `analysis` JSON from app/analysis.py.
CREATE TABLE IF NOT EXISTS workouts (
    id                INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id           INTEGER NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    -- Chosen by the phone, so a retried upload doesn't create a duplicate.
    client_id         TEXT    NOT NULL CHECK (length(client_id) BETWEEN 1 AND 64),
    -- Older databases get this column from init_db (app/model.py).
    activity          TEXT    NOT NULL DEFAULT 'running' CHECK (activity IN ('running', 'walking')),
    -- 1 for a treadmill or indoor track: no route, and distance_m comes from
    -- the shoes' stride lengths instead of GPS. Added to older databases by
    -- init_db too.
    indoor            INTEGER NOT NULL DEFAULT 0 CHECK (indoor IN (0, 1)),
    started_at        TEXT    NOT NULL,
    ended_at          TEXT    NOT NULL,
    moving_seconds    REAL    NOT NULL CHECK (moving_seconds >= 0),
    distance_m        REAL    NOT NULL CHECK (distance_m >= 0),
    step_count        INTEGER NOT NULL CHECK (step_count >= 0),
    cadence_spm       REAL,
    -- Mean impact peak in g. Used to build later runs' baselines; never sent
    -- to the app, which shows impact only relative to the baseline.
    impact_g          REAL,
    baseline_impact_g REAL,
    analysis          TEXT    NOT NULL,
    -- JSON {"left": [...], "right": [...]}: each FSR's mean pressure in kPa
    -- while that foot was on the ground, sensor 1 first; null for a foot (or
    -- sensor) with no readings. Null for workouts recorded before this
    -- existed. Added to older databases by init_db too.
    pressure_kpa      TEXT,
    created_at        TEXT    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (user_id, client_id)
);

CREATE INDEX IF NOT EXISTS idx_workouts_user_started ON workouts (user_id, started_at);

-- GPS fixes in order (none for indoor workouts). A new segment starts after each pause, and the map and
-- distance don't join the gap.
CREATE TABLE IF NOT EXISTS workout_route_points (
    workout_id INTEGER NOT NULL REFERENCES workouts (id) ON DELETE CASCADE,
    seq        INTEGER NOT NULL,
    segment    INTEGER NOT NULL,
    t          REAL    NOT NULL,
    lat        REAL    NOT NULL,
    lon        REAL    NOT NULL,
    PRIMARY KEY (workout_id, seq)
) WITHOUT ROWID;

-- One row per foot-down. See app/analysis.py for the fields.
CREATE TABLE IF NOT EXISTS workout_steps (
    workout_id       INTEGER NOT NULL REFERENCES workouts (id) ON DELETE CASCADE,
    seq              INTEGER NOT NULL,
    foot             TEXT    NOT NULL CHECK (foot IN ('left', 'right')),
    t                REAL    NOT NULL,
    strike_angle_deg REAL,
    impact_g         REAL,
    swing_speed_dps  REAL,
    contact_ms       REAL,
    stride_length_cm REAL,
    cadence_spm      REAL,
    PRIMARY KEY (workout_id, seq)
) WITHOUT ROWID;
