# Laptop integration (phase 1, SPEC.md §5.14)

How the engineer's agent (Claude Code first, then Copilot) uses local models on Mac A.
Everything goes to `https://gw.<tailnet>`: never to the engine directly, never via LM Link.

## Status
Delegation mechanism not chosen yet (SPEC.md §14 #0). Candidates:

1. **Subagent / skill running a headless agent against the gateway**: e.g. `claude -p` with its base
   URL set to the gateway's Anthropic-compatible endpoint, or `opencode run` with an
   OpenAI-compatible provider pointing at the gateway.
2. **MCP tool `ask_local_model`**: text-only subtasks; the local model gets no tools.

Not allowed: a router proxy that mixes premium and local models behind one base URL.

## Requirements for whatever we pick
- Uses the laptop's Tailscale identity: no API keys on laptops.
- Sends attribution headers: `X-Repo: <org/repo>`, `X-Task-Class: <tests|refactor|docs|other>`.
- Installed by one script from this directory; no manual edits to user config.
