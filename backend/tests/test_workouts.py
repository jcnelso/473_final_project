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


def suggestions(steps, moving=600.0, baseline=2.0):
    summary, _ = analysis.analyze(steps, moving, baseline)
    return summary["suggestions"]


def test_r1_overstriding_low_cadence():
    [s] = suggestions(make_steps(strike_angle_deg=15.0, impact_g=2.4, cadence_spm=80.0))
    assert s["id"] == "R1"
    assert s["text"].startswith("You're overstriding") and "5–10% more steps" in s["text"]


def test_r1_overstriding_long_contacts():
    # Was R3: long contacts with impact above the ±10% band, normal cadence.
    [s] = suggestions(make_steps(strike_angle_deg=12.0, impact_g=2.3, contact_ms=320.0, cadence_spm=85.0))
    assert s["id"] == "R1"
    assert s["text"].startswith("You're overstriding") and "steps per minute" not in s["text"]
    # Within the ±10% band is not "above baseline".
    steps = make_steps(strike_angle_deg=12.0, impact_g=2.1, contact_ms=320.0, cadence_spm=85.0)
    assert "R1" not in ids(steps)


def test_r1_both_signs_give_one_suggestion():
    [s] = suggestions(make_steps(strike_angle_deg=15.0, impact_g=2.4, contact_ms=320.0, cadence_spm=80.0))
    assert s["id"] == "R1"
    assert "5–10% more steps" in s["text"]


def test_r2_low_cadence_only_when_nothing_else():
    assert ids(make_steps(cadence_spm=78.0)) == ["R2"]
    # Forefoot fires R5, which suppresses R2.
    assert ids(make_steps(cadence_spm=78.0, strike_angle_deg=-5.0)) == ["R5"]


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


# A typical walk: heel-first, long contacts, 110 spm for the walker.
WALK = {"strike_angle_deg": 20.0, "contact_ms": 650.0, "cadence_spm": 55.0}


def walk_ids(steps, moving=600.0, baseline=2.0):
    summary, _ = analysis.analyze(steps, moving, baseline, "walking")
    assert summary["activity"] == "walking"
    return [s["id"] for s in summary["suggestions"]]


def test_walk_good():
    # Heel-first with long contacts and a cadence R2 would flag on a run.
    assert ids(make_steps(**WALK)) == ["R2"]
    assert walk_ids(make_steps(**WALK)) == ["W3", "W7"]


def test_walk_skips_running_form_rules():
    # Would be R1 (overstriding) on a run; on a walk it's W6 (hard landings).
    assert walk_ids(make_steps(**{**WALK, "impact_g": 2.4})) == ["W6", "W3"]


def test_walk_landing_message_on_every_walk():
    flat = make_steps(**{**WALK, "strike_angle_deg": 3.0})
    toes = make_steps(**{**WALK, "strike_angle_deg": -5.0})
    assert walk_ids(flat) == ["W4"]
    assert walk_ids(toes) == ["W5"]
    # Flat-footed and toes-first are issues, so they suppress W2 as well as W7.
    slow_flat = make_steps(**{**WALK, "strike_angle_deg": 3.0, "cadence_spm": 45.0})
    assert walk_ids(slow_flat) == ["W4"]
    # Heel-first isn't: it comes with the other messages.
    assert walk_ids(make_steps(**WALK), baseline=None) == ["W3"]
    # Too few steps to tell the pattern: no landing message.
    assert walk_ids(make_steps(n=8, **WALK)) == []


def test_walk_hard_landings():
    summary, _ = analysis.analyze(make_steps(**{**WALK, "impact_g": 3.68}), 600.0, 2.0, "walking")
    assert [s["id"] for s in summary["suggestions"]] == ["W6", "W3"]
    assert summary["suggestions"][0]["text"].startswith("Your landings were 84% harder")
    # Below 15% isn't flagged; W6 also needs a baseline.
    assert walk_ids(make_steps(**{**WALK, "impact_g": 2.28})) == ["W3"]
    assert walk_ids(make_steps(**{**WALK, "impact_g": 2.31})) == ["W6", "W3"]
    assert walk_ids(make_steps(**{**WALK, "impact_g": 9.0}), baseline=None) == ["W3"]
    # It's an issue, so a slow walk with hard landings doesn't also get W2.
    assert walk_ids(make_steps(**{**WALK, "impact_g": 2.4, "cadence_spm": 45.0})) == ["W6", "W3"]


def test_walk_low_cadence():
    assert walk_ids(make_steps(**{**WALK, "cadence_spm": 45.0})) == ["W2", "W3"]
    # W2 doesn't need a baseline; W7 does.
    assert walk_ids(make_steps(**{**WALK, "cadence_spm": 45.0}), baseline=None) == ["W2", "W3"]


def test_walk_fatigue_and_variability_use_walking_words():
    steps = make_steps(n=1000, duration=1200.0, **WALK)
    for s in steps:
        if s["t"] >= 900:
            s["impact_g"] = 2.6
    summary, _ = analysis.analyze(steps, 1200.0, 2.0, "walking")
    assert [s["id"] for s in summary["suggestions"]] == ["R4", "W3"]
    assert "walk went on" in summary["suggestions"][0]["text"]

    steps = make_steps(**WALK)
    for i, s in enumerate(steps):
        s["stride_length_cm"] = 60.0 if (i // 2) % 2 else 90.0
    assert walk_ids(steps) == ["R6", "W3"]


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


def test_activity_defaults_to_running_and_is_returned(client, token):
    run = client.post("/api/workouts", json=upload_body(), headers=bearer(token)).json["workout"]
    assert run["activity"] == run["analysis"]["activity"] == "running"

    body = {**upload_body(client_id="walk", steps=make_steps(**WALK)), "activity": "walking"}
    walk = client.post("/api/workouts", json=body, headers=bearer(token)).json["workout"]
    assert walk["activity"] == "walking"
    assert [s["id"] for s in walk["analysis"]["suggestions"]] == ["W3"]  # first walk: no baseline, so no W7

    listing = client.get("/api/workouts", headers=bearer(token)).json["workouts"]
    assert sorted(w["activity"] for w in listing) == ["running", "walking"]


def test_runs_and_walks_have_separate_baselines(client, token):
    def upload(client_id, day, activity, impact):
        body = {
            **upload_body(client_id=client_id, started=f"2026-10-0{day}T14:00:00Z", steps=make_steps(impact_g=impact)),
            "activity": activity,
        }
        return client.post("/api/workouts", json=body, headers=bearer(token)).json["workout"]["analysis"]

    upload("run-1", 1, "running", 3.0)
    upload("walk-1", 2, "walking", 1.0)
    run = upload("run-2", 3, "running", 3.3)
    walk = upload("walk-2", 4, "walking", 1.2)
    assert run["impact_vs_baseline_pct"] == pytest.approx(10.0)  # vs run-1 only
    assert walk["impact_vs_baseline_pct"] == pytest.approx(20.0)  # vs walk-1 only


def test_indoor_workout_uses_imu_distance_and_has_no_route(client, token):
    body = {**upload_body(client_id="treadmill", route=[]), "indoor": True, "imu_distance_m": 1600.0}
    workout = client.post("/api/workouts", json=body, headers=bearer(token)).json["workout"]
    assert workout["indoor"] is True
    assert workout["distance_m"] == pytest.approx(1600.0)
    assert workout["pace_s_per_km"] == pytest.approx(600 / 1.6)
    assert workout["route"] == []

    outdoor = client.post("/api/workouts", json=upload_body(), headers=bearer(token)).json["workout"]
    assert outdoor["indoor"] is False
    listing = client.get("/api/workouts", headers=bearer(token)).json["workouts"]
    assert sorted(w["indoor"] for w in listing) == [False, True]


def test_outdoor_workout_ignores_imu_distance(client, token):
    body = {**upload_body(), "imu_distance_m": 99.0}
    workout = client.post("/api/workouts", json=body, headers=bearer(token)).json["workout"]
    assert workout["distance_m"] == pytest.approx(2000, rel=0.01)


def test_average_pressure_is_stored_and_returned(client, token):
    left = [100.0 + i for i in range(10)] + [None]
    body = {**upload_body(), "pressure_kpa": {"left": left}}
    workout = client.post("/api/workouts", json=body, headers=bearer(token)).json["workout"]
    assert workout["pressure_kpa"] == {"left": left, "right": None}
    detail = client.get(f"/api/workouts/{workout['id']}", headers=bearer(token)).json["workout"]
    assert detail["pressure_kpa"] == {"left": left, "right": None}

    plain = client.post("/api/workouts", json=upload_body(client_id="no-map"), headers=bearer(token))
    assert plain.json["workout"]["pressure_kpa"] is None


def test_init_db_adds_activity_to_an_older_database(tmp_path):
    from importlib import resources

    path = tmp_path / "old.sqlite"
    schema = resources.files("app").joinpath("schema.sql").read_text()
    old_schema = "\n".join(
        line
        for line in schema.splitlines()
        if not any(new in line for new in ("activity", "indoor", "pressure_kpa"))
    )
    old = __import__("sqlite3").connect(path)
    old.executescript(old_schema)
    old.execute("INSERT INTO users (email, password_hash, display_name) VALUES ('a@b.c', 'x', 'A')")
    old.execute(
        "INSERT INTO workouts (user_id, client_id, started_at, ended_at, moving_seconds, distance_m,"
        " step_count, analysis) VALUES (1, 'old', '2026-10-01 14:00:00', '2026-10-01 14:10:00', 600, 0, 0, '{}')"
    )
    old.commit()
    old.close()

    app = create_app({"TESTING": True, "DATABASE": str(path)})
    with app.app_context():
        init_db()
        init_db()  # safe to run again
        row = get_db().execute("SELECT activity, indoor, pressure_kpa FROM workouts").fetchone()
        assert tuple(row) == ("running", 0, None)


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
        {"activity": "cycling"},
        {"activity": None},
        {"indoor": "yes"},
        {"indoor": True},  # no imu_distance_m, and a route
        {"indoor": True, "imu_distance_m": 100.0},  # has a route
        {"indoor": True, "route": [], "imu_distance_m": -1},
        {"indoor": True, "route": [], "imu_distance_m": 100_000},  # faster than running
        {"pressure_kpa": [1, 2]},
        {"pressure_kpa": {"left": [1.0] * 10}},  # wrong sensor count
        {"pressure_kpa": {"left": [1.0] * 10 + [-1.0]}},
        {"pressure_kpa": {"right": ["high"] * 11}},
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
