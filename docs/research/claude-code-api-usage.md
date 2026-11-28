# Claude Code API-key usage and limits

## Findings

**Observed in this checkout.** Claude Code analytics is local-log based. `src/client_usage.rs` scans `projects/**/*.jsonl` under `CLAUDE_CONFIG_DIR` (default `~/.claude`) and every path in `AETHER_CLAUDE_HOMES`. It accepts `type: "assistant"` records with a timestamp and `message.usage`. The parser reads input, output, cache-read, cache-creation, optional reasoning, `message.id`, and either `costUSD`/`costUsd` or `message.usage.cost.total`. Claude usage rows are assigned provider `anthropic`; the auth mode does not filter them. Thus API-key sessions can contribute local input/cache usage and recorded cost where Claude writes logs. The implementation deliberately reports Claude output as zero/incomplete because streamed assistant usage can be provisional. Positive recorded costs are retained; recorded zero costs use the exact catalogue estimate when available. A saved client-calculated cost remains estimated unless `totalFromProvider: true`; top-level recorded `costUSD` takes precedence unless zero.

The implementation now also reads `~/.claude/stats-cache.json` (and the equivalent file beside each configured Claude profile) when transcript files do not contain usage rows. It imports `dailyModelTokens` by UTC day and model, leaves token categories unknown and uses an approximate catalogue estimate where the model is priced, and only skips transcript records through the last date actually present in the cache. This avoids trusting a newer `lastComputedDate` when the cache has missing days.

Deduplication key is `<account path>:anthropic:<message.id>`, falling back to record UUID and then session/file line. Repeated snapshots merge per-field maxima, not sums. Different profile paths remain separate accounts. Subagents are included only if their JSONL records are within the recursively scanned `projects` trees; this code does not classify or aggregate them separately. The local implementation does not currently read Claude's `statsig` usage files or infer API usage from provider billing.

**Documented in this checkout.** `docs/CONFIGURATION.md` says Claude OAuth credentials use Anthropic's subscription usage endpoint for five-hour and seven-day quota windows. API-key and gateway logins are recognized but do not report subscription limits. API-key sessions may still have local analytics. Treat provider quota as unknown for these logins, not zero and not a guessed percentage.

## Anthropic endpoints and auth

Anthropic's [Admin API usage endpoint](https://docs.anthropic.com/en/api/usage-cost-api) exposes organization-level usage reporting. The Admin API key is a distinct credential (`sk-ant-admin...`) and requires the `org:usage:read` permission. Ordinary inference API keys (`sk-ant-api...`) authenticate Messages requests, but do not grant organization reporting access. Admin usage reports cover API usage, not Claude.ai subscription allowance. The corresponding [cost endpoint](https://docs.anthropic.com/en/api/usage-cost-api) requires `org:cost:read` and returns cost reports; it is not available from a normal inference key.

Claude Code OAuth quota uses the client credential and Anthropic's `GET /api/oauth/usage` subscription endpoint. It is not an API-key endpoint. The endpoint reports subscription windows, so it cannot be used to represent Console/API-key consumption. An OAuth-only quota display for OAuth credentials and "unknown / not provided" for API-key credentials is an honest distinction. If later adding Admin API reporting, label it explicitly as organization API usage and require the separate Admin key. Do not repurpose the OAuth quota percentage.

## Pricing

The [Anthropic pricing page](https://docs.anthropic.com/en/docs/about-claude/pricing) lists model-specific input/output rates and special rates for cache reads/writes, batch, and other features. A local estimate is valid only when the exact model and applicable token categories have known current rates. Claude Code logs may contain provider-supplied `costUSD`, which should be identified as the client's recorded cost and preserve its estimate/provenance flag. For unknown models, custom base URLs, gateways, or provider-specific rates, show cost as unavailable. Do not apply a similarly named Anthropic model's price or infer rates from token counts.

The implementation now keeps a compact pricing cache from [Models.dev's public API](https://github.com/anomalyco/models.dev#api). The catalog documents prices in USD per million tokens and includes optional cache read/write fields. A stored ETag is sent with the next refresh after the daily freshness window, and a stable local fingerprint is saved with the normalized model entries. If the request fails, the last valid catalogue remains available offline. Aggregate-only Claude stats-cache rows use a blended input/output rate and stay marked approximate because the source does not provide the token split.

## Evidence and limits

- Repository code inspected: `src/client_usage.rs`, `src/providers.rs`; local behavior summarized above is observed from the implementation.
- Repository documentation inspected: `docs/CONFIGURATION.md` sections "Account discovery" and "Usage analytics".
- Anthropic's official [Usage and Cost API](https://docs.anthropic.com/en/api/usage-cost-api) documents organization reporting and Admin API permissions; the [API key guide](https://docs.anthropic.com/en/api/getting-started) describes ordinary API-key authentication. The [pricing page](https://docs.anthropic.com/en/docs/about-claude/pricing) is the authoritative rate source.
- Context7 lookup was attempted for Anthropic SDK documentation. It returned SDK request-auth material, not endpoint access requirements; those claims above are based on Anthropic's official API documentation.
- No live credential, billing account, or real Claude session was inspected. Local record shape is what this repository parses, not a guarantee that every Claude Code version or gateway writes those fields. No usage/cost endpoint was called.
