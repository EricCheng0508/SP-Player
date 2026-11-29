use anyhow::{bail, ensure, Context, Result};
use qwen3_aligner_wgpu::{align_inference::Aligner, gpu::Backend as AlignBackend};
use qwen3_asr_wgpu::{AsrInference, Backend, StopReason, TranscribeOptions};
use serde::Serialize;
use std::{
    io::Read,
    path::Path,
    process::{Command, Stdio},
    sync::atomic::{AtomicBool, Ordering},
};

const SAMPLE_RATE: usize = 16_000;
const MAX_PCM_BYTES: u64 = 1_024 * 1_024 * 1_024;

pub struct Engines {
    asr: AsrInference,
    aligner: Aligner,
}

#[derive(Clone, Debug, Serialize)]
pub struct Word {
    pub word: String,
    pub start: f64,
    pub end: f64,
}

#[derive(Debug, Serialize)]
pub struct Segment {
    pub start: f64,
    pub end: f64,
    pub text: String,
    pub words: Vec<Word>,
}

#[derive(Debug, Serialize)]
pub struct TranscriptionInfo {
    pub language: String,
    pub duration: f64,
}

#[derive(Debug, Serialize)]
pub struct Transcript {
    pub text: String,
    pub language: String,
    pub segments: Vec<Segment>,
    pub word_count: usize,
    #[serde(rename = "transcriptionInfo")]
    pub info: TranscriptionInfo,
    pub engine: &'static str,
    pub alignment: &'static str,
}

impl Engines {
    pub fn load(model: &Path, align_model: &Path, backend: &str) -> Result<Self> {
        let asr_backend = match backend {
            "auto" => Backend::Auto,
            "cpu" => Backend::Cpu,
            "gpu" => Backend::Gpu,
            _ => bail!("unsupported backend"),
        };
        let align_backend = match backend {
            "auto" => AlignBackend::Auto,
            "cpu" => AlignBackend::Cpu,
            "gpu" => AlignBackend::Gpu(Default::default()),
            _ => unreachable!(),
        };
        let asr = AsrInference::load(model, asr_backend).context("qwen_asr_load_failed")?;
        let mut aligner = Aligner::load_backend(align_backend, align_model)
            .context("qwen_aligner_load_failed")?;
        aligner
            .set_local_head_enabled(true)
            .context("qwen_local_head_missing")?;
        Ok(Self { asr, aligner })
    }

    pub fn devices(&self) -> (String, String) {
        (self.asr.device_description(), self.aligner.describe())
    }

    pub fn transcribe(
        &mut self,
        audio: &Path,
        language: Option<&str>,
        prompt: Option<&str>,
        cancelled: &AtomicBool,
        mut progress: impl FnMut(&str, Option<u8>),
    ) -> Result<Transcript> {
        let samples = decode_audio(audio)?;
        ensure!(!samples.is_empty(), "empty_audio");
        ensure!(
            samples.iter().all(|v| v.is_finite()),
            "invalid_audio_samples"
        );
        let duration = samples.len() as f64 / SAMPLE_RATE as f64;
        let chunks = chunk_ranges(&samples);
        let mut recognized = Vec::with_capacity(chunks.len());
        progress("asr", Some(0));
        for (start, end) in chunks {
            ensure!(!cancelled.load(Ordering::Relaxed), "cancelled");
            let mut options = TranscribeOptions::default();
            if let Some(language) = language.filter(|s| !s.trim().is_empty()) {
                options = options.with_language(language);
            }
            if let Some(prompt) = prompt.filter(|s| !s.trim().is_empty()) {
                options = options.with_context(prompt);
            }
            let result = self.asr.transcribe_samples(&samples[start..end], options)?;
            ensure!(
                !matches!(result.stop_reason, StopReason::MaxTokens),
                "transcription_token_limit"
            );
            recognized.push((start, end, result.text, result.language));
            progress(
                "asr",
                Some(((end as f64 / samples.len() as f64) * 100.0) as u8),
            );
        }
        let detected = recognized
            .iter()
            .find(|r| !r.2.trim().is_empty())
            .map(|r| language_tag(&r.3))
            .unwrap_or_else(|| language.unwrap_or("en").to_string());
        progress("align", Some(0));
        let mut segments = Vec::new();
        let mut texts = Vec::new();
        for (start, end, text, detected_language) in recognized {
            ensure!(!cancelled.load(Ordering::Relaxed), "cancelled");
            if !text.trim().is_empty() {
                let (_, items) = self
                    .aligner
                    .align_samples(&samples[start..end], &text, Some(&detected_language))
                    .context("qwen_alignment_failed")?;
                ensure!(!items.is_empty(), "qwen_alignment_empty");
                let surfaces = word_surfaces(
                    &text,
                    &items.iter().map(|w| w.text.as_str()).collect::<Vec<_>>(),
                )?;
                let offset = start as f64 / SAMPLE_RATE as f64;
                let clip_duration = (end - start) as f64 / SAMPLE_RATE as f64;
                let mut words = Vec::with_capacity(items.len());
                for (item, word) in items.into_iter().zip(surfaces) {
                    ensure!(
                        item.start_time.is_finite() && item.end_time.is_finite(),
                        "invalid_word_time"
                    );
                    let local_start = item.start_time.clamp(0.0, clip_duration);
                    let local_end = item.end_time.clamp(0.0, clip_duration);
                    ensure!(local_end > local_start, "invalid_word_duration");
                    if let Some(previous) = words.last() {
                        let previous: &Word = previous;
                        ensure!(
                            offset + local_start + 0.001 >= previous.start,
                            "unordered_word_time"
                        );
                    }
                    words.push(Word {
                        word,
                        start: offset + local_start,
                        end: offset + local_end,
                    });
                }
                let first = words.first().context("empty_alignment")?;
                let last = words.last().context("empty_alignment")?;
                segments.push(Segment {
                    start: first.start,
                    end: last.end,
                    text: text.clone(),
                    words,
                });
                texts.push(text);
            }
            progress(
                "align",
                Some(((end as f64 / samples.len() as f64) * 100.0) as u8),
            );
        }
        ensure!(!cancelled.load(Ordering::Relaxed), "cancelled");
        progress("segment", Some(0));
        let word_count = segments.iter().map(|s| s.words.len()).sum();
        let transcript = Transcript {
            text: texts.join(" "),
            language: detected.clone(),
            segments,
            word_count,
            info: TranscriptionInfo {
                language: detected,
                duration,
            },
            engine: "qwen3-asr-wgpu",
            alignment: "qwen3-forced-aligner-ultra",
        };
        progress("segment", Some(100));
        Ok(transcript)
    }
}

pub fn chunk_ranges(samples: &[f32]) -> Vec<(usize, usize)> {
    let mut ranges = Vec::new();
    let mut start = 0;
    while samples.len() - start > SAMPLE_RATE * 30 {
        let low = start + SAMPLE_RATE * 20;
        let high = start + SAMPLE_RATE * 28;
        let cut = (low..=high)
            .step_by(320)
            .min_by(|a, b| {
                let energy = |index: usize| {
                    samples[index..index + 320]
                        .iter()
                        .map(|v| (*v as f64).powi(2))
                        .sum::<f64>()
                };
                energy(*a).total_cmp(&energy(*b))
            })
            .unwrap_or(low);
        ranges.push((start, cut));
        start = cut;
    }
    if start < samples.len() {
        ranges.push((start, samples.len()));
    }
    ranges
}

pub fn word_surfaces(text: &str, aligned: &[&str]) -> Result<Vec<String>> {
    let mut starts = Vec::with_capacity(aligned.len());
    let mut cursor = 0;
    for word in aligned {
        ensure!(!word.is_empty(), "empty_aligned_word");
        let relative = text[cursor..].find(word).context("aligned_text_mismatch")?;
        let start = cursor + relative;
        ensure!(
            !text[cursor..start].chars().any(char::is_alphanumeric),
            "aligned_text_gap"
        );
        starts.push(start);
        cursor = start + word.len();
    }
    ensure!(
        !text[cursor..].chars().any(char::is_alphanumeric),
        "aligned_text_tail"
    );
    if let Some(first) = starts.first_mut() {
        *first = 0;
    }
    Ok(starts
        .iter()
        .enumerate()
        .map(|(i, start)| {
            text[*start..starts.get(i + 1).copied().unwrap_or(text.len())]
                .trim()
                .to_string()
        })
        .collect())
}

fn language_tag(language: &str) -> String {
    match language.to_lowercase().as_str() {
        "english" => "en",
        "chinese" => "zh",
        "japanese" => "ja",
        "korean" => "ko",
        "french" => "fr",
        "german" => "de",
        "spanish" => "es",
        "italian" => "it",
        "portuguese" => "pt",
        "russian" => "ru",
        "dutch" => "nl",
        "norwegian" => "nb",
        "arabic" => "ar",
        "hindi" => "hi",
        "turkish" => "tr",
        _ => language,
    }
    .to_string()
}

fn decode_audio(path: &Path) -> Result<Vec<f32>> {
    if let Ok(samples) = qwen3_asr_wgpu::load_audio_wav(path, SAMPLE_RATE as u32) {
        return Ok(samples);
    }
    let exe = std::env::current_exe()?
        .parent()
        .context("missing_executable_dir")?
        .join("ffmpeg.exe");
    ensure!(exe.is_file(), "ffmpeg_missing_for_audio_decode");
    let mut command = Command::new(exe);
    command
        .args(["-nostdin", "-v", "error", "-i"])
        .arg(path)
        .args(["-vn", "-f", "f32le", "-ar", "16000", "-ac", "1", "pipe:1"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(0x08000000);
    }
    let mut child = command.spawn().context("audio_decoder_start_failed")?;
    let mut bytes = Vec::new();
    let read = child
        .stdout
        .take()
        .context("audio_decoder_stdout_missing")?
        .take(MAX_PCM_BYTES + 1)
        .read_to_end(&mut bytes);
    if read.is_err() || bytes.len() as u64 > MAX_PCM_BYTES {
        let _ = child.kill();
        let _ = child.wait();
        bail!("audio_decode_size_limit");
    }
    ensure!(
        child.wait()?.success() && bytes.len() % 4 == 0,
        "audio_decode_failed"
    );
    Ok(bytes
        .chunks_exact(4)
        .map(|b| f32::from_le_bytes(b.try_into().unwrap()))
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chunks_cover_every_sample_without_overlap() {
        let samples = vec![0.0; SAMPLE_RATE * 73 + 177];
        let ranges = chunk_ranges(&samples);
        assert_eq!(ranges.first().unwrap().0, 0);
        assert_eq!(ranges.last().unwrap().1, samples.len());
        for pair in ranges.windows(2) {
            assert_eq!(pair[0].1, pair[1].0);
        }
        assert!(ranges
            .iter()
            .all(|(a, b)| b > a && b - a <= SAMPLE_RATE * 30));
    }

    #[test]
    fn sentence_punctuation_and_quotes_are_preserved() {
        let words = word_surfaces("\"Hello, world!\"", &["Hello", "world"]).unwrap();
        assert_eq!(words, vec!["\"Hello,", "world!\""]);
        assert!(word_surfaces("Hello omitted world", &["Hello", "world"]).is_err());
    }

    #[test]
    fn short_and_empty_audio_have_bounded_chunks() {
        assert!(chunk_ranges(&[]).is_empty());
        assert_eq!(chunk_ranges(&[0.0; 10]), vec![(0, 10)]);
    }
}
