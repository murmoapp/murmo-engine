use crate::recognition::{BLOCK_SAMPLES, recognize};
use std::io::{self, BufRead, Read, Write};

const MAX_CONFIG_BYTES: usize = 64 * 1024;
const AUDIO_BYTES: usize = BLOCK_SAMPLES * size_of::<f32>();

pub(crate) fn run_worker() -> Result<(), String> {
    let mut input = io::stdin().lock();
    let mut config = Vec::new();
    (&mut input)
        .take(MAX_CONFIG_BYTES as u64)
        .read_until(b'\n', &mut config)
        .map_err(|error| error.to_string())?;
    if config.pop() != Some(b'\n') {
        return Err("Missing or oversized engine configuration line".into());
    }
    let settings = serde_json::from_slice(&config).map_err(|error| error.to_string())?;

    let mut input_error = None;
    let chunks = std::iter::from_fn(|| match read_audio(&mut input) {
        Ok(samples) => samples,
        Err(error) => {
            input_error = Some(error);
            None
        }
    })
    .fuse();
    let text = recognize(&settings, chunks)?;
    if let Some(error) = input_error {
        return Err(error.to_string());
    }
    io::stdout()
        .lock()
        .write_all(text.as_bytes())
        .map_err(|error| error.to_string())
}

fn read_audio(input: &mut impl Read) -> io::Result<Option<Vec<f32>>> {
    let mut bytes = [0; AUDIO_BYTES];
    let mut filled = 0;
    while filled < bytes.len() {
        match input.read(&mut bytes[filled..]) {
            Ok(0) => break,
            Ok(count) => filled += count,
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error),
        }
    }
    if filled == 0 {
        return Ok(None);
    }
    let (samples, remainder) = bytes[..filled].as_chunks::<4>();
    if !remainder.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::UnexpectedEof,
            "Incomplete audio sample",
        ));
    }
    Ok(Some(
        samples.iter().copied().map(f32::from_le_bytes).collect(),
    ))
}
