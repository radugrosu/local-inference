"""LiteLLM custom auth: model API by Tailscale identity, everything else by master key (SPEC.md §5.4).

Loaded by LiteLLM via `general_settings.custom_auth: platform_auth.user_api_key_auth`. LiteLLM calls
it for every request and its answer is final (no other key check runs after it).

- Model API routes (chat/completions, completions, embeddings, models, Anthropic messages and
  token counting) need no key but the Tailscale-User-Login header that `tailscale serve` adds, and
  that login must be a team member (policy service /v1/member; unreachable -> 503, fail closed).
  This covers routes the pre-call hook does not see (model listing, token counting). Whether the
  member may use the requested model is decided per call by the policy service (platform_hooks).
- Every other route (key/user/team/model management, config, UI, spend, ...) needs the master key
  as `Authorization: Bearer <key>`. Nobody needs it day to day: models and settings come from Nix.
- Liveness probes are open; they reveal nothing.

The master key is generated on the node at deploy time (provisioning/nix gateway module) and given
to LiteLLM as LITELLM_MASTER_KEY. Identity caveat as in platform_hooks: any process on the host can
set the header; acceptable in phase 1 (only trusted services on the host), not in phase 2.
"""
import hmac
import os

import httpx
from fastapi import HTTPException, Request
from litellm.proxy._types import LitellmUserRoles, UserAPIKeyAuth

MODEL_API_ROUTES = frozenset({
    "/chat/completions", "/v1/chat/completions",
    "/completions", "/v1/completions",
    "/embeddings", "/v1/embeddings",
    "/models", "/v1/models",
    "/v1/messages", "/v1/messages/count_tokens",
})
OPEN_ROUTES = frozenset({"/health/liveliness", "/health/liveness"})
IDENTITY_HEADER = "tailscale-user-login"
POLICY_MEMBER_URL = os.environ.get("POLICY_URL", "http://127.0.0.1:4010/v1/decide").rsplit("/", 1)[0] + "/member"
_client = httpx.AsyncClient(timeout=2.0)


def _is_master_key(api_key: str | None) -> bool:
    master_key = os.environ.get("LITELLM_MASTER_KEY", "")
    return bool(master_key and api_key) and hmac.compare_digest(api_key.encode(), master_key.encode())


async def user_api_key_auth(request: Request, api_key: str) -> UserAPIKeyAuth:
    route = request.url.path.rstrip("/") or "/"
    if _is_master_key(api_key):
        return UserAPIKeyAuth(api_key=api_key, user_id="admin", user_role=LitellmUserRoles.PROXY_ADMIN)
    if route in OPEN_ROUTES:
        return UserAPIKeyAuth(user_role=LitellmUserRoles.INTERNAL_USER_VIEW_ONLY)
    if route in MODEL_API_ROUTES:
        login = request.headers.get(IDENTITY_HEADER, "").strip()
        if not login:
            raise HTTPException(status_code=401, detail="no identity: call the gateway through the tailnet")
        try:
            resp = await _client.post(POLICY_MEMBER_URL, json={"login": login})
            resp.raise_for_status()
            membership = resp.json()
        except Exception:
            raise HTTPException(status_code=503, detail="policy service unavailable")
        if not membership.get("allow"):
            raise HTTPException(status_code=403, detail=membership.get("reason", "denied"))
        return UserAPIKeyAuth(user_id=login, user_role=LitellmUserRoles.INTERNAL_USER)
    raise HTTPException(status_code=401, detail="this route needs the gateway master key")
