use serde::Deserialize;
use std::sync::LazyLock;

#[derive(Deserialize)]
struct Entry {
    languages: Vec<String>,
    model: String,
}

pub(crate) struct Model {
    pub(crate) code: String,
    pub(crate) filename: String,
}

static MODELS: LazyLock<Vec<Model>> = LazyLock::new(|| {
    let entries: Vec<Entry> = serde_json::from_str(include_str!("../.build/tinyasr/models.json"))
        .expect("invalid embedded tinyASR model catalog");
    let mut models: Vec<Model> = Vec::new();
    for entry in entries {
        let filename = entry.model.rsplit('/').next().unwrap();
        if !filename.ends_with(".tzf.gz")
            || !filename.bytes().all(|byte| {
                byte.is_ascii_lowercase() || byte.is_ascii_digit() || matches!(byte, b'-' | b'.')
            })
        {
            continue;
        }
        for code in entry.languages {
            if !models
                .iter()
                .any(|model| model.code.eq_ignore_ascii_case(&code))
            {
                models.push(Model {
                    code,
                    filename: filename.to_owned(),
                });
            }
        }
    }
    models
});

pub(crate) fn resolve(requested: &str) -> Result<&'static Model, String> {
    let normalized = requested.trim().replace('_', "-");
    MODELS
        .iter()
        .find(|model| model.code.eq_ignore_ascii_case(&normalized))
        .ok_or_else(|| format!("Unknown language {requested}"))
}
