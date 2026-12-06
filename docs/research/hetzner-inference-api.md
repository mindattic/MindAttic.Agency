# Hetzner Inference API: ways MindAttic could use it (MAT-T569)

Researched 2026-12-06 from Hetzner's public docs and pricing page only. No account, key, or API call was made.
Sources: docs.hetzner.com/general/company-and-policy/experiments/inference/, docs.hetzner.com/ai/inference-api/ (api-usage/anthropic, api-usage/limits, models/models-and-licences), hetzner.com/ai/inference-api, and a July 2026 dev.to hands-on of the earlier free experiment.

## 1. What it is (facts)

| Item | Value |
|---|---|
| Access | API only, no GUI. Bearer "Inference Token" from Hetzner Console. |
| OpenAI endpoints | `/v1/chat/completions`, `/v1/responses`, `/v1/embeddings`. Base URL `https://inference.hetzner.com/v1`. |
| Anthropic endpoint | `/v1/messages` (+ `/v1/messages/count_tokens`), streaming, `output_config.effort`, base64 images. `ANTHROPIC_BASE_URL=https://inference.hetzner.com`, `ANTHROPIC_AUTH_TOKEN=<token>`. `x-api-key` NOT supported; `anthropic-version`/`anthropic-beta` ignored; `claude-*` names not mapped. |
| Not available | `/v1/completions`, `/v1/batches`, PDF/document blocks, image URLs (base64 only). Tool calling and `cache_control` on `/v1/messages` are undocumented: test before relying on them. |
| Hosting | Hetzner's own data centers in Europe; page claims GDPR and ISO 27001, 100% green power. No SLA stated; no free trial. |
| ZDR | Prompts/outputs not stored on disk or in logs, not used for training; all customers, no setup. Cache held briefly in memory. Consequence: no stored responses, resend full history every call. |
| Prompt caching | Always on, cannot be configured or disabled, fixed-size token blocks, exact prefix match, not guaranteed. Cached tokens reported in `usage` (`cached_tokens` / `cache_read_input_tokens`). Cached input is about 25% of the input price. |
| Rate limit | 100 RPM per model per token (raisable via Console support assistant). |
| Spend cap | Per token, EUR 1 to 20,000 per calendar month, default EUR 10 excl. VAT. Hitting it returns HTTP 429 ("token limit exceeded"). A request that starts under the cap may finish over it. Up to 20 tokens per account. |
| Other limits | Request 32 MiB, duration 300 s, context window 1,048,576 (GLM) / 262,144 (Kolibri) / 8,192 (BGE). |
| Gotchas | Reasoning on by default (default effort `max` for GLM), eats `max_tokens`; unsupported effort values silently fall back to `max`; `thinking: disabled` on Flash still reasons briefly. Models can be shut down without redirect (401). Prices below are incl. 19% VAT on the product page. |

## 2. Models and price (EUR per million tokens, incl. 19% VAT)

| Model | ID | Context | Input | Cached | Output | Notes |
|---|---|---|---|---|---|---|
| GLM 5.3 | `zai-org/GLM-5.3` | 1.05M | 0.7497 | 0.1880 | 2.9988 | text only, Chat/Code, license GLM-5.3 (read it before commercial use) |
| GLM 5.3 Flash | `zai-org/GLM-5.3-Flash` | 1.05M | 0.1190 | 0.0298 | 0.4760 | vision, MIT |
| Kolibri 1 | `Aleph-Alpha/Kolibri-1` | 262k | 0.0833 | 0.0214 | 0.3332 | German/English, Apache 2.0 |
| BGE M3 | `BAAI/bge-m3` | 8k | 0.0119 | n/a | free | embeddings, 100+ languages, MIT |

Secondary coverage reports ex-VAT figures and conflicting "from" prices; the Hetzner page is authoritative. Third parties say GLM 5.3 is not at Claude/GPT top-end level.

## 3. Ways MindAttic could use it

Context: MindAttic's agent standard is provider-neutral (CLIENTS.md lists Claude, OpenAI, Gemini, Kimi, DeepSeek and local hosts), the Orchestrator paces Claude logins to hard cutoffs (98% of 5h, 90% of week), and the API key is never spent automatically. Hetzner is metered per token with its own hard cap, so it fits as a separate, bounded lane rather than a Claude replacement.

1. **Overflow lane when Claude logins hit pacing cutoffs.** Use the Anthropic-compatible endpoint with a CLI that honors `ANTHROPIC_BASE_URL`/`ANTHROPIC_AUTH_TOKEN` to keep low-risk work flowing (docs, research summaries, mechanical edits). Per-token cap (EUR 1 to 20,000/month) gives a built-in hard budget that matches the "hard cutoffs only" goal. Risks: unverified tool-calling over `/v1/messages`, weaker model, no SLA. Needs a pilot; the owner's rule against spending on LLM APIs means the owner must create the token and cap.
2. **Minnow / leaf-task worker.** Every dispatch is a ~80k-token level:task leaf. GLM 5.3 Flash at about EUR 0.12/0.48 per M is roughly 1 to 2 orders of magnitude cheaper than frontier pricing, so a leaf of 80k input costs about EUR 0.01 uncached. Good for classification, ticket triage, draft notes, test-failure summarization. Keep Claude for review and landing.
3. **Embeddings for search/RAG.** BGE M3 at EUR 0.0119/M, 8k context, multilingual: ticket search, docs/research retrieval, dedup of tickets (e.g. find a sibling ticket already fixed). EU-hosted, ZDR, effectively free to run at MindAttic's volume.
4. **Privacy-sensitive prompts.** ZDR + EU hosting suits content that should not go to US providers: member emails, usage tables (`/org usage`), Vault-adjacent logs, customer-facing data on the web properties. Hetzner does not state a DPA in the pages read; confirm before routing personal data.
5. **Prompt-cache-friendly bulk jobs.** Always-on caching with cached input at about 25% price rewards large fixed prefixes (AGENTS.md + standard + repo docs as system prompt, changing task last). Order tool definitions and JSON fields stably.
6. **Vision on Flash.** Screenshot triage (the `/capture` and `/preview` outputs, UI regressions) via base64 images; 32 MiB request cap.
7. **German/English product text via Kolibri 1** for localized UI copy or customer-facing German content.
8. **Orchestrator "cheap pacing" signal.** The per-token monthly cap and `usage` counters can feed the Orchestrator's usage table as another login-like lane; 429 "token limit exceeded" vs "rate limit exceeded" are distinguishable and map to hard-stop vs back-off (honor `Retry-After`).
9. **Fallback/redundancy for provider outages** behind a thin OpenAI-compatible client (change only base URL and token), keeping the agent standard provider-neutral.
10. **Local-model replacement.** Where an Ollama/local model was considered for GPU cost reasons, a pay-per-token EU endpoint avoids owning GPUs.

## 4. Not a fit / cautions

- No batch API, no SLA, no free trial; launch pricing and cache behavior can change. Models can disappear with a 401.
- Not a replacement for Claude on complex agentic coding until tool use over `/v1/messages` is proven.
- Reasoning defaults to max effort: always set `output_config.effort`/`reasoning_effort` and a generous `max_tokens`, or output is empty.
- Secrets: the Inference Token belongs in MindAttic.Vault, never in repo files.

## 5. Suggested next step (owner action required)

Owner creates one Inference Token in Hetzner Console with a EUR 1 cap and stores it in Vault. A follow-up ticket then runs a small smoke test: `/v1/messages` with a tool definition on GLM 5.3 Flash, cache hit check via `cache_read_input_tokens`, and one BGE M3 embedding call. Decide per use case above from the result. Nothing was spent or created for this report.
