use std::{fs, path::PathBuf};

use serde::Deserialize;

use crate::Result;

const MAX_CONFIG_BYTES: u64 = 64 * 1024;

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Config {
    pub cpu_sample_window_ms: u64,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            cpu_sample_window_ms: 200,
        }
    }
}

impl Config {
    pub fn load(path: Option<&PathBuf>) -> Result<Self> {
        let Some(path) = path else {
            return Ok(Self::default());
        };
        let metadata = fs::metadata(path).map_err(|source| crate::Error::Io {
            path: path.display().to_string(),
            source,
        })?;
        if metadata.len() > MAX_CONFIG_BYTES {
            return Err(crate::Error::Config("configuration exceeds 64 KiB".into()));
        }
        let text = fs::read_to_string(path).map_err(|source| crate::Error::Io {
            path: path.display().to_string(),
            source,
        })?;
        Self::parse(&text)
    }

    pub fn parse(text: &str) -> Result<Self> {
        let config: Self =
            toml::from_str(text).map_err(|error| crate::Error::Config(error.to_string()))?;
        config.validate()?;
        Ok(config)
    }

    pub fn validate(&self) -> Result<()> {
        if !(1..=1000).contains(&self.cpu_sample_window_ms) {
            return Err(crate::Error::Config(
                "cpu_sample_window_ms must be 1..=1000".into(),
            ));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_invalid_and_unknown_configuration() {
        assert!(Config::parse("cpu_sample_window_ms = 0").is_err());
        assert!(Config::parse("cpu_sample_window_ms = 1001").is_err());
        assert!(Config::parse("cpu_sample_window_ms = 200\nunknown = 1").is_err());
        assert!(Config::parse("not toml").is_err());
    }

    #[test]
    fn accepts_explicit_valid_configuration() {
        let config = Config::parse("cpu_sample_window_ms = 1").unwrap();
        assert_eq!(config.cpu_sample_window_ms, 1);
    }
}
