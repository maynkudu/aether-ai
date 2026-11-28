//! Read Pi and Claude Code usage metadata without retaining message content.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    fs,
    io::{BufRead, BufReader, Read},
    path::{Path, PathBuf},
};

const MAX_USAGE_LINE: u64 = 4 * 1024 * 1024;

#[derive(Clone, Copy)]
enum ClientKind {
    Pi,
    Claude,
}

impl ClientKind {
    fn name(self) -> &'static str {
        match self {
            Self::Pi => "Pi",
            Self::Claude => "Claude Code",
        }
    }
}

#[derive(Deserialize)]
#[serde(untagged)]
enum UsageTime {
    Text(String),
    Number(u64),
}

impl UsageTime {
    fn seconds(&self) -> Option<u64> {
        match self {
            Self::Text(value) => super::analytics::parse_timestamp(value),
            Self::Number(value) => Some(if *value > 100_000_000_000 {
                value / 1000
            } else {
                *value
            }),
        }
    }
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct LocalTokens {
    #[serde(alias = "input_tokens")]
    input: u64,
    #[serde(alias = "output_tokens")]
    output: u64,
    #[serde(alias = "cache_read_input_tokens")]
    cache_read: u64,
    #[serde(alias = "cache_creation_input_tokens")]
    cache_write: u64,
    reasoning: u64,
    cost: Option<LocalCost>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LocalCost {
    total: f64,
    total_from_provider: Option<bool>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LocalMessage {
    id: Option<String>,
    response_id: Option<String>,
    role: Option<String>,
    provider: Option<String>,
    model: Option<String>,
    timestamp: Option<UsageTime>,
    usage: Option<LocalTokens>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LocalRecord {
    #[serde(rename = "type")]
    kind: String,
    id: Option<String>,
    uuid: Option<String>,
    timestamp: Option<UsageTime>,
    message: Option<LocalMessage>,
    #[serde(rename = "costUSD", alias = "costUsd")]
    cost_usd: Option<f64>,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct ClaudeStatsCache {
    daily_model_tokens: Vec<ClaudeDailyModelTokens>,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct ClaudeDailyModelTokens {
    date: String,
    tokens_by_model: BTreeMap<String, u64>,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct UsageTotals {
    input_tokens: u64,
    output_tokens: u64,
    cached_input_tokens: u64,
    cache_write_input_tokens: u64,
    reasoning_tokens: u64,
    total_tokens: u64,
    steps: u64,
    cost_usd: Option<f64>,
    cost_complete: bool,
    cost_estimated: bool,
    tokens_complete: bool,
}

#[derive(Clone)]
struct UsageEntry {
    account: String,
    provider: String,
    model: String,
    time: u64,
    input: u64,
    output: u64,
    cached: u64,
    cache_write: u64,
    reasoning: u64,
    total: u64,
    cost: Option<f64>,
    cost_recorded: bool,
    cost_complete: bool,
    estimated: bool,
    output_complete: bool,
}

fn safe_id(value: Option<String>) -> Option<String> {
    value.filter(|value| !value.is_empty() && value.len() <= 512)
}

fn parse_usage_entry_with_pricing(
    record: LocalRecord,
    kind: ClientKind,
    account: &str,
    session: &str,
    fallback: &str,
    pricing: &super::pricing::PricingCatalog,
) -> Option<(String, UsageEntry)> {
    let message = record.message?;
    let assistant = match kind {
        ClientKind::Pi => record.kind == "message" && message.role.as_deref() == Some("assistant"),
        ClientKind::Claude => record.kind == "assistant",
    };
    if !assistant {
        return None;
    }
    let time = record.timestamp.or(message.timestamp)?.seconds()?;
    let usage = message.usage?;
    let provider = match kind {
        ClientKind::Pi => safe_id(message.provider)?,
        ClientKind::Claude => "anthropic".into(),
    };
    if super::providers::removed_provider(&provider) {
        return None;
    }
    let input = usage
        .input
        .checked_add(usage.cache_read)?
        .checked_add(usage.cache_write)?;
    let total = if matches!(kind, ClientKind::Claude) {
        input
    } else {
        input.checked_add(usage.output)?
    };
    let model = safe_id(message.model).unwrap_or_else(|| "Unknown model".into());
    let recorded_cost = record.cost_usd.or(usage.cost.as_ref().map(|c| c.total));
    let recorded_cost = recorded_cost.filter(|c| c.is_finite() && *c >= 0.0);
    let estimated_cost = {
        pricing.estimate_detailed(
            &provider,
            &model,
            usage.input.checked_add(usage.cache_read)?,
            usage.cache_read,
            usage.cache_write,
            usage.output,
        )
    };
    let (cost, catalogue_estimate_used) =
        super::pricing::prefer_catalogue_estimate(recorded_cost, estimated_cost);
    let estimated = catalogue_estimate_used
        || recorded_cost.is_none()
        || record.cost_usd.is_none()
            && usage
                .cost
                .as_ref()
                .is_none_or(|cost| cost.total_from_provider != Some(true));
    let id = match kind {
        ClientKind::Pi => safe_id(message.response_id)
            .or_else(|| safe_id(record.id).map(|id| format!("{session}:{id}"))),
        ClientKind::Claude => safe_id(message.id),
    }
    .or_else(|| safe_id(record.uuid))
    .unwrap_or_else(|| fallback.into());
    Some((
        format!("{account}:{provider}:{id}"),
        UsageEntry {
            account: account.into(),
            provider,
            model,
            time,
            input,
            output: if matches!(kind, ClientKind::Pi) {
                usage.output
            } else {
                0
            },
            cached: usage.cache_read,
            cache_write: usage.cache_write,
            // Pi output and Claude output already include reasoning tokens.
            reasoning: if matches!(kind, ClientKind::Pi) {
                usage.reasoning.min(usage.output)
            } else {
                0
            },
            total,
            cost,
            cost_recorded: recorded_cost.is_some() && !catalogue_estimate_used,
            cost_complete: if catalogue_estimate_used || recorded_cost.is_none() {
                cost.is_some() && matches!(kind, ClientKind::Pi)
            } else {
                recorded_cost.is_some()
            },
            estimated: estimated && cost.is_some(),
            // Claude streamed assistant output can be a message_start placeholder.
            // Only input/cache totals are claimed without an authoritative result.
            output_complete: matches!(kind, ClientKind::Pi),
        },
    ))
}

#[cfg(test)]
fn parse_usage_entry(
    record: LocalRecord,
    kind: ClientKind,
    account: &str,
    session: &str,
    fallback: &str,
) -> Option<(String, UsageEntry)> {
    parse_usage_entry_with_pricing(
        record,
        kind,
        account,
        session,
        fallback,
        &super::pricing::PricingCatalog::default(),
    )
}

fn merge_usage_snapshot(previous: &mut UsageEntry, latest: UsageEntry) {
    previous.time = previous.time.max(latest.time);
    previous.input = previous.input.max(latest.input);
    previous.output = previous.output.max(latest.output);
    previous.cached = previous.cached.max(latest.cached);
    previous.cache_write = previous.cache_write.max(latest.cache_write);
    previous.reasoning = previous.reasoning.max(latest.reasoning);
    previous.total = previous.total.max(latest.total);
    if latest.cost_recorded && !previous.cost_recorded || previous.cost.is_none() {
        previous.cost = latest.cost;
        previous.cost_recorded = latest.cost_recorded;
        previous.cost_complete = latest.cost_complete;
        previous.estimated = latest.estimated;
    } else if previous.cost_recorded == latest.cost_recorded && latest.cost.is_some() {
        previous.cost = previous.cost.zip(latest.cost).map(|(a, b)| a.max(b));
        previous.cost_complete |= latest.cost_complete;
        previous.estimated |= latest.estimated;
    }
    previous.output_complete &= latest.output_complete;
}

fn usage_files(root: &Path, paths: &mut Vec<PathBuf>, partial: &mut bool) {
    let entries = match fs::read_dir(root) {
        Ok(entries) => entries,
        Err(error) => {
            *partial |= error.kind() != std::io::ErrorKind::NotFound;
            return;
        }
    };
    for entry in entries {
        let Ok(entry) = entry else {
            *partial = true;
            continue;
        };
        let Ok(kind) = entry.file_type() else {
            *partial = true;
            continue;
        };
        if kind.is_dir() {
            usage_files(&entry.path(), paths, partial);
        } else if kind.is_file() && entry.path().extension().is_some_and(|s| s == "jsonl") {
            paths.push(entry.path());
        }
    }
}

fn read_usage_file(
    path: &Path,
    kind: ClientKind,
    account: &str,
    records: &mut BTreeMap<String, UsageEntry>,
    partial: &mut bool,
    minimum_time: Option<u64>,
    pricing: &super::pricing::PricingCatalog,
) {
    let Ok(file) = fs::File::open(path) else {
        *partial = true;
        return;
    };
    let mut reader = BufReader::new(file);
    let mut line = Vec::new();
    let mut line_index = 0;
    let mut session = path.to_string_lossy().into_owned();
    loop {
        line.clear();
        let count = reader
            .by_ref()
            .take(MAX_USAGE_LINE + 1)
            .read_until(b'\n', &mut line);
        match count {
            Ok(0) => break,
            Err(_) => {
                *partial = true;
                break;
            }
            _ => {}
        }
        line_index += 1;
        if line.len() as u64 > MAX_USAGE_LINE {
            *partial = true;
            if !line.ends_with(b"\n") && reader.skip_until(b'\n').is_err() {
                break;
            }
            continue;
        }
        let Ok(record) = serde_json::from_slice::<LocalRecord>(&line) else {
            continue;
        };
        if record.kind == "session" {
            if let Some(id) = safe_id(record.id) {
                session = id;
            }
            continue;
        }
        let fallback = format!("{session}:{line_index}");
        if let Some((key, value)) =
            parse_usage_entry_with_pricing(record, kind, account, &session, &fallback, pricing)
        {
            if minimum_time.is_some_and(|cutoff| value.time <= cutoff) {
                continue;
            }
            records
                .entry(key)
                .and_modify(|old| merge_usage_snapshot(old, value.clone()))
                .or_insert(value);
        }
    }
}

fn read_claude_stats_cache(
    root: &Path,
    account: &str,
    records: &mut BTreeMap<String, UsageEntry>,
    partial: &mut bool,
    pricing: &super::pricing::PricingCatalog,
) -> Option<u64> {
    let path = root.parent()?.join("stats-cache.json");
    let file = fs::File::open(path).ok()?;
    if file.metadata().ok()?.len() > MAX_USAGE_LINE * 4 {
        *partial = true;
        return None;
    }
    let cache = match serde_json::from_reader::<_, ClaudeStatsCache>(file) {
        Ok(cache) => cache,
        Err(_) => {
            *partial = true;
            return None;
        }
    };
    // Use the last date actually present in the cache. Claude Code can report
    // a newer lastComputedDate while dailyModelTokens still has gaps.
    let cutoff = cache
        .daily_model_tokens
        .iter()
        .filter_map(|row| super::analytics::parse_timestamp(&format!("{}T00:00:00Z", row.date)))
        .max()
        .map(|time| time.saturating_add(86_399));
    for row in cache.daily_model_tokens {
        let Some(time) = super::analytics::parse_timestamp(&format!("{}T00:00:00Z", row.date))
        else {
            *partial = true;
            continue;
        };
        for (model, total) in row.tokens_by_model {
            if total == 0 {
                continue;
            }
            let model = safe_id(Some(model)).unwrap_or_else(|| "Unknown model".into());
            let estimated_cost = pricing.estimate_total_only("anthropic", &model, total);
            let priced = pricing.find("anthropic", &model).is_some();
            let key = format!("{account}:anthropic:stats:{time}:{model}");
            let value = UsageEntry {
                account: account.into(),
                provider: "anthropic".into(),
                model: model.clone(),
                time,
                input: 0,
                output: 0,
                cached: 0,
                cache_write: 0,
                reasoning: 0,
                total,
                cost: estimated_cost,
                cost_recorded: false,
                cost_complete: false,
                estimated: priced,
                output_complete: false,
            };
            records
                .entry(key)
                .and_modify(|old| merge_usage_snapshot(old, value.clone()))
                .or_insert(value);
        }
    }
    Some(cutoff.unwrap_or(0))
}

fn aggregate_usage<'a>(
    entries: impl Iterator<Item = &'a UsageEntry>,
    partial: bool,
) -> UsageTotals {
    let mut totals = UsageTotals {
        cost_complete: !partial,
        tokens_complete: !partial,
        ..UsageTotals::default()
    };
    for entry in entries {
        totals.input_tokens = totals.input_tokens.saturating_add(entry.input);
        totals.output_tokens = totals.output_tokens.saturating_add(entry.output);
        totals.cached_input_tokens = totals.cached_input_tokens.saturating_add(entry.cached);
        totals.cache_write_input_tokens = totals
            .cache_write_input_tokens
            .saturating_add(entry.cache_write);
        totals.reasoning_tokens = totals.reasoning_tokens.saturating_add(entry.reasoning);
        totals.total_tokens = totals.total_tokens.saturating_add(entry.total);
        totals.steps = totals.steps.saturating_add(1);
        totals.tokens_complete &= entry.output_complete;
        totals.cost_estimated |= entry.estimated;
        if let Some(cost) = entry.cost {
            totals.cost_usd = Some(totals.cost_usd.unwrap_or(0.0) + cost).filter(|n| n.is_finite());
            totals.cost_complete &= entry.cost_complete;
        } else {
            totals.cost_complete = false;
        }
    }
    if totals.steps == 0 {
        totals.cost_usd = Some(0.0);
    }
    totals
}

fn query_client_usage_with_pricing(
    kind: ClientKind,
    roots: &[(String, PathBuf)],
    days: u64,
    now: u64,
    pricing: &super::pricing::PricingCatalog,
) -> Value {
    let from = now.saturating_sub(days.clamp(1, 90) * 86400);
    let mut records = BTreeMap::new();
    let mut partial = false;
    let mut files = Vec::new();
    for (account, root) in roots {
        let cutoff = if matches!(kind, ClientKind::Claude) {
            read_claude_stats_cache(root, account, &mut records, &mut partial, pricing)
        } else {
            None
        };
        files.clear();
        usage_files(root, &mut files, &mut partial);
        files.sort();
        for path in &files {
            read_usage_file(
                path,
                kind,
                account,
                &mut records,
                &mut partial,
                cutoff,
                pricing,
            );
        }
    }
    records.retain(|_, r| r.time >= from && r.time <= now);
    let any_records = !records.is_empty();
    let recorded_accounts: std::collections::BTreeSet<_> =
        records.values().map(|r| r.account.clone()).collect();
    let entries: Vec<_> = records.values().collect();
    let providers: std::collections::BTreeSet<_> = entries.iter().map(|r| &r.provider).collect();
    let accounts: std::collections::BTreeSet<_> =
        roots.iter().map(|(account, _)| account).collect();
    let step = if days <= 1 { 3600 } else { 86400 };
    let mut samples: BTreeMap<_, Vec<&UsageEntry>> = BTreeMap::new();
    for entry in &entries {
        samples
            .entry((
                entry.time / step * step,
                &entry.account,
                &entry.provider,
                &entry.model,
            ))
            .or_default()
            .push(entry);
    }
    json!({"provider":kind.name(),"status":if any_records {"ok"} else if partial {"unavailable"} else {"empty"},
        "scope":"device","days":days.clamp(1,90),"updated":now,"partial":partial,"estimated":entries.iter().any(|r|r.estimated),
        "totals":aggregate_usage(entries.iter().copied(),partial),
        "samples":samples.into_iter().map(|((time,account,provider,model),entries)|{
            let mut sample=serde_json::to_value(aggregate_usage(entries.into_iter(),false)).unwrap_or_default();
            sample["time"]=json!(time); sample["id"]=json!(account);
            sample["providerID"]=json!(provider); sample["modelID"]=json!(model);
            sample
        }).collect::<Vec<_>>(),
        "providers":providers.iter().map(|provider|json!({"providerID":provider,"totals":aggregate_usage(entries.iter().copied().filter(|r|&r.provider==*provider),partial)})).collect::<Vec<_>>(),
        "accounts":accounts.iter().map(|account|json!({"id":account,"status":if recorded_accounts.contains(*account){"ok"}else{"empty"},"totals":aggregate_usage(entries.iter().copied().filter(|r|&r.account==*account),partial)})).collect::<Vec<_>>()})
}

#[cfg(test)]
fn query_client_usage(kind: ClientKind, roots: &[(String, PathBuf)], days: u64, now: u64) -> Value {
    query_client_usage_with_pricing(
        kind,
        roots,
        days,
        now,
        &super::pricing::PricingCatalog::default(),
    )
}

/// Return local client usage for a rolling day range; never query inference or credentials.
pub(crate) fn collect_client_usage(
    days: u64,
    now: u64,
    pricing: &super::pricing::PricingCatalog,
) -> Vec<Value> {
    let claude = std::env::var_os("CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| super::home().join(".claude"));
    let mut homes = vec![claude];
    if let Some(paths) = std::env::var_os("AETHER_CLAUDE_HOMES") {
        homes.extend(std::env::split_paths(&paths));
    }
    homes.sort();
    homes.dedup();
    let roots: Vec<_> = homes
        .into_iter()
        .map(|home| (format!("claude:{}", home.display()), home.join("projects")))
        .collect();
    let pi = std::env::var_os("PI_CODING_AGENT_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| super::home().join(".pi/agent"));
    vec![
        query_client_usage_with_pricing(ClientKind::Claude, &roots, days, now, pricing),
        query_client_usage_with_pricing(
            ClientKind::Pi,
            &[(format!("pi:{}", pi.display()), pi.join("sessions"))],
            days,
            now,
            pricing,
        ),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn catalogue_estimates_recorded_zero_and_positive_recorded_cost_wins() {
        let pricing: super::super::pricing::PricingCatalog = serde_json::from_value(json!({"fingerprint":"fixture","fetchedAt":1,"etag":null,"models":{"anthropic/test":{"input":5,"output":25,"cacheRead":0.5,"cacheWrite":6.25}}})).unwrap();
        let make = |cost| {
            serde_json::from_value(json!({"type":"message","timestamp":2000000000,"message":{"role":"assistant","provider":"anthropic","model":"test","usage":{"input":10,"output":2,"cacheRead":20,"cacheWrite":4,"cost":cost}}})).unwrap()
        };
        let (_, mut entry) = parse_usage_entry_with_pricing(
            make(Value::Null),
            ClientKind::Pi,
            "account",
            "session",
            "id",
            &pricing,
        )
        .unwrap();
        assert!((entry.cost.unwrap() - 0.000135).abs() < 1e-12);
        assert!(entry.estimated && entry.cost_complete);
        let (_, recorded) = parse_usage_entry_with_pricing(
            make(json!({"total":0,"totalFromProvider":true})),
            ClientKind::Pi,
            "account",
            "session",
            "id",
            &pricing,
        )
        .unwrap();
        merge_usage_snapshot(&mut entry, recorded);
        assert!((entry.cost.unwrap() - 0.000135).abs() < 1e-12);
        assert!(entry.estimated);
        let totals = serde_json::to_value(aggregate_usage(std::iter::once(&entry), false)).unwrap();
        assert_eq!(totals["costEstimated"], true);
        assert_eq!(totals["costComplete"], true);

        let (_, positive) = parse_usage_entry_with_pricing(
            make(json!({"total":0.01,"totalFromProvider":true})),
            ClientKind::Pi,
            "account",
            "session",
            "id",
            &pricing,
        )
        .unwrap();
        assert_eq!(positive.cost, Some(0.01));
        assert!(!positive.estimated);
    }

    #[test]
    fn pi_includes_cache_without_counting_reasoning_twice() {
        let record: LocalRecord=serde_json::from_value(json!({"type":"message","id":"one","timestamp":2000000000000_u64,"message":{"role":"assistant","provider":"custom","responseId":"response-1","content":["private prompt"],"usage":{"input":10,"output":8,"reasoning":3,"cacheRead":20,"cacheWrite":2,"cost":{"total":0,"totalFromProvider":false}}}})).unwrap();
        let (_, entry) =
            parse_usage_entry(record, ClientKind::Pi, "pi:test", "session", "fallback").unwrap();
        let totals = serde_json::to_value(aggregate_usage(std::iter::once(&entry), false)).unwrap();
        assert_eq!(totals["inputTokens"], 32);
        assert_eq!(totals["totalTokens"], 40);
        assert_eq!(totals["reasoningTokens"], 3);
        assert_eq!(totals["costUsd"], 0.0);
        assert!(!totals.to_string().contains("private"));
    }

    #[test]
    fn claude_streaming_snapshots_count_once_and_unknown_cost_stays_unknown() {
        let root = std::env::temp_dir().join(format!("aether-client-usage-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();
        let path = root.join("session.jsonl");
        let records=[1,9].map(|output|json!({"type":"assistant","timestamp":"2026-11-27T00:00:00Z","requestId":"request","message":{"id":"message","role":"assistant","content":"private","usage":{"input_tokens":10,"output_tokens":output,"cache_read_input_tokens":20,"cache_creation_input_tokens":2}}}).to_string()).join("\n");
        fs::write(&path, records).unwrap();
        let result = query_client_usage(
            ClientKind::Claude,
            &[("claude:test".into(), root.clone())],
            7,
            1795737600,
        );
        assert_eq!(result["totals"]["steps"], 1);
        assert_eq!(result["totals"]["totalTokens"], 32);
        assert_eq!(result["totals"]["tokensComplete"], false);
        assert!(result["totals"]["costUsd"].is_null());
        assert_eq!(result["totals"]["costComplete"], false);
        assert!(!result.to_string().contains("private"));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn claude_stats_cache_fills_api_key_usage_when_transcripts_have_no_usage_rows() {
        let root = std::env::temp_dir().join(format!("aether-claude-cache-{}", std::process::id()));
        let projects = root.join("projects");
        fs::create_dir_all(&projects).unwrap();
        fs::write(
            root.join("stats-cache.json"),
            json!({
                "lastComputedDate": "2026-11-27",
                "dailyModelTokens": [{
                    "date": "2026-11-26",
                    "tokensByModel": {"claude-sonnet-5": 1234}
                }]
            })
            .to_string(),
        )
        .unwrap();
        fs::write(
            projects.join("session.jsonl"),
            json!({
                "type": "assistant",
                "timestamp": "2026-11-27T12:00:00Z",
                "message": {
                    "id": "live-message",
                    "usage": {"input_tokens": 5, "output_tokens": 7}
                }
            })
            .to_string(),
        )
        .unwrap();
        let result = query_client_usage(
            ClientKind::Claude,
            &[("claude:test".into(), projects.clone())],
            7,
            super::super::analytics::parse_timestamp("2026-11-28T00:00:00Z").unwrap(),
        );
        assert_eq!(result["status"], "ok");
        assert_eq!(result["totals"]["totalTokens"], 1239);
        assert!(result["totals"]["costUsd"].is_null());
        assert_eq!(result["totals"]["costComplete"], false);
        assert_eq!(result["totals"]["tokensComplete"], false);
        assert_eq!(result["samples"].as_array().unwrap().len(), 2);
        assert!(result["samples"]
            .as_array()
            .unwrap()
            .iter()
            .any(|sample| sample["modelID"] == "claude-sonnet-5"));
        assert!(!result.to_string().contains("stats-cache.json"));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn pi_replayed_responses_and_removed_providers_do_not_inflate_usage() {
        let root = std::env::temp_dir().join(format!("aether-pi-usage-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();
        let make = |provider: &str, output: u64, time: u64| {
            json!({"type":"message","id":"entry","timestamp":time,"message":{"role":"assistant","provider":provider,"model":"model-one","responseId":"same-response","usage":{"input":10,"output":output,"cost":{"total":0.5,"totalFromProvider":true}}}}).to_string()
        };
        fs::write(root.join("one.jsonl"), make("custom", 5, 2000000000)).unwrap();
        fs::write(
            root.join("two.jsonl"),
            [
                make("custom", 8, 2000000000),
                make("freegg", 99, 2000000000),
                make("agentrouter", 99, 2000000000),
                make("other", 99, 2001000000),
            ]
            .join("\n"),
        )
        .unwrap();
        let result = query_client_usage(
            ClientKind::Pi,
            &[("pi:test".into(), root.clone())],
            7,
            2000000010,
        );
        assert_eq!(result["totals"]["steps"], 1);
        assert_eq!(result["totals"]["totalTokens"], 18);
        assert_eq!(result["totals"]["costUsd"], 0.5);
        assert_eq!(result["totals"]["tokensComplete"], true);
        assert_eq!(result["providers"].as_array().unwrap().len(), 1);
        assert_eq!(result["samples"].as_array().unwrap().len(), 1);
        assert_eq!(result["samples"][0]["modelID"], "model-one");
        assert_eq!(result["samples"][0]["providerID"], "custom");
        assert_eq!(
            result["samples"][0]["totalTokens"],
            result["totals"]["totalTokens"]
        );
        assert_eq!(result["samples"][0]["costUsd"], result["totals"]["costUsd"]);
        fs::remove_dir_all(root).unwrap();
    }
}
