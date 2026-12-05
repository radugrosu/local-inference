# Node contract

What any inference engine must provide to sit behind the gateway (SPEC.md §5.1). An engine swap
(llama-server → mlx-lm, vLLM, …) is accepted when this suite passes.

| # | Requirement | Test |
|---|---|---|
| N1 | `GET /v1/models` lists the configured model id | `test_models_listed` |
| N2 | Non-streaming chat completion returns content and token usage | `test_chat_completion` |
| N3 | Streaming returns SSE chunks and final usage with `stream_options.include_usage` | `test_streaming_usage` |
| N4 | Tool calling returns `tool_calls` with valid JSON arguments | `test_tool_call` |
| N5 | Engine is not reachable from the tailnet (listens on internal interface only) | manual for now: `curl http://<node>.<tailnet>:8100` must fail |
| N6 | Prometheus metrics endpoint at `<base>/metrics` | `test_metrics` |

Known engine behaviour (not tested here, enforced by the gateway): llama-server, like LM Studio,
answers a request for **any** model name with its loaded model. Only the gateway maps aliases.

Run against a node (on the node itself, or through an SSH tunnel):

```bash
NODE_BASE_URL=http://127.0.0.1:8100/v1 NODE_MODEL=<engine_model_id> \
  python3 -m unittest contracts/node/test_node_contract.py -v
```
