"""FastAPI-Anwendung für das HA-Backup-Server-Dashboard.

Lesende Endpunkte (/health öffentlich, /api/status und /api/credentials mit
HTTP Basic Auth) und Einstellungs-Endpunkte (/api/settings/*), die Änderungen
über den Root-Helferdienst (Unix-Socket) anwenden. Das Web-Dashboard selbst
bleibt unprivilegiert; Backups werden ausschließlich per SMB von Home Assistant
gelesen/geschrieben.
"""
from __future__ import annotations

import logging
import secrets
import socket
from dataclasses import replace
from urllib.parse import urlsplit

from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

from . import VERSION, helper
from .auth import parse_basic_auth, verify_password
from .config import Settings, load_settings
from .status import build_status, detect_server_ip, get_samba_state
from .validation import (
    ValidationError,
    normalize_allow,
    validate_auth_user,
    validate_limits,
    validate_port,
    validate_secret,
    validate_share,
    validate_smb_user,
)

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
logger = logging.getLogger("habackup")

REALM = 'Basic realm="HA Backup Server", charset="UTF-8"'
CSRF_HEADER = "x-habackup-action"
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


class SambaUpdate(BaseModel):
    share_name: str
    smb_user: str
    allow: str
    smb_password: str = ""


class DashboardUpdate(BaseModel):
    auth_user: str
    current_password: str
    new_password: str = ""


class LimitsUpdate(BaseModel):
    warn_hours: float
    error_hours: float


class PortUpdate(BaseModel):
    port: int


def _settings_payload(settings: Settings) -> dict:
    return {
        "share_name": settings.share_name,
        "smb_user": settings.smb_user,
        "allow": settings.allow,
        "auth_user": settings.auth_user,
        "port": settings.port,
        "warn_hours": settings.warn_hours,
        "error_hours": settings.error_hours,
        "data_dir": str(settings.data_dir),
        "server_ip": settings.server_ip or detect_server_ip(),
        "version": settings.app_version,
        "hostname": socket.gethostname(),
    }


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings if settings is not None else load_settings()
    app = FastAPI(title="HA Backup Server", docs_url=None, redoc_url=None, openapi_url=None)
    app.state.settings = settings

    @app.middleware("http")
    async def add_security_headers(request: Request, call_next):
        if request.method not in ("GET", "HEAD", "OPTIONS") and request.url.path.startswith("/api/"):
            if request.headers.get(CSRF_HEADER) != "1":
                response = JSONResponse({"detail": "Ungültige Anfrage (CSRF-Schutz)."}, status_code=403)
            else:
                origin = request.headers.get("origin")
                if origin and urlsplit(origin).netloc != request.headers.get("host", ""):
                    response = JSONResponse({"detail": "Ungültige Herkunft der Anfrage."}, status_code=403)
                else:
                    response = await call_next(request)
        else:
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

    def current_settings() -> Settings:
        return app.state.settings

    def require_auth(request: Request) -> str:
        current = current_settings()
        parsed = parse_basic_auth(request.headers.get("authorization"))
        valid = False
        if parsed is not None:
            user, password = parsed
            user_ok = secrets.compare_digest(user.encode("utf-8"), current.auth_user.encode("utf-8"))
            # Immer den (teuren) Hash prüfen, damit die Antwortzeit nicht den Benutzernamen verrät.
            password_ok = verify_password(password, current.auth_password_hash)
            valid = user_ok and password_ok
        if not valid:
            raise HTTPException(
                status_code=401,
                detail="Anmeldung erforderlich",
                headers={"WWW-Authenticate": REALM},
            )
        return parsed[0] if parsed else ""

    def call_helper(action: str, payload: dict) -> dict:
        try:
            return helper.call_helper(action, payload)
        except helper.HelperUnavailable as exc:
            logger.error("Helferdienst nicht erreichbar: %s", exc)
            raise HTTPException(status_code=503, detail=str(exc)) from exc
        except helper.HelperError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    @app.get("/health")
    def health() -> dict[str, str]:
        return {"status": "ok", "app": "habackup", "version": VERSION}

    @app.get("/api/status")
    def api_status(_user: str = Depends(require_auth)) -> dict:
        return build_status(current_settings())

    @app.get("/api/settings")
    def api_settings(_user: str = Depends(require_auth)) -> dict:
        return {"settings": _settings_payload(current_settings())}

    @app.get("/api/credentials")
    def api_credentials(_user: str = Depends(require_auth)) -> dict:
        result = call_helper("get-credentials", {})
        source = result.get("credentials") if isinstance(result.get("credentials"), dict) else {}
        keys = (
            "dashboard_url",
            "dashboard_user",
            "dashboard_password",
            "smb_server",
            "smb_share",
            "smb_user",
            "smb_password",
        )
        return {"credentials": {key: str(source.get(key) or "") for key in keys}}

    @app.put("/api/settings/samba")
    def api_update_samba(body: SambaUpdate, _user: str = Depends(require_auth)) -> dict:
        current = current_settings()
        try:
            share_name = validate_share(body.share_name)
            smb_user = validate_smb_user(body.smb_user)
            allow = normalize_allow(body.allow)
            smb_password = validate_secret(body.smb_password, "SMB-Passwort") if body.smb_password else ""
            if smb_user != current.smb_user and not smb_password:
                raise ValidationError("Für einen neuen SMB-Benutzer ist ein neues SMB-Passwort erforderlich.")
        except ValidationError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        result = call_helper(
            "apply-samba",
            {
                "share_name": share_name,
                "smb_user": smb_user,
                "allow": allow,
                "smb_password": smb_password,
            },
        )
        app.state.settings = replace(
            current,
            share_name=str(result.get("share_name") or share_name),
            smb_user=str(result.get("smb_user") or smb_user),
            allow=str(result.get("allow") or allow),
        )
        return {
            "ok": True,
            "settings": _settings_payload(app.state.settings),
            "password_changed": bool(result.get("password_changed")),
        }

    @app.put("/api/settings/dashboard")
    def api_update_dashboard(body: DashboardUpdate, _user: str = Depends(require_auth)) -> dict:
        current = current_settings()
        try:
            auth_user = validate_auth_user(body.auth_user)
            if not verify_password(body.current_password, current.auth_password_hash):
                raise ValidationError("Aktuelles Passwort ist falsch.")
            new_password = validate_secret(body.new_password, "Neues Dashboard-Passwort") if body.new_password else ""
        except ValidationError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        result = call_helper("set-auth", {"auth_user": auth_user, "auth_password": new_password})
        new_hash = str(result.get("auth_password_hash") or current.auth_password_hash)
        app.state.settings = replace(
            current,
            auth_user=str(result.get("auth_user") or auth_user),
            auth_password_hash=new_hash,
        )
        return {
            "ok": True,
            "auth_user": app.state.settings.auth_user,
            "password_changed": bool(result.get("password_changed")),
            "settings": _settings_payload(app.state.settings),
        }

    @app.put("/api/settings/limits")
    def api_update_limits(body: LimitsUpdate, _user: str = Depends(require_auth)) -> dict:
        current = current_settings()
        try:
            warn_hours, error_hours = validate_limits(body.warn_hours, body.error_hours)
        except ValidationError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        result = call_helper("set-limits", {"warn_hours": warn_hours, "error_hours": error_hours})
        app.state.settings = replace(
            current,
            warn_hours=float(result.get("warn_hours", warn_hours)),
            error_hours=float(result.get("error_hours", error_hours)),
        )
        return {"ok": True, "settings": _settings_payload(app.state.settings)}

    @app.put("/api/settings/port")
    def api_update_port(body: PortUpdate, _user: str = Depends(require_auth)) -> dict:
        current = current_settings()
        try:
            port = validate_port(body.port)
        except ValidationError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        result = call_helper("set-port", {"port": port})
        new_port = int(result.get("port", port))
        restart_scheduled = bool(result.get("restart_scheduled"))
        if not restart_scheduled:
            app.state.settings = replace(current, port=new_port)
        return {
            "ok": True,
            "port": new_port,
            "restart_scheduled": restart_scheduled,
            "restart_in": float(result.get("restart_in", 0)),
            "old_port": current.port,
            "settings": _settings_payload(replace(current, port=new_port)),
        }

    dist = current_settings().frontend_dist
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
