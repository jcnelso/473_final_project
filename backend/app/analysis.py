"""Run summaries and form suggestions, computed from a run's steps and route.

Everything here is a pure function of its arguments, so it can be tested
without a database. app/workouts.py stores what these return.

What the summary may claim (see the README's Workouts section):
- Strike pattern is reported only as heel / midfoot / forefoot, never as an
  angle.
- Impact is reported only as a percentage change from the runner's own
  baseline, never in g or newtons.
- Suggestions are coaching cues for form. They are not injury predictions or
  medical advice.

A step is a dict with these keys (None where the board had no value):
    foot              "left" or "right"
    t                 seconds of moving time when the foot came down
    strike_angle_deg  foot angle at contact; positive means heel first (toes
                      up), negative means toes first. Confirmed on the real
                      shoes.
    impact_g          impact peak
    swing_speed_dps   swing speed, degrees per second
    contact_ms        ground contact time
    stride_length_cm  set only on steps where the board accepted a stride
    cadence_spm       the board's cadence for this foot
"""

import math
from statistics import fmean, pstdev

# Strike pattern from the angle at contact (Altman & Davis 2012). The
# firmware reports positive angles for heel first, negative for toes first;
# tested on the real shoes.
HEEL_STRIKE_MIN_DEG = 8.0
FOREFOOT_STRIKE_MAX_DEG = -1.6

# The board's cadence counts one foot's steps. A runner's cadence counts both
# feet, so it is twice one foot's. Set to False if the firmware changes to
# report both feet. The app has the same switch (SensorPacket.cadenceIsPerFoot).
CADENCE_IS_PER_FOOT = True

# The baseline impact is the mean of this many of the runner's previous runs.
BASELINE_RUN_COUNT = 5

# R4 compares the first and last FATIGUE_WINDOW_S of moving time, only on runs
# of at least FATIGUE_MIN_RUN_S, so the windows are well apart.
FATIGUE_MIN_RUN_S = 15 * 60
FATIGUE_WINDOW_S = 5 * 60

# Averages over fewer steps than this are too noisy to act on.
MIN_STEPS = 10

# Pace is left out below this distance, where GPS error dominates.
MIN_PACE_DISTANCE_M = 50

# R1's long-contact sign counts impact as "above baseline" beyond the same
# band R7 calls normal, so a run is never both normal and above baseline.
IMPACT_NORMAL_BAND_PCT = 10.0

# R1 (overstriding) has no fixed text: overstride_text adds a cadence
# target when cadence was low. R3 (long, heavy contacts) was merged into
# it; the id is retired so old runs' stored suggestions keep their meaning.
SUGGESTIONS = {
    "R2": "Your cadence is on the low side. Try a few more steps per minute (about 5%) "
    "at the same pace.",
    "R4": "Your landings got harder and your leg drive dropped as the run went on, "
    "which often means fatigue. Consider shortening the run or easing the pace.",
    "R5": "You land on your forefoot. That lowers impact but loads your calves and "
    "Achilles more; build mileage gradually.",
    "R6": "Your landing changes a lot from step to step. Uneven ground or changing pace "
    "can cause this; on a flat route, try a steady rhythm.",
    "R7": "Smooth, consistent stride. Cadence and landings look good.",
}

# Walks get their own rules (W2–W7) plus the running rules that don't
# depend on running form (R4 fatigue, R6 variability). Heel-first landings
# are normal when walking, so the overstriding and forefoot rules don't
# apply; instead every walk gets one landing message from its strike
# pattern: W3 (heel-first, good), W4 (flat-footed) or W5 (toes first).
# W6 flags hard landings: impact well above the walking baseline.
# W2's threshold is the usual cadence for brisk walking (Tudor-Locke et al.).
WALK_BRISK_CADENCE_SPM = 100
WALK_GOOD_CADENCE_MAX_SPM = 130
# W6 (hard landings) uses the same "well above baseline" mark as R1.
WALK_HIGH_IMPACT_PCT = 15.0

WALKING_SUGGESTIONS = {
    "R4": "Your landings got harder and your leg drive dropped as the walk went on, "
    "which often means fatigue. Consider shortening the walk or easing the pace.",
    "W2": "Your cadence was under 100 steps per minute, below the usual pace for brisk "
    "walking. If you're walking for exercise, try quicker steps.",
    "W3": "You're landing heel-first and rolling through to your toes, the normal "
    "walking pattern.",
    "W4": "Most of your steps landed flat-footed. Try landing on your heel and rolling "
    "through to your toes, lifting your toes as your foot swings forward.",
    "W5": "Most of your steps landed toes-first. Try landing on your heel and rolling "
    "through to your toes.",
    "W7": "Steady, consistent walk. Cadence and landings look good.",
}

def hard_landing_text(impact_pct):
    """W6, with the walk's impact change in it."""
    return (
        f"Your landings were {round(impact_pct)}% harder than on your recent walks. "
        "A faster pace, downhill stretches or hard ground can do this; otherwise, try "
        "softer, quieter steps that roll from heel to toe."
    )


# The landing message for each strike pattern on a walk.
WALK_STRIKE_SUGGESTION = {"heel": "W3", "midfoot": "W4", "forefoot": "W5"}

ACTIVITIES = ("running", "walking")
FEET = ("left", "right")
STRIKE_TYPES = ("heel", "midfoot", "forefoot")
EARTH_RADIUS_M = 6_371_008.8


# --- Helpers ------------------------------------------------------------------


def _values(steps, key):
    return [s[key] for s in steps if s.get(key) is not None]


def _mean(steps, key):
    values = _values(steps, key)
    return fmean(values) if len(values) >= MIN_STEPS else None


def _pct_change(value, baseline):
    if value is None or not baseline:
        return None
    return (value / baseline - 1) * 100


def strike_type(angle_deg):
    if angle_deg > HEEL_STRIKE_MIN_DEG:
        return "heel"
    if angle_deg < FOREFOOT_STRIKE_MAX_DEG:
        return "forefoot"
    return "midfoot"


def strike_summary(steps):
    """Share of steps of each strike type, and the most common one."""
    types = [strike_type(a) for a in _values(steps, "strike_angle_deg")]
    if len(types) < MIN_STEPS:
        return {"pattern": None, **{f"{t}_pct": None for t in STRIKE_TYPES}}
    counts = {t: types.count(t) for t in STRIKE_TYPES}
    # Ties go to the earlier type in STRIKE_TYPES.
    pattern = max(STRIKE_TYPES, key=lambda t: counts[t])
    return {
        "pattern": pattern,
        **{f"{t}_pct": 100 * counts[t] / len(types) for t in STRIKE_TYPES},
    }


# --- Distance and pace --------------------------------------------------------


def haversine_m(a, b):
    lat1, lon1 = map(math.radians, a)
    lat2, lon2 = map(math.radians, b)
    h = (
        math.sin((lat2 - lat1) / 2) ** 2
        + math.cos(lat1) * math.cos(lat2) * math.sin((lon2 - lon1) / 2) ** 2
    )
    return 2 * EARTH_RADIUS_M * math.asin(math.sqrt(h))


def route_distance_m(segments):
    """Length of a route given as lists of (lat, lon). Gaps between segments
    (pauses) are not counted."""
    return sum(
        haversine_m(seg[i - 1], seg[i]) for seg in segments for i in range(1, len(seg))
    )


def pace_s_per_km(moving_seconds, distance_m):
    if distance_m < MIN_PACE_DISTANCE_M or moving_seconds <= 0:
        return None
    return moving_seconds / (distance_m / 1000)


def runner_cadence(per_foot_cadences):
    """Steps per minute for both feet, from each foot's mean board cadence."""
    cadences = [c for c in per_foot_cadences if c is not None]
    if not cadences:
        return None
    mean = fmean(cadences)
    return mean * 2 if CADENCE_IS_PER_FOOT else mean


# --- Metrics ------------------------------------------------------------------


def _metrics(steps):
    """Internal averages for a group of steps. Includes raw impact and angles,
    which are used by the rules but never sent to the app."""
    angles = _values(steps, "strike_angle_deg")
    strides = _values(steps, "stride_length_cm")
    stride_mean = fmean(strides) if len(strides) >= MIN_STEPS else None
    return {
        "step_count": len(steps),
        "impact_g": _mean(steps, "impact_g"),
        "contact_ms": _mean(steps, "contact_ms"),
        "swing_speed_dps": _mean(steps, "swing_speed_dps"),
        "stride_length_cm": stride_mean,
        "cadence_spm": _mean(steps, "cadence_spm"),
        "strike_angle_sd": pstdev(angles) if len(angles) >= MIN_STEPS else None,
        "stride_cv": pstdev(strides) / stride_mean if stride_mean else None,
        "strike": strike_summary(steps),
    }


def _public(metrics, baseline_impact_g):
    return {
        "step_count": metrics["step_count"],
        "impact_vs_baseline_pct": _pct_change(metrics["impact_g"], baseline_impact_g),
        "contact_ms": metrics["contact_ms"],
        "swing_speed_dps": metrics["swing_speed_dps"],
        "stride_length_cm": metrics["stride_length_cm"],
        "strike": metrics["strike"],
    }


def fatigue_detected(steps, moving_seconds):
    """R4: last window vs first window of the run."""
    if moving_seconds < FATIGUE_MIN_RUN_S:
        return False
    first = [s for s in steps if s["t"] < FATIGUE_WINDOW_S]
    last = [s for s in steps if s["t"] >= moving_seconds - FATIGUE_WINDOW_S]

    def change(key):
        a, b = _mean(first, key), _mean(last, key)
        return None if a is None or b is None else (a, b)

    impact = change("impact_g")
    swing = change("swing_speed_dps")
    angle = change("strike_angle_deg")
    return bool(
        (impact and impact[0] > 0 and impact[1] >= impact[0] * 1.20)
        or (swing and swing[0] > 0 and swing[1] <= swing[0] * 0.90)
        or (angle and angle[1] - angle[0] >= 5.0)
    )


def variability_high(per_foot):
    """R6, checked per foot so a left/right difference doesn't count as
    step-to-step variation."""
    return any(
        (m["strike_angle_sd"] is not None and m["strike_angle_sd"] > 15.0)
        or (m["stride_cv"] is not None and m["stride_cv"] > 0.10)
        for m in per_foot.values()
    )


def overstride_signs(cadence, impact_pct, contact_ms, pattern):
    """R1: heel-first landings with raised impact plus either sign of
    overstriding. Returns (low_cadence, long_contact); R1 fires if either is
    True. impact_pct is None without a baseline, so neither fires then."""
    if pattern != "heel" or impact_pct is None:
        return False, False
    low_cadence = impact_pct >= 15 and cadence is not None and cadence < 165
    long_contact = impact_pct > IMPACT_NORMAL_BAND_PCT and contact_ms is not None and contact_ms > 300
    return low_cadence, long_contact


def overstride_text(low_cadence):
    text = (
        "You're overstriding: landing heel-first, out in front of your body. "
        "Take shorter, quicker steps so your feet land under your hips."
    )
    return text + " Aim for 5–10% more steps per minute." if low_cadence else text


def suggestion_ids(cadence, impact_pct, contact_ms, pattern, fatigue, variable):
    """Which of R1, R2 and R4–R7 apply. impact_pct is None when there's no
    baseline yet, so the rules that compare impact to the baseline don't
    fire."""
    fired = []
    if any(overstride_signs(cadence, impact_pct, contact_ms, pattern)):
        fired.append("R1")
    if fatigue:
        fired.append("R4")
    if pattern == "forefoot":
        fired.append("R5")
    if variable:
        fired.append("R6")
    if not fired and cadence is not None and cadence < 160:
        fired.append("R2")
    if (
        not fired
        and cadence is not None
        and 170 <= cadence <= 180
        and impact_pct is not None
        and abs(impact_pct) <= IMPACT_NORMAL_BAND_PCT
    ):
        fired.append("R7")
    return sorted(fired)


def walking_suggestion_ids(cadence, impact_pct, pattern, fatigue, variable):
    """Which of R4, R6 and W2–W7 apply to a walk, cues first.

    The landing message (W3–W5) comes from the strike pattern; it's missing
    only when there were too few steps to tell. Flat-footed (W4),
    toes-first (W5) and hard landings (W6) are issues; heel-first (W3)
    isn't. Like R2 and R7, W2 and W7 only fire when there were no issues."""
    strike = WALK_STRIKE_SUGGESTION.get(pattern)
    issues = [i for i in (strike,) if i in ("W4", "W5")]
    if impact_pct is not None and impact_pct >= WALK_HIGH_IMPACT_PCT:
        issues.append("W6")
    if fatigue:
        issues.append("R4")
    if variable:
        issues.append("R6")
    fired = list(issues)
    if not issues and cadence is not None and cadence < WALK_BRISK_CADENCE_SPM:
        fired.append("W2")
    if strike == "W3":
        fired.append("W3")
    if (
        not issues
        and cadence is not None
        and WALK_BRISK_CADENCE_SPM <= cadence <= WALK_GOOD_CADENCE_MAX_SPM
        and impact_pct is not None
        and abs(impact_pct) <= IMPACT_NORMAL_BAND_PCT
    ):
        fired.append("W7")
    return fired


def analyze(steps, moving_seconds, baseline_impact_g, activity="running"):
    """Summarize a run or walk. baseline_impact_g should come from earlier
    workouts of the same activity.

    Returns (analysis, mean_impact_g). analysis is the JSON sent to the app.
    mean_impact_g is stored to build later workouts' baselines.
    """
    overall = _metrics(steps)
    per_foot = {
        foot: _metrics(foot_steps)
        for foot in FEET
        if (foot_steps := [s for s in steps if s["foot"] == foot])
    }
    cadence = runner_cadence(m["cadence_spm"] for m in per_foot.values())
    impact_pct = _pct_change(overall["impact_g"], baseline_impact_g)
    contact_ms = overall["contact_ms"]
    pattern = overall["strike"]["pattern"]
    fatigue = fatigue_detected(steps, moving_seconds)
    variable = variability_high(per_foot)
    if activity == "walking":
        ids = walking_suggestion_ids(cadence, impact_pct, pattern, fatigue, variable)
    else:
        ids = suggestion_ids(cadence, impact_pct, contact_ms, pattern, fatigue, variable)

    def text(i):
        if i == "R1":
            return overstride_text(overstride_signs(cadence, impact_pct, contact_ms, pattern)[0])
        if i == "W6":
            return hard_landing_text(impact_pct)
        if activity == "walking" and i in WALKING_SUGGESTIONS:
            return WALKING_SUGGESTIONS[i]
        return SUGGESTIONS[i]

    analysis = {
        "activity": activity,
        **_public(overall, baseline_impact_g),
        "cadence_spm": cadence,
        "has_baseline": baseline_impact_g is not None,
        "feet": {foot: _public(m, baseline_impact_g) for foot, m in per_foot.items()},
        "suggestions": [{"id": i, "text": text(i)} for i in ids],
    }
    return analysis, overall["impact_g"]
