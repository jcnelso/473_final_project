from app import create_app


def test_health_endpoint():
    app = create_app({"TESTING": True})
    response = app.test_client().get("/api/health")

    assert response.status_code == 200
    assert response.json == {"status": "ok"}
    assert app.test_client().get("/").status_code == 404
