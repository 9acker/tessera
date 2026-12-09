//! Integration tests against a mocked homeserver, in one binary: each test binary
//! links all of matrix-sdk, so one instead of eight saves most of the build time.

#[path = "../common/mod.rs"]
mod common;

mod account;
mod call_keys;
mod calls;
mod directory;
mod live_calls;
mod media;
mod members;
mod notifications;
mod packs;
mod push;
mod recovery;
mod rooms;
mod search;
mod session;
mod spaces;
mod timeline;
mod verification;
