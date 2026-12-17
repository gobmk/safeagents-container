# safeagents-container

Docker packaging of [Hugging Face's safeagents](https://github.com/huggingface/safeagents):
a local proxy that sits between an AI agent and its model server, scans every
tool call with rule-based detectors (atif-scan), optionally routes mild
findings through an LLM judge, and blocks or flags the risky ones before they
reach the model or the host.

```
agent ──► safeagents proxy (:8787) ──► model server (UPSTREAM_URL)
              │  verdicts: PASS / WARN / FLAG / BLOCK
              ▼
          journal/calls.jsonl   (every non-passed call, full args)
```

Speak any OpenAI-compatible protocol to the proxy (chat completions transport);
point your agent at `http://<guard-host>:<PROXY_PORT>/v1`.

## Quick start
```bash
docker compose build
cp .env.example .env                                    # edit UPSTREAM_URL, PROXY_BIND_IP
mkdir -p journal && sudo chown 10001:10001 journal      # once; the image runs non-root
docker compose up -d
docker compose logs -f safeagents                       # PASS / WARN / FLAG / BLOCK verdicts
```

Start with `LOG_ONLY=1` and watch the verdicts for a while; add recurring
legitimate hosts to `ALLOW_HOSTS`; then flip `LOG_ONLY=0` to hard-block severe
findings (the agent receives a text notice and the tool call never runs).

## Configuration
All knobs live in `.env` (see `.env.example`):

| var | meaning |
|---|---|
| `UPSTREAM_URL` | model server the agent normally talks to (required) |
| `PROXY_BIND_IP` / `PROXY_PORT` | published port; defaults to loopback only |
| `LOG_ONLY` | `1` = report without blocking (recommended first), `0` = block |
| `ALLOW_HOSTS` | comma-separated hosts that skip the scanner flag |
| `JUDGE_URL` / `JUDGE_MODEL` / `JUDGE_TIMEOUT` / `JUDGE_FAIL_CLOSED` | optional LLM judge for mild findings; any service implementing `POST {JUDGE_URL}/chat/completions` → `{"verdict": "allow"\|"block", "reason": ...}` |

## Smoke test (no real backends needed)
```bash
docker compose build
./test/smoke.sh
```
Runs the proxy against a stub model server and a stub judge, and asserts all
verdict paths: clean pass-through (incl. streaming), undeclared-tool block,
unseen-host exfil block, medium finding through the judge chain (blocked when
the judge says block, passed through when it says allow), the `--allow-host`
flag wiring, and journal contents. Exits non-zero on the first failure.

## CI and published images
`.github/workflows/build.yml` builds the image on every push to `main`, on
`v*.*.*` tags, and on demand (Actions tab → *Run workflow*, with an optional
`safeagents_ref` input to build a different upstream commit). The image is
smoke-tested before it is pushed, to GitHub Container Registry:

```
ghcr.io/<owner>/safeagents-container:latest        # main
ghcr.io/<owner>/safeagents-container:<version>     # release tags
ghcr.io/<owner>/safeagents-container:sha-<commit>  # every build
```

No secrets are needed: the workflow authenticates with the built-in
`GITHUB_TOKEN`, so it works as-is in forks. Pull requests build and smoke-test
without pushing. To publish elsewhere (e.g. Docker Hub), swap the registry
login step and add the registry's secrets; nothing else changes.

## Pinning / tracking upstream
- Upstream publishes **no releases**, so the image pins a commit. Default:
  `fbc06c774bc22c8f0cc2abd463bc07ecda9cd6cc` (huggingface/safeagents main,
  verified 2026-12-16).
- Bump deliberately: `docker compose build --build-arg SAFEAGENTS_REF=<sha|branch>`
  (or the `safeagents_ref` workflow input for CI builds).
- If you enable a judge, validate the judge model on the HF dataset
  `harness-hub/safeagents-judge-bench` (661 real labelled tool calls) first.

## Notes
- Full upstream docs live in the repo (`docs/`): CLI commands, agent
  integrations, and the `--plugin` / `--sink` extension points for custom
  scanner checks and blocked-call delivery.
- The journal can contain secrets (full tool-call args). safeagents writes it
  `0600` owned by the container's uid 10001; on the host read it with
  `sudo cat journal/calls.jsonl` or `docker compose exec safeagents cat /data/calls.jsonl`.
  Never commit it (`.gitignore` covers it).
- safeagents self-protects: calls by the agent that try to stop, kill, or read
  the guard's own state are flagged, and refused in blocking mode.
- The container runs as uid 10001 with `cap_drop: ALL` and
  `no-new-privileges`; only the proxy port is published.
- Verified end to end: the image builds at the pinned commit and the smoke
  test passes all paths listed above.