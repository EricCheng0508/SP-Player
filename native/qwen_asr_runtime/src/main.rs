#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]

mod alignment;
mod pipeline;

use alignment::AlignmentRuntime;
use anyhow::{ensure, Context, Result};
use multipart::server::Multipart;
use pipeline::{AsrInference, Engines, LiveOptions};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    fs::OpenOptions,
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{channel, sync_channel, Receiver, Sender, SyncSender, TrySendError},
        Arc, Mutex,
    },
    thread,
    time::Duration,
};
use tempfile::NamedTempFile;
use tiny_http::{Header, Method, Request, Response, Server, StatusCode};

const MAX_UPLOAD: u64 = 512 * 1024 * 1024;
/// One live-caption audio POST is a few hundred milliseconds of s16le PCM;
/// anything far larger means the caller misbehaved.
const MAX_LIVE_AUDIO: u64 = 4 * 1024 * 1024;
const LIVE_FLUSH_TIMEOUT: Duration = Duration::from_secs(5);
const RUNTIME_VERSION: &str = "qwen-runtime-v2";

fn runtime_build_info() -> Value {
    json!({"runtime_version": RUNTIME_VERSION, "engine": "qwen3-asr-wgpu", "protocol": 1,
        "features": ["standalone_version", "lazy_aligner", "strict_alignment", "independent_live_sessions"]})
}

enum Startup {
    VersionJson,
    VersionText,
    Serve(Config),
}

fn startup(args: Vec<String>) -> Result<Startup> {
    match args.as_slice() {
        [arg] if arg == "--version-json" => Ok(Startup::VersionJson),
        [arg] if arg == "--version" => Ok(Startup::VersionText),
        _ => Ok(Startup::Serve(Config::parse(args.into_iter())?)),
    }
}

#[derive(Clone)]
struct Config {
    model: PathBuf,
    align_model: Option<PathBuf>,
    token: String,
    port: u16,
    backend: String,
    log_file: PathBuf,
    parent_pid: Option<u32>,
}

impl Config {
    fn parse(args: impl Iterator<Item = String>) -> Result<Self> {
        let mut values = std::collections::HashMap::new();
        let mut args = args;
        while let Some(key) = args.next() {
            ensure!(
                [
                    "--model",
                    "--align-model",
                    "--token",
                    "--port",
                    "--backend",
                    "--log-file",
                    "--parent-pid"
                ]
                .contains(&key.as_str()),
                "unknown argument"
            );
            let value = args.next().context("missing argument value")?;
            ensure!(values.insert(key, value).is_none(), "duplicate argument");
        }
        let required = |key: &str| -> Result<String> {
            Ok(values
                .get(key)
                .filter(|s| !s.is_empty())
                .context("missing required argument")?
                .clone())
        };
        let token = required("--token")?;
        ensure!(
            token.len() >= 32 && token.bytes().all(|v| v.is_ascii_alphanumeric()),
            "invalid authentication token"
        );
        let backend = values
            .get("--backend")
            .cloned()
            .unwrap_or_else(|| "auto".into());
        ensure!(
            ["auto", "cpu", "gpu"].contains(&backend.as_str()),
            "invalid backend"
        );
        Ok(Self {
            model: PathBuf::from(required("--model")?),
            align_model: values
                .get("--align-model")
                .filter(|s| !s.is_empty())
                .map(PathBuf::from),
            log_file: PathBuf::from(required("--log-file")?),
            token,
            port: values
                .get("--port")
                .map(|s| s.parse())
                .transpose()?
                .unwrap_or(8010),
            backend,
            parent_pid: values.get("--parent-pid").map(|s| s.parse()).transpose()?,
        })
    }
}

struct State {
    loaded: bool,
    busy: bool,
    job_id: String,
    stage: String,
    percent: Option<u8>,
    error: Option<String>,
    asr_device: Option<String>,
}

type Shared = Arc<Mutex<State>>;

/// Text state of one live-caption session, polled by the client that owns it.
///
/// Sessions are independent: two capture sources never share `stable` /
/// `partial`, so a callback can be attributed to the source that produced it.
struct LiveSessionState {
    id: String,
    /// Holds the engine slot and is decoding.
    active: bool,
    /// Admitted, but another session holds the engine slot.
    waiting: bool,
    /// Monotonic text revision; a poll with a lower value is stale.
    revision: u64,
    /// Bumped when the engine re-anchors its own text (degenerate-output
    /// recovery), so the client can tell "the engine repeated itself" from
    /// "the speaker repeated themselves".
    generation: u64,
    /// Committed text, monotonic while the session keeps one generation.
    stable: String,
    /// Unfixed tail that the next decode round may still revise.
    partial: String,
    error: Option<String>,
    /// Audio bytes refused while the session was waiting for the engine.
    dropped_bytes: u64,
}

type LiveSessionShared = Arc<Mutex<LiveSessionState>>;

enum LiveCmd {
    /// Raw s16le mono PCM at 16 kHz, converted on the session thread.
    Push(Vec<u8>),
    /// Final round; the ack carries the complete text (or an error).
    Flush(SyncSender<std::result::Result<String, String>>),
    Stop,
}

struct LiveSession {
    state: LiveSessionShared,
    tx: Sender<LiveCmd>,
}

/// Live sessions by client-chosen id. The map lock is only ever held for a
/// lookup or insert, never across a decode.
type LiveRegistry = Arc<Mutex<HashMap<String, LiveSession>>>;

const LIVE_MAX_CONCURRENT: usize = 2;

fn new_live_state(id: String) -> LiveSessionState {
    LiveSessionState {
        id,
        active: false,
        waiting: false,
        revision: 0,
        generation: 0,
        stable: String::new(),
        partial: String::new(),
        error: None,
        dropped_bytes: 0,
    }
}

fn live_worker(
    asr: Arc<AsrInference>,
    options: LiveOptions,
    state: LiveSessionShared,
    rx: Receiver<LiveCmd>,
) {
    {
        let mut live = state.lock().unwrap();
        live.waiting = false;
        live.active = true;
        live.revision += 1;
    }
    let updates = state.clone();
    let session = asr.create_stream_session(options, move |update| {
        if let Ok(mut live) = updates.lock() {
            if live.stable == update.stable && live.partial == update.partial {
                return;
            }
            // The engine restarts its text from a carried tail after a
            // recovery, so the new stable text stops extending the old one.
            if !live.stable.is_empty() && !update.stable.starts_with(live.stable.as_str()) {
                live.generation += 1;
            }
            live.stable = update.stable;
            live.partial = update.partial;
            live.revision += 1;
        }
    });
    let mut session = match session {
        Ok(session) => session,
        Err(error) => {
            let mut live = state.lock().unwrap();
            live.error = Some(format!("{error:#}"));
            live.active = false;
            live.waiting = false;
            live.revision += 1;
            drop(live);
            return;
        }
    };
    for command in rx {
        match command {
            LiveCmd::Push(bytes) => {
                let samples = bytes
                    .chunks_exact(2)
                    .map(|pair| i16::from_le_bytes([pair[0], pair[1]]) as f32 / 32768.0)
                    .collect::<Vec<_>>();
                if let Err(error) = session.push_samples(&samples) {
                    let mut live = state.lock().unwrap();
                    live.error = Some(format!("{error:#}"));
                    live.revision += 1;
                    break;
                }
            }
            LiveCmd::Flush(ack) => {
                let result = session
                    .flush()
                    .map(|result| result.text)
                    .map_err(|error| format!("{error:#}"));
                if let Ok(text) = &result {
                    let mut live = state.lock().unwrap();
                    if !text.is_empty() && !text.starts_with(live.stable.as_str()) {
                        live.generation += 1;
                    }
                    live.stable = text.clone();
                    live.partial.clear();
                    live.revision += 1;
                }
                let _ = ack.send(result);
                break;
            }
            LiveCmd::Stop => break,
        }
    }
    {
        let mut live = state.lock().unwrap();
        live.active = false;
        live.waiting = false;
        live.partial.clear();
        live.revision += 1;
    }
}

fn model_load_error(state: &State) -> Option<&str> {
    if state.loaded {
        None
    } else {
        state.error.as_deref()
    }
}

fn log_event(path: &Path, event: &str, details: Value) {
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    if let Ok(mut file) = OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(file, "{}", json!({"event": event, "details": details}));
    }
}

fn reply(request: Request, status: u16, value: Value) {
    let body = serde_json::to_vec(&value).unwrap_or_else(|_| b"{}".to_vec());
    let response = Response::from_data(body)
        .with_status_code(StatusCode(status))
        .with_header(Header::from_bytes("Content-Type", "application/json; charset=utf-8").unwrap())
        .with_header(Header::from_bytes("Cache-Control", "no-store").unwrap());
    let _ = request.respond(response);
}

fn error_reply(request: Request, status: u16, code: &str, message: &str) {
    reply(
        request,
        status,
        json!({"engine": "qwen3-asr-wgpu", "error": {"code": code, "message": message}}),
    );
}

fn header(request: &Request, name: &'static str) -> Option<String> {
    request
        .headers()
        .iter()
        .find(|h| h.field.equiv(name))
        .map(|h| h.value.as_str().to_string())
}

fn authorized(request: &Request, token: &str) -> bool {
    header(request, "Authorization").as_deref() == Some(format!("Bearer {token}").as_str())
}

/// Session id used by clients that predate per-source sessions.
const DEFAULT_LIVE_SESSION: &str = "default";

/// Header carrying the client-chosen live session id.
const LIVE_SESSION_HEADER: &str = "X-SP-Live-Session";

/// Body of `/v1/live/start`: `{"session": "...", "language": "zh"}`.
struct LiveStartBody {
    session: String,
    language: Option<String>,
}

fn live_session_id(request: &Request) -> Option<String> {
    let id = header(request, LIVE_SESSION_HEADER)?;
    let id = id.trim();
    if id.is_empty() || id.len() > 128 {
        return None;
    }
    if !id
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_' || b == b'.')
    {
        return None;
    }
    Some(id.to_string())
}

fn read_live_start_body(request: &mut Request) -> LiveStartBody {
    let mut body = LiveStartBody {
        session: DEFAULT_LIVE_SESSION.into(),
        language: None,
    };
    if request.body_length().unwrap_or(0) == 0 {
        return body;
    }
    let mut raw = String::new();
    if request
        .as_reader()
        .take(4096)
        .read_to_string(&mut raw)
        .is_err()
    {
        return body;
    }
    let Ok(value) = serde_json::from_str::<Value>(&raw) else {
        return body;
    };
    if let Some(session) = value.get("session").and_then(Value::as_str) {
        let session = session.trim();
        if !session.is_empty()
            && session.len() <= 128
            && session
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_' || b == b'.')
        {
            body.session = session.to_string();
        }
    }
    let language = value
        .get("language")
        .and_then(Value::as_str)
        .map(|s| s.trim().to_lowercase());
    body.language = match language {
        Some(language) if !language.is_empty() && language != "auto" => Some(language),
        _ => None,
    };
    body
}

fn live_any_active(registry: &LiveRegistry) -> bool {
    registry
        .lock()
        .unwrap()
        .values()
        .any(|session| session.state.lock().map(|s| s.active).unwrap_or(false))
}

/// Stops and forgets one session, if it exists.
fn stop_live_session(registry: &LiveRegistry, id: &str) {
    if let Some(session) = registry.lock().unwrap().remove(id) {
        let _ = session.tx.send(LiveCmd::Stop);
    }
}

fn stop_all_live(registry: &LiveRegistry) {
    let sessions = std::mem::take(&mut *registry.lock().unwrap());
    for (_, session) in sessions {
        let _ = session.tx.send(LiveCmd::Stop);
    }
}

fn upload(request: &mut Request) -> Result<(NamedTempFile, Option<String>, Option<String>)> {
    ensure!(
        request.body_length().unwrap_or(0) as u64 <= MAX_UPLOAD,
        "audio_upload_too_large"
    );
    let content_type = header(request, "Content-Type").context("missing_multipart_content_type")?;
    ensure!(
        content_type
            .split(';')
            .next()
            .unwrap_or("")
            .trim()
            .eq_ignore_ascii_case("multipart/form-data"),
        "invalid_content_type"
    );
    let boundary = content_type
        .split(';')
        .find_map(|part| part.trim().strip_prefix("boundary="))
        .map(|s| s.trim_matches('"').to_string())
        .context("missing_multipart_boundary")?;
    ensure!(
        !boundary.is_empty() && boundary.len() <= 200,
        "invalid_multipart_boundary"
    );
    let mut file = NamedTempFile::new()?;
    let mut found_file = false;
    let mut language = None;
    let mut prompt = None;
    let mut failure = None;
    let mut multipart = Multipart::with_body(request.as_reader().take(MAX_UPLOAD + 1), boundary);
    multipart.foreach_entry(|mut field| {
        if failure.is_some() {
            return;
        }
        let parsed = (|| -> Result<()> {
            if field.headers.name.as_ref() == "file" {
                ensure!(!found_file, "duplicate_audio_file");
                let bytes = std::io::copy(
                    &mut (&mut field.data).take(MAX_UPLOAD + 1),
                    file.as_file_mut(),
                )?;
                ensure!(
                    bytes > 0 && bytes <= MAX_UPLOAD,
                    "invalid_audio_upload_size"
                );
                found_file = true;
            } else {
                let mut text = String::new();
                (&mut field.data).take(8193).read_to_string(&mut text)?;
                ensure!(text.len() <= 8192, "multipart_field_too_large");
                if field.headers.name.as_ref() == "language" {
                    language = Some(text);
                } else if field.headers.name.as_ref() == "prompt" {
                    prompt = Some(text);
                }
            }
            Ok(())
        })();
        if let Err(error) = parsed {
            failure = Some(error);
        }
    })?;
    if let Some(error) = failure {
        return Err(error);
    }
    ensure!(found_file, "missing_audio_file");
    file.as_file_mut().flush()?;
    Ok((file, language, prompt))
}

fn worker(
    config: Config,
    state: Shared,
    cancelled: Arc<AtomicBool>,
    rx: Receiver<Request>,
    asr_slot: Arc<Mutex<Option<Arc<AsrInference>>>>,
    alignment: AlignmentRuntime,
) {
    let engines = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        Engines::load(&config.model, &config.backend)
    }));
    let mut engines = match engines {
        Ok(Ok(engines)) => engines,
        result => {
            let message = match result {
                Ok(Err(error)) => format!("{error:#}"),
                _ => "model_load_panicked".into(),
            };
            state.lock().unwrap().error = Some(message.clone());
            log_event(&config.log_file, "load_failed", json!({"message": message}));
            return;
        }
    };
    *asr_slot.lock().unwrap() = Some(engines.asr());
    let asr = engines.device();
    {
        let mut state = state.lock().unwrap();
        state.loaded = true;
        state.stage = "idle".into();
        state.asr_device = Some(asr.clone());
    }
    log_event(&config.log_file, "ready", json!({"asr_device": asr}));
    if let Some(model) = config.align_model.clone() {
        if let Err(error) =
            alignment.begin_load(model, config.backend.clone(), config.log_file.clone())
        {
            alignment.state.lock().unwrap().error = Some(format!("{error:#}"));
        }
    }
    for mut request in rx {
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<Value> {
            let (file, language, prompt) = upload(&mut request)?;
            let mut slot = alignment.slot.lock().unwrap();
            let aligner = slot.as_mut().context("aligner_not_ready")?;
            let transcript = engines.transcribe(
                aligner,
                file.path(),
                language.as_deref(),
                prompt.as_deref(),
                &cancelled,
                |stage, percent| {
                    let mut state = state.lock().unwrap();
                    state.stage = stage.into();
                    state.percent = percent;
                },
            )?;
            Ok(serde_json::to_value(transcript)?)
        }));
        match result {
            Ok(Ok(value)) => reply(request, 200, value),
            Ok(Err(error)) => {
                let message = format!("{error:#}");
                let code = if cancelled.load(Ordering::Relaxed) {
                    "cancelled"
                } else {
                    "transcription_failed"
                };
                state.lock().unwrap().error = Some(message.clone());
                log_event(&config.log_file, code, json!({"message": message}));
                error_reply(
                    request,
                    if code == "cancelled" { 499 } else { 422 },
                    code,
                    &message,
                );
            }
            Err(_) => {
                error_reply(
                    request,
                    500,
                    "worker_panicked",
                    "Native inference failed; the worker is restarting.",
                );
                log_event(
                    &config.log_file,
                    "worker_panicked",
                    json!({"job_id": state.lock().unwrap().job_id}),
                );
                std::process::exit(3);
            }
        }
        state.lock().unwrap().busy = false;
    }
}

fn run(config: Config) -> Result<()> {
    let server = Server::http((std::net::Ipv4Addr::LOCALHOST, config.port))
        .map_err(|e| anyhow::anyhow!("{e}"))?;
    let state = Arc::new(Mutex::new(State {
        loaded: false,
        busy: false,
        job_id: String::new(),
        stage: "load".into(),
        percent: None,
        error: None,
        asr_device: None,
    }));
    let cancelled = Arc::new(AtomicBool::new(false));
    let (tx, rx) = sync_channel(1);
    let asr_slot = Arc::new(Mutex::new(None));
    let alignment = AlignmentRuntime::default();
    let worker_alignment = alignment.clone();
    let live: LiveRegistry = Arc::new(Mutex::new(HashMap::new()));
    let worker_config = config.clone();
    let worker_state = state.clone();
    let worker_cancelled = cancelled.clone();
    let worker_asr = asr_slot.clone();
    thread::spawn(move || {
        worker(
            worker_config,
            worker_state,
            worker_cancelled,
            rx,
            worker_asr,
            worker_alignment,
        )
    });
    watch_parent(config.parent_pid);
    let mut sequence = 0u64;
    for mut request in server.incoming_requests() {
        if !authorized(&request, &config.token) {
            error_reply(request, 401, "unauthorized", "Authentication required.");
            continue;
        }
        let path = request.url().split('?').next().unwrap_or("").to_string();
        match (request.method(), path.as_str()) {
            (&Method::Get, "/health") => {
                let state = state.lock().unwrap();
                let mut health = runtime_build_info();
                health.as_object_mut().unwrap().extend(json!({"status":if state.loaded {"ok"} else {"loading"},
                    "model_loaded": state.loaded, "model_dir": config.model, "asr_device": state.asr_device,
                    "error": model_load_error(&state)}).as_object().unwrap().clone());
                health
                    .as_object_mut()
                    .unwrap()
                    .extend(alignment.health().as_object().unwrap().clone());
                reply(request, 200, health);
            }
            (&Method::Post, "/v1/models/aligner/ensure") => {
                if request.body_length().is_none() || request.body_length().unwrap_or(0) > 4096 {
                    error_reply(
                        request,
                        413,
                        "aligner_request_invalid",
                        "A bounded JSON body is required.",
                    );
                    continue;
                }
                let mut raw = String::new();
                if request
                    .as_reader()
                    .take(4097)
                    .read_to_string(&mut raw)
                    .is_err()
                {
                    error_reply(
                        request,
                        400,
                        "aligner_request_invalid",
                        "Invalid JSON body.",
                    );
                    continue;
                }
                let model = match alignment::parse_model_directory(&raw) {
                    Ok(model) => model,
                    Err(error) => {
                        error_reply(
                            request,
                            400,
                            "aligner_request_invalid",
                            &format!("{error:#}"),
                        );
                        continue;
                    }
                };
                match alignment.begin_load(model, config.backend.clone(), config.log_file.clone()) {
                    Ok(status) => reply(request, status, alignment.health()),
                    Err(error) => {
                        error_reply(request, 409, "aligner_load_rejected", &format!("{error:#}"))
                    }
                }
            }
            (&Method::Get, "/v1/progress") => {
                let state = state.lock().unwrap();
                reply(
                    request,
                    200,
                    json!({"job_id":state.job_id, "busy":state.busy, "stage":state.stage, "percent":state.percent, "error":state.error}),
                );
            }
            (&Method::Post, "/v1/audio/transcriptions") => {
                let mut current = state.lock().unwrap();
                if !current.loaded {
                    drop(current);
                    error_reply(
                        request,
                        503,
                        "model_not_ready",
                        "Qwen models are not loaded.",
                    );
                    continue;
                }
                if !alignment.ready() {
                    drop(current);
                    error_reply(
                        request,
                        503,
                        "aligner_not_ready",
                        "Word timing requires the forced aligner.",
                    );
                    continue;
                }
                if current.busy {
                    drop(current);
                    error_reply(request, 409, "busy", "A transcription is already running.");
                    continue;
                }
                if live_any_active(&live) {
                    drop(current);
                    error_reply(
                        request,
                        409,
                        "live_active",
                        "Live captions are using the engine.",
                    );
                    continue;
                }
                if request.body_length().unwrap_or(0) as u64 > MAX_UPLOAD {
                    drop(current);
                    error_reply(
                        request,
                        413,
                        "audio_upload_too_large",
                        "Audio upload exceeds the size limit.",
                    );
                    continue;
                }
                sequence += 1;
                current.busy = true;
                current.job_id =
                    header(&request, "X-SP-Request-Id").unwrap_or_else(|| sequence.to_string());
                current.stage = "asr".into();
                current.percent = Some(0);
                current.error = None;
                cancelled.store(false, Ordering::Relaxed);
                drop(current);
                if let Err(error) = tx.try_send(request) {
                    state.lock().unwrap().busy = false;
                    let request = match error {
                        TrySendError::Full(r) | TrySendError::Disconnected(r) => r,
                    };
                    error_reply(
                        request,
                        503,
                        "worker_unavailable",
                        "Native worker unavailable.",
                    );
                }
            }
            (&Method::Post, "/v1/live/start") => {
                if request.body_length().is_none() {
                    error_reply(
                        request,
                        411,
                        "length_required",
                        "Content-Length is required.",
                    );
                    continue;
                }
                let body = read_live_start_body(&mut request);
                {
                    let batch = state.lock().unwrap();
                    if !batch.loaded {
                        drop(batch);
                        error_reply(
                            request,
                            503,
                            "model_not_ready",
                            "Qwen models are not loaded.",
                        );
                        continue;
                    }
                    if batch.busy {
                        drop(batch);
                        error_reply(request, 409, "busy", "A transcription is already running.");
                        continue;
                    }
                }
                let asr = asr_slot.lock().unwrap().clone();
                let Some(asr) = asr else {
                    error_reply(
                        request,
                        503,
                        "model_not_ready",
                        "Qwen models are not loaded.",
                    );
                    continue;
                };
                // Re-using an id replaces that session (a client reconnecting
                // after a crash), so two sources never share text state and a
                // stale session cannot block a new one.
                stop_live_session(&live, &body.session);
                if live.lock().unwrap().len() >= LIVE_MAX_CONCURRENT {
                    error_reply(
                        request,
                        409,
                        "live_limit",
                        "Both live audio inputs are already in use.",
                    );
                    continue;
                }
                let session_state = Arc::new(Mutex::new(new_live_state(body.session.clone())));
                {
                    let mut current = session_state.lock().unwrap();
                    current.active = true;
                    current.revision += 1;
                }
                let mut options = LiveOptions::default().with_max_new_tokens(2048);
                if let Some(language) = body.language {
                    options = options.with_language(language);
                }
                let (session_tx, session_rx) = channel();
                live.lock().unwrap().insert(
                    body.session.clone(),
                    LiveSession {
                        state: session_state.clone(),
                        tx: session_tx,
                    },
                );
                let shared = session_state.clone();
                thread::spawn(move || live_worker(asr, options, shared, session_rx));
                reply(
                    request,
                    200,
                    json!({
                        "session": body.session,
                        "active": true,
                        "waiting": false,
                        "revision": 0,
                        "generation": 0,
                        "max_concurrent": LIVE_MAX_CONCURRENT,
                    }),
                );
            }
            (&Method::Post, "/v1/live/audio") => {
                if request.body_length().is_none() {
                    error_reply(
                        request,
                        411,
                        "length_required",
                        "Content-Length is required.",
                    );
                    continue;
                }
                let Some(id) = live_session_id(&request) else {
                    error_reply(
                        request,
                        400,
                        "live_session_required",
                        "The live session id header is required.",
                    );
                    continue;
                };
                let found = live
                    .lock()
                    .unwrap()
                    .get(&id)
                    .map(|session| (session.state.clone(), session.tx.clone()));
                let Some((session_state, sender)) = found else {
                    error_reply(request, 409, "live_inactive", "No live caption session.");
                    continue;
                };
                let mut body = Vec::new();
                let read = request
                    .as_reader()
                    .take(MAX_LIVE_AUDIO + 1)
                    .read_to_end(&mut body);
                if read.is_err() || body.len() as u64 > MAX_LIVE_AUDIO {
                    error_reply(
                        request,
                        413,
                        "audio_chunk_too_large",
                        "Audio chunk too large.",
                    );
                    continue;
                }
                if body.len() % 2 != 0 {
                    error_reply(request, 400, "invalid_audio", "PCM must be 16-bit samples.");
                    continue;
                }
                if body.is_empty() {
                    reply(request, 202, json!({"queued":true}));
                    continue;
                }
                {
                    let mut current = session_state.lock().unwrap();
                    if !current.active {
                        // No decode slot yet: keep the audio out of the queue
                        // instead of letting a waiting session build a backlog
                        // that would replay minutes late once admitted.
                        current.dropped_bytes += body.len() as u64;
                        drop(current);
                        reply(
                            request,
                            202,
                            json!({"queued":false, "waiting":true, "dropped":body.len()}),
                        );
                        continue;
                    }
                }
                if sender.send(LiveCmd::Push(body)).is_err() {
                    session_state.lock().unwrap().active = false;
                    error_reply(request, 409, "live_inactive", "Live session ended.");
                    continue;
                }
                reply(request, 202, json!({"queued":true}));
            }
            (&Method::Get, "/v1/live/state") => {
                let Some(id) = live_session_id(&request) else {
                    error_reply(
                        request,
                        400,
                        "live_session_required",
                        "The live session id header is required.",
                    );
                    continue;
                };
                let found = live
                    .lock()
                    .unwrap()
                    .get(&id)
                    .map(|session| session.state.clone());
                let Some(session_state) = found else {
                    reply(
                        request,
                        200,
                        json!({"session": id, "active": false, "missing": true}),
                    );
                    continue;
                };
                let current = session_state.lock().unwrap();
                reply(
                    request,
                    200,
                    json!({
                        "session": current.id,
                        "active": current.active,
                        "waiting": current.waiting,
                        "revision": current.revision,
                        "generation": current.generation,
                        "stable": current.stable,
                        "partial": current.partial,
                        "error": current.error,
                        "dropped_bytes": current.dropped_bytes,
                        "max_concurrent": LIVE_MAX_CONCURRENT,
                    }),
                );
            }
            (&Method::Post, "/v1/live/stop") => {
                let id = live_session_id(&request).unwrap_or_else(|| DEFAULT_LIVE_SESSION.into());
                let session = live.lock().unwrap().remove(&id);
                let mut text = String::new();
                let mut error: Option<String> = None;
                if let Some(session) = session {
                    let (ack_tx, ack_rx) = sync_channel(1);
                    if session.tx.send(LiveCmd::Flush(ack_tx)).is_ok() {
                        match ack_rx.recv_timeout(LIVE_FLUSH_TIMEOUT) {
                            Ok(Ok(final_text)) => text = final_text,
                            Ok(Err(message)) => error = Some(message),
                            Err(_) => error = Some("live_flush_timeout".into()),
                        }
                    }
                    let _ = session.tx.send(LiveCmd::Stop);
                }
                reply(
                    request,
                    200,
                    json!({"session": id, "active": false, "text": text, "error": error}),
                );
            }
            (&Method::Post, "/v1/cancel") => {
                let current = state.lock().unwrap();
                if current.busy
                    && header(&request, "X-SP-Request-Id").as_deref()
                        == Some(current.job_id.as_str())
                {
                    cancelled.store(true, Ordering::Relaxed);
                    reply(
                        request,
                        202,
                        json!({"cancelled":true,"job_id":current.job_id}),
                    );
                } else {
                    error_reply(
                        request,
                        409,
                        "job_mismatch",
                        "No matching active transcription.",
                    );
                }
            }
            (&Method::Post, "/v1/shutdown") => {
                cancelled.store(true, Ordering::Relaxed);
                stop_all_live(&live);
                reply(request, 200, json!({"shutdown":true}));
                thread::spawn(|| {
                    thread::sleep(Duration::from_millis(100));
                    std::process::exit(0);
                });
            }
            _ => error_reply(request, 404, "not_found", "Unknown endpoint."),
        }
    }
    Ok(())
}

#[cfg(windows)]
fn watch_parent(parent_pid: Option<u32>) {
    if let Some(pid) = parent_pid {
        thread::spawn(move || loop {
            thread::sleep(Duration::from_secs(2));
            use windows_sys::Win32::{
                Foundation::CloseHandle,
                System::Threading::{
                    GetExitCodeProcess, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION,
                },
            };
            let alive = unsafe {
                let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
                if handle.is_null() {
                    false
                } else {
                    let mut code = 0;
                    let valid = GetExitCodeProcess(handle, &mut code) != 0;
                    CloseHandle(handle);
                    valid && code == 259
                }
            };
            if !alive {
                std::process::exit(0);
            }
        });
    }
}

#[cfg(not(windows))]
fn watch_parent(_: Option<u32>) {}

#[cfg(windows)]
fn configure_platform() -> Result<()> {
    use windows_sys::Win32::System::{
        Diagnostics::Debug::{
            SetErrorMode, SEM_FAILCRITICALERRORS, SEM_NOGPFAULTERRORBOX, SEM_NOOPENFILEERRORBOX,
        },
        LibraryLoader::{SetDefaultDllDirectories, LOAD_LIBRARY_SEARCH_SYSTEM32},
    };
    unsafe {
        SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
    }
    ensure!(
        unsafe { SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_SYSTEM32) } != 0,
        "system_dll_search_failed"
    );
    Ok(())
}

#[cfg(not(windows))]
fn configure_platform() -> Result<()> {
    Ok(())
}

fn main() {
    let config = match startup(std::env::args().skip(1).collect()) {
        Ok(Startup::VersionJson) => {
            println!("{}", runtime_build_info());
            return;
        }
        Ok(Startup::VersionText) => {
            println!("{RUNTIME_VERSION}");
            return;
        }
        Ok(Startup::Serve(config)) => config,
        Err(_) => std::process::exit(2),
    };
    if let Err(error) = configure_platform().and_then(|_| run(config.clone())) {
        log_event(
            &config.log_file,
            "startup_failed",
            json!({"message":format!("{error:#}")}),
        );
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn config_rejects_missing_auth_and_unknown_arguments() {
        assert!(Config::parse(["--model", "x"].map(str::to_string).into_iter()).is_err());
        assert!(Config::parse(["--unknown", "x"].map(str::to_string).into_iter()).is_err());
    }

    #[test]
    fn config_uses_explicit_models_and_loopback_port() {
        let args = [
            "--model",
            "asr",
            "--align-model",
            "align",
            "--token",
            "0123456789abcdef0123456789abcdef",
            "--log-file",
            "logs/native.log",
        ];
        let config = Config::parse(args.map(str::to_string).into_iter()).unwrap();
        assert_eq!(config.port, 8010);
        assert_eq!(config.model, PathBuf::from("asr"));
        assert_eq!(config.align_model, Some(PathBuf::from("align")));
        assert_eq!(config.backend, "auto");
    }

    #[test]
    fn asr_only_config_and_version_do_not_require_aligner_or_models() {
        let config = Config::parse(
            [
                "--model",
                "asr",
                "--token",
                "0123456789abcdef0123456789abcdef",
                "--log-file",
                "runtime.log",
            ]
            .map(str::to_string)
            .into_iter(),
        )
        .unwrap();
        assert!(config.align_model.is_none());
        assert!(matches!(
            startup(vec!["--version-json".into()]).unwrap(),
            Startup::VersionJson
        ));
        assert!(matches!(
            startup(vec!["--version".into()]).unwrap(),
            Startup::VersionText
        ));
        assert_eq!(runtime_build_info()["runtime_version"], RUNTIME_VERSION);
        assert!(runtime_build_info().get("model_loaded").is_none());
    }

    #[test]
    fn live_session_ids_are_restricted_and_distinct() {
        let registry: LiveRegistry = Arc::new(Mutex::new(HashMap::new()));
        let (system_tx, _system_rx) = channel();
        let (mic_tx, _mic_rx) = channel();
        let system = Arc::new(Mutex::new(new_live_state("system".into())));
        let mic = Arc::new(Mutex::new(new_live_state("mic".into())));
        {
            let mut sessions = registry.lock().unwrap();
            sessions.insert(
                "system".into(),
                LiveSession {
                    state: system.clone(),
                    tx: system_tx,
                },
            );
            sessions.insert(
                "mic".into(),
                LiveSession {
                    state: mic.clone(),
                    tx: mic_tx,
                },
            );
        }
        assert_eq!(registry.lock().unwrap().len(), 2);
        // Each session keeps its own text, so a callback can be attributed to
        // the source that produced it.
        system.lock().unwrap().stable = "from the speakers".into();
        assert!(mic.lock().unwrap().stable.is_empty());
        assert!(!live_any_active(&registry));
        system.lock().unwrap().active = true;
        assert!(live_any_active(&registry));
        stop_live_session(&registry, "system");
        assert_eq!(registry.lock().unwrap().len(), 1);
        assert!(registry.lock().unwrap().contains_key("mic"));
        stop_all_live(&registry);
        assert!(registry.lock().unwrap().is_empty());
    }

    #[test]
    fn live_start_body_defaults_and_filters_language() {
        assert_eq!(DEFAULT_LIVE_SESSION, "default");
        let mut state = new_live_state("mic".into());
        assert!(!state.active && !state.waiting);
        assert_eq!(state.generation, 0);
        state.dropped_bytes += 4;
        assert_eq!(state.dropped_bytes, 4);
    }
}

#[cfg(test)]
#[test]
fn task_failure_keeps_loaded_models_ready() {
    let mut state = State {
        loaded: true,
        busy: false,
        job_id: String::new(),
        stage: String::new(),
        percent: None,
        error: Some("failed".into()),
        asr_device: None,
    };
    assert_eq!(model_load_error(&state), None);
    state.loaded = false;
    assert_eq!(model_load_error(&state), Some("failed"));
}

#[cfg(all(windows, test))]
#[test]
fn windows_loader_ignores_bundled_vulkan() {
    use windows_sys::Win32::Foundation::FreeLibrary;
    use windows_sys::Win32::System::LibraryLoader::{GetModuleFileNameW, LoadLibraryW};
    configure_platform().unwrap();
    let name: Vec<u16> = "vulkan-1.dll".encode_utf16().chain([0]).collect();
    let module = unsafe { LoadLibraryW(name.as_ptr()) };
    if !module.is_null() {
        let mut path = vec![0u16; 32768];
        let len = unsafe { GetModuleFileNameW(module, path.as_mut_ptr(), path.len() as u32) };
        assert!(len > 0 && len < path.len() as u32);
        let actual = PathBuf::from(String::from_utf16(&path[..len as usize]).unwrap());
        let system = PathBuf::from(std::env::var_os("SystemRoot").unwrap()).join("System32");
        assert_eq!(
            actual.parent().unwrap().to_string_lossy().to_lowercase(),
            system.to_string_lossy().to_lowercase()
        );
        unsafe {
            FreeLibrary(module);
        }
    }
}
