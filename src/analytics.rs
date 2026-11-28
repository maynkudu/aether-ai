//! Read token-count events from local Codex session logs without retaining prompt content.
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, HashSet},
    fs,
    io::{BufRead, BufReader},
    path::{Path, PathBuf},
};

#[derive(Default, Deserialize)]
struct SessionLine {
    timestamp: Option<String>,
    #[serde(rename = "type")]
    kind: Option<String>,
    payload: Option<Payload>,
}

#[derive(Default, Deserialize)]
struct Payload {
    #[serde(rename = "type")]
    kind: Option<String>,
    model: Option<String>,
    model_slug: Option<String>,
    info: Option<UsageInfo>,
    usage: Option<TokenUsage>,
    id: Option<String>,
    session_id: Option<String>,
    response_id: Option<String>,
    forked_from_id: Option<String>,
    source: Option<Value>,
}

#[derive(Default, Deserialize)]
struct UsageInfo {
    last_token_usage: Option<TokenUsage>,
    total_token_usage: Option<TokenUsage>,
}

#[derive(Clone, Default, Deserialize, serde::Serialize)]
#[serde(default)]
struct TokenUsage {
    input_tokens: u64,
    cached_input_tokens: u64,
    cache_write_input_tokens: u64,
    output_tokens: u64,
    reasoning_output_tokens: u64,
    total_tokens: u64,
}

#[derive(Default)]
struct Bucket {
    time: u64,
    id: String,
    name: String,
    auth_kind: String,
    model: String,
    input_tokens: u64,
    cached_input_tokens: u64,
    output_tokens: u64,
    reasoning_tokens: u64,
    total_tokens: u64,
    request_count: u64,
    estimated_cost_usd: Option<f64>,
    known_cost_usd: Option<f64>,
}

#[derive(Default)]
struct SessionState {
    model: String,
    id: String,
    ledger_active: bool,
    last_usage: Option<String>,
    last_cumulative: Option<TokenUsage>,
    suppressing_fork_copies: bool,
    fork_copy_anchor: u64,
}

struct UsageEvent {
    time: u64,
    usage: TokenUsage,
    session: String,
    response_id: Option<String>,
}

fn estimate_cost_with_pricing(
    model: &str,
    usage: &TokenUsage,
    pricing: &super::pricing::PricingCatalog,
) -> Option<f64> {
    pricing.estimate_detailed(
        "openai",
        model,
        usage.input_tokens,
        usage.cached_input_tokens,
        usage.cache_write_input_tokens,
        usage.output_tokens,
    )
}

#[cfg(test)]
fn estimate_cost(model: &str, usage: &TokenUsage) -> Option<f64> {
    estimate_cost_with_pricing(model, usage, &super::pricing::fixture())
}

pub(crate) fn parse_timestamp(value: &str) -> Option<u64> {
    let (date, time) = value.split_once('T')?;
    let mut date_parts = date.split('-');
    let year = date_parts.next()?.parse::<i64>().ok()?;
    let month = date_parts.next()?.parse::<i64>().ok()?;
    let day = date_parts.next()?.parse::<i64>().ok()?;
    if date_parts.next().is_some()
        || !(0..=9999).contains(&year)
        || !(1..=12).contains(&month)
        || !(1..=31).contains(&day)
    {
        return None;
    }

    let clock_end = time.find(['Z', '+', '-']).unwrap_or(time.len());
    let clock = &time[..clock_end];
    let mut time_parts = clock.split(':');
    let hour = time_parts.next()?.parse::<i64>().ok()?;
    let minute = time_parts.next()?.parse::<i64>().ok()?;
    let second_text = time_parts.next()?.split('.').next()?;
    if time_parts.next().is_some() || !(0..=23).contains(&hour) || !(0..=59).contains(&minute) {
        return None;
    }
    let zone_at = (clock_end < time.len()).then_some(clock_end);
    let second = second_text.parse::<i64>().ok()?;
    if !(0..=59).contains(&second) {
        return None;
    }
    let offset = if let Some(i) = zone_at {
        let zone = &time[i..];
        if zone == "Z" {
            0
        } else {
            let sign = if zone.starts_with('-') { -1 } else { 1 };
            let mut parts = zone[1..].split(':');
            let hours = parts.next()?.parse::<i64>().ok()?;
            let minutes = parts.next()?.parse::<i64>().ok()?;
            if parts.next().is_some() || hours > 23 || minutes > 59 {
                return None;
            }
            sign * (hours * 3600 + minutes * 60)
        }
    } else {
        0
    };

    let adjusted_year = year - i64::from(month <= 2);
    let era = if adjusted_year >= 0 {
        adjusted_year
    } else {
        adjusted_year - 399
    } / 400;
    let year_of_era = adjusted_year - era * 400;
    let adjusted_month = month + if month > 2 { -3 } else { 9 };
    let day_of_year = (153 * adjusted_month + 2) / 5 + day - 1;
    let day_of_era = year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year;
    let days = era * 146097 + day_of_era - 719468;
    u64::try_from(days * 86400 + hour * 3600 + minute * 60 + second - offset).ok()
}

fn collect_files(directory: &Path, files: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(directory) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let Ok(kind) = entry.file_type() else {
            continue;
        };
        if kind.is_dir() {
            collect_files(&path, files);
        } else if kind.is_file() && path.extension().and_then(|s| s.to_str()) == Some("jsonl") {
            files.push(path);
        }
    }
}

fn record_line(line: &str, state: &mut SessionState) -> Option<UsageEvent> {
    // Most transcript lines are prompts or tool output. Skip them before JSON parsing.
    if ![
        "\"token_count\"",
        "\"token_usage_record\"",
        "\"turn_context\"",
        "\"session_meta\"",
    ]
    .iter()
    .any(|marker| line.contains(marker))
    {
        return None;
    }
    let parsed: SessionLine = serde_json::from_str(line).ok()?;
    let payload = parsed.payload?;
    if parsed.kind.as_deref() == Some("session_meta") {
        if let Some(id) = payload.id.or(payload.session_id) {
            state.id = id;
        }
        let source_is_fork = payload.forked_from_id.is_some()
            || payload.source.as_ref().is_some_and(|source| {
                source
                    .pointer("/subagent/thread_spawn/parent_thread_id")
                    .and_then(Value::as_str)
                    .is_some()
            });
        if source_is_fork {
            if let Some(time) = parsed.timestamp.as_deref().and_then(parse_timestamp) {
                state.suppressing_fork_copies = true;
                state.fork_copy_anchor = time;
            }
        }
        return None;
    }
    if parsed.kind.as_deref() == Some("turn_context") {
        state.ledger_active = false;
        if let Some(model) = payload.model.or(payload.model_slug) {
            if model != state.model {
                state.last_usage = None;
            }
            state.model = model;
        }
        return None;
    }
    if state.suppressing_fork_copies {
        let time = parsed.timestamp.as_deref().and_then(parse_timestamp)?;
        if time.saturating_sub(state.fork_copy_anchor) < 1 {
            state.fork_copy_anchor = time;
            return None;
        }
        state.suppressing_fork_copies = false;
        state.last_usage = None;
    }
    if parsed.kind.as_deref() == Some("token_usage_record")
        || payload.kind.as_deref() == Some("token_usage_record")
    {
        let time = parse_timestamp(parsed.timestamp.as_deref()?)?;
        let usage = payload.usage?;
        if state.model.is_empty() || usage.input_tokens + usage.output_tokens == 0 {
            return None;
        }
        state.ledger_active = true;
        state.last_cumulative = Some(
            state
                .last_cumulative
                .as_ref()
                .map(|previous| TokenUsage {
                    input_tokens: previous.input_tokens.saturating_add(usage.input_tokens),
                    cached_input_tokens: previous
                        .cached_input_tokens
                        .saturating_add(usage.cached_input_tokens),
                    cache_write_input_tokens: previous
                        .cache_write_input_tokens
                        .saturating_add(usage.cache_write_input_tokens),
                    output_tokens: previous.output_tokens.saturating_add(usage.output_tokens),
                    reasoning_output_tokens: previous
                        .reasoning_output_tokens
                        .saturating_add(usage.reasoning_output_tokens),
                    total_tokens: previous.total_tokens.saturating_add(usage.total_tokens),
                })
                .unwrap_or_else(|| usage.clone()),
        );
        return Some(UsageEvent {
            time,
            usage,
            session: state.id.clone(),
            response_id: payload.response_id,
        });
    }
    if payload.kind.as_deref() != Some("token_count") {
        return None;
    }
    let time = parse_timestamp(parsed.timestamp.as_deref()?)?;
    let info = payload.info?;
    let usage = info.last_token_usage?;
    if state.ledger_active {
        if let Some(cumulative) = info.total_token_usage {
            state.last_cumulative = Some(cumulative);
        }
        return None;
    }
    if usage.input_tokens + usage.output_tokens == 0 && usage.total_tokens == 0 {
        return None;
    }
    let signature = serde_json::to_string(&usage).ok()?;
    if state.last_usage.as_deref() == Some(&signature) {
        return None;
    }
    let usage = if let Some(cumulative) = info.total_token_usage {
        let Some(previous) = state.last_cumulative.as_ref() else {
            state.last_cumulative = Some(cumulative);
            state.last_usage = Some(signature);
            return Some(UsageEvent {
                time,
                usage,
                session: state.id.clone(),
                response_id: None,
            });
        };
        let lowered = cumulative.input_tokens < previous.input_tokens
            || cumulative.output_tokens < previous.output_tokens
            || cumulative.cached_input_tokens < previous.cached_input_tokens
            || cumulative.cache_write_input_tokens < previous.cache_write_input_tokens
            || cumulative.reasoning_output_tokens < previous.reasoning_output_tokens;
        let unchanged = cumulative.input_tokens == previous.input_tokens
            && cumulative.cached_input_tokens == previous.cached_input_tokens
            && cumulative.cache_write_input_tokens == previous.cache_write_input_tokens
            && cumulative.output_tokens == previous.output_tokens
            && cumulative.reasoning_output_tokens == previous.reasoning_output_tokens
            && cumulative.total_tokens == previous.total_tokens;
        if !lowered && unchanged {
            return None;
        }
        let delta = if lowered {
            None
        } else {
            Some(TokenUsage {
                input_tokens: cumulative
                    .input_tokens
                    .saturating_sub(previous.input_tokens),
                cached_input_tokens: cumulative
                    .cached_input_tokens
                    .saturating_sub(previous.cached_input_tokens),
                cache_write_input_tokens: cumulative
                    .cache_write_input_tokens
                    .saturating_sub(previous.cache_write_input_tokens),
                output_tokens: cumulative
                    .output_tokens
                    .saturating_sub(previous.output_tokens),
                reasoning_output_tokens: cumulative
                    .reasoning_output_tokens
                    .saturating_sub(previous.reasoning_output_tokens),
                total_tokens: cumulative
                    .total_tokens
                    .saturating_sub(previous.total_tokens),
            })
        };
        state.last_cumulative = Some(cumulative);
        delta
            .filter(|delta| delta.input_tokens + delta.output_tokens > 0)
            .unwrap_or(usage)
    } else {
        usage
    };
    state.last_usage = Some(signature);
    if state.model.is_empty()
        || usage.input_tokens + usage.output_tokens == 0 && usage.total_tokens == 0
    {
        return None;
    }
    Some(UsageEvent {
        time,
        usage,
        session: state.id.clone(),
        response_id: None,
    })
}

fn add_usage_with_pricing(
    bucket: &mut Bucket,
    usage: &TokenUsage,
    model: &str,
    pricing: &super::pricing::PricingCatalog,
) {
    bucket.input_tokens += usage.input_tokens;
    bucket.cached_input_tokens += usage.cached_input_tokens.min(usage.input_tokens);
    bucket.output_tokens += usage.output_tokens;
    bucket.reasoning_tokens += usage.reasoning_output_tokens.min(usage.output_tokens);
    bucket.total_tokens += if usage.total_tokens > 0 {
        usage.total_tokens
    } else {
        usage.input_tokens + usage.output_tokens
    };
    bucket.request_count += 1;
    let cost = estimate_cost_with_pricing(model, usage, pricing);
    if let Some(cost) = cost {
        bucket.known_cost_usd = Some(bucket.known_cost_usd.unwrap_or(0.0) + cost);
    }
    bucket.estimated_cost_usd = match (bucket.estimated_cost_usd, cost) {
        (Some(current), Some(cost)) => Some(current + cost),
        _ => None,
    };
}

#[cfg(test)]
fn add_usage(bucket: &mut Bucket, usage: &TokenUsage, model: &str) {
    add_usage_with_pricing(bucket, usage, model, &super::pricing::fixture());
}

pub async fn query(days: u64) -> Value {
    let now = super::now();
    let pricing = super::pricing::load_and_refresh().await;
    let codex_pricing = pricing.clone();
    let clients_pricing = pricing.clone();
    let pricing_summary = pricing.summary();
    let homes: Vec<_> = super::discover()
        .into_iter()
        .map(|(path, name)| {
            let auth_kind = super::auth_kind(&path).to_owned();
            (path, name, auth_kind)
        })
        .collect();
    let (codex, clients, mut open_code, timeline) = tokio::join!(
        tokio::task::spawn_blocking(move || query_homes_with_pricing(
            &homes,
            days,
            now,
            &codex_pricing
        )),
        tokio::task::spawn_blocking(move || super::client_usage::collect_client_usage(
            days,
            now,
            &clients_pricing
        )),
        super::opencode::statistics_with_pricing(days, &pricing),
        super::opencode_local::model_usage(days, now, &pricing)
    );
    let mut result = codex.unwrap_or_else(|_| json!({"samples":[]}));
    if open_code["status"] == "ok" {
        open_code["timeline"] = timeline;
    }
    result["openCode"] = open_code;
    result["clients"] = json!(clients.unwrap_or_default());
    result["pricing"] = pricing_summary;
    result
}

#[cfg(test)]
fn query_homes(homes: &[(PathBuf, String, String)], days: u64, now: u64) -> Value {
    query_homes_with_pricing(homes, days, now, &super::pricing::fixture())
}

fn query_homes_with_pricing(
    homes: &[(PathBuf, String, String)],
    days: u64,
    now: u64,
    pricing: &super::pricing::PricingCatalog,
) -> Value {
    let start = now.saturating_sub(days.clamp(1, 90) * 86400);
    // Match the chart's scale to the selected window: hourly for 24h and daily
    // for longer ranges, so a busy hour or day doesn't dominate the line.
    let step = if days <= 1 { 3600 } else { 86400 };
    let mut buckets: BTreeMap<(u64, String, String), Bucket> = BTreeMap::new();
    let mut seen_responses = HashSet::new();
    let mut seen_snapshots = HashSet::new();
    for (home, account_name, auth_kind) in homes {
        let mut files = Vec::new();
        collect_files(&home.join("sessions"), &mut files);
        collect_files(&home.join("archived_sessions"), &mut files);
        files.sort();
        for path in files {
            // Session filenames are immutable after a run; metadata avoids opening old logs.
            if let Ok(modified) = fs::metadata(&path).and_then(|m| m.modified()) {
                if let Ok(age) = modified.duration_since(std::time::UNIX_EPOCH) {
                    if age.as_secs() < start {
                        continue;
                    }
                }
            }
            let file_id = path
                .file_name()
                .and_then(|s| s.to_str())
                .unwrap_or("session")
                .to_owned();
            let account_id = home.to_string_lossy().into_owned();
            let fallback_id = format!("{account_id}:{file_id}");
            let Ok(file) = fs::File::open(path) else {
                continue;
            };
            let mut state = SessionState {
                id: fallback_id,
                ..SessionState::default()
            };
            for line in BufReader::new(file).lines().map_while(Result::ok) {
                let Some(event) = record_line(&line, &mut state) else {
                    continue;
                };
                let UsageEvent {
                    time,
                    usage,
                    session,
                    response_id,
                } = event;
                if time < start || time > now {
                    continue;
                }
                if let Some(response_id) = response_id {
                    if !seen_responses.insert((session.clone(), response_id)) {
                        continue;
                    }
                } else {
                    let signature = serde_json::to_string(&usage).unwrap_or_default();
                    if !seen_snapshots.insert((
                        session.clone(),
                        time,
                        state.model.clone(),
                        signature,
                    )) {
                        continue;
                    }
                }
                let bucket_time = time / step * step;
                let bucket = buckets
                    .entry((bucket_time, account_id.clone(), state.model.clone()))
                    .or_insert_with(|| Bucket {
                        time: bucket_time,
                        id: account_id.clone(),
                        name: account_name.clone(),
                        auth_kind: auth_kind.clone(),
                        model: state.model.clone(),
                        estimated_cost_usd: Some(0.0),
                        ..Bucket::default()
                    });
                add_usage_with_pricing(bucket, &usage, &state.model, pricing);
            }
        }
    }
    let samples: Vec<Value> = buckets.into_values().map(|b| json!({
        "time": b.time, "id": b.id, "name": b.name, "provider": "Codex", "authKind": b.auth_kind,
        "providerID":"openai", "modelID": if b.model.is_empty() {"Unknown model"} else {&b.model},
        "inputTokens": b.input_tokens, "cachedInputTokens": b.cached_input_tokens,
        "outputTokens": b.output_tokens, "reasoningTokens": b.reasoning_tokens,
        "totalTokens": b.total_tokens, "requestCount": b.request_count,
        "estimatedCostUsd": b.estimated_cost_usd, "knownCostUsd":b.known_cost_usd,
        "costComplete": b.estimated_cost_usd.is_some(), "costEstimated": b.known_cost_usd.is_some()
    })).collect();
    json!({"source":"codex-session-logs","days":days.clamp(1, 90),"samples":samples})
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_utc_and_offset_timestamps() {
        assert_eq!(
            parse_timestamp("2026-11-26T09:01:20.178Z"),
            Some(1_795_683_680)
        );
        assert_eq!(
            parse_timestamp("2026-11-26T14:31:20+05:30"),
            Some(1_795_683_680)
        );
    }

    #[test]
    fn reads_only_token_usage_fields_and_prices_known_models() {
        let line = r#"{"timestamp":"2026-11-26T09:01:20Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":800,"cache_write_input_tokens":0,"output_tokens":200,"reasoning_output_tokens":50,"total_tokens":1200}},"prompt":"private text"}}"#;
        let mut state = SessionState {
            model: "gpt-5.3-codex".into(),
            ..SessionState::default()
        };
        let event = record_line(line, &mut state).unwrap();
        assert_eq!(event.time, 1_795_683_680);
        assert_eq!(event.usage.input_tokens, 1000);
        assert_eq!(event.usage.cached_input_tokens, 800);
        assert_eq!(event.usage.output_tokens, 200);
        assert!((estimate_cost(&state.model, &event.usage).unwrap() - 0.003_29).abs() < 1e-12);
        assert!(estimate_cost("unpriced-model", &event.usage).is_none());
        assert!(estimate_cost_with_pricing(
            "gpt-6.1-sol",
            &event.usage,
            &crate::pricing::PricingCatalog::default()
        )
        .is_none());
    }

    #[test]
    fn accumulates_cost_only_when_every_event_is_priced() {
        let mut bucket = Bucket {
            estimated_cost_usd: Some(0.0),
            ..Bucket::default()
        };
        let usage = TokenUsage {
            input_tokens: 1000,
            cached_input_tokens: 0,
            output_tokens: 200,
            ..TokenUsage::default()
        };
        add_usage(&mut bucket, &usage, "gpt-5.3-codex");
        assert_eq!(bucket.request_count, 1);
        assert!(bucket.estimated_cost_usd.unwrap() > 0.0);
        add_usage(&mut bucket, &usage, "unpriced-model");
        assert!(bucket.estimated_cost_usd.is_none());
        assert!(bucket.known_cost_usd.unwrap() > 0.0);
    }

    #[test]
    fn model_changes_keep_unpriced_usage_separate_from_known_costs() {
        let home = std::env::temp_dir().join(format!("aether-model-usage-{}", std::process::id()));
        fs::create_dir_all(home.join("sessions")).unwrap();
        let mut lines = Vec::new();
        for model in ["gpt-6.1-sol", "unpriced-model"] {
            lines.push(json!({"type":"turn_context","payload":{"model":model}}).to_string());
            lines.push(json!({"timestamp":"2026-11-26T09:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"output_tokens":100,"total_tokens":1100}}}}).to_string());
        }
        lines.push(
            json!({"type":"response_item","payload":{"content":"private prompt"}}).to_string(),
        );
        fs::write(home.join("sessions/run.jsonl"), lines.join("\n")).unwrap();
        let result = query_homes(
            &[(home.clone(), "Fixture".into(), "chatgpt".into())],
            7,
            parse_timestamp("2026-11-27T00:00:00Z").unwrap(),
        );
        let samples = result["samples"].as_array().unwrap();
        assert_eq!(samples.len(), 2);
        assert_eq!(
            samples
                .iter()
                .map(|row| row["totalTokens"].as_u64().unwrap())
                .sum::<u64>(),
            2200
        );
        assert!(
            samples
                .iter()
                .find(|row| row["modelID"] == "gpt-6.1-sol")
                .unwrap()["knownCostUsd"]
                .as_f64()
                .unwrap()
                > 0.0
        );
        assert!(samples
            .iter()
            .find(|row| row["modelID"] == "unpriced-model")
            .unwrap()["knownCostUsd"]
            .is_null());
        assert!(!result.to_string().contains("private"));
        fs::remove_dir_all(home).unwrap();
    }

    #[test]
    fn daily_view_combines_activity_and_24_hour_view_uses_hourly_buckets() {
        let home = std::env::temp_dir().join(format!("aether-analytics-{}", super::super::now()));
        let sessions = home.join("sessions/2026/11/26");
        fs::create_dir_all(&sessions).unwrap();
        let path = sessions.join("rollout.jsonl");
        let context = r#"{"type":"turn_context","payload":{"model":"gpt-6.1-sol"}}"#;
        let first = r#"{"timestamp":"2026-11-24T09:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":100,"output_tokens":10,"total_tokens":110}}}}"#;
        let second = r#"{"timestamp":"2026-11-24T09:45:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":200,"output_tokens":20,"total_tokens":220}}}}"#;
        let third = r#"{"timestamp":"2026-11-25T10:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":300,"output_tokens":30,"total_tokens":330}}}}"#;
        fs::write(&path, format!("{context}\n{first}\n{second}\n{third}\n")).unwrap();
        let homes = [(home.clone(), "Fixture".to_owned(), "chatgpt".to_owned())];
        let now = parse_timestamp("2026-11-26T09:01:20Z").unwrap();
        let mut state = SessionState {
            model: "gpt-6.1-sol".into(),
            ..SessionState::default()
        };
        assert!(record_line(context, &mut SessionState::default()).is_none());
        assert!(record_line(first, &mut state).is_some());

        let daily = query_homes(&homes, 30, now)["samples"]
            .as_array()
            .unwrap()
            .clone();
        assert_eq!(daily.len(), 2);
        assert_eq!(daily[0]["requestCount"], 2);
        assert_eq!(daily[0]["totalTokens"], 330);
        assert!(daily[0]["estimatedCostUsd"].as_f64().unwrap() > 0.0);

        let hourly = query_homes(&homes, 1, now)["samples"]
            .as_array()
            .unwrap()
            .clone();
        assert_eq!(hourly.len(), 1);
        assert_eq!(hourly[0]["requestCount"], 1);
        assert_eq!(hourly[0]["totalTokens"], 330);
        fs::remove_dir_all(home).unwrap();
    }

    #[test]
    fn reads_archived_sessions_and_request_ledger_without_counting_snapshots_twice() {
        let home = std::env::temp_dir().join(format!("aether-archive-{}", std::process::id()));
        let active = home.join("sessions/active.jsonl");
        let archived = home.join("archived_sessions/archive.jsonl");
        fs::create_dir_all(active.parent().unwrap()).unwrap();
        fs::create_dir_all(archived.parent().unwrap()).unwrap();
        let now = parse_timestamp("2026-11-27T00:00:00Z").unwrap();
        let ledger = json!({"timestamp":"2026-11-26T09:00:00Z","type":"token_usage_record","payload":{"session_id":"shared-session","response_id":"request-1","usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":10,"total_tokens":110}}});
        let archived_lines=[
            json!({"timestamp":"2026-11-26T09:00:00Z","type":"session_meta","payload":{"id":"shared-session"}}).to_string(),
            json!({"type":"turn_context","payload":{"model":"gpt-6.1-sol"}}).to_string(),
            ledger.to_string(),
            json!({"type":"turn_context","payload":{"model":"gpt-6.1-sol"}}).to_string(),
            json!({"timestamp":"2026-11-26T09:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":10,"total_tokens":110},"total_token_usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":10,"total_tokens":110}}}}).to_string()
        ].join("\n");
        fs::write(&archived, archived_lines).unwrap();
        let active_lines=[
            json!({"timestamp":"2026-11-26T09:00:00Z","type":"session_meta","payload":{"id":"shared-session"}}).to_string(),
            json!({"type":"turn_context","payload":{"model":"gpt-6.1-sol"}}).to_string(),
            ledger.to_string()
        ].join("\n");
        fs::write(active, active_lines).unwrap();
        let result = query_homes(
            &[(home.clone(), "Fixture".into(), "chatgpt".into())],
            7,
            now,
        );
        let samples = result["samples"].as_array().unwrap();
        assert_eq!(samples.len(), 1);
        assert_eq!(samples[0]["totalTokens"], 110);
        assert_eq!(samples[0]["requestCount"], 1);
        fs::remove_dir_all(home).unwrap();
    }
}
