use anyhow::{ensure, Result};
use qwen3_aligner_wgpu::align_inference::Aligner;
use serde_json::{json, Value};
use std::{
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    thread,
};

#[derive(Default)]
pub struct AlignmentState {
    pub model: Option<PathBuf>,
    pub loaded: bool,
    pub loading: bool,
    pub device: Option<String>,
    pub error: Option<String>,
}

#[derive(Clone, Default)]
pub struct AlignmentRuntime {
    pub state: Arc<Mutex<AlignmentState>>,
    pub slot: Arc<Mutex<Option<Aligner>>>,
}

impl AlignmentRuntime {
    pub fn ready(&self) -> bool {
        self.state.lock().unwrap().loaded
    }

    pub fn health(&self) -> Value {
        let state = self.state.lock().unwrap();
        json!({"aligner_loaded": state.loaded, "aligner_loading": state.loading,
            "aligner_dir": state.model, "aligner_device": state.device, "aligner_error": state.error})
    }

    pub fn begin_load(&self, model: PathBuf, backend: String, log: PathBuf) -> Result<u16> {
        ensure!(
            model.is_absolute() && model.is_dir(),
            "invalid_aligner_directory"
        );
        {
            let mut state = self.state.lock().unwrap();
            if state.loaded || state.loading {
                ensure!(
                    state.model.as_deref().and_then(|p| p.canonicalize().ok())
                        == model.canonicalize().ok(),
                    "aligner_directory_mismatch"
                );
                return Ok(if state.loaded { 200 } else { 202 });
            }
            state.model = Some(model.clone());
            state.loading = true;
            state.error = None;
        }
        let runtime = self.clone();
        thread::spawn(move || {
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                super::pipeline::load_aligner(&model, &backend)
            }));
            match result {
                Ok(Ok(aligner)) => {
                    let device = aligner.describe();
                    *runtime.slot.lock().unwrap() = Some(aligner);
                    let mut state = runtime.state.lock().unwrap();
                    state.loaded = true;
                    state.loading = false;
                    state.device = Some(device.clone());
                    super::log_event(&log, "aligner_ready", json!({"aligner_device": device}));
                }
                failure => {
                    let message = match failure {
                        Ok(Err(error)) => format!("{error:#}"),
                        _ => "aligner_load_panicked".to_string(),
                    };
                    let mut state = runtime.state.lock().unwrap();
                    state.loading = false;
                    state.error = Some(message.clone());
                    super::log_event(&log, "aligner_load_failed", json!({"message": message}));
                }
            }
        });
        Ok(202)
    }
}

pub fn parse_model_directory(source: &str) -> Result<PathBuf> {
    ensure!(source.len() <= 4096, "aligner_request_too_large");
    let value: Value = serde_json::from_str(source)?;
    let model = value
        .get("model_dir")
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow::anyhow!("missing_aligner_directory"))?;
    ensure!(
        !model.is_empty() && model.len() <= 2048,
        "invalid_aligner_directory"
    );
    let path = Path::new(model);
    ensure!(
        path.is_absolute() && path.is_dir(),
        "invalid_aligner_directory"
    );
    Ok(path.to_path_buf())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn readiness_is_independent_from_aligner_errors() {
        let runtime = AlignmentRuntime::default();
        assert!(!runtime.ready());
        runtime.state.lock().unwrap().error = Some("load failed".into());
        assert!(!runtime.ready());
        assert_eq!(runtime.health()["aligner_error"], "load failed");
    }
    #[test]
    fn request_rejects_missing_relative_and_oversized_paths() {
        assert!(parse_model_directory("{}").is_err());
        assert!(parse_model_directory(r#"{"model_dir":"../weights"}"#).is_err());
        assert!(parse_model_directory(&" ".repeat(4097)).is_err());
        let directory = tempfile::tempdir().unwrap();
        let body = json!({"model_dir": directory.path()}).to_string();
        assert_eq!(parse_model_directory(&body).unwrap(), directory.path());
    }
    #[test]
    fn repeated_loading_does_not_start_another_worker() {
        let directory = tempfile::tempdir().unwrap();
        let runtime = AlignmentRuntime::default();
        {
            let mut state = runtime.state.lock().unwrap();
            state.model = Some(directory.path().into());
            state.loading = true;
        }
        assert_eq!(
            runtime
                .begin_load(
                    directory.path().into(),
                    "cpu".into(),
                    directory.path().join("log")
                )
                .unwrap(),
            202
        );
        runtime.state.lock().unwrap().loaded = true;
        assert_eq!(
            runtime
                .begin_load(
                    directory.path().into(),
                    "cpu".into(),
                    directory.path().join("log")
                )
                .unwrap(),
            200
        );
        let other = tempfile::tempdir().unwrap();
        assert!(runtime
            .begin_load(
                other.path().into(),
                "cpu".into(),
                directory.path().join("log")
            )
            .is_err());
    }
}
