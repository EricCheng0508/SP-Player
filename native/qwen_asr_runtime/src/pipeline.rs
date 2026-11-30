use anyhow::{bail, ensure, Context, Result};
use qwen3_aligner_wgpu::{align_inference::Aligner, gpu::Backend as AlignBackend};
use qwen3_asr_wgpu::{Backend, StopReason, TranscribeOptions};
use serde::Serialize;
use std::{
    io::Read,
    path::Path,
    process::{Command, Stdio},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
};

/// Engine handle shared with the live-caption session thread.
pub use qwen3_asr_wgpu::{AsrInference, TranscribeOptions as LiveOptions};

const SAMPLE_RATE: usize = 16_000;
const MAX_PCM_BYTES: u64 = 1_024 * 1_024 * 1_024;

/// Target length of one recognition window. The model handles 1200 s in a
/// single pass, but the decoder's default budget is 2048 tokens and ~600 s of
/// speech already spends most of it (a 10 min file hit the ceiling and lost its
/// tail). 300 s keeps a wide margin while still cutting the number of
/// decode/align restarts by an order of magnitude versus the former 20–28 s
/// hard split (a 45 min track: ~100 windows -> ~9).
const CHUNK_TARGET_SECS: usize = 300;
/// How far before the target we search for a quiet point to cut on, so the
/// boundary does not land in the middle of a word.
const CHUNK_SEARCH_SECS: usize = 40;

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
    #[serde(rename = "transcriptionInfo")]
    pub info: TranscriptionInfo,
    pub engine: &'static str,
    pub alignment: &'static str,
    /// Non-fatal issues collected while transcribing (a window that produced
    /// degenerate output, a window whose alignment fell back to estimated
    /// timings, ...). The transcript is still usable; the client surfaces
    /// these instead of discarding the whole result.
    #[serde(default)]
    pub warnings: Vec<String>,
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
        Ok(Self {
            asr: Arc::new(asr),
            aligner,
        })
    }

    /// Shared ASR engine for the live-caption session.
    ///
    /// `AsrInference` serialises internally, so a live session and a batch job
    /// cannot run at the same time; the HTTP layer rejects one while the other
    /// is active instead of letting a request block indefinitely.
    pub fn asr(&self) -> Arc<AsrInference> {
        self.asr.clone()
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
        let mut warnings: Vec<String> = Vec::new();
        progress("asr", Some(0));
        for (start, end) in chunks {
            ensure!(!cancelled.load(Ordering::Relaxed), "cancelled");
            let mut options = TranscribeOptions::default();
            // The default 2048-token budget is sized for a short clip. A
            // multi-minute window needs proportionally more, otherwise the
            // decoder stops mid-sentence and the tail of the window is lost.
            // Speech runs at most ~6 words/s, so 8 tokens/s is a safe ceiling.
            let seconds = (end - start) / SAMPLE_RATE;
            options = options.with_max_new_tokens((seconds * 8 + 256).clamp(1024, 16384));
            if let Some(language) = language.filter(|s| !s.trim().is_empty()) {
                options = options.with_language(language);
            }
            if let Some(prompt) = prompt.filter(|s| !s.trim().is_empty()) {
                options = options.with_context(prompt);
            }
            let result = match self.asr.transcribe_samples(&samples[start..end], options) {
                Ok(result) => result,
                Err(error) => {
                    // A single window must never discard the whole job: keep
                    // the windows that did succeed and report the failure.
                    warnings.push(format!("asr_window_failed:{error}"));
                    progress(
                        "asr",
                        Some(((end as f64 / samples.len() as f64) * 100.0) as u8),
                    );
                    continue;
                }
            };
            // Hitting the token budget means the decoder looped (repeated
            // tail) or the window is longer than the budget allows. Treat it
            // as a truncated window with the degenerate tail removed instead
            // of failing the entire transcription.
            let text = if matches!(result.stop_reason, StopReason::MaxTokens) {
                warnings.push("asr_window_truncated".to_string());
                trim_degenerate_tail(&result.text)
            } else {
                result.text
            };
            recognized.push((start, end, text, result.language));
            progress(
                "asr",
                Some(((end as f64 / samples.len() as f64) * 100.0) as u8),
            );
        }
        ensure!(!recognized.is_empty(), "transcription_no_windows");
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
                let offset = start as f64 / SAMPLE_RATE as f64;
                let clip_duration = (end - start) as f64 / SAMPLE_RATE as f64;
                match self.aligned_words(&samples[start..end], &text, &detected_language) {
                    Ok(words) if !words.is_empty() => {
                        let mut placed = Vec::with_capacity(words.len());
                        let mut bad = false;
                        for w in words {
                            let local_start = w.start.clamp(0.0, clip_duration);
                            let local_end = w.end.clamp(0.0, clip_duration);
                            if !(local_end > local_start)
                                || (local_start + offset + 0.001)
                                    < placed.last().map(|p: &Word| p.start).unwrap_or(0.0)
                            {
                                bad = true;
                                break;
                            }
                            placed.push(Word {
                                word: w.word,
                                start: offset + local_start,
                                end: offset + local_end,
                            });
                        }
                        if bad || placed.is_empty() {
                            warnings.push("alignment_fallback_timing".to_string());
                            placed = estimate_words(&text, offset, clip_duration);
                        }
                        if let (Some(first), Some(last)) = (placed.first(), placed.last()) {
                            segments.push(Segment {
                                start: first.start,
                                end: last.end,
                                text: text.clone(),
                                words: placed,
                            });
                            texts.push(text);
                        }
                    }
                    Ok(_) | Err(_) => {
                        // Alignment unreachable for this window: keep the
                        // recognised text with estimated timings rather than
                        // dropping the window entirely.
                        warnings.push("alignment_fallback_timing".to_string());
                        let estimated = estimate_words(&text, offset, clip_duration);
                        if let (Some(first), Some(last)) =
                            (estimated.first(), estimated.last())
                        {
                            segments.push(Segment {
                                start: first.start,
                                end: last.end,
                                text: text.clone(),
                                words: estimated,
                            });
                            texts.push(text);
                        }
                    }
                }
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
            warnings,
        };
        progress("segment", Some(100));
        Ok(transcript)
    }

    /// Aligned word timings for one window, normalised to the window's own
    /// time base (seconds from the window start).
    fn aligned_words(
        &mut self,
        samples: &[f32],
        text: &str,
        language: &str,
    ) -> Result<Vec<Word>> {
        let (_, items) = self
            .aligner
            .align_samples(samples, text, Some(language))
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
            if word.is_empty() {
                // Token could not be located in the recognised text; keep the
                // neighbouring timings instead of emitting an empty word.
                continue;
            }
            words.push(Word {
                word,
                start: item.start_time,
                end: item.end_time,
            });
        }
        Ok(words)
    }
}

pub fn chunk_ranges(samples: &[f32]) -> Vec<(usize, usize)> {
    let mut ranges = Vec::new();
    let mut start = 0;
    // Only split while the remainder is clearly longer than one window, so a
    // short tail (e.g. 30 min track -> 5 windows) stays attached instead of
    // becoming its own decode round.
    while samples.len() - start
        > SAMPLE_RATE * (CHUNK_TARGET_SECS + CHUNK_SEARCH_SECS)
    {
        let low = start + SAMPLE_RATE * (CHUNK_TARGET_SECS - CHUNK_SEARCH_SECS);
        let high = start + SAMPLE_RATE * CHUNK_TARGET_SECS;
        let cut = quietest_point(samples, low, high);
        ranges.push((start, cut));
        start = cut;
    }
    if start < samples.len() {
        ranges.push((start, samples.len()));
    }
    ranges
}

/// Index of the quietest 20 ms frame in `[low, high]`, used as a cut point so
/// the boundary lands in a pause rather than inside a word.
fn quietest_point(samples: &[f32], low: usize, high: usize) -> usize {
    let high = high.min(samples.len().saturating_sub(1));
    if low >= high {
        return high;
    }
    (low..=high)
        .step_by(320)
        .filter(|index| index + 320 <= samples.len())
        .min_by(|a, b| {
            let energy = |index: usize| {
                samples[index..index + 320]
                    .iter()
                    .map(|v| (*v as f64).powi(2))
                    .sum::<f64>()
            };
            energy(*a).total_cmp(&energy(*b))
        })
        .unwrap_or(low)
}

/// Removes a looping tail such as `"The. The. The. The. …"` that made the
/// decoder run to its token budget. Returns an empty string when the whole
/// window was degenerate, so the caller can skip it.
pub fn trim_degenerate_tail(text: &str) -> String {
    let words: Vec<&str> = text.split_whitespace().collect();
    if words.len() < 4 {
        return text.trim().to_string();
    }
    let mut cut: Option<usize> = None;
    for period in 1..=12.min(words.len() / 3) {
        let tail = &words[words.len() - period..];
        let mut repeats = 1;
        let mut cursor = words.len() - period;
        while cursor >= period && &words[cursor - period..cursor] == tail {
            repeats += 1;
            cursor -= period;
        }
        if repeats >= 3 {
            cut = Some(cursor + period);
            break;
        }
    }
    let trimmed = match cut {
        Some(end) => words[..end].join(" "),
        None => words.join(" "),
    };
    // A window that degenerated into a couple of hallucinated tokens carries
    // no usable content — treat it as empty instead of inventing subtitles.
    if words.len() > 20 && trimmed.split_whitespace().count() <= 2 {
        return String::new();
    }
    trimmed
}

/// Last-resort timings when the forced aligner cannot be used for a window:
/// spread the recognised text evenly across it so the cue still appears with a
/// sensible position instead of being dropped.
pub fn estimate_words(text: &str, offset: f64, clip_duration: f64) -> Vec<Word> {
    let mut pieces: Vec<String> = text
        .split_whitespace()
        .map(|word| word.to_string())
        .collect();
    if pieces.len() <= 1 {
        // CJK text has no spaces: chunk it into short runs so per-word
        // highlighting still has something to move through.
        let chars: Vec<char> = text.chars().filter(|c| !c.is_whitespace()).collect();
        if chars.is_empty() {
            return Vec::new();
        }
        let size = (chars.len() / 8).max(2);
        pieces = chars
            .chunks(size)
            .map(|chunk| chunk.iter().collect::<String>())
            .filter(|piece| !piece.is_empty())
            .collect();
    }
    let count = pieces.len();
    if count == 0 {
        return Vec::new();
    }
    let step = clip_duration / count as f64;
    pieces
        .into_iter()
        .enumerate()
        .map(|(index, word)| {
            let start = offset + step * index as f64;
            let end = offset + step * (index + 1) as f64;
            Word {
                word,
                start,
                end,
            }
        })
        .collect()
}

/// Maps the aligner's token strings back onto the recognised text.
///
/// The aligner normalises tokens (case, punctuation, hyphenation, curly vs
/// straight quotes), so a strict substring search constantly misses and used to
/// abort the whole transcription with `aligned_text_mismatch` — the exact
/// error behind "regenerate subtitles failed" on long media. Matching is now
/// best-effort: tokens that cannot be located yield an empty surface (the
/// caller drops them and keeps the surrounding timings) instead of failing.
pub fn word_surfaces(text: &str, aligned: &[&str]) -> Result<Vec<String>> {
    let mut spans: Vec<Option<(usize, usize)>> = Vec::with_capacity(aligned.len());
    let mut cursor = 0;
    for word in aligned {
        if word.trim().is_empty() {
            spans.push(None);
            continue;
        }
        let found = text[cursor..]
            .find(word)
            .map(|relative| (cursor + relative, cursor + relative + word.len()))
            .or_else(|| find_normalized(text, word, cursor));
        match found {
            Some((start, end)) => {
                spans.push(Some((start, end)));
                cursor = end;
            }
            None => spans.push(None),
        }
    }
    Ok(spans
        .iter()
        .map(|span| match span {
            Some((start, end)) => text[*start..*end].trim().to_string(),
            None => String::new(),
        })
        .collect())
}

/// Case/punctuation-insensitive search for `needle` in `text` at or after
/// `from`, returning the original byte span.
fn find_normalized(text: &str, needle: &str, from: usize) -> Option<(usize, usize)> {
    let needle_norm: String = needle
        .chars()
        .flat_map(|c| c.to_lowercase())
        .filter(|c| c.is_alphanumeric())
        .collect();
    if needle_norm.is_empty() {
        return None;
    }
    let mut norm = String::new();
    let mut origin: Vec<usize> = Vec::new();
    for (index, character) in text.char_indices().filter(|(i, _)| *i >= from) {
        for lower in character.to_lowercase() {
            if lower.is_alphanumeric() {
                norm.push(lower);
                origin.push(index);
            }
        }
    }
    let position = norm.find(&needle_norm)?;
    let start = *origin.get(position)?;
    let last = *origin.get(position + needle_norm.len() - 1)?;
    let end = text[last..]
        .chars()
        .next()
        .map(|c| last + c.len_utf8())
        .unwrap_or(text.len());
    Some((start, end))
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
