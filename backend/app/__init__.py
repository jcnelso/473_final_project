from pathlib import Path

from flask import Flask, jsonify, request
from werkzeug.exceptions import HTTPException

from app.accounts import accounts
from app.api import api
from app.errors import ApiError, handle_api_error
from app.workouts import workouts
from app import model


def create_app(test_config=None):
    app = Flask(__name__, instance_relative_config=True, static_folder=None)
    app.config.from_mapping(
        DATABASE=str(Path(app.instance_path) / "app.sqlite"),
        # A long run's steps and route come to a few MB of JSON.
        MAX_CONTENT_LENGTH=32 * 1024 * 1024,
    )

    if test_config is not None:
        app.config.update(test_config)

    Path(app.instance_path).mkdir(parents=True, exist_ok=True)
    model.init_app(app)
    app.register_blueprint(api)
    app.register_blueprint(accounts)
    app.register_blueprint(workouts)
    app.register_error_handler(ApiError, handle_api_error)

    @app.errorhandler(HTTPException)
    def _http_error(error):
        if not request.path.startswith("/api/"):
            return error
        code = (error.name or "error").lower().replace(" ", "_")
        response = jsonify(error=code, message=error.description)
        response.status_code = error.code
        return response

    return app
