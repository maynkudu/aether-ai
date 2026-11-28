//! Read only OpenCode's model and failure metadata. Prompts and credentials stay in its database.
use rusqlite::{params, Connection, OpenFlags};
use serde::Serialize;
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    path::PathBuf,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

const MAX_RETRY_MS: u64 = 45 * 86_400_000;

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Observation {
    pub last_success_at: Option<u64>,
    pub limit_observed_at: Option<u64>,
    pub retry_at: Option<u64>,
}

pub(crate) type Observations = BTreeMap<(String, String), Observation>;

fn database_path() -> PathBuf {
    std::env::var_os("AETHER_OPENCODE_DB")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            std::env::var_os("XDG_DATA_HOME")
                .map(PathBuf::from)
                .unwrap_or_else(|| super::home().join(".local/share"))
                .join("opencode/opencode.db")
        })
}

fn open(path: PathBuf) -> rusqlite::Result<Connection> {
    let db = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    db.busy_timeout(Duration::from_millis(250))?;
    db.pragma_update(None, "query_only", true)?;
    Ok(db)
}

// CASE keeps malformed optional JSON from invalidating otherwise usable rows.
const SELECT_OBSERVATIONS: &str = "
WITH messages AS (
    SELECT CASE WHEN json_valid(data) THEN data ELSE '{}' END AS data, time_updated
    FROM session_message WHERE type = 'assistant'
)
SELECT json_extract(data, '$.model.providerID'),
       json_extract(data, '$.model.id'),
       CASE WHEN json_type(data, '$.time.completed') = 'integer'
            THEN json_extract(data, '$.time.completed') END,
       json_extract(data, '$.error.type'),
       CASE WHEN json_type(data, '$.error.retryAfterMs') = 'integer'
            THEN json_extract(data, '$.error.retryAfterMs') END,
       json_type(data, '$.error') IS NULL OR json_type(data, '$.error') = 'null'
FROM messages
WHERE json_extract(data, '$.model.providerID') IN ('opencode', 'opencode-go')
  AND json_type(data, '$.model.id') = 'text'
  AND (json_type(data, '$.error.type') IS NULL OR json_type(data, '$.error.type') = 'text')
  AND json_type(data, '$.time.completed') = 'integer'
ORDER BY time_updated DESC
LIMIT 8192
";

fn read(db: &Connection, now_ms: u64) -> rusqlite::Result<Observations> {
    let mut statement = db.prepare(SELECT_OBSERVATIONS)?;
    let mut rows = statement.query([])?;
    let mut result = Observations::new();
    while let Some(row) = rows.next()? {
        let (provider, model): (String, String) = (row.get(0)?, row.get(1)?);
        if model.is_empty() || model.len() > 256 {
            continue;
        }
        let Some(completed) = row
            .get::<_, Option<i64>>(2)?
            .and_then(|n| u64::try_from(n).ok())
        else {
            continue;
        };
        if completed > now_ms || now_ms - completed > MAX_RETRY_MS {
            continue;
        }
        let error: Option<String> = row.get(3)?;
        let succeeded: bool = row.get(5)?;
        if !succeeded && error.as_deref() != Some("provider.free-limit") {
            continue;
        }
        let observation = result.entry((provider, model)).or_default();
        if succeeded {
            observation.last_success_at =
                Some(observation.last_success_at.unwrap_or(0).max(completed));
        } else if observation
            .limit_observed_at
            .is_none_or(|old| completed > old)
        {
            observation.limit_observed_at = Some(completed);
            observation.retry_at = row
                .get::<_, Option<i64>>(4)?
                .and_then(|n| u64::try_from(n).ok())
                .filter(|delay| *delay <= MAX_RETRY_MS)
                .and_then(|delay| completed.checked_add(delay));
        }
    }
    Ok(result)
}

pub(crate) async fn observations() -> Option<Observations> {
    tokio::task::spawn_blocking(|| {
        let now = SystemTime::now().duration_since(UNIX_EPOCH).ok()?;
        let now_ms = u64::try_from(now.as_millis()).ok()?;
        read(&open(database_path()).ok()?, now_ms).ok()
    })
    .await
    .ok()
    .flatten()
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ModelSample {
    time: u64,
    #[serde(rename = "providerID")]
    provider: String,
    #[serde(rename = "modelID")]
    model: String,
    total_tokens: u64,
    steps: u64,
    cost_usd: Option<f64>,
    cost_complete: bool,
    cost_estimated: bool,
}

// Materialize only the small usage projection. Repeated JSON reads then avoid
// reparsing full messages and their content. Grouped results stay bounded.
const MAX_TIMELINE_BUCKETS: i64 = 100_000;
const SELECT_MODEL_USAGE: &str = "
WITH messages AS MATERIALIZED (
    SELECT jsonb_extract(CASE WHEN json_valid(data) THEN data ELSE '{}' END,
                         '$.model', '$.tokens', '$.cost') AS data,
           time_created / ?1 * ?2 AS bucket
    FROM session_message
    WHERE type = 'assistant' AND time_created >= ?3 AND time_created <= ?4
), typed AS (
    SELECT bucket, data,
           CASE WHEN json_type(data, '$[0].providerID') = 'text'
                THEN json_extract(data, '$[0].providerID') END AS provider,
           CASE WHEN json_type(data, '$[0].id') = 'text'
                THEN json_extract(data, '$[0].id') END AS model,
           json_type(data, '$[1]') = 'object'
             AND json_type(data, '$[1].input') = 'integer'
             AND json_type(data, '$[1].output') = 'integer'
             AND json_type(data, '$[1].reasoning') = 'integer'
             AND json_type(data, '$[1].cache.read') = 'integer'
             AND json_type(data, '$[1].cache.write') = 'integer'
             AND json_extract(data, '$[1].input') >= 0
             AND json_extract(data, '$[1].output') >= 0
             AND json_extract(data, '$[1].reasoning') >= 0
             AND json_extract(data, '$[1].cache.read') >= 0
             AND json_extract(data, '$[1].cache.write') >= 0 AS valid_tokens,
           CASE WHEN json_type(data, '$[2]') IN ('integer', 'real')
                  AND json_extract(data, '$[2]') >= 0
                THEN json_extract(data, '$[2]') END AS cost
    FROM messages
)
SELECT bucket, provider, model,
       SUM(CASE WHEN valid_tokens THEN
           json_extract(data, '$[1].input')
         + json_extract(data, '$[1].output')
         + json_extract(data, '$[1].reasoning')
         + json_extract(data, '$[1].cache.read')
         + json_extract(data, '$[1].cache.write') ELSE 0 END),
       SUM(CASE WHEN valid_tokens THEN 1 ELSE 0 END),
       SUM(CASE WHEN valid_tokens AND cost > 0 THEN cost ELSE 0 END),
       SUM(CASE WHEN valid_tokens AND cost IS NOT NULL THEN 1 ELSE 0 END),
       COUNT(*) - SUM(CASE WHEN valid_tokens THEN 1 ELSE 0 END),
       SUM(CASE WHEN valid_tokens AND (cost IS NULL OR cost = 0) THEN json_extract(data, '$[1].input') ELSE 0 END),
       SUM(CASE WHEN valid_tokens AND (cost IS NULL OR cost = 0) THEN json_extract(data, '$[1].cache.read') ELSE 0 END),
       SUM(CASE WHEN valid_tokens AND (cost IS NULL OR cost = 0) THEN json_extract(data, '$[1].cache.write') ELSE 0 END),
       SUM(CASE WHEN valid_tokens AND (cost IS NULL OR cost = 0) THEN json_extract(data, '$[1].output') + json_extract(data, '$[1].reasoning') ELSE 0 END),
       SUM(CASE WHEN valid_tokens AND cost > 0 THEN 1 ELSE 0 END)
FROM typed
GROUP BY bucket, provider, model
ORDER BY bucket, provider, model
LIMIT ?5
";

#[cfg(test)]
fn read_model_usage(db: &Connection, days: u64, now: u64) -> rusqlite::Result<Value> {
    read_model_usage_with_pricing(db, days, now, &super::pricing::PricingCatalog::default())
}

fn read_model_usage_with_pricing(
    db: &Connection,
    days: u64,
    now: u64,
    pricing: &super::pricing::PricingCatalog,
) -> rusqlite::Result<Value> {
    let from = now.saturating_sub(days.clamp(1, 90) * 86400);
    let step = if days <= 1 { 3600_i64 } else { 86400_i64 };
    let step_ms = step * 1000;
    let from_ms = i64::try_from(from.saturating_mul(1000)).unwrap_or(i64::MAX);
    let now_ms = i64::try_from(now.saturating_mul(1000)).unwrap_or(i64::MAX);
    let mut statement = db.prepare(SELECT_MODEL_USAGE)?;
    let mut rows = statement.query(params![
        step_ms,
        step,
        from_ms,
        now_ms,
        MAX_TIMELINE_BUCKETS + 1
    ])?;
    let mut buckets = Vec::new();
    let mut partial = false;
    let mut truncated = false;
    let mut grouped_rows = 0;
    while let Some(row) = rows.next()? {
        grouped_rows += 1;
        if grouped_rows > MAX_TIMELINE_BUCKETS {
            partial = true;
            truncated = true;
            break;
        }
        let skipped = row.get::<_, i64>(7)?.max(0) as u64;
        if skipped > 0 {
            partial = true;
        }
        let identity = row
            .get::<_, Option<String>>(1)?
            .zip(row.get::<_, Option<String>>(2)?);
        let Some((provider, model)) = identity.filter(|(provider, model)| {
            !provider.is_empty() && provider.len() <= 256 && !model.is_empty() && model.len() <= 256
        }) else {
            partial = true;
            continue;
        };
        let steps = u64::try_from(row.get::<_, i64>(4)?.max(0)).unwrap_or(0);
        if steps == 0 {
            continue;
        }
        let time = u64::try_from(row.get::<_, i64>(0)?.max(0)).unwrap_or(0);
        let tokens = u64::try_from(row.get::<_, i64>(3)?.max(0)).unwrap_or(0);
        let reported_steps = u64::try_from(row.get::<_, i64>(6)?.max(0)).unwrap_or(0);
        let cost = row
            .get::<_, f64>(5)
            .ok()
            .filter(|n| n.is_finite() && *n >= 0.0);
        let positive_steps = u64::try_from(row.get::<_, i64>(12)?.max(0)).unwrap_or(0);
        let estimated_cost = if positive_steps < steps {
            let input = row.get::<_, i64>(8)?.max(0) as u64;
            let cached = row.get::<_, i64>(9)?.max(0) as u64;
            input.checked_add(cached).and_then(|input| {
                pricing.estimate_detailed(
                    &provider,
                    &model,
                    input,
                    cached,
                    u64::try_from(row.get::<_, i64>(10).ok()?).ok()?,
                    u64::try_from(row.get::<_, i64>(11).ok()?).ok()?,
                )
            })
        } else {
            None
        };
        let recorded_positive_cost = (positive_steps > 0).then_some(cost.unwrap_or(0.0));
        let recorded_zero_cost = (positive_steps == 0 && reported_steps > 0).then_some(0.0);
        let (recorded_zero_or_estimate, estimated_recorded_zero) =
            super::pricing::prefer_catalogue_estimate(recorded_zero_cost, estimated_cost);
        let cost = if let Some(recorded) = recorded_positive_cost {
            Some(recorded + estimated_cost.unwrap_or(0.0))
        } else {
            recorded_zero_or_estimate
        };
        let estimate_used = estimated_recorded_zero || estimated_cost.is_some();
        buckets.push(ModelSample {
            time,
            provider,
            model,
            total_tokens: tokens,
            steps,
            cost_usd: cost,
            cost_complete: skipped == 0
                && (reported_steps == steps || estimated_cost.is_some())
                && cost.is_some(),
            cost_estimated: estimate_used,
        });
    }
    Ok(
        json!({"status":"ok","source":"opencode-local-model-metadata","interval":step,
        "partial":partial,"truncated":truncated,"samples":buckets}),
    )
}

/// Read model timelines only for analytics, independently of quota polling.
pub(crate) async fn model_usage(
    days: u64,
    now: u64,
    pricing: &super::pricing::PricingCatalog,
) -> Value {
    let pricing = pricing.clone();
    tokio::task::spawn_blocking(move || {
        read_model_usage_with_pricing(&open(database_path())?, days, now, &pricing)
    })
    .await
    .ok()
    .and_then(Result::ok)
    .unwrap_or_else(|| json!({"status":"unavailable","samples":[]}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn projects_metadata_and_keeps_failure_clock_and_later_success() {
        let db = Connection::open_in_memory().unwrap();
        db.execute_batch(
            "CREATE TABLE session_message(type TEXT, data TEXT, time_updated INTEGER)",
        )
        .unwrap();
        for (model, completed, error) in [
            (
                "a",
                1000,
                json!({"type":"provider.free-limit","retryAfterMs":4000,"response":{"body":"private-body"}}),
            ),
            ("a", 2000, serde_json::Value::Null),
            (
                "b",
                3000,
                json!({"type":"provider.free-limit","retryAfterMs":true}),
            ),
            (
                "c",
                4000,
                json!({"type":"provider.free-limit","retryAfterMs":-1}),
            ),
            ("d", 5000, json!({"type":"provider.auth"})),
            (
                "future",
                10000,
                json!({"type":"provider.free-limit","retryAfterMs":1}),
            ),
        ] {
            let data = json!({"model":{"providerID":"opencode","id":model},"time":{"created":1,"completed":completed},"content":["private-prompt"],"error":error});
            db.execute(
                "INSERT INTO session_message VALUES ('assistant',?1,?2)",
                (data.to_string(), completed),
            )
            .unwrap();
        }
        db.execute(
            "INSERT INTO session_message VALUES ('assistant','broken json',9000)",
            [],
        )
        .unwrap();
        let rows = read(&db, 6000).unwrap();
        let first = &rows[&("opencode".into(), "a".into())];
        assert_eq!(first.limit_observed_at, Some(1000));
        assert_eq!(first.retry_at, Some(5000));
        assert_eq!(first.last_success_at, Some(2000));
        assert!(rows[&("opencode".into(), "b".into())].retry_at.is_none());
        assert!(rows[&("opencode".into(), "c".into())].retry_at.is_none());
        assert_eq!(rows.len(), 3);
        assert!(!serde_json::to_string(first).unwrap().contains("private"));
    }

    #[test]
    fn missing_database_is_never_created() {
        let path =
            std::env::temp_dir().join(format!("aether-missing-opencode-{}.db", std::process::id()));
        assert!(!path.exists());
        assert!(open(path.clone()).is_err());
        assert!(!path.exists());
    }

    #[test]
    fn mixed_bucket_prices_only_requests_without_recorded_cost() {
        let db = Connection::open_in_memory().unwrap();
        db.execute_batch(
            "CREATE TABLE session_message(type TEXT, data TEXT, time_created INTEGER)",
        )
        .unwrap();
        let now = 10 * 86400;
        for cost in [json!(0), Value::Null] {
            let data = json!({"model":{"providerID":"openai","id":"gpt-6.1-sol"},"tokens":{"input":10,"output":3,"reasoning":2,"cache":{"read":5,"write":2}},"cost":cost});
            db.execute(
                "INSERT INTO session_message VALUES ('assistant',?1,?2)",
                (data.to_string(), (now - 3600) * 1000),
            )
            .unwrap();
        }
        let value =
            read_model_usage_with_pricing(&db, 7, now as u64, &super::super::pricing::fixture())
                .unwrap();
        let sample = &value["samples"][0];
        assert_eq!(sample["steps"], 2);
        assert!((sample["costUsd"].as_f64().unwrap() - 0.000149).abs() < 1e-12);
        assert_eq!(sample["costComplete"], true);
        assert_eq!(sample["costEstimated"], true);
    }

    #[test]
    fn model_timeline_buckets_metadata_and_preserves_unknown_costs() {
        let db = Connection::open_in_memory().unwrap();
        db.execute_batch(
            "CREATE TABLE session_message(type TEXT, data TEXT, time_created INTEGER)",
        )
        .unwrap();
        let now = 10 * 86400;
        let first = now - 3600;
        for (time, provider, cost) in [
            (first, "one", json!(0)),
            (first + 600, "one", Value::Null),
            (first, "two", json!(2)),
            (first, "zzz", Value::Null),
        ] {
            let data = json!({"model":{"providerID":provider,"id":"same-name"},
                "tokens":{"input":10,"output":3,"reasoning":2,"cache":{"read":5,"write":2}},
                "cost":cost,"content":["private-prompt"]});
            db.execute(
                "INSERT INTO session_message VALUES ('assistant',?1,?2)",
                (data.to_string(), (time * 1000) as i64),
            )
            .unwrap();
        }
        db.execute(
            "INSERT INTO session_message VALUES ('assistant','broken',?1)",
            [(first * 1000) as i64],
        )
        .unwrap();
        db.execute(
            "INSERT INTO session_message VALUES ('assistant','{}',?1)",
            [((now + 1) * 1000) as i64],
        )
        .unwrap();
        let daily = read_model_usage(&db, 7, now).unwrap();
        let samples = daily["samples"].as_array().unwrap();
        assert_eq!(samples.len(), 3);
        assert_eq!(samples[0]["time"], 9 * 86400);
        assert_eq!(samples[0]["totalTokens"], 44);
        assert_eq!(samples[0]["costUsd"].as_f64(), Some(0.0));
        assert_eq!(samples[0]["costComplete"], false);
        assert_eq!(samples[1]["costUsd"].as_f64(), Some(2.0));
        assert!(samples[2]["costUsd"].is_null());
        assert_eq!(samples[2]["costComplete"], false);
        assert_eq!(daily["partial"], true);
        let hourly = read_model_usage(&db, 1, now).unwrap();
        assert_eq!(hourly["interval"], 3600);
        assert_eq!(hourly["samples"][0]["time"], first);
        assert!(!hourly.to_string().contains("private"));
    }
}
