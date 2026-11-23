import re

import pytest

from app import create_app
from app.model import get_db, init_db


@pytest.fixture
def app(tmp_path):
    app = create_app({"TESTING": True, "DATABASE": str(tmp_path / "test.sqlite")})
    with app.app_context():
        init_db()
    return app


@pytest.fixture
def client(app):
    return app.test_client()


def bearer(token):
    return {"Authorization": f"Bearer {token}"}


def sign_up(client, email="runner@umich.edu", password="correct horse", display_name="Runner"):
    return client.post(
        "/api/accounts", json={"email": email, "password": password, "display_name": display_name}
    )


ISO = re.compile(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")


def test_sign_up_returns_user_and_token(client):
    response = sign_up(client, email="  Runner@UMich.edu ", display_name=" Jo ")
    assert response.status_code == 201
    body = response.json
    assert body["user"]["email"] == "runner@umich.edu"
    assert body["user"]["display_name"] == "Jo"
    assert ISO.match(body["user"]["created_at"])
    assert ISO.match(body["expires_at"])
    assert len(body["token"]) >= 40
    assert "password" not in str(body["user"])

    me = client.get("/api/accounts/me", headers=bearer(body["token"]))
    assert me.status_code == 200
    assert me.json["user"]["id"] == body["user"]["id"]


def test_password_and_token_are_not_stored_in_plain_text(app, client):
    body = sign_up(client).json
    with app.app_context():
        user = get_db().execute("SELECT password_hash FROM users").fetchone()
        session = get_db().execute("SELECT token_hash FROM sessions").fetchone()
    assert "correct horse" not in user["password_hash"]
    assert user["password_hash"].startswith("scrypt:")
    assert session["token_hash"] != body["token"]


@pytest.mark.parametrize(
    "payload, code",
    [
        ({"email": "not-an-email", "password": "longenough", "display_name": "A"}, "invalid_email"),
        ({"email": "a@b.c", "password": "short", "display_name": "A"}, "weak_password"),
        ({"email": "a@b.c", "password": "x" * 257, "display_name": "A"}, "invalid_password"),
        ({"email": "a@b.c", "display_name": "A"}, "weak_password"),
        ({"password": "longenough", "display_name": "A"}, "invalid_email"),
        ({"email": "a@b.c", "password": "longenough"}, "invalid_display_name"),
        ({"email": "a@b.c", "password": "longenough", "display_name": None}, "invalid_display_name"),
        ({"email": "a@b.c", "password": "longenough", "display_name": "   "}, "invalid_display_name"),
        ({"email": "a@b.c", "password": "longenough", "display_name": 5}, "invalid_display_name"),
        ({"email": "a@b.c", "password": "longenough", "display_name": "x" * 101}, "invalid_display_name"),
    ],
)
def test_sign_up_validation(client, payload, code):
    response = client.post("/api/accounts", json=payload)
    assert response.status_code == 400
    assert response.json["error"] == code


def test_sign_up_rejects_non_json(client):
    response = client.post("/api/accounts", data="email=a", content_type="text/plain")
    assert response.status_code == 400
    assert response.json["error"] == "invalid_json"


def test_duplicate_email_is_rejected_case_insensitively(client):
    assert sign_up(client).status_code == 201
    response = sign_up(client, email="RUNNER@umich.edu")
    assert response.status_code == 409
    assert response.json["error"] == "email_taken"


def test_login(client):
    sign_up(client)
    response = client.post(
        "/api/sessions", json={"email": "Runner@umich.edu", "password": "correct horse"}
    )
    assert response.status_code == 201
    assert client.get("/api/accounts/me", headers=bearer(response.json["token"])).status_code == 200


@pytest.mark.parametrize(
    "payload",
    [
        {"email": "runner@umich.edu", "password": "wrong password"},
        {"email": "nobody@umich.edu", "password": "correct horse"},
        {"email": "runner@umich.edu"},
        {"email": 5, "password": None},
    ],
)
def test_login_failures_look_the_same(client, payload):
    sign_up(client)
    response = client.post("/api/sessions", json=payload)
    assert response.status_code == 401
    assert response.json == {"error": "invalid_credentials", "message": "Incorrect email or password."}


@pytest.mark.parametrize(
    "headers",
    [{}, {"Authorization": "Bearer nope"}, {"Authorization": "Basic abc"}, {"Authorization": "Bearer "}],
)
def test_protected_routes_need_a_valid_token(client, headers):
    response = client.get("/api/accounts/me", headers=headers)
    assert response.status_code == 401
    assert response.json["error"] == "unauthorized"
    assert response.headers["WWW-Authenticate"] == "Bearer"


def test_expired_token_is_rejected(app, client):
    token = sign_up(client).json["token"]
    with app.app_context():
        db = get_db()
        db.execute("UPDATE sessions SET expires_at = datetime('now', '-1 second')")
        db.commit()
    assert client.get("/api/accounts/me", headers=bearer(token)).status_code == 401


def test_logout_ends_only_this_session(client):
    first = sign_up(client).json["token"]
    second = client.post(
        "/api/sessions", json={"email": "runner@umich.edu", "password": "correct horse"}
    ).json["token"]
    assert client.delete("/api/sessions/current", headers=bearer(first)).status_code == 204
    assert client.get("/api/accounts/me", headers=bearer(first)).status_code == 401
    assert client.get("/api/accounts/me", headers=bearer(second)).status_code == 200


def test_logout_everywhere(client):
    first = sign_up(client).json["token"]
    second = client.post(
        "/api/sessions", json={"email": "runner@umich.edu", "password": "correct horse"}
    ).json["token"]
    assert client.delete("/api/sessions", headers=bearer(first)).status_code == 204
    assert client.get("/api/accounts/me", headers=bearer(first)).status_code == 401
    assert client.get("/api/accounts/me", headers=bearer(second)).status_code == 401


def test_change_password(client):
    current = sign_up(client).json["token"]
    other = client.post(
        "/api/sessions", json={"email": "runner@umich.edu", "password": "correct horse"}
    ).json["token"]

    wrong = client.put(
        "/api/accounts/me/password",
        headers=bearer(current),
        json={"current_password": "nope nope", "new_password": "battery staple"},
    )
    assert wrong.status_code == 403
    assert wrong.json["error"] == "incorrect_password"

    weak = client.put(
        "/api/accounts/me/password",
        headers=bearer(current),
        json={"current_password": "correct horse", "new_password": "short"},
    )
    assert weak.status_code == 400

    ok = client.put(
        "/api/accounts/me/password",
        headers=bearer(current),
        json={"current_password": "correct horse", "new_password": "battery staple"},
    )
    assert ok.status_code == 204
    # This device stays signed in; others are signed out.
    assert client.get("/api/accounts/me", headers=bearer(current)).status_code == 200
    assert client.get("/api/accounts/me", headers=bearer(other)).status_code == 401

    old = client.post("/api/sessions", json={"email": "runner@umich.edu", "password": "correct horse"})
    assert old.status_code == 401
    new = client.post("/api/sessions", json={"email": "runner@umich.edu", "password": "battery staple"})
    assert new.status_code == 201


def test_update_display_name(client):
    token = sign_up(client).json["token"]
    response = client.patch("/api/accounts/me", headers=bearer(token), json={"display_name": "Jae"})
    assert response.status_code == 200
    assert response.json["user"]["display_name"] == "Jae"
    blank = client.patch("/api/accounts/me", headers=bearer(token), json={"display_name": "  "})
    assert blank.status_code == 400
    assert blank.json["error"] == "invalid_display_name"
    # Leaving display_name out keeps it; null means "not sent" too.
    for body in ({}, {"display_name": None}):
        unchanged = client.patch("/api/accounts/me", headers=bearer(token), json=body)
        assert unchanged.status_code == 200
        assert unchanged.json["user"]["display_name"] == "Jae"


def test_change_email_needs_password_and_must_be_free(client):
    token = sign_up(client).json["token"]
    sign_up(client, email="taken@umich.edu")

    no_password = client.patch("/api/accounts/me", headers=bearer(token), json={"email": "new@umich.edu"})
    assert no_password.status_code == 403

    taken = client.patch(
        "/api/accounts/me",
        headers=bearer(token),
        json={"email": "Taken@umich.edu", "current_password": "correct horse"},
    )
    assert taken.status_code == 409

    ok = client.patch(
        "/api/accounts/me",
        headers=bearer(token),
        json={"email": "New@umich.edu", "current_password": "correct horse"},
    )
    assert ok.status_code == 200
    assert ok.json["user"]["email"] == "new@umich.edu"
    login = client.post("/api/sessions", json={"email": "new@umich.edu", "password": "correct horse"})
    assert login.status_code == 201


def test_delete_account(app, client):
    token = sign_up(client).json["token"]
    wrong = client.delete("/api/accounts/me", headers=bearer(token), json={"password": "nope nope"})
    assert wrong.status_code == 403

    ok = client.delete("/api/accounts/me", headers=bearer(token), json={"password": "correct horse"})
    assert ok.status_code == 204
    assert client.get("/api/accounts/me", headers=bearer(token)).status_code == 401
    with app.app_context():
        assert get_db().execute("SELECT COUNT(*) FROM sessions").fetchone()[0] == 0
    # The email can be used again.
    assert sign_up(client).status_code == 201


def test_api_errors_are_json(client):
    missing = client.get("/api/nope")
    assert missing.status_code == 404
    assert missing.json["error"] == "not_found"
    wrong_method = client.get("/api/sessions")
    assert wrong_method.status_code == 405
    assert wrong_method.json["error"] == "method_not_allowed"
