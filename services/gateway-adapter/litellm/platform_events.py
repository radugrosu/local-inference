"""Build platform events in our schema and encode them as OTLP/JSON log records.

Gateway-independent: any gateway adapter (LiteLLM hook, agentgateway sidecar, ...) can use it.
Schema: schema/events/inference_request.schema.json. Never put prompt or completion text here.
"""
import time
from typing import Any, Dict, Optional

EVENT_INFERENCE_REQUEST = "platform.inference_request"
SCHEMA_VERSION = "0.1"


def inference_request_event(
    *,
    tags: Dict[str, str],
    request_model: str,
    response_model: Optional[str],
    input_tokens: Optional[int],
    output_tokens: Optional[int],
    start_s: float,
    end_s: float,
    first_token_s: Optional[float],
    status: str,
    error_type: Optional[str] = None,
    stream: Optional[bool] = None,
) -> Dict[str, Any]:
    """Flat event: OTel GenAI semantic-convention names + our platform.* attributes."""
    event: Dict[str, Any] = {
        "event.name": EVENT_INFERENCE_REQUEST,
        "platform.schema_version": SCHEMA_VERSION,
        "gen_ai.operation.name": "chat",
        "gen_ai.request.model": request_model,
        "platform.status": status,
        "platform.duration_ms": int(round((end_s - start_s) * 1000)),
    }
    if response_model:
        event["gen_ai.response.model"] = response_model
    if input_tokens is not None:
        event["gen_ai.usage.input_tokens"] = int(input_tokens)
    if output_tokens is not None:
        event["gen_ai.usage.output_tokens"] = int(output_tokens)
    if stream is not None:
        event["platform.stream"] = bool(stream)
    # Time to first token exists only for streamed responses; for others it would equal the duration.
    if first_token_s is not None and stream is not False:
        event["platform.ttft_ms"] = int(round((first_token_s - start_s) * 1000))
    if error_type:
        event["error.type"] = error_type
    for k, v in tags.items():
        event[f"platform.{k}"] = v
    return event


def _otlp_value(v: Any) -> Dict[str, Any]:
    if isinstance(v, bool):
        return {"boolValue": v}
    if isinstance(v, int):
        return {"intValue": str(v)}  # OTLP/JSON encodes int64 as string
    if isinstance(v, float):
        return {"doubleValue": v}
    return {"stringValue": str(v)}


def to_otlp_logs(event: Dict[str, Any], service_name: str = "llm-gateway",
                 now_s: Optional[float] = None) -> Dict[str, Any]:
    ts = str(int((now_s if now_s is not None else time.time()) * 1e9))
    return {
        "resourceLogs": [{
            "resource": {"attributes": [{"key": "service.name",
                                         "value": {"stringValue": service_name}}]},
            "scopeLogs": [{
                "scope": {"name": "platform.gateway"},
                "logRecords": [{
                    "timeUnixNano": ts,
                    "body": {"stringValue": event["event.name"]},
                    "attributes": [{"key": k, "value": _otlp_value(v)}
                                   for k, v in sorted(event.items())],
                }],
            }],
        }]
    }
