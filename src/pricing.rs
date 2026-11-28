//! Keep a small, offline-capable model pricing catalogue.
use reqwest::{header, Client, StatusCode};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{collections::BTreeMap, time::Duration};

const PRICING_URL: &str = "https://models.dev/api.json";
const MAX_PRICING_BYTES: usize = 16 * 1024 * 1024;
const REFRESH_AFTER_SECS: u64 = 24 * 60 * 60;

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct PricingCatalog {
    pub(crate) fingerprint: String,
    pub(crate) fetched_at: u64,
    pub(crate) etag: Option<String>,
    pub(crate) models: BTreeMap<String, PricingEntry>,
}

#[derive(Clone, Copy, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct PricingEntry {
    pub(crate) input: f64,
    pub(crate) output: f64,
    #[serde(alias = "cache_read")]
    pub(crate) cache_read: Option<f64>,
    #[serde(alias = "cache_write")]
    pub(crate) cache_write: Option<f64>,
}

fn fingerprint(bytes: &[u8]) -> String {
    // Stable content fingerprint for cache validation. The remote ETag remains
    // the HTTP validator; this fingerprint also detects changed JSON content.
    let mut hash = 0xcbf29ce484222325_u64;
    for byte in bytes {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(0x100000001b3);
    }
    format!("fnv1a-{hash:016x}")
}

fn slug(value: &str) -> String {
    value
        .trim()
        .to_ascii_lowercase()
        .replace(['_', '.', ' '], "-")
}

fn model_key(provider: &str, model: &str) -> String {
    format!("{}/{}", slug(provider), slug(model))
}

fn provider_aliases(provider: &str) -> impl Iterator<Item = String> {
    let normalized = slug(provider);
    let mut aliases = vec![normalized.clone()];
    if matches!(
        normalized.as_str(),
        "aether-anthropic" | "claude" | "claude-code"
    ) {
        aliases.push("anthropic".into());
    }
    if matches!(normalized.as_str(), "openai-codex" | "codex") {
        aliases.push("openai".into());
    }
    aliases.into_iter()
}

fn number(value: Option<&Value>) -> Option<f64> {
    value
        .and_then(Value::as_f64)
        .filter(|value| value.is_finite() && *value >= 0.0)
}

/// Prefer catalogue pricing when recorded cost is absent or zero.
pub(crate) fn prefer_catalogue_estimate(
    recorded_cost: Option<f64>,
    estimated_cost: Option<f64>,
) -> (Option<f64>, bool) {
    let recorded_cost = recorded_cost.filter(|cost| cost.is_finite() && *cost >= 0.0);
    let estimated_cost = estimated_cost.filter(|cost| cost.is_finite() && *cost >= 0.0);
    if recorded_cost.is_none_or(|cost| cost == 0.0) {
        if let Some(estimated_cost) = estimated_cost {
            return (Some(estimated_cost), true);
        }
    }
    (recorded_cost, false)
}

fn parse_catalogue(bytes: &[u8], etag: Option<String>, fetched_at: u64) -> Option<PricingCatalog> {
    let value: Value = serde_json::from_slice(bytes).ok()?;
    let providers = value.as_object()?;
    let mut models = BTreeMap::new();
    for (provider_id, provider) in providers {
        let provider_name = provider
            .get("id")
            .and_then(Value::as_str)
            .unwrap_or(provider_id);
        let Some(entries) = provider.get("models").and_then(Value::as_object) else {
            continue;
        };
        for (model_id, model) in entries {
            let Some(cost) = model.get("cost").and_then(Value::as_object) else {
                continue;
            };
            let Some(input) = number(cost.get("input")) else {
                continue;
            };
            let Some(output) = number(cost.get("output")) else {
                continue;
            };
            let entry = PricingEntry {
                input,
                output,
                cache_read: number(cost.get("cache_read")),
                cache_write: number(cost.get("cache_write")),
            };
            models.insert(model_key(provider_name, model_id), entry);
            if let Some(canonical_id) = model.get("id").and_then(Value::as_str) {
                models.insert(model_key(provider_name, canonical_id), entry);
            }
        }
    }
    Some(PricingCatalog {
        fingerprint: fingerprint(bytes),
        fetched_at,
        etag,
        models,
    })
}

impl PricingCatalog {
    pub(crate) fn summary(&self) -> Value {
        json!({
            "source": PRICING_URL,
            "fingerprint": self.fingerprint,
            "fetchedAt": self.fetched_at,
            "modelCount": self.models.len(),
        })
    }

    pub(crate) fn find(&self, provider: &str, model: &str) -> Option<PricingEntry> {
        provider_aliases(provider)
            .find_map(|provider| self.models.get(&model_key(&provider, model)).copied())
            .filter(|price| {
                [
                    Some(price.input),
                    Some(price.output),
                    price.cache_read,
                    price.cache_write,
                ]
                .into_iter()
                .flatten()
                .all(|rate| rate.is_finite() && rate >= 0.0)
            })
    }

    /// Estimate a detailed request from USD-per-million-token rates.
    pub(crate) fn estimate_detailed(
        &self,
        provider: &str,
        model: &str,
        input: u64,
        cached: u64,
        cache_write: u64,
        output: u64,
    ) -> Option<f64> {
        let price = self.find(provider, model)?;
        let cached = cached.min(input);
        let uncached = input - cached;
        let cache_read = price.cache_read.unwrap_or(price.input);
        let cache_write_rate = price.cache_write.unwrap_or(price.input);
        let cost = (uncached as f64 * price.input
            + cached as f64 * cache_read
            + cache_write as f64 * cache_write_rate
            + output as f64 * price.output)
            / 1_000_000.0;
        cost.is_finite().then_some(cost)
    }

    /// Estimate aggregate tokens when the source has no input/output split.
    pub(crate) fn estimate_total_only(
        &self,
        provider: &str,
        model: &str,
        total: u64,
    ) -> Option<f64> {
        let price = self.find(provider, model)?;
        let blended_rate = (price.input + price.output) / 2.0;
        let cost = total as f64 * blended_rate / 1_000_000.0;
        cost.is_finite().then_some(cost)
    }
}

fn read_cached() -> PricingCatalog {
    super::read(&super::pricing_cache())
        .and_then(|value| serde_json::from_value(value).ok())
        .unwrap_or_default()
}

fn write_cached(catalog: &PricingCatalog) -> std::io::Result<()> {
    use std::io::Write;
    let path = super::pricing_cache();
    super::private_dir(path.parent().unwrap())?;
    let temp = path.with_extension(format!("{}.{}.tmp", std::process::id(), super::now()));
    let result = (|| {
        let mut file = super::private_options()
            .write(true)
            .create_new(true)
            .open(&temp)?;
        serde_json::to_writer(&mut file, catalog).map_err(std::io::Error::other)?;
        file.write_all(b"\n")?;
        file.sync_all()?;
        drop(file);
        std::fs::rename(&temp, path)
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(temp);
    }
    result
}

async fn refresh_catalogue_at(mut cached: PricingCatalog, url: &str, now: u64) -> PricingCatalog {
    if cached.fetched_at > 0 && now.saturating_sub(cached.fetched_at) < REFRESH_AFTER_SECS {
        return cached;
    }
    let Ok(client) = Client::builder()
        .timeout(Duration::from_secs(5))
        .redirect(reqwest::redirect::Policy::none())
        .user_agent("aether-ai/0.2.0")
        .build()
    else {
        return cached;
    };
    let mut request = client.get(url);
    if let Some(etag) = cached.etag.as_deref() {
        request = request.header(header::IF_NONE_MATCH, etag);
    }
    let Ok(response) = request.send().await else {
        return cached;
    };
    if response.status() == StatusCode::NOT_MODIFIED {
        cached.fetched_at = now;
        return cached;
    }
    if !response.status().is_success()
        || response
            .content_length()
            .is_some_and(|size| size as usize > MAX_PRICING_BYTES)
    {
        return cached;
    }
    let etag = response
        .headers()
        .get(header::ETAG)
        .and_then(|value| value.to_str().ok())
        .map(str::to_owned);
    let Ok(bytes) = response.bytes().await else {
        return cached;
    };
    if bytes.len() > MAX_PRICING_BYTES {
        return cached;
    }
    let Some(mut fresh) = parse_catalogue(&bytes, etag, now) else {
        return cached;
    };
    if fresh.models.is_empty() {
        return cached;
    }
    if fresh.fingerprint == cached.fingerprint {
        fresh.models = cached.models;
    }
    fresh
}

/// Load the cached catalogue and conditionally refresh it once per day.
pub(crate) async fn load_and_refresh() -> PricingCatalog {
    let cached = read_cached();
    if std::env::var_os("AETHER_DISABLE_PRICING_REFRESH").is_some() {
        return cached;
    }
    let fetched_at = cached.fetched_at;
    let refreshed = refresh_catalogue_at(cached, PRICING_URL, super::now()).await;
    if refreshed.fetched_at != fetched_at {
        let _ = write_cached(&refreshed);
    }
    refreshed
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_prices_and_resolves_provider_aliases() {
        let catalog = parse_catalogue(
            br#"{"anthropic":{"id":"anthropic","models":{"claude-opus-5":{"cost":{"input":5,"output":25,"cache_read":0.5}}}},"openai":{"models":{"gpt-6.1-sol":{"cost":{"input":2,"output":10}}}}}"#,
            Some("etag-1".into()),
            10,
        )
        .unwrap();
        assert_eq!(catalog.fingerprint, fingerprint(br#"{"anthropic":{"id":"anthropic","models":{"claude-opus-5":{"cost":{"input":5,"output":25,"cache_read":0.5}}}},"openai":{"models":{"gpt-6.1-sol":{"cost":{"input":2,"output":10}}}}}"#));
        assert!(
            (catalog
                .estimate_detailed("aether-anthropic", "claude-opus-5", 100, 20, 0, 10)
                .unwrap()
                - 0.000_66)
                .abs()
                < 1e-12
        );
        assert_eq!(
            catalog.find("openai-codex", "gpt-6.1-sol").unwrap().input,
            2.0
        );
        assert!(catalog.find("anthropic", "unknown").is_none());
    }

    #[tokio::test]
    async fn refresh_uses_etag_and_keeps_cached_prices_offline() {
        use tokio::{
            io::{AsyncReadExt, AsyncWriteExt},
            net::TcpListener,
        };
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut request = vec![0; 8192];
            let count = socket.read(&mut request).await.unwrap();
            assert!(String::from_utf8_lossy(&request[..count])
                .to_lowercase()
                .contains("if-none-match: fixture-etag"));
            socket
                .write_all(b"HTTP/1.1 304 Not Modified\r\nContent-Length: 0\r\n\r\n")
                .await
                .unwrap();
        });
        let mut cached = fixture();
        cached.etag = Some("fixture-etag".into());
        let old_fingerprint = cached.fingerprint.clone();
        let refreshed = refresh_catalogue_at(cached, &url, REFRESH_AFTER_SECS + 2).await;
        server.await.unwrap();
        assert_eq!(refreshed.fetched_at, REFRESH_AFTER_SECS + 2);
        assert_eq!(refreshed.fingerprint, old_fingerprint);
        let offline = refresh_catalogue_at(refreshed, &url, 2 * REFRESH_AFTER_SECS + 3).await;
        assert_eq!(offline.fingerprint, old_fingerprint);
        assert_eq!(offline.fetched_at, REFRESH_AFTER_SECS + 2);
        assert!(offline.find("openai", "gpt-6.1-sol").is_some());
    }

    #[test]
    fn cached_rates_round_trip_and_custom_providers_do_not_borrow_prices() {
        let catalog = fixture();
        let decoded: PricingCatalog =
            serde_json::from_value(serde_json::to_value(&catalog).unwrap()).unwrap();
        assert_eq!(
            decoded.find("openai", "gpt-6.1-sol").unwrap().cache_read,
            Some(0.1)
        );
        assert!(decoded.find("custom-openai", "gpt-6.1-sol").is_none());
        let cost = decoded
            .estimate_detailed("openai", "gpt-6.1-sol", 10, 20, 0, 0)
            .unwrap();
        assert!((cost - 0.000001).abs() < 1e-12);
    }

    #[test]
    fn aggregate_cost_is_marked_approximate() {
        let catalog = parse_catalogue(
            br#"{"anthropic":{"models":{"claude-opus-5":{"cost":{"input":5,"output":25}}}}}"#,
            None,
            10,
        )
        .unwrap();
        assert_eq!(
            catalog.estimate_total_only("anthropic", "claude-opus-5", 1_000_000),
            Some(15.0)
        );
    }
}

#[cfg(test)]
pub(crate) fn fixture() -> PricingCatalog {
    parse_catalogue(br#"{"openai":{"models":{"gpt-6.1-sol":{"cost":{"input":2,"output":10,"cache_read":0.1}},"gpt-5.3-codex":{"cost":{"input":1.75,"output":14,"cache_read":0.175}}}}}"#, None, 1).unwrap()
}
