"""FastAPI-Anwendung für das HA-Backup-Server-Dashboard.

Nur lesende Endpunkte: /health (öffentlich) und /api/status (HTTP Basic).
Die eigentlichen Backups werden ausschließlich per SMB von Home Assistant
gelesen/geschrieben – das Dashboard zeigt ausschließlich Metadaten.
"""
from __future__ import annotations

import logging
import secrets

from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles

from .auth import parse_basic_auth, verify_password
from .config import Settings, load_settings
from .status import build_status

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
logger = logging.getLogger("habackup")

REALM = 'Basic realm="HA Backup Server", charset="UTF-8"'
CSP = (
    "default-src 'self'; "
    "script-src 'self'; "
    "style-src 'self' 'unsafe-inline'; "
    "img-src 'self' data:; "
    "connect-src 'self'; "
    "font-src 'self'; "
    "object-src 'none'; "
    "base-uri 'self'; "
    "form-action 'self'; "
    "frame-ancestors 'none'; "
    "manifest-src 'self'; "
    "worker-src 'self'"
)
SECURITY_HEADERS = {
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
    "X-Frame-Options": "DENY",
    "Permissions-Policy": "camera=(), microphone=(), geolocation=(), payment=()",
    "Content-Security-Policy": CSP,
    "Cross-Origin-Opener-Policy": "same-origin",
    "Cross-Origin-Resource-Policy": "same-origin",
}


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings if settings is not None else load_settings()
    app = FastAPI(title="HA Backup Server", docs_url=None, redoc_url=None, openapi_url=None)
    app.state.settings = settings

    @app.middleware("http")
    async def add_security_headers(request: Request, call_next):
        response = await call_next(request)
        for key, value in SECURITY_HEADERS.items():
            response.headers.setdefault(key, value)
        if request.url.path.startswith("/api/"):
            response.headers["Cache-Control"] = "no-store"
        elif request.url.path in ("/", "/index.html", "/sw.js", "/manifest.webmanifest"):
            response.headers.setdefault("Cache-Control", "no-cache")
        elif request.url.path.startswith("/assets/"):
            response.headers.setdefault("Cache-Control", "public, max-age=31536000, immutable")
        elif request.url.path.startswith("/icons/"):
            response.headers.setdefault("Cache-Control", "public, max-age=86400")
        return response

    def require_auth(request: Request) -> str:
        parsed = parse_basic_auth(request.headers.get("authorization"))
        valid = False
        if parsed is not None:
            user, password = parsed
            user_ok = secrets.compare_digest(user.encode("utf-8"), settings.auth_user.encode("utf-8"))
            # Immer den (teuren) Hash prüfen, damit die Antwortzeit nicht den Benutzernamen verrät.
            password_ok = verify_password(password, settings.auth_password_hash)
            valid = user_ok and password_ok
        if not valid:
            raise HTTPException(
                status_code=401,
                detail="Anmeldung erforderlich",
                headers={"WWW-Authenticate": REALM},
            )
        return parsed[0] if parsed else ""

    @app.get("/health")
    def health() -> dict[str, str]:
        return {"status": "ok", "app": "habackup", "version": settings.app_version}

    @app.get("/api/status")
    def api_status(_user: str = Depends(require_auth)) -> dict:
        return build_status(settings)

    dist = settings.frontend_dist
    if dist.is_dir():
        app.mount("/", StaticFiles(directory=str(dist), html=True), name="static")
    else:
        logger.warning("Frontend-Verzeichnis fehlt: %s", dist)

        @app.get("/")
        def frontend_missing() -> JSONResponse:
            return JSONResponse(
                {"detail": "Frontend nicht installiert", "app": "habackup"},
                status_code=503,
            )

    return app


app = create_app()
