# 473 Final Project

A Flask, SQLite, and React starter application.

## Requirements

- Python 3.12+
- Node.js and npm

## Setup

Create a local Python environment, install the app and its test dependencies,
then install the JavaScript dependencies and build the React bundle:

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -e ".[test]"
npm install
npm run build
```

Start the development server:

```sh
.venv/bin/python -m flask --app app run --debug
```

The site is served at <http://127.0.0.1:5000>. The JSON health endpoint is
available at `/api/health`.

Run the backend tests with:

```sh
.venv/bin/python -m pytest
```

React source is in `src/`; Webpack writes the generated bundle to
`app/static/js/bundle.js`. SQLite connections are managed by `app/model.py`.
Add tables when the application's data model is defined.
