pub mod analytics;
mod client_usage;
pub mod history;
mod opencode;
mod opencode_local;
mod pricing;
pub mod providers;
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    process::Command,
};
// Platform storage is deliberately independent of frontend configuration.
pub fn home() -> PathBuf {
    if cfg!(windows) {
        std::env::var_os("USERPROFILE")
            .or_else(|| std::env::var_os("HOME"))
            .map(PathBuf::from)
            .unwrap_or_else(std::env::temp_dir)
    } else {
        std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(std::env::temp_dir)
    }
}
fn local_data() -> PathBuf {
    std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join("AppData/Local"))
}
pub fn cache() -> PathBuf {
    std::env::var_os("XDG_CACHE_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            if cfg!(windows) {
                local_data()
            } else if cfg!(target_os = "macos") {
                home().join("Library/Caches")
            } else {
                home().join(".cache")
            }
        })
        .join("aether/usage.json")
}
pub fn pricing_cache() -> PathBuf {
    std::env::var_os("XDG_CACHE_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            if cfg!(windows) {
                local_data()
            } else if cfg!(target_os = "macos") {
                home().join("Library/Caches")
            } else {
                home().join(".cache")
            }
        })
        .join("aether/model-pricing.json")
}
pub fn state_dir() -> PathBuf {
    std::env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            if cfg!(windows) {
                local_data()
            } else if cfg!(target_os = "macos") {
                home().join("Library/Application Support")
            } else {
                home().join(".local/state")
            }
        })
        .join("aether")
}
pub fn private_dir(path: &Path) -> std::io::Result<()> {
    let mut builder = std::fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder.create(path)
}
pub fn private_options() -> std::fs::OpenOptions {
    let mut opts = std::fs::OpenOptions::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    opts
}
// Native GUI launches (especially Finder) may have a minimal PATH.
pub fn codex_bin() -> PathBuf {
    if let Some(p) = std::env::var_os("AETHER_CODEX_BIN") {
        return PathBuf::from(p);
    }
    let mut dirs: Vec<PathBuf> = std::env::var_os("PATH")
        .map(|p| std::env::split_paths(&p).collect())
        .unwrap_or_default();
    if cfg!(windows) {
        if let Some(p) = std::env::var_os("APPDATA") {
            dirs.push(PathBuf::from(p).join("npm"));
        }
        dirs.push(local_data().join("Programs").join("nodejs"));
    } else {
        dirs.extend([
            home().join(".local/bin"),
            home().join(".cargo/bin"),
            PathBuf::from("/opt/homebrew/bin"),
            PathBuf::from("/usr/local/bin"),
        ]);
    }
    let names: &[&str] = if cfg!(windows) {
        &["codex.exe", "codex.cmd"]
    } else {
        &["codex"]
    };
    for dir in dirs {
        for name in names {
            let p = dir.join(name);
            if p.is_file() {
                return p;
            }
        }
    }
    PathBuf::from(if cfg!(windows) { "codex.exe" } else { "codex" })
}
pub fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}
pub fn read(p: &Path) -> Option<Value> {
    serde_json::from_slice(&std::fs::read(p).ok()?).ok()
}
fn discover_canonical_homes(
    home: &Path,
    code_home: Option<&Path>,
    settings: &[PathBuf],
    extra_homes: &[PathBuf],
) -> BTreeMap<PathBuf, String> {
    let mut out = BTreeMap::new();
    let default = code_home
        .map(Path::to_path_buf)
        .unwrap_or_else(|| home.join(".codex"));
    for (path, label) in [
        (home.join(".codex"), "Default".to_owned()),
        (default.clone(), "CODEX_HOME".to_owned()),
    ] {
        if path.join("auth.json").exists()
            || path.join("sessions").exists()
            || path.join("archived_sessions").exists()
        {
            out.insert(path, label);
        }
    }
    for p in settings {
        if let Some(v) = read(p) {
            if let Some(inst) = v.get("providerInstances").and_then(Value::as_object) {
                for (id, a) in inst {
                    if a.get("driver").and_then(Value::as_str) != Some("codex") {
                        continue;
                    }
                    let c = a.get("config").unwrap_or(a);
                    let path = ["shadowHomePath", "homePath"]
                        .iter()
                        .find_map(|k| {
                            c.get(k)
                                .or_else(|| a.get(k))
                                .and_then(Value::as_str)
                                .filter(|s| !s.is_empty())
                        })
                        .map(|s| {
                            if s.starts_with("~/") {
                                home.join(&s[2..])
                            } else {
                                PathBuf::from(s)
                            }
                        })
                        .unwrap_or_else(|| default.clone());
                    let label = a
                        .get("displayName")
                        .or_else(|| a.get("name"))
                        .and_then(Value::as_str)
                        .unwrap_or(id);
                    out.insert(path, label.into());
                }
            }
        }
    }
    for p in extra_homes {
        let label = p
            .file_name()
            .unwrap_or_default()
            .to_string_lossy()
            .into_owned();
        out.insert(p.clone(), label);
    }
    out.into_iter()
        .map(|(p, n)| (p.canonicalize().unwrap_or(p), n))
        .collect()
}
pub fn discover() -> BTreeMap<PathBuf, String> {
    let user_home = home();
    let code_home = std::env::var_os("CODEX_HOME").map(PathBuf::from);
    let config = std::env::var_os("AETHER_T3_SETTINGS").map(PathBuf::from);
    let mut candidates = vec![
        home().join(".t3/userdata/settings.json"),
        home().join(".t3code/userdata/settings.json"),
        home().join(".config/t3code/userdata/settings.json"),
    ];
    if cfg!(target_os = "macos") {
        candidates.push(home().join("Library/Application Support/t3code/userdata/settings.json"));
    }
    if cfg!(windows) {
        if let Some(p) = std::env::var_os("APPDATA") {
            candidates.push(PathBuf::from(p).join("t3code/userdata/settings.json"));
        }
    }
    let mut settings: Vec<_> = config.into_iter().chain(candidates).collect();
    settings.sort();
    settings.dedup();
    let extra = std::env::var_os("AETHER_CODEX_HOMES")
        .map(|v| std::env::split_paths(&v).collect::<Vec<_>>())
        .unwrap_or_default();
    discover_canonical_homes(&user_home, code_home.as_deref(), &settings, &extra)
}
fn auth_kind_from(auth: &Value, env_api_key: bool) -> &'static str {
    if env_api_key {
        return "api_key";
    }
    let mode = auth
        .get("auth_mode")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_ascii_lowercase()
        .replace(['_', '-'], "");
    if matches!(
        mode.as_str(),
        "apikey" | "bedrockapikey" | "bedrockaccesskeys"
    ) || ["openai_api_key", "openaiApiKey", "OPENAI_API_KEY"]
        .iter()
        .any(|key| {
            auth.get(*key)
                .and_then(Value::as_str)
                .is_some_and(|v| !v.trim().is_empty())
        })
    {
        return "api_key";
    }
    if matches!(mode.as_str(), "chatgpt" | "chatgptauthtokens") || auth.get("tokens").is_some() {
        return "chatgpt";
    }
    "unknown"
}
fn auth_kind_at(path: &Path, active_home: &Path, env_api_key: bool) -> &'static str {
    let auth = read(&path.join("auth.json")).unwrap_or(Value::Null);
    let active = path.canonicalize().unwrap_or_else(|_| path.to_path_buf())
        == active_home
            .canonicalize()
            .unwrap_or_else(|_| active_home.to_path_buf());
    auth_kind_from(&auth, active && env_api_key)
}
pub fn auth_kind(path: &Path) -> &'static str {
    let active_home = std::env::var_os("CODEX_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join(".codex"));
    let env_api_key = std::env::var_os("OPENAI_API_KEY").is_some_and(|v| !v.is_empty())
        || std::env::var_os("CODEX_API_KEY").is_some_and(|v| !v.is_empty());
    auth_kind_at(path, &active_home, env_api_key)
}
async fn probe(path: PathBuf) -> Result<Value, String> {
    let mut command = Command::new(codex_bin());
    command
        .arg("app-server")
        .env("CODEX_HOME", path)
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .kill_on_drop(true);
    #[cfg(windows)]
    command.creation_flags(0x08000000);
    let mut child = command
        .spawn()
        .map_err(|_| "Cannot start Codex".to_string())?;
    let mut input = child.stdin.take().ok_or("No stdin")?;
    let mut lines = BufReader::new(child.stdout.take().ok_or("No stdout")?).lines();
    async fn send(w: &mut tokio::process::ChildStdin, v: Value) -> Result<(), String> {
        w.write_all(format!("{}\n", v).as_bytes())
            .await
            .map_err(|_| "RPC write failed".into())
    }
    async fn recv(
        r: &mut tokio::io::Lines<BufReader<tokio::process::ChildStdout>>,
        id: u64,
    ) -> Result<Value, String> {
        while let Some(l) = r.next_line().await.map_err(|_| "RPC read failed")? {
            if let Ok(v) = serde_json::from_str::<Value>(&l) {
                if v.get("id").and_then(Value::as_u64) == Some(id) {
                    return v
                        .get("result")
                        .cloned()
                        .ok_or_else(|| "RPC request rejected".into());
                }
            }
        }
        Err("Codex closed connection".into())
    }
    send(&mut input,json!({"id":1,"method":"initialize","params":{"clientInfo":{"name":"aether","version":env!("CARGO_PKG_VERSION")}}})).await?;
    recv(&mut lines, 1).await?;
    send(&mut input, json!({"method":"initialized"})).await?;
    send(
        &mut input,
        json!({"id":2,"method":"account/rateLimits/read","params":{}}),
    )
    .await?;
    let result = recv(&mut lines, 2).await?;
    let _ = child.kill().await;
    Ok(result)
}
pub async fn refresh() -> Value {
    providers::refresh().await
}
pub fn save(v: &Value) -> std::io::Result<()> {
    use std::io::Write;
    let p = cache();
    private_dir(p.parent().unwrap())?;
    let tmp = p.with_extension(format!(
        "{}.{}.tmp",
        std::process::id(),
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos()
    ));
    let result = (|| {
        let mut f = private_options().write(true).create_new(true).open(&tmp)?;
        f.write_all(v.to_string().as_bytes())?;
        f.sync_all()?;
        drop(f);
        std::fs::rename(&tmp, &p)
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    result
}
pub async fn usage() -> Value {
    let mut value = read(&cache()).unwrap_or(json!({"accounts":[],"updated":null}));
    opencode::update_observations(&mut value).await;
    value
}
pub async fn refresh_and_record() -> Value {
    let v = refresh().await;
    if let Err(e) = history::record(&v) {
        eprintln!("History write: {e}")
    }
    if let Err(e) = save(&v) {
        eprintln!("Cache write: {e}")
    }
    v
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn state_paths_are_absolute() {
        assert!(cache().is_absolute());
        assert!(state_dir().is_absolute());
        assert_eq!(cache().file_name().unwrap(), "usage.json");
    }
    #[test]
    fn api_key_auth_is_distinguished_from_chatgpt_login() {
        assert_eq!(
            auth_kind_from(&json!({"auth_mode":"api_key"}), false),
            "api_key"
        );
        assert_eq!(
            auth_kind_from(&json!({"openai_api_key":"present"}), false),
            "api_key"
        );
        assert_eq!(
            auth_kind_from(
                &json!({"auth_mode":"chatgpt","tokens":{"access_token":"present"}}),
                false
            ),
            "chatgpt"
        );
        assert_eq!(
            auth_kind_from(&json!({"auth_mode":"chatgpt"}), true),
            "api_key"
        );
    }

    #[test]
    fn environment_api_key_only_classifies_the_active_home() {
        let root =
            std::env::temp_dir().join(format!("aether-auth-home-{}-{}", std::process::id(), now()));
        let oauth = root.join("oauth");
        let active = root.join("active");
        std::fs::create_dir_all(&oauth).unwrap();
        std::fs::create_dir_all(&active).unwrap();
        std::fs::write(
            oauth.join("auth.json"),
            json!({"auth_mode":"chatgpt"}).to_string(),
        )
        .unwrap();
        assert_eq!(auth_kind_at(&oauth, &active, true), "chatgpt");
        assert_eq!(auth_kind_at(&active, &active, true), "api_key");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn discovery_keeps_standard_and_active_codex_homes_and_all_configured_profiles() {
        let root =
            std::env::temp_dir().join(format!("aether-discovery-{}-{}", std::process::id(), now()));
        let standard = root.join(".codex");
        let active = root.join(".codex-other");
        let third = root.join(".codex-third");
        for path in [&standard, &active, &third] {
            std::fs::create_dir_all(path.join("sessions")).unwrap();
        }
        let settings = root.join("settings.json");
        std::fs::write(
            &settings,
            json!({"providerInstances":{
                "primary":{"driver":"codex","config":{"homePath":""},"enabled":true},
                "disabled-history":{"driver":"codex","config":{"homePath":third},"enabled":false},
                "other-client":{"driver":"claude","config":{"homePath":root.join(".claude")}}
            }})
            .to_string(),
        )
        .unwrap();
        let found =
            discover_canonical_homes(&root, Some(&active), std::slice::from_ref(&settings), &[]);
        assert!(found.contains_key(&standard));
        assert!(found.contains_key(&active));
        assert!(found.contains_key(&third));
        assert_eq!(found.len(), 3);
        std::fs::remove_dir_all(root).unwrap();
    }
}
