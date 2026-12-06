"""LiteLLM adapter: the only LiteLLM-specific code (SPEC.md §5.4).

- pre-call (inline):  ask the policy service; deny -> 403; policy unreachable -> 503 (fail closed)
- log events (async): emit our event to the OTel Collector; failures are swallowed (fail open)

Loaded by LiteLLM via `litellm_settings.callbacks: platform_hooks.proxy_handler_instance`.
UNTESTED against a pinned LiteLLM version: verify hook signatures, header access and metadata
propagation when pinning (they change between releases).

Identity: the gateway listens on 127.0.0.1 only and is published with `tailscale serve`, which adds
the verified Tailscale-User-Login header. Any process on the host could forge it, which is
acceptable in phase 1 (only trusted services run on the host) and fixed in phase 2 (gateway in
the platform VM, workers identified by task token).
"""
import os
from typing import Any, Dict, Optional

import httpx
from fastapi import HTTPException
from litellm.integrations.custom_logger import CustomLogger

from platform_events import inference_request_event, to_otlp_logs

POLICY_URL = os.environ.get("POLICY_URL", "http://127.0.0.1:4010/v1/decide")
OTLP_LOGS_URL = os.environ.get("OTLP_LOGS_URL", "http://127.0.0.1:4318/v1/logs")
TAGS_KEY = "platform_tags"


def _request_headers(data: Dict[str, Any]) -> Dict[str, str]:
    headers = (data.get("proxy_server_request") or {}).get("headers") or {}
    return {str(k).lower(): str(v) for k, v in headers.items()}


def _ts(value: Any) -> Optional[float]:
    if value is None:
        return None
    return value.timestamp() if hasattr(value, "timestamp") else float(value)


class PlatformHooks(CustomLogger):
    def __init__(self) -> None:
        super().__init__()
        self._client = httpx.AsyncClient(timeout=2.0)

    async def async_pre_call_hook(self, user_api_key_dict, cache, data: dict, call_type):
        headers = _request_headers(data)
        body = {
            "login": headers.get("tailscale-user-login"),
            "alias": data.get("model"),
            "repo": headers.get("x-repo"),
            "task_class": headers.get("x-task-class"),
        }
        try:
            resp = await self._client.post(POLICY_URL, json=body)
            resp.raise_for_status()
            decision = resp.json()
        except Exception:
            raise HTTPException(status_code=503, detail="policy service unavailable")
        if not decision.get("allow"):
            raise HTTPException(status_code=403, detail=decision.get("reason", "denied"))
        data.setdefault("metadata", {})[TAGS_KEY] = decision.get("tags", {})
        return data

    async def async_log_success_event(self, kwargs, response_obj, start_time, end_time):
        await self._emit(kwargs, response_obj, start_time, end_time, status="ok")

    async def async_log_failure_event(self, kwargs, response_obj, start_time, end_time):
        await self._emit(kwargs, response_obj, start_time, end_time, status="error")

    async def _emit(self, kwargs, response_obj, start_time, end_time, status: str) -> None:
        try:
            metadata = (kwargs.get("litellm_params") or {}).get("metadata") or {}
            tags = metadata.get(TAGS_KEY) or {}
            if not tags:
                return  # denied before routing; the denial is visible in gateway logs
            usage = getattr(response_obj, "usage", None)
            exc = kwargs.get("exception")
            # LiteLLM sets completion_start_time to the end time when nothing was streamed.
            stream = bool(kwargs.get("stream"))
            event = inference_request_event(
                tags=tags,
                request_model=tags.get("model_alias", kwargs.get("model", "")),
                response_model=getattr(response_obj, "model", None),
                input_tokens=getattr(usage, "prompt_tokens", None),
                output_tokens=getattr(usage, "completion_tokens", None),
                start_s=_ts(start_time),
                end_s=_ts(end_time),
                first_token_s=_ts(kwargs.get("completion_start_time")) if stream else None,
                status=status,
                error_type=type(exc).__name__ if exc is not None else None,
                stream=stream,
            )
            await self._client.post(OTLP_LOGS_URL, json=to_otlp_logs(event))
        except Exception:
            pass  # fail open: accounting must never affect inference. TODO: local buffer + retry


proxy_handler_instance = PlatformHooks()
