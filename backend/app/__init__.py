from pathlib import Path

from flask import Flask, jsonify, request
from werkzeug.exceptions import HTTPException

from app.accounts import accounts
from app.api import api
from app import model


def create_app(test_config=None):
    app = Flask(__name__, instance_relative_config=True, static_folder=None)
    app.config.from_mapping(
        DATABASE=str(Path(app.instance_path) / "app.sqlite"),
    )

    if test_config is not None:
        app.config.update(test_config)

    Path(app.instance_path).mkdir(parents=True, exist_ok=True)
    model.init_app(app)
    app.register_blueprint(api)
    app.register_blueprint(accounts)

    @app.errorhandler(HTTPException)
    def _http_error(error):
        # The iOS client expects JSON from the API, not Flask's HTML pages.
        if not request.path.startswith("/api/"):
            return error
        code = (error.name or "error").lower().replace(" ", "_")
        response = jsonify(error=code, message=error.description)
        response.status_code = error.code
        return response

    return app
