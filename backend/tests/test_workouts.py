import pytest

from app import analysis, create_app
from app.model import get_db, init_db

from test_accounts import bearer, sign_up


@pytest.fixture
def app(tmp_path):
    app = create_app({"TESTING": True, "DATABASE": str(tmp_path / "test.sqlite")})
    with app.app_context():
        init_db()
    return app


@pytest.fixture
def client(app):
    return app.test_client()


@pytest.fixture
def token(client):
    return sign_up(client).json["token"]


def make_steps(n=100, duration=600.0, **overrides):
    """n alternating left/right steps spread over `duration` seconds."""
    base = {
        "strike_angle_deg": 3.0,  # midfoot
        "impact_g": 2.0,
        "swing_speed_dps": 400.0,
        "contact_ms": 250.0,
        "stride_length_cm": 120.0,
        "cadence_spm": 87.5,  # one foot; 175 for the runner
    }
    base.update(overrides)
    return [
        {"foot": "left" if i % 2 == 0 else "right", "t": duration * i / n, **base}
        for i in range(n)
    ]


def upload_body(client_id="run-1", started="2026-11-01T14:00:00Z", moving=600.0, steps=None, route=None):
    return {
        "client_id": client_id,
        "started_at": started,
        "ended_at": started.replace("14:00:00", "14:15:00"),
        "moving_seconds": moving,
        "route": route
        if route is not None
        else [
            {"segment": 0, "t": 0, "lat": 42.2808, "lon": -83.7430},
            {"segment": 0, "t": 300, "lat": 42.2898, "lon": -83.7430},  # ~1 km north
            {"segment": 1, "t": 301, "lat": 42.3000, "lon": -83.7430},  # pause gap, not counted
            {"segment": 1, "t": 600, "lat": 42.3090, "lon": -83.7430},  # ~1 km
        ],
        "steps": steps if steps is not None else make_steps(),
    }


# --- Analysis -----------------------------------------------------------------


def test_strike_type_thresholds():
    assert analysis.strike_type(8.1) == "heel"
    assert analysis.strike_type(8.0) == "midfoot"
    assert analysis.strike_type(-1.6) == "midfoot"
    assert analysis.strike_type(-1.7) == "forefoot"


def test_route_distance_skips_gaps_between_segments():
    segments = [[(42.2808, -83.7430), (42.2898, -83.7430)], [(42.3000, -83.7430), (42.3090, -83.7430)]]
    assert analysis.route_distance_m(segments) == pytest.approx(2001, rel=0.01)


def test_cadence_combines_both_feet():
    assert analysis.runner_cadence([87.0, 88.0]) == pytest.approx(175.0)
    assert analysis.runner_cadence([85.0]) == pytest.approx(170.0)  # one shoe connected
    assert analysis.runner_cadence([None]) is None


def ids(steps, moving=600.0, baseline=2.0):
    summary, _ = analysis.analyze(steps, moving, baseline)
    return [s["id"] for s in summary["suggestions"]]


def test_r7_good_run():
    assert ids(make_steps()) == ["R7"]


def test_r7_needs_baseline():
    assert ids(make_steps(), baseline=None) == []


def test_r1_overstriding():
    steps = make_steps(strike_angle_deg=15.0, impact_g=2.4, cadence_spm=80.0)
    assert ids(steps) == ["R1"]


def test_r2_low_cadence_only_when_nothing_else():
    assert ids(make_steps(cadence_spm=78.0)) == ["R2"]
    # Forefoot fires R5, which suppresses R2.
    assert ids(make_steps(cadence_spm=78.0, strike_angle_deg=-5.0)) == ["R5"]


def test_r3_long_heavy_contacts():
    steps = make_steps(strike_angle_deg=12.0, impact_g=2.3, contact_ms=320.0, cadence_spm=85.0)
    assert ids(steps) == ["R3"]
    # Within the ±10% band is not "above baseline".
    steps = make_steps(strike_angle_deg=12.0, impact_g=2.1, contact_ms=320.0, cadence_spm=85.0)
    assert "R3" not in ids(steps)


def test_r4_fatigue_needs_long_run():
    steps = make_steps(n=1000, duration=1200.0)
    for s in steps:
        if s["t"] >= 900:
            s["impact_g"] = 2.6  # +30% in the last 5 minutes
    assert "R4" in ids(steps, moving=1200.0)

    short = make_steps(n=500, duration=600.0)
    for s in short:
        if s["t"] >= 300:
            s["impact_g"] = 2.6
    assert "R4" not in ids(short, moving=600.0)


def test_r4_swing_drop_and_strike_angle_rise():
    steps = make_steps(n=1000, duration=1200.0)
    for s in steps:
        if s["t"] >= 900:
            s["swing_speed_dps"] = 350.0  # −12.5%
    assert "R4" in ids(steps, moving=1200.0)

    steps = make_steps(n=1000, duration=1200.0)
    for s in steps:
        if s["t"] >= 900:
            s["strike_angle_deg"] = 8.0  # +5°
    assert "R4" in ids(steps, moving=1200.0)


def test_r6_variable_stride():
    steps = make_steps()
    for i, s in enumerate(steps):
        s["stride_length_cm"] = 100.0 if (i // 2) % 2 else 140.0  # CV ~17% within each foot
    assert ids(steps) == ["R6"]


def test_r6_ignores_left_right_difference():
    steps = make_steps()
    for s in steps:
        s["stride_length_cm"] = 100.0 if s["foot"] == "left" else 140.0
    assert "R6" not in ids(steps)


def test_summary_never_exposes_raw_impact_or_angle():
    summary, impact = analysis.analyze(make_steps(impact_g=2.2), 600.0, 2.0)
    assert impact == pytest.approx(2.2)
    text = repr(summary)
    assert "impact_g" not in text and "strike_angle" not in text
    assert summary["impact_vs_baseline_pct"] == pytest.approx(10.0)
    assert summary["strike"]["pattern"] == "midfoot"
    assert summary["strike"]["midfoot_pct"] == 100
    assert set(summary["feet"]) == {"left", "right"}


# --- Endpoints ----------------------------------------------------------------


def test_upload_list_detail_delete(client, token):
    response = client.post("/api/workouts", json=upload_body(), headers=bearer(token))
    assert response.status_code == 201, response.json
    workout = response.json["workout"]
    assert workout["distance_m"] == pytest.approx(2001, rel=0.01)
    assert workout["pace_s_per_km"] == pytest.approx(600 / 2.001, rel=0.01)
    assert workout["step_count"] == 100
    assert workout["cadence_spm"] == pytest.approx(175.0)
    assert len(workout["route"]) == 2 and workout["route"][0][0] == [42.2808, -83.743]
    assert workout["analysis"]["has_baseline"] is False
    assert workout["analysis"]["impact_vs_baseline_pct"] is None

    listing = client.get("/api/workouts", headers=bearer(token)).json["workouts"]
    assert [w["id"] for w in listing] == [workout["id"]]
    assert "route" not in listing[0]

    detail = client.get(f"/api/workouts/{workout['id']}", headers=bearer(token))
    assert detail.json["workout"] == workout

    assert client.delete(f"/api/workouts/{workout['id']}", headers=bearer(token)).status_code == 204
    assert client.get(f"/api/workouts/{workout['id']}", headers=bearer(token)).status_code == 404


def test_retried_upload_is_not_duplicated(client, token):
    first = client.post("/api/workouts", json=upload_body(), headers=bearer(token))
    again = client.post("/api/workouts", json=upload_body(), headers=bearer(token))
    assert again.status_code == 200
    assert again.json["workout"]["id"] == first.json["workout"]["id"]
    assert len(client.get("/api/workouts", headers=bearer(token)).json["workouts"]) == 1


def test_baseline_is_mean_of_previous_runs(client, token, app):
    for i, impact in enumerate([2.0, 3.0]):
        body = upload_body(client_id=f"old-{i}", started=f"2026-10-0{i + 1}T14:00:00Z",
                           steps=make_steps(impact_g=impact))
        assert client.post("/api/workouts", json=body, headers=bearer(token)).status_code == 201

    body = upload_body(client_id="new", steps=make_steps(impact_g=3.0))
    analysis_json = client.post("/api/workouts", json=body, headers=bearer(token)).json["workout"]["analysis"]
    assert analysis_json["has_baseline"] is True
    assert analysis_json["impact_vs_baseline_pct"] == pytest.approx(20.0)  # 3.0 vs mean 2.5


def test_workouts_are_private(client, token):
    workout_id = client.post("/api/workouts", json=upload_body(), headers=bearer(token)).json["workout"]["id"]
    other = sign_up(client, email="other@umich.edu").json["token"]
    assert client.get("/api/workouts", headers=bearer(other)).json["workouts"] == []
    assert client.get(f"/api/workouts/{workout_id}", headers=bearer(other)).status_code == 404
    assert client.delete(f"/api/workouts/{workout_id}", headers=bearer(other)).status_code == 404
    assert client.get("/api/workouts").status_code == 401


@pytest.mark.parametrize(
    "change",
    [
        {"client_id": ""},
        {"started_at": "yesterday"},
        {"started_at": "2026-11-01T14:00:00"},  # no time zone
        {"moving_seconds": 99999},
        {"moving_seconds": True},
        {"steps": [{"foot": "middle", "t": 1}]},
        {"steps": [{"foot": "left", "t": 1, "impact_g": -1}]},
        {"route": [{"segment": 0, "t": 0, "lat": 91, "lon": 0}]},
        {"route": "nope"},
    ],
)
def test_upload_validation(client, token, change):
    body = {**upload_body(), **change}
    response = client.post("/api/workouts", json=body, headers=bearer(token))
    assert response.status_code == 400
    assert response.json["error"] in ("invalid_workout", "invalid_json")


def test_deleting_account_deletes_workouts(client, token, app):
    client.post("/api/workouts", json=upload_body(), headers=bearer(token))
    client.delete("/api/accounts/me", json={"password": "correct horse"}, headers=bearer(token))
    with app.app_context():
        db = get_db()
        for table in ("workouts", "workout_route_points", "workout_steps"):
            assert db.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0] == 0
