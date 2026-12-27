#![allow(
    unsafe_code,
    reason = "isolated Linux uname/statvfs FFI with documented safety contracts"
)]

mod collector;
mod config;
mod error;
mod model;
mod service;

pub use collector::{ProcfsCollector, collect};
pub use config::Config;
pub use error::{Error, Result};
pub use model::Snapshot;
pub use service::run;
