use anyhow::{bail, ensure, Context, Result};
use qwen3_aligner_wgpu::{align_inference::Aligner, gpu::Backend as AlignBackend};
pub use qwen3_asr_wgpu::{AsrInference, TranscribeOptions as LiveOptions};
use qwen3_asr_wgpu::{Backend, StopReason, TranscribeOptions};
use serde::Serialize;
use std::{
    io::Read,
    path::Path,
    process::{Command, Stdio},
    sync::Arc,
    sync::atomic::{AtomicBool, Ordering},
};

const SAMPLE_RATE: usize = 16_000;
const MAX_PCM_BYTES: u64 = 1_024 * 1_024 * 1_024;

pub struct Engines {
    asr: Arc<AsrInference>,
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
    pub warnings: Vec<String>,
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
        let asr = Arc::new(AsrInference::load(model, asr_backend).context("qwen_asr_load_failed")?);
        let mut aligner = Aligner::load_backend(align_backend, align_model)
            .context("qwen_aligner_load_failed")?;
        aligner
            .set_local_head_enabled(true)
            .context("qwen_local_head_missing")?;
        Ok(Self { asr, aligner })
    }

    pub fn asr(&self) -> Arc<AsrInference> {
        Arc::clone(&self.asr)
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
        let mut warnings = Vec::new();
        progress("asr", Some(0));
        for (start, end) in chunks {
            let parts = self.transcribe_chunk(
                &samples,
                start,
                end,
                language,
                prompt,
                cancelled,
                &mut warnings,
            )?;
            recognized.extend(parts);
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
            if text.trim().is_empty() {
                progress(
                    "align",
                    Some(((end as f64 / samples.len() as f64) * 100.0) as u8),
                );
                continue;
            }
            let clip_duration = (end - start) as f64 / SAMPLE_RATE as f64;
            let offset = start as f64 / SAMPLE_RATE as f64;
            let words = match self.aligned_words(
                &samples[start..end],
                &text,
                &detected_language,
                offset,
                clip_duration,
            ) {
                Ok(words) => words,
                Err(error) => {
                    warnings.push(format!("alignment_degraded@{offset:.1}s: {error:#}"));
                    pseudo_words(&text, offset, clip_duration)
                }
            };
            ensure!(!words.is_empty(), "empty_alignment");
            let first = words.first().context("empty_alignment")?;
            let last = words.last().context("empty_alignment")?;
            segments.push(Segment {
                start: first.start,
                end: last.end,
                text: text.clone(),
                words,
            });
            texts.push(text);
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
            warnings,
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

    fn transcribe_chunk(
        &mut self,
        samples: &[f32],
        start: usize,
        end: usize,
        language: Option<&str>,
        prompt: Option<&str>,
        cancelled: &AtomicBool,
        warnings: &mut Vec<String>,
    ) -> Result<Vec<(usize, usize, String, String)>> {
        ensure!(!cancelled.load(Ordering::Relaxed), "cancelled");
        let mut options = TranscribeOptions::default();
        if let Some(language) = language.filter(|s| !s.trim().is_empty()) {
            options = options.with_language(language);
        }
        if let Some(prompt) = prompt.filter(|s| !s.trim().is_empty()) {
            options = options.with_context(prompt);
        }
        let result = self.asr.transcribe_samples(&samples[start..end], options);
        let hit_limit = match &result {
            Ok(result) => matches!(result.stop_reason, StopReason::MaxTokens),
            Err(error) => error.to_string().contains("transcription_token_limit"),
        };
        if hit_limit {
            return self.retry_halved(samples, start, end, language, prompt, cancelled, warnings);
        }
        let result = match result {
            Ok(result) => result,
            Err(error) => {
                warnings.push(format!(
                    "asr_skipped@{:.1}s: {error:#}",
                    start as f64 / SAMPLE_RATE as f64
                ));
                return Ok(Vec::new());
            }
        };
        Ok(vec![(start, end, result.text, result.language)])
    }

    fn retry_halved(
        &mut self,
        samples: &[f32],
        start: usize,
        end: usize,
        language: Option<&str>,
        prompt: Option<&str>,
        cancelled: &AtomicBool,
        warnings: &mut Vec<String>,
    ) -> Result<Vec<(usize, usize, String, String)>> {
        let mid = (start + end) / 2;
        if end - start <= MIN_CHUNK_SAMPLES || mid <= start || mid >= end {
            warnings.push(format!(
                "asr_token_limit_skipped@{:.1}-{:.1}s",
                start as f64 / SAMPLE_RATE as f64,
                end as f64 / SAMPLE_RATE as f64
            ));
            return Ok(Vec::new());
        }
        let mut out =
            self.transcribe_chunk(samples, start, mid, language, prompt, cancelled, warnings)?;
        out.extend(
            self.transcribe_chunk(samples, mid, end, language, prompt, cancelled, warnings)?,
        );
        Ok(out)
    }

    fn aligned_words(
        &mut self,
        clip: &[f32],
        text: &str,
        language: &str,
        offset: f64,
        clip_duration: f64,
    ) -> Result<Vec<Word>> {
        let (_, items) = self
            .aligner
            .align_samples(clip, text, Some(language))
            .context("qwen_alignment_failed")?;
        ensure!(!items.is_empty(), "qwen_alignment_empty");
        let surfaces = word_surfaces(
            text,
            &items.iter().map(|w| w.text.as_str()).collect::<Vec<_>>(),
        )?;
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
        ensure!(!words.is_empty(), "empty_alignment");
        Ok(words)
    }
}

pub const CHUNK_TARGET_SECONDS: usize = 60;
pub const CHUNK_MIN_SECONDS: usize = 30;
pub const CHUNK_MAX_SECONDS: usize = 90;
pub const MIN_CHUNK_SAMPLES: usize = SAMPLE_RATE * 5;

const CHUNK_FRAME_SAMPLES: usize = 320;
const SILENCE_RUN_FRAMES_LONG: usize = 15;
const SILENCE_RUN_FRAMES_SHORT: usize = 6;

pub fn chunk_ranges(samples: &[f32]) -> Vec<(usize, usize)> {
    let mut ranges = Vec::new();
    let mut start = 0;
    while samples.len() - start > SAMPLE_RATE * CHUNK_MAX_SECONDS {
        let low = start + SAMPLE_RATE * CHUNK_MIN_SECONDS;
        let ideal = start + SAMPLE_RATE * CHUNK_TARGET_SECONDS;
        let high = start + SAMPLE_RATE * CHUNK_MAX_SECONDS;
        let cut = pick_cut_point(samples, low, ideal, high);
        ranges.push((start, cut));
        start = cut;
    }
    if start < samples.len() {
        ranges.push((start, samples.len()));
    }
    ranges
}

fn frame_energy(samples: &[f32], index: usize) -> f64 {
    samples[index..index + CHUNK_FRAME_SAMPLES]
        .iter()
        .map(|v| (*v as f64).powi(2))
        .sum()
}

fn ideal_frame(frame_starts: &[usize], ideal: usize) -> usize {
    frame_starts
        .iter()
        .enumerate()
        .min_by(|a, b| a.1.abs_diff(ideal).cmp(&b.1.abs_diff(ideal)))
        .map(|(index, _)| index)
        .unwrap_or(0)
}

fn pick_cut_point(samples: &[f32], low: usize, ideal: usize, high: usize) -> usize {
    let frame_starts: Vec<usize> = (low..high - CHUNK_FRAME_SAMPLES + 1)
        .step_by(CHUNK_FRAME_SAMPLES)
        .collect();
    let energies: Vec<f64> = frame_starts
        .iter()
        .map(|&index| frame_energy(samples, index))
        .collect();
    let peak = energies.iter().cloned().fold(0.0, f64::max);
    let threshold = (peak * 0.1).max(1e-9);
    for min_run in [SILENCE_RUN_FRAMES_LONG, SILENCE_RUN_FRAMES_SHORT] {
        let mut run_start: Option<usize> = None;
        let mut best: Option<(usize, usize)> = None;
        for (index, &frame) in frame_starts.iter().enumerate() {
            let silent = energies[index] < threshold;
            let run = match (run_start, silent) {
                (Some(begin), false) => {
                    run_start = None;
                    Some((begin, index - begin))
                }
                (Some(begin), true) if frame + CHUNK_FRAME_SAMPLES >= high => {
                    run_start = None;
                    Some((begin, index - begin + 1))
                }
                _ => None,
            };
            if let Some((begin, length)) = run {
                if length >= min_run {
                    let mid_frame = begin + length / 2;
                    let distance = mid_frame.abs_diff(ideal_frame(&frame_starts, ideal));
                    if best.map_or(true, |(_, best_distance)| distance < best_distance) {
                        best = Some((mid_frame, distance));
                    }
                }
            }
        }
        if let Some((mid_frame, _)) = best {
            return frame_starts[mid_frame];
        }
    }
    let quietest = energies
        .iter()
        .enumerate()
        .min_by(|a, b| a.1.total_cmp(b.1))
        .map(|(index, _)| index)
        .unwrap_or(0);
    frame_starts[quietest]
}

pub fn pseudo_words(text: &str, offset: f64, duration: f64) -> Vec<Word> {
    let trimmed = text.trim();
    if trimmed.is_empty() || duration <= 0.0 {
        return Vec::new();
    }
    let chars: Vec<char> = trimmed.chars().collect();
    let max_units = ((duration * 1000.0) / 10.0).max(1.0).floor() as usize;
    let unit_count = chars.len().clamp(1, max_units);
    let base = chars.len() / unit_count;
    let remainder = chars.len() % unit_count;
    let mut units = Vec::with_capacity(unit_count);
    let mut cursor = 0;
    for index in 0..unit_count {
        let take = base + usize::from(index < remainder);
        units.push(chars[cursor..cursor + take].iter().collect::<String>());
        cursor += take;
    }
    let step = duration / unit_count as f64;
    units
        .into_iter()
        .enumerate()
        .map(|(index, word)| Word {
            word,
            start: offset + step * index as f64,
            end: offset + step * (index + 1) as f64,
        })
        .collect()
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
    fn chunks_are_bounded_and_contiguous() {
        let samples = vec![0.0; SAMPLE_RATE * 200];
        let ranges = chunk_ranges(&samples);
        assert_eq!(ranges.first().unwrap().0, 0);
        assert_eq!(ranges.last().unwrap().1, samples.len());
        for pair in ranges.windows(2) {
            assert_eq!(pair[0].1, pair[1].0);
        }
        assert!(ranges
            .iter()
            .all(|(a, b)| b > a && b - a <= SAMPLE_RATE * CHUNK_MAX_SECONDS));
        assert!(ranges
            .iter()
            .all(|(a, b)| b - a >= SAMPLE_RATE * CHUNK_MIN_SECONDS || *b == samples.len()));
    }

    #[test]
    fn chunks_cut_in_silence_when_available() {
        let mut samples = vec![0.9f32; SAMPLE_RATE * 110];
        for value in &mut samples[SAMPLE_RATE * 40..SAMPLE_RATE * 42] {
            *value = 0.0;
        }
        let ranges = chunk_ranges(&samples);
        assert!(ranges.len() >= 2);
        let cut = ranges[0].1;
        assert!(
            cut >= SAMPLE_RATE * 40 && cut <= SAMPLE_RATE * 42,
            "cut at {}",
            cut
        );
    }

    #[test]
    fn energy_fallback_picks_quietest_point() {
        let mut samples = vec![0.9f32; SAMPLE_RATE * 110];
        for value in &mut samples[SAMPLE_RATE * 60..SAMPLE_RATE * 60 + SAMPLE_RATE / 10] {
            *value = 0.1;
        }
        let ranges = chunk_ranges(&samples);
        let cut = ranges[0].1;
        assert!(
            cut >= SAMPLE_RATE * 59 && cut <= SAMPLE_RATE * 61,
            "cut at {}",
            cut
        );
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
