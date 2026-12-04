# Gateway contract

What any LLM gateway must satisfy (SPEC.md §5.4). Used to compare LiteLLM and agentgateway (§14 #2).
Tests to be written in M2; they run from a pilot laptop against `https://gw.<tailnet>`.

| # | Requirement |
|---|---|
| G1 | OpenAI-compatible `/v1/chat/completions` (streaming + tool calls) and `/v1/models` for every active alias |
| G2 | Anthropic-compatible `/v1/messages` for every active alias |
| G3 | A tailnet member listed in `inventory/teams.toml` is allowed without an API key |
| G4 | A tailnet user not in any team gets 403 |
| G5 | An alias not allowed by the caller's profile gets 403; an alias not served on the node gets 403 |
| G6 | Policy service down → 503 (fail closed) |
| G7 | OTel Collector down → requests still succeed (fail open) |
| G8 | Each allowed request produces exactly one `platform.inference_request` event with user, team, node, alias and token counts |
| G9 | No event or gateway log contains prompt or completion text |
| G10 | The gateway has no route to any non-local provider (config inspection) |
