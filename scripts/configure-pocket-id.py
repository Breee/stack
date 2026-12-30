#!/usr/bin/env python3
"""Provision the local Pocket ID admin group and OIDC clients idempotently."""

import json
import os
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE_URL = os.environ.get("POCKET_ID_URL", "https://id.localhost").rstrip("/")
CA_FILE = os.environ.get("POCKET_ID_CA")
API_KEY = os.environ["POCKET_ID_API_KEY"]
CONTEXT = ssl.create_default_context(cafile=CA_FILE) if CA_FILE else None


def api(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(
        f"{BASE_URL}{path}",
        data=data,
        method=method,
        headers={"X-API-KEY": API_KEY, "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(request, context=CONTEXT, timeout=30) as response:
            content = response.read()
            return json.loads(content) if content else None
    except urllib.error.HTTPError as error:
        detail = error.read()
        try:
            problem = json.loads(detail)
            message = problem.get("title") or problem.get("detail") or "request failed"
        except (json.JSONDecodeError, UnicodeDecodeError):
            message = "request failed"
        raise RuntimeError(f"Pocket ID {method} {path}: HTTP {error.code}: {message}") from None


def listing(resource):
    return api("GET", f"/api/admin/{resource}?" + urllib.parse.urlencode({
        "pagination[page]": 1, "pagination[limit]": 100,
    }))["data"] or []


def ensure_secret(client_id, secret, generated_secret_id=None):
    secrets = api("GET", f"/api/admin/clients/{client_id}/secrets") or []
    if any(
        item.get("isActive", True)
        and item.get("prefix")
        and secret.startswith(item["prefix"])
        for item in secrets
    ):
        return
    api("POST", f"/api/admin/clients/{client_id}/secrets", {"secret": secret})
    if generated_secret_id:
        api("DELETE", f"/api/admin/clients/{client_id}/secrets/{generated_secret_id}")


def ensure_client(client_id, name, callbacks, secret, group_id, logout_callbacks=None, pkce=False,
                   restrict_to_group=True, is_public=False):
    clients = listing("clients")
    existing = next((client for client in clients if client["id"] == client_id), None)
    payload = {
        "name": name,
        "callbackURLs": callbacks,
        "logoutCallbackURLs": logout_callbacks or [],
        "isPublic": is_public,
        # traefik-oidc-auth v0.25.1 does not send a PKCE challenge; LiteLLM does.
        # Confidential clients retain TLS + client secrets in either mode.
        "pkceEnabled": pkce,
        "skipConsent": True,
        "isGroupRestricted": restrict_to_group,
    }
    generated_secret_id = None
    if existing is None:
        created = api("POST", "/api/admin/clients", {"id": client_id, **payload})
        generated_secret_id = (created.get("createdSecret") or {}).get("id")
    else:
        api("PATCH", f"/api/admin/clients/{client_id}", payload)
    if restrict_to_group:
        api("PUT", f"/api/admin/clients/{client_id}/allowed-user-groups", {
            "userGroupIds": [group_id],
        })
    if secret is not None:
        ensure_secret(client_id, secret, generated_secret_id)


def main():
    admins = [user for user in listing("users") if user.get("isAdmin") and not user.get("disabled")]
    if not admins:
        print(f"Enroll the initial admin and YubiKey at {BASE_URL}/signup/setup, then run 'make pocket-id-config'.")
        return
    admin = admins[0]

    groups = listing("user-groups")
    group = next((item for item in groups if item["name"] == "admins"), None)
    if group is None:
        group = api("POST", "/api/admin/user-groups", {"name": "admins", "friendlyName": "Admins"})
    group_id = group["id"]
    members = api("GET", f"/api/admin/user-groups/{group_id}").get("users") or []
    member_ids = [user["id"] for user in members]
    if admin["id"] not in member_ids:
        api("PUT", f"/api/admin/user-groups/{group_id}/users", {
            "userIds": [*member_ids, admin["id"]],
        })

    ensure_client(
        "argocd", "Argo CD", ["https://argocd.localhost/auth/callback"],
        os.environ["ARGOCD_CLIENT_SECRET"], group_id,
    )
    callbacks = [
        "https://traefik.localhost/oidc/callback",
        "https://services.localhost/oidc/callback",
        "https://paperclip.localhost/oidc/callback",
        "https://openhands.localhost/oidc/callback",
    ]
    ensure_client(
        "traefik", "Traefik", callbacks,
        os.environ["TRAEFIK_CLIENT_SECRET"], group_id, logout_callbacks=callbacks,
    )
    ensure_client(
        "litellm", "LiteLLM", ["https://litellm.localhost/sso/callback"],
        os.environ["LITELLM_CLIENT_SECRET"], group_id,
        logout_callbacks=["https://litellm.localhost"], pkce=True,
    )
    ensure_client(
        "gitlab", "GitLab", ["https://gitlab.localhost/users/auth/openid_connect/callback"],
        os.environ["GITLAB_POCKET_ID_CLIENT_SECRET"], group_id,
    )
    ensure_client(
        "warden", "Warden", ["http://localhost:8251/oidc/callback"],
        os.environ["WARDEN_POCKET_ID_CLIENT_SECRET"], group_id, pkce=True,
    )
    ensure_client(
        "grafana", "Grafana", ["https://grafana.localhost/login/generic_oauth"],
        os.environ["GRAFANA_CLIENT_SECRET"], group_id,
        logout_callbacks=["https://grafana.localhost/login"], pkce=True,
    )
    # Public PKCE client for gcx login --web and other native/CLI tools that present
    # Grafana with a Pocket ID ID token for [auth.jwt]. Not restricted to "admins":
    # any signed-in user may use it, and Grafana's role_attribute_path still decides
    # their role. No client secret: public clients authenticate with PKCE only.
    ensure_client(
        "grafana-cli", "Grafana CLI (gcx)", ["http://localhost/callback"],
        None, group_id, pkce=True, restrict_to_group=False, is_public=True,
    )
    print(
        "Pocket ID provisioned: admin "
        f"{admin['username']}, group admins, clients argocd, traefik, litellm, gitlab, "
        "warden, grafana and grafana-cli"
    )


if __name__ == "__main__":
    try:
        main()
    except (KeyError, RuntimeError, urllib.error.URLError) as error:
        print(f"Pocket ID provisioning failed: {error}", file=sys.stderr)
        sys.exit(1)
