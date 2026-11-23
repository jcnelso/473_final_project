"""Account and session endpoints.

Clients send the token from sign-up or login as `Authorization: Bearer <token>`.
Errors are JSON: {"error": "<code>", "message": "<text for the user>"}.
"""

from flask import Blueprint, g, jsonify, request

from app import auth
from app.auth import AuthError, login_required

accounts = Blueprint("accounts", __name__, url_prefix="/api")


def _iso(timestamp):
    """SQLite 'YYYY-MM-DD HH:MM:SS' (UTC) -> ISO 8601 'YYYY-MM-DDTHH:MM:SSZ'."""
    return timestamp.replace(" ", "T") + "Z"


def _user_json(user):
    return {
        "id": user["id"],
        "email": user["email"],
        "display_name": user["display_name"],
        "created_at": _iso(user["created_at"]),
        "updated_at": _iso(user["updated_at"]),
    }


def _session_json(user, token, expires_at):
    return {"user": _user_json(user), "token": token, "expires_at": _iso(expires_at)}


def _body():
    data = request.get_json(silent=True)
    if not isinstance(data, dict):
        raise AuthError(400, "invalid_json", "Request body must be a JSON object.")
    return data


@accounts.errorhandler(AuthError)
def _auth_error(error):
    response = jsonify(error=error.code, message=error.message)
    response.status_code = error.status
    if error.status == 401:
        response.headers["WWW-Authenticate"] = "Bearer"
    return response


# --- Account ------------------------------------------------------------------


@accounts.post("/accounts")
def sign_up():
    """Create an account and sign it in. Body: email, password, display_name."""
    data = _body()
    user = auth.create_user(data.get("email"), data.get("password"), data.get("display_name"))
    token, expires_at = auth.create_session(user)
    return jsonify(_session_json(user, token, expires_at)), 201


@accounts.get("/accounts/me")
@login_required
def get_account():
    return jsonify(user=_user_json(g.user))


@accounts.patch("/accounts/me")
@login_required
def update_account():
    """Body: display_name?, email?; current_password is required to change email."""
    data = _body()
    user = auth.update_profile(
        g.user,
        display_name=data.get("display_name"),
        email=data.get("email"),
        current_password=data.get("current_password"),
    )
    return jsonify(user=_user_json(user))


@accounts.put("/accounts/me/password")
@login_required
def change_password():
    """Body: current_password, new_password. Signs out every other device."""
    data = _body()
    auth.change_password(
        g.user,
        data.get("current_password"),
        data.get("new_password"),
        keep_token_hash=g.session["token_hash"],
    )
    return "", 204


@accounts.delete("/accounts/me")
@login_required
def delete_account():
    """Body: password. Deletes the account and all of its sessions."""
    auth.delete_user(g.user, _body().get("password"))
    return "", 204


# --- Sessions -----------------------------------------------------------------


@accounts.post("/sessions")
def log_in():
    """Body: email, password."""
    data = _body()
    user = auth.authenticate(data.get("email"), data.get("password"))
    token, expires_at = auth.create_session(user)
    return jsonify(_session_json(user, token, expires_at)), 201


@accounts.delete("/sessions/current")
@login_required
def log_out():
    auth.end_session(g.session["token_hash"])
    return "", 204


@accounts.delete("/sessions")
@login_required
def log_out_everywhere():
    auth.end_all_sessions(g.user["id"])
    return "", 204
