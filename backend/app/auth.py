"""Password hashing, account storage, and bearer-token sessions.

These functions hold the account rules and talk to the database. The HTTP
layer in app/accounts.py only parses requests and calls them.
"""

import hashlib
import secrets
import sqlite3
from functools import wraps

from flask import g, request
from werkzeug.security import check_password_hash, generate_password_hash

from app.model import get_db

PASSWORD_MIN_LENGTH = 8
PASSWORD_MAX_LENGTH = 256
EMAIL_MAX_LENGTH = 254
DISPLAY_NAME_MAX_LENGTH = 100
SESSION_LIFETIME_DAYS = 30


class AuthError(Exception):
    """A request the account rules reject. Carries the HTTP status to send."""

    def __init__(self, status, code, message):
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message


# --- Validation ---------------------------------------------------------------


def normalize_email(value):
    if not isinstance(value, str):
        raise AuthError(400, "invalid_email", "Email is required.")
    email = value.strip().lower()
    local, at, domain = email.partition("@")
    if not at or not local or not domain or "@" in domain or any(c.isspace() for c in email):
        raise AuthError(400, "invalid_email", "Enter a valid email address.")
    if len(email) > EMAIL_MAX_LENGTH:
        raise AuthError(400, "invalid_email", "Email is too long.")
    return email


def validate_new_password(value):
    if not isinstance(value, str) or len(value) < PASSWORD_MIN_LENGTH:
        raise AuthError(
            400, "weak_password", f"Password must be at least {PASSWORD_MIN_LENGTH} characters."
        )
    if len(value) > PASSWORD_MAX_LENGTH:
        raise AuthError(
            400, "invalid_password", f"Password must be at most {PASSWORD_MAX_LENGTH} characters."
        )
    return value


def normalize_display_name(value):
    name = value.strip() if isinstance(value, str) else ""
    if not name:
        raise AuthError(400, "invalid_display_name", "Display name is required.")
    if len(name) > DISPLAY_NAME_MAX_LENGTH:
        raise AuthError(400, "invalid_display_name", f"Display name must be at most {DISPLAY_NAME_MAX_LENGTH} characters.")
    return name


# --- Passwords ----------------------------------------------------------------


def hash_password(password):
    return generate_password_hash(password)


_dummy_hash = None


def _password_matches(user, password):
    """Check a password, spending the same time whether or not the user exists. 
    Dummy hash prevents timing attacks."""

    global _dummy_hash
    if not isinstance(password, str) or len(password) > PASSWORD_MAX_LENGTH:
        password = ""
    if user is None:
        if _dummy_hash is None:
            _dummy_hash = generate_password_hash(secrets.token_hex(16))
        check_password_hash(_dummy_hash, password)
        return False
    return check_password_hash(user["password_hash"], password)


# --- Users --------------------------------------------------------------------


def get_user(user_id):
    return get_db().execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()


def create_user(email, password, display_name):
    email = normalize_email(email)
    validate_new_password(password)
    display_name = normalize_display_name(display_name)
    db = get_db()
    try:
        with db:
            cursor = db.execute(
                "INSERT INTO users (email, password_hash, display_name) VALUES (?, ?, ?)",
                (email, hash_password(password), display_name),
            )
    except sqlite3.IntegrityError:
        raise AuthError(409, "email_taken", "An account with this email already exists.")
    return get_user(cursor.lastrowid)


def authenticate(email, password):
    """Return the user for a correct email and password, else raise 401."""
    try:
        email = normalize_email(email)
    except AuthError:
        email = None
    user = None
    if email is not None:
        user = get_db().execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
    if not _password_matches(user, password):
        raise AuthError(401, "invalid_credentials", "Incorrect email or password.")
    return user


def verify_password(user, password):
    if not _password_matches(user, password):
        raise AuthError(403, "incorrect_password", "Current password is incorrect.")


def update_profile(user, display_name=None, email=None, current_password=None):
    """Change display name and/or email. Changing email needs the password."""
    fields = {}
    if display_name is not None:
        fields["display_name"] = normalize_display_name(display_name)
    if email is not None:
        new_email = normalize_email(email)
        if new_email != user["email"]:
            verify_password(user, current_password)
            fields["email"] = new_email
    if not fields:
        return user
    assignments = ", ".join(f"{column} = ?" for column in fields)
    db = get_db()
    try:
        with db:
            db.execute(
                f"UPDATE users SET {assignments} WHERE id = ?", (*fields.values(), user["id"])
            )
    except sqlite3.IntegrityError:
        raise AuthError(409, "email_taken", "An account with this email already exists.")
    return get_user(user["id"])


def change_password(user, current_password, new_password, keep_token_hash):
    """Set a new password and sign out every other device."""
    verify_password(user, current_password)
    validate_new_password(new_password)
    db = get_db()
    with db:
        db.execute(
            "UPDATE users SET password_hash = ? WHERE id = ?",
            (hash_password(new_password), user["id"]),
        )
        db.execute(
            "DELETE FROM sessions WHERE user_id = ? AND token_hash != ?",
            (user["id"], keep_token_hash),
        )


def delete_user(user, password):
    verify_password(user, password)
    db = get_db()
    with db:
        # Sessions go too, through ON DELETE CASCADE.
        db.execute("DELETE FROM users WHERE id = ?", (user["id"],))


# --- Sessions -----------------------------------------------------------------


def _hash_token(token):
    return hashlib.sha256(token.encode()).hexdigest()


def create_session(user):
    """Start a session and return (raw token, expires_at).

    The raw token is only ever handed to the client; the database keeps its
    hash.
    """
    token = secrets.token_urlsafe(32)
    db = get_db()
    with db:
        db.execute("DELETE FROM sessions WHERE expires_at <= datetime('now')")
        db.execute(
            "INSERT INTO sessions (token_hash, user_id, expires_at)"
            " VALUES (?, ?, datetime('now', ?))",
            (_hash_token(token), user["id"], f"+{SESSION_LIFETIME_DAYS} days"),
        )
    expires_at = db.execute(
        "SELECT expires_at FROM sessions WHERE token_hash = ?", (_hash_token(token),)
    ).fetchone()["expires_at"]
    return token, expires_at


def _session_for_request():
    header = request.headers.get("Authorization", "")
    scheme, _, token = header.partition(" ")
    token = token.strip()
    if scheme.lower() != "bearer" or not token:
        return None
    token_hash = _hash_token(token)
    db = get_db()
    session = db.execute(
        "SELECT * FROM sessions WHERE token_hash = ? AND expires_at > datetime('now')",
        (token_hash,),
    ).fetchone()
    if session is None:
        return None
    with db:
        db.execute(
            "UPDATE sessions SET last_used_at = CURRENT_TIMESTAMP WHERE token_hash = ?",
            (token_hash,),
        )
    return session


def end_session(token_hash):
    db = get_db()
    with db:
        db.execute("DELETE FROM sessions WHERE token_hash = ?", (token_hash,))


def end_all_sessions(user_id):
    db = get_db()
    with db:
        db.execute("DELETE FROM sessions WHERE user_id = ?", (user_id,))


def login_required(view):
    """Require `Authorization: Bearer <token>`; sets g.user and g.session."""

    @wraps(view)
    def wrapped(*args, **kwargs):
        session = _session_for_request()
        if session is None:
            raise AuthError(401, "unauthorized", "Sign in to continue.")
        user = get_user(session["user_id"])
        if user is None:
            raise AuthError(401, "unauthorized", "Sign in to continue.")
        g.session = session
        g.user = user
        return view(*args, **kwargs)

    return wrapped
