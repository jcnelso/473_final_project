import sqlite3
from importlib import resources

import click
from flask import current_app, g
from flask.cli import with_appcontext


def get_db():
    if "db" not in g:
        g.db = sqlite3.connect(current_app.config["DATABASE"])
        g.db.row_factory = sqlite3.Row
        # SQLite disables foreign key enforcement per connection by default.
        g.db.execute("PRAGMA foreign_keys = ON")
    return g.db


def close_db(_error=None):
    db = g.pop("db", None)
    if db is not None:
        db.close()


def init_db():
    db = get_db()
    schema = resources.files("app").joinpath("schema.sql").read_text()
    db.executescript(schema)
    _add_missing_columns(db)


# Columns added to the workouts table after it first shipped, with their
# definitions. Existing workouts were all outdoor runs with no pressure map.
_LATER_WORKOUT_COLUMNS = {
    "activity": "TEXT NOT NULL DEFAULT 'running' CHECK (activity IN ('running', 'walking'))",
    "indoor": "INTEGER NOT NULL DEFAULT 0 CHECK (indoor IN (0, 1))",
    "pressure_kpa": "TEXT",
}


def _add_missing_columns(db):
    """CREATE TABLE IF NOT EXISTS leaves existing tables alone, so columns
    added to schema.sql later are added here."""
    columns = {row["name"] for row in db.execute("PRAGMA table_info(workouts)")}
    for name, definition in _LATER_WORKOUT_COLUMNS.items():
        if name not in columns:
            with db:
                db.execute(f"ALTER TABLE workouts ADD COLUMN {name} {definition}")


@click.command("init-db")
@with_appcontext
def init_db_command():
    """Create database tables that do not exist yet."""
    init_db()
    click.echo("Initialized the database.")


def init_app(app):
    app.teardown_appcontext(close_db)
    app.cli.add_command(init_db_command)
