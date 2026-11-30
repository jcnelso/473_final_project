"""The JSON error every /api endpoint sends: {"error": code, "message": text}."""

from flask import jsonify


class ApiError(Exception):
    """A request the API rejects. Carries the HTTP status to send."""

    def __init__(self, status, code, message):
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message


def handle_api_error(error):
    response = jsonify(error=error.code, message=error.message)
    response.status_code = error.status
    if error.status == 401:
        response.headers["WWW-Authenticate"] = "Bearer"
    return response
