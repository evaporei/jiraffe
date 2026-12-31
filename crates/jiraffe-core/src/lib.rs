pub mod api;
pub mod config;
pub mod demo;
pub mod error;
pub mod models;
pub mod services;
pub mod state;
pub mod storage;

#[cfg(feature = "uniffi")]
uniffi::setup_scaffolding!();
