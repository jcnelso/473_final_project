from app import create_app


def test_health_endpoint():
    app = create_app({"TESTING": True})
    response = app.test_client().get("/api/health")

    assert response.status_code == 200
    assert response.json == {"status": "ok"}
    assert app.test_client().get("/").status_code == 404


def test_init_db_creates_schema(tmp_path):
    import sqlite3

    import pytest

    from app.model import get_db, init_db

    app = create_app({"TESTING": True, "DATABASE": str(tmp_path / "test.sqlite")})
    with app.app_context():
        init_db()
        init_db()  # idempotent
        db = get_db()
        tables = {r["name"] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        assert {"users", "sessions"} <= tables

        db.execute("INSERT INTO users (email, password_hash, display_name) VALUES ('a@b.com', 'x', 'A')")
        with pytest.raises(sqlite3.IntegrityError):
            db.execute("INSERT INTO users (email, password_hash, display_name) VALUES ('A@B.com', 'x', 'B')")
        with pytest.raises(sqlite3.IntegrityError):
            db.execute("INSERT INTO users (email, password_hash) VALUES ('c@d.com', 'x')")

        user_id = db.execute("SELECT id FROM users").fetchone()["id"]
        db.execute(
            "INSERT INTO sessions (token_hash, user_id, expires_at) VALUES (?, ?, datetime('now', '+30 days'))",
            ("0" * 64, user_id),
        )
        db.execute("DELETE FROM users WHERE id = ?", (user_id,))
        assert db.execute("SELECT COUNT(*) FROM sessions").fetchone()[0] == 0


def test_init_db_command(tmp_path):
    app = create_app({"TESTING": True, "DATABASE": str(tmp_path / "cli.sqlite")})
    result = app.test_cli_runner().invoke(args=["init-db"])
    assert result.exit_code == 0, result.output
    assert "Initialized the database." in result.output
