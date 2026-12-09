"""Workout upload, history, and detail endpoints.

The phone records a run and uploads its GPS route and one row per foot-down.
The server works out distance, averages, the impact baseline, and the form
suggestions (app/analysis.py), so the history is the same on every device.

Indoor workouts (treadmill, indoor track) have no route. The phone sends the
distance it added up from the shoes' stride lengths instead.
"""

import json
import math
from datetime import datetime, timezone

from flask import Blueprint, g, jsonify, request

from app import analysis
from app.auth import login_required
from app.errors import ApiError
from app.model import get_db

workouts = Blueprint("workouts", __name__, url_prefix="/api")

MAX_STEPS = 200_000
MAX_ROUTE_POINTS = 100_000
MAX_RUN_SECONDS = 24 * 3600
# Faster than this on average isn't running. Matches the phone's GPS filter
# (WorkoutRecorder.maxSpeedMps).
MAX_SPEED_MPS = 12.0
# Sensors per insole (SensorPacket.fsrCount in the app).
FSR_COUNT = 11
# Well above anything a foot produces; larger means a bad value.
MAX_PRESSURE_KPA = 10_000

STEP_FIELDS = (
    "strike_angle_deg",
    "impact_g",
    "swing_speed_dps",
    "contact_ms",
    "stride_length_cm",
    "cadence_spm",
)


def _invalid(message):
    return ApiError(400, "invalid_workout", message)


# --- Parsing ------------------------------------------------------------------


def _number(value, name, minimum=None, maximum=None, optional=False):
    if value is None and optional:
        return None
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        raise _invalid(f"{name} must be a number.")
    if (minimum is not None and value < minimum) or (maximum is not None and value > maximum):
        raise _invalid(f"{name} is out of range.")
    return float(value)


def _timestamp(value, name):
    """ISO 8601 with a time zone -> SQLite UTC 'YYYY-MM-DD HH:MM:SS'."""
    try:
        parsed = datetime.fromisoformat(value)
    except (TypeError, ValueError):
        raise _invalid(f"{name} must be an ISO 8601 timestamp.")
    if parsed.tzinfo is None:
        raise _invalid(f"{name} must include a time zone.")
    return parsed.astimezone(timezone.utc).strftime("%Y-%m-%d %H:%M:%S"), parsed


def _list(data, key, limit):
    value = data.get(key, [])
    if not isinstance(value, list):
        raise _invalid(f"{key} must be a list.")
    if len(value) > limit:
        raise _invalid(f"{key} has too many entries.")
    if not all(isinstance(item, dict) for item in value):
        raise _invalid(f"Each entry in {key} must be an object.")
    return value


def _pressure(data):
    """pressure_kpa: {"left": [11 kPa or null] or null, "right": ...}, or
    absent/null. Returns the same shape with both feet present, or None."""
    value = data.get("pressure_kpa")
    if value is None:
        return None
    if not isinstance(value, dict):
        raise _invalid("pressure_kpa must be an object.")
    feet = {}
    for foot in analysis.FEET:
        sensors = value.get(foot)
        if sensors is None:
            feet[foot] = None
            continue
        if not isinstance(sensors, list) or len(sensors) != FSR_COUNT:
            raise _invalid(f"pressure_kpa.{foot} must be a list of {FSR_COUNT} values.")
        feet[foot] = [
            _number(v, f"pressure_kpa.{foot}[{i}]", 0, MAX_PRESSURE_KPA, optional=True)
            for i, v in enumerate(sensors)
        ]
    return feet if any(feet.values()) else None


def _parse_upload(data):
    if not isinstance(data, dict):
        raise ApiError(400, "invalid_json", "Request body must be a JSON object.")

    client_id = data.get("client_id")
    if not isinstance(client_id, str) or not 1 <= len(client_id) <= 64:
        raise _invalid("client_id must be a string of 1–64 characters.")

    started_at, started = _timestamp(data.get("started_at"), "started_at")
    ended_at, ended = _timestamp(data.get("ended_at"), "ended_at")
    span = (ended - started).total_seconds()
    if not 0 <= span <= MAX_RUN_SECONDS:
        raise _invalid("ended_at must be after started_at, and within 24 hours of it.")
    # A second of slack for the phone's own rounding.
    moving_seconds = _number(data.get("moving_seconds"), "moving_seconds", 0, span + 1)

    # Optional so runs saved by an older app version still upload.
    indoor = data.get("indoor", False)
    if not isinstance(indoor, bool):
        raise _invalid("indoor must be true or false.")
    imu_distance_m = None
    if indoor:
        imu_distance_m = _number(
            data.get("imu_distance_m"), "imu_distance_m", 0, MAX_SPEED_MPS * (moving_seconds + 1)
        )
        if data.get("route"):
            raise _invalid("An indoor workout has no route.")

    route = []
    for i, point in enumerate(_list(data, "route", MAX_ROUTE_POINTS)):
        segment = point.get("segment")
        if isinstance(segment, bool) or not isinstance(segment, int) or segment < 0:
            raise _invalid(f"route[{i}].segment must be a whole number.")
        route.append(
            {
                "segment": segment,
                "t": _number(point.get("t"), f"route[{i}].t", 0, moving_seconds + 1),
                "lat": _number(point.get("lat"), f"route[{i}].lat", -90, 90),
                "lon": _number(point.get("lon"), f"route[{i}].lon", -180, 180),
            }
        )

    steps = []
    for i, step in enumerate(_list(data, "steps", MAX_STEPS)):
        if step.get("foot") not in analysis.FEET:
            raise _invalid(f"steps[{i}].foot must be 'left' or 'right'.")
        parsed = {
            "foot": step["foot"],
            "t": _number(step.get("t"), f"steps[{i}].t", 0, moving_seconds + 1),
        }
        for field in STEP_FIELDS:
            minimum = None if field == "strike_angle_deg" else 0
            parsed[field] = _number(step.get(field), f"steps[{i}].{field}", minimum, optional=True)
        steps.append(parsed)

    # Optional so runs saved by an older app version still upload.
    activity = data.get("activity", "running")
    if activity not in analysis.ACTIVITIES:
        raise _invalid("activity must be 'running' or 'walking'.")

    return {
        "client_id": client_id,
        "activity": activity,
        "indoor": indoor,
        "imu_distance_m": imu_distance_m,
        "pressure_kpa": _pressure(data),
        "started_at": started_at,
        "ended_at": ended_at,
        "moving_seconds": moving_seconds,
        "route": route,
        "steps": steps,
    }


def _segments(points):
    """Route points (in order) -> list of segments, each a list of (lat, lon)."""
    segments = []
    current = None
    for p in points:
        if p["segment"] != current:
            segments.append([])
            current = p["segment"]
        segments[-1].append((p["lat"], p["lon"]))
    return segments


# --- Storage ------------------------------------------------------------------


def _baseline_impact_g(db, user_id, activity, started_at):
    """Mean impact of the user's previous workouts of the same activity, or
    None for the first one. Walking impacts are much lower than running
    ones, so the two never share a baseline."""
    rows = db.execute(
        "SELECT impact_g FROM workouts"
        " WHERE user_id = ? AND activity = ? AND started_at < ? AND impact_g IS NOT NULL"
        " ORDER BY started_at DESC LIMIT ?",
        (user_id, activity, started_at, analysis.BASELINE_RUN_COUNT),
    ).fetchall()
    if not rows:
        return None
    return sum(r["impact_g"] for r in rows) / len(rows)


def _find(db, user_id, workout_id):
    workout = db.execute(
        "SELECT * FROM workouts WHERE id = ? AND user_id = ?", (workout_id, user_id)
    ).fetchone()
    if workout is None:
        raise ApiError(404, "not_found", "Workout not found.")
    return workout


def create_workout(user, upload):
    """Store a run and return its row. A repeat of an earlier upload (same
    client_id) returns the stored row unchanged, with created=False."""
    db = get_db()
    existing = db.execute(
        "SELECT * FROM workouts WHERE user_id = ? AND client_id = ?",
        (user["id"], upload["client_id"]),
    ).fetchone()
    if existing is not None:
        return existing, False

    steps = sorted(upload["steps"], key=lambda s: s["t"])
    route = upload["route"]
    if upload["indoor"]:
        distance_m = upload["imu_distance_m"]
    else:
        distance_m = analysis.route_distance_m(_segments(route))
    baseline = _baseline_impact_g(db, user["id"], upload["activity"], upload["started_at"])
    summary, impact_g = analysis.analyze(steps, upload["moving_seconds"], baseline, upload["activity"])

    with db:
        cursor = db.execute(
            "INSERT INTO workouts (user_id, client_id, activity, indoor, started_at, ended_at,"
            " moving_seconds, distance_m, step_count, cadence_spm, impact_g, baseline_impact_g,"
            " analysis, pressure_kpa) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (
                user["id"],
                upload["client_id"],
                upload["activity"],
                int(upload["indoor"]),
                upload["started_at"],
                upload["ended_at"],
                upload["moving_seconds"],
                distance_m,
                len(steps),
                summary["cadence_spm"],
                impact_g,
                baseline,
                json.dumps(summary),
                json.dumps(upload["pressure_kpa"]) if upload["pressure_kpa"] else None,
            ),
        )
        workout_id = cursor.lastrowid
        db.executemany(
            "INSERT INTO workout_route_points (workout_id, seq, segment, t, lat, lon)"
            " VALUES (?, ?, ?, ?, ?, ?)",
            [(workout_id, i, p["segment"], p["t"], p["lat"], p["lon"]) for i, p in enumerate(route)],
        )
        db.executemany(
            "INSERT INTO workout_steps (workout_id, seq, foot, t, "
            + ", ".join(STEP_FIELDS)
            + ") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            [
                (workout_id, i, s["foot"], s["t"], *(s[f] for f in STEP_FIELDS))
                for i, s in enumerate(steps)
            ],
        )
    return _find(db, user["id"], workout_id), True


# --- JSON ---------------------------------------------------------------------


def _iso(timestamp):
    return timestamp.replace(" ", "T") + "Z"


def _summary_json(workout):
    return {
        "id": workout["id"],
        "client_id": workout["client_id"],
        "activity": workout["activity"],
        "indoor": bool(workout["indoor"]),
        "started_at": _iso(workout["started_at"]),
        "ended_at": _iso(workout["ended_at"]),
        "moving_seconds": workout["moving_seconds"],
        "distance_m": workout["distance_m"],
        "pace_s_per_km": analysis.pace_s_per_km(workout["moving_seconds"], workout["distance_m"]),
        "step_count": workout["step_count"],
        "cadence_spm": workout["cadence_spm"],
    }


def _detail_json(workout):
    points = get_db().execute(
        "SELECT segment, lat, lon FROM workout_route_points WHERE workout_id = ? ORDER BY seq",
        (workout["id"],),
    ).fetchall()
    return {
        **_summary_json(workout),
        "route": [[list(p) for p in seg] for seg in _segments(points)],
        "analysis": json.loads(workout["analysis"]),
        "pressure_kpa": json.loads(workout["pressure_kpa"]) if workout["pressure_kpa"] else None,
    }


# --- Endpoints ----------------------------------------------------------------


@workouts.post("/workouts")
@login_required
def upload_workout():
    """Body: client_id, activity ('running' or 'walking'; default running),
    indoor (default false), imu_distance_m (required when indoor), started_at,
    ended_at, moving_seconds, route (empty when indoor), steps, pressure_kpa
    (optional).
    201 with the new workout, or 200 with the stored one for a repeated
    client_id."""
    workout, created = create_workout(g.user, _parse_upload(request.get_json(silent=True)))
    return jsonify(workout=_detail_json(workout)), 201 if created else 200


@workouts.get("/workouts")
@login_required
def list_workouts():
    """The signed-in user's workouts, newest first."""
    rows = get_db().execute(
        "SELECT * FROM workouts WHERE user_id = ? ORDER BY started_at DESC, id DESC",
        (g.user["id"],),
    ).fetchall()
    return jsonify(workouts=[_summary_json(r) for r in rows])


@workouts.get("/workouts/<int:workout_id>")
@login_required
def get_workout(workout_id):
    return jsonify(workout=_detail_json(_find(get_db(), g.user["id"], workout_id)))


@workouts.delete("/workouts/<int:workout_id>")
@login_required
def delete_workout(workout_id):
    db = get_db()
    _find(db, g.user["id"], workout_id)
    with db:
        db.execute("DELETE FROM workouts WHERE id = ?", (workout_id,))
    return "", 204
