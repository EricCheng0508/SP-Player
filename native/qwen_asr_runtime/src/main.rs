#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]

mod pipeline;

use anyhow::{ensure, Context, Result};
use multipart::server::Multipart;
use pipeline::{AsrInference, Engines, LiveOptions};
use serde_json::{json, Value};
use std::{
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

#[derive(Clone)]
struct Config {
    model: PathBuf,
    align_model: PathBuf,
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
            align_model: PathBuf::from(required("--align-model")?),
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
    aligner_device: Option<String>,
}

type Shared = Arc<Mutex<State>>;

/// Text state of the single live-caption session, polled by the client.
struct LiveState {
    active: bool,
    revision: u64,
    /// Committed text, monotonic while the session lives.
    stable: String,
    /// Unfixed tail that the next decode round may still revise.
    partial: String,
    error: Option<String>,
}

type LiveShared = Arc<Mutex<LiveState>>;

enum LiveCmd {
    /// Raw s16le mono PCM at 16 kHz, converted on the session thread.
    Push(Vec<u8>),
    /// Final round; the ack carries the complete text (or an error).
    Flush(SyncSender<std::result::Result<String, String>>),
    Stop,
}

type LiveSender = Arc<Mutex<Option<Sender<LiveCmd>>>>;

/// Owns the streaming session (and therefore the engine lock) on its own
/// thread, because `AsrStreamSession` is `!Send`.
fn live_worker(
    asr: Arc<AsrInference>,
    options: LiveOptions,
    live: LiveShared,
    rx: Receiver<LiveCmd>,
) {
    let updates = live.clone();
    let session = asr.create_stream_session(options, move |update| {
        if let Ok(mut live) = updates.lock() {
            if live.stable != update.stable || live.partial != update.partial {
                live.stable = update.stable;
                live.partial = update.partial;
                live.revision += 1;
            }
        }
    });
    let mut session = match session {
        Ok(session) => session,
        Err(error) => {
            let mut live = live.lock().unwrap();
            live.error = Some(format!("{error:#}"));
            live.active = false;
            live.revision += 1;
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
                    let mut live = live.lock().unwrap();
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
                    let mut live = live.lock().unwrap();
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
    let mut live = live.lock().unwrap();
    live.active = false;
    live.partial.clear();
    live.revision += 1;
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

/// Optional `{"language": "zh"}` body for `/v1/live/start`.
fn read_live_language(request: &mut Request) -> Option<String> {
    if request.body_length().unwrap_or(0) == 0 {
        return None;
    }
    let mut body = String::new();
    if request
        .as_reader()
        .take(4096)
        .read_to_string(&mut body)
        .is_err()
    {
        return None;
    }
    let value: Value = serde_json::from_str(&body).ok()?;
    let language = value.get("language")?.as_str()?.trim().to_lowercase();
    if language.is_empty() || language == "auto" {
        None
    } else {
        Some(language)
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
) {
    let engines = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        Engines::load(&config.model, &config.align_model, &config.backend)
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
    let (asr, aligner) = engines.devices();
    {
        let mut state = state.lock().unwrap();
        state.loaded = true;
        state.stage = "idle".into();
        state.asr_device = Some(asr.clone());
        state.aligner_device = Some(aligner.clone());
    }
    log_event(
        &config.log_file,
        "ready",
        json!({"asr_device": asr, "aligner_device": aligner}),
    );
    for mut request in rx {
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<Value> {
            let (file, language, prompt) = upload(&mut request)?;
            let transcript = engines.transcribe(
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
        aligner_device: None,
    }));
    let cancelled = Arc::new(AtomicBool::new(false));
    let (tx, rx) = sync_channel(1);
    let asr_slot = Arc::new(Mutex::new(None));
    let live = Arc::new(Mutex::new(LiveState {
        active: false,
        revision: 0,
        stable: String::new(),
        partial: String::new(),
        error: None,
    }));
    let live_tx: LiveSender = Arc::new(Mutex::new(None));
    let worker_config = config.clone();
    let worker_state = state.clone();
    let worker_cancelled = cancelled.clone();
    let worker_asr = asr_slot.clone();
    thread::spawn(move || {
        worker(worker_config, worker_state, worker_cancelled, rx, worker_asr)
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
                reply(
                    request,
                    200,
                    json!({"engine":"qwen3-asr-wgpu", "protocol":1, "status":if state.loaded {"ok"} else {"loading"}, "model_loaded":state.loaded, "aligner_loaded":state.loaded, "model_dir":config.model, "aligner_dir":config.align_model, "asr_device":state.asr_device, "aligner_device":state.aligner_device, "error":model_load_error(&state)}),
                );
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
                if current.busy {
                    drop(current);
                    error_reply(request, 409, "busy", "A transcription is already running.");
                    continue;
                }
                if live.lock().unwrap().active {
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
                let language = read_live_language(&mut request);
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
                {
                    let mut current = live.lock().unwrap();
                    if current.active {
                        drop(current);
                        error_reply(request, 409, "live_active", "Live captions are already running.");
                        continue;
                    }
                    current.active = true;
                    current.stable.clear();
                    current.partial.clear();
                    current.error = None;
                    current.revision += 1;
                }
                let asr = asr_slot.lock().unwrap().clone();
                let Some(asr) = asr else {
                    live.lock().unwrap().active = false;
                    error_reply(
                        request,
                        503,
                        "model_not_ready",
                        "Qwen models are not loaded.",
                    );
                    continue;
                };
                let mut options = LiveOptions::default().with_max_new_tokens(2048);
                if let Some(language) = language {
                    options = options.with_language(language);
                }
                let (live_tx_new, live_rx) = channel();
                let shared = live.clone();
                thread::spawn(move || live_worker(asr, options, shared, live_rx));
                *live_tx.lock().unwrap() = Some(live_tx_new);
                reply(request, 200, json!({"active":true}));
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
                let sender = {
                    let current = live.lock().unwrap();
                    if !current.active {
                        drop(current);
                        error_reply(request, 409, "live_inactive", "No live caption session.");
                        continue;
                    }
                    live_tx.lock().unwrap().clone()
                };
                let Some(sender) = sender else {
                    error_reply(request, 409, "live_inactive", "No live caption session.");
                    continue;
                };
                let mut body = Vec::new();
                let read = request
                    .as_reader()
                    .take(MAX_LIVE_AUDIO + 1)
                    .read_to_end(&mut body);
                if read.is_err() || body.len() as u64 > MAX_LIVE_AUDIO {
                    error_reply(request, 413, "audio_chunk_too_large", "Audio chunk too large.");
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
                if sender.send(LiveCmd::Push(body)).is_err() {
                    live.lock().unwrap().active = false;
                    error_reply(request, 409, "live_inactive", "Live session ended.");
                    continue;
                }
                reply(request, 202, json!({"queued":true}));
            }
            (&Method::Get, "/v1/live/state") => {
                let current = live.lock().unwrap();
                reply(
                    request,
                    200,
                    json!({
                        "active": current.active,
                        "revision": current.revision,
                        "stable": current.stable,
                        "partial": current.partial,
                        "error": current.error,
                    }),
                );
            }
            (&Method::Post, "/v1/live/stop") => {
                let sender = live_tx.lock().unwrap().take();
                let mut text = String::new();
                let mut error: Option<String> = None;
                if let Some(sender) = sender {
                    let (ack_tx, ack_rx) = sync_channel(1);
                    if sender.send(LiveCmd::Flush(ack_tx)).is_ok() {
                        match ack_rx.recv_timeout(LIVE_FLUSH_TIMEOUT) {
                            Ok(Ok(final_text)) => text = final_text,
                            Ok(Err(message)) => error = Some(message),
                            Err(_) => error = Some("live_flush_timeout".into()),
                        }
                    }
                    let _ = sender.send(LiveCmd::Stop);
                }
                {
                    let mut current = live.lock().unwrap();
                    if !text.is_empty() {
                        current.stable = text.clone();
                    }
                    current.partial.clear();
                    current.active = false;
                    current.revision += 1;
                }
                reply(
                    request,
                    200,
                    json!({"active":false, "text":text, "error":error}),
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
                if let Some(sender) = live_tx.lock().unwrap().take() {
                    let _ = sender.send(LiveCmd::Stop);
                }
                live.lock().unwrap().active = false;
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
    let config = match Config::parse(std::env::args().skip(1)) {
        Ok(config) => config,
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
        assert_eq!(config.align_model, PathBuf::from("align"));
        assert_eq!(config.backend, "auto");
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
        aligner_device: None,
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
