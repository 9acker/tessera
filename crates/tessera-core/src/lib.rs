//! Tessera's Matrix core.
//!
//! Everything Matrix-specific lives here so the UI layer (Flutter, via the bridge crate)
//! only deals with plain data and streams. This crate has no FFI concerns and can be
//! tested and used on its own.

pub mod account;
pub mod attachments;
pub mod call_keys;
pub mod calls;
pub mod compose;
pub mod directory;
pub mod image_pack;
pub mod media;
pub mod members;
pub mod notifications;
pub mod packs;
pub mod push;
pub mod rich_text;
pub mod rooms;
pub mod search;
pub mod secrets;
pub mod security;
pub mod session;
pub mod spaces;
pub mod std_emoji;
pub mod timeline;

pub use rooms::RoomSummary;
pub use session::Tessera;
