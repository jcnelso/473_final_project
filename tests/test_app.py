from app import create_app


def test_index_renders_react_mount_point(tmp_path):
    app = create_app({"TESTING": True, "DATABASE": str(tmp_path / "test.sqlite")})
    response = app.test_client().get("/")

    assert response.status_code == 200
    assert b'id="root"' in response.data
    assert b"bundle.js" in response.data


def test_health_endpoint():
    app = create_app({"TESTING": True})
    response = app.test_client().get("/api/health")

    assert response.status_code == 200
    assert response.json == {"status": "ok"}
