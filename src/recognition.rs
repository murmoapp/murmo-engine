use crate::catalog;
use std::{io::Read, path::PathBuf};
use tinyasr::{Files, Models, Transcription, lid};

#[derive(serde::Deserialize)]
pub(crate) struct Settings {
    folder: PathBuf,
    #[serde(default)]
    extra: PathBuf,
    languages: Vec<String>,
}
pub(crate) const BLOCK_SAMPLES: usize = 1600;
const DETECTION_SAMPLES: usize = 16_000 * 5;
const DETECTION_OVERLAP: usize = 8000;

impl Settings {
    fn load(&self, name: &str) -> Result<Vec<u8>, String> {
        let file = std::fs::File::open(self.folder.join(name))
            .or_else(|_| std::fs::File::open(self.extra.join(name)))
            .map_err(|_| format!("Missing {name}"))?;
        let mut bytes = Vec::new();
        flate2::read::GzDecoder::new(file)
            .take(160_000_000)
            .read_to_end(&mut bytes)
            .map_err(|e| e.to_string())?;
        Ok(bytes)
    }
}

pub(crate) fn recognize(
    settings: &Settings,
    chunks: impl Iterator<Item = Vec<f32>>,
) -> Result<String, String> {
    let mut candidates = Vec::new();
    for requested in &settings.languages {
        let code = catalog::resolve(requested)?.code.as_str();
        if !candidates.contains(&code) {
            candidates.push(code);
        }
    }
    let Some(&first) = candidates.first() else {
        return Err("Select at least one recognition language".into());
    };
    let vad = settings.load("silero_vad.onnx.gz")?;
    let mut samples = chunks.flatten();
    let mut prefix = Vec::new();
    let lang = if candidates.len() == 1 {
        first.to_owned()
    } else {
        let mut detector = lid::Model::from_bytes(&settings.load("tinylid.bin.gz")?)?;
        detector.set_vad(&vad)?;
        detector.set_threads(3);
        loop {
            prefix.extend(samples.by_ref().take(DETECTION_SAMPLES - prefix.len()));
            if let Some((code, _)) = detector.detect(&prefix, &candidates) {
                break code;
            }
            if prefix.len() < DETECTION_SAMPLES {
                return Ok(String::new());
            }
            prefix.drain(..DETECTION_SAMPLES - DETECTION_OVERLAP);
        }
    };
    let model = catalog::resolve(&lang)?;
    let mut models = Models::load(Files {
        asr: &settings.load(&model.filename)?,
        vad: &vad,
    })?;
    models.set_threads(4);
    let mut transcript = Transcription::new(&models, &lang, tinyasr::DEFAULT_BEAM)?;
    let mut text = String::new();
    let mut collect = |t: &mut Transcription| {
        while let Some(words) = t.next() {
            for word in words {
                if !word.join && !text.is_empty() {
                    text.push(' ')
                }
                text.push_str(&word.text);
            }
        }
    };
    transcript.push(&prefix);
    collect(&mut transcript);
    let mut block = Vec::with_capacity(BLOCK_SAMPLES);
    loop {
        block.extend(samples.by_ref().take(BLOCK_SAMPLES));
        if block.is_empty() {
            break;
        }
        transcript.push(&block);
        collect(&mut transcript);
        block.clear();
    }
    transcript.finish();
    collect(&mut transcript);
    Ok(text)
}
