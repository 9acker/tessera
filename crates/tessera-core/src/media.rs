//! Downloading media (avatars, images, stickers) via authenticated media.
//!
//! The UI refers to media by a *handle*: an `mxc://` URI for unencrypted media, or the
//! JSON of the encrypted file (URI plus key) for encrypted media. Handles come from
//! timeline and chat-list data and are opaque to the UI.

use anyhow::{Context, Result};
use matrix_sdk::media::{MediaFormat, MediaRequestParameters, MediaThumbnailSettings};
use matrix_sdk::ruma::events::room::{EncryptedFile, MediaSource};
use matrix_sdk::ruma::{OwnedMxcUri, UInt};

use crate::Tessera;

/// Thumbnails are requested in a few fixed sizes so cached copies get reused.
const THUMBNAIL_SIZES: [u32; 4] = [64, 128, 320, 800];

/// The handle for a media source.
pub fn handle(source: &MediaSource) -> String {
    match source {
        MediaSource::Plain(uri) => uri.to_string(),
        MediaSource::Encrypted(file) => serde_json::to_string(file).unwrap_or_default(),
    }
}

fn parse(handle: &str) -> Result<MediaSource> {
    if handle.starts_with("mxc://") {
        let uri = OwnedMxcUri::from(handle);
        uri.validate().context("invalid media URI")?;
        Ok(MediaSource::Plain(uri))
    } else {
        let file: EncryptedFile = serde_json::from_str(handle).context("invalid media handle")?;
        Ok(MediaSource::Encrypted(Box::new(file)))
    }
}

impl Tessera {
    /// The bytes of the media behind `handle`.
    ///
    /// With `max_size`, unencrypted media comes as a server-side thumbnail at least that
    /// big (in pixels). Encrypted media can't be thumbnailed by the server and always
    /// comes in full. `animated` keeps animation in thumbnails (stickers, emotes).
    pub async fn media(&self, handle: &str, max_size: Option<u32>, animated: bool) -> Result<Vec<u8>> {
        let source = parse(handle)?;
        let format = match (&source, max_size) {
            (MediaSource::Plain(_), Some(size)) => {
                let size = THUMBNAIL_SIZES.into_iter().find(|s| *s >= size).unwrap_or(size);
                let mut settings = MediaThumbnailSettings::new(UInt::from(size), UInt::from(size));
                settings.animated = animated;
                MediaFormat::Thumbnail(settings)
            }
            _ => MediaFormat::File,
        };
        let request = MediaRequestParameters { source, format };
        let started = std::time::Instant::now();
        let bytes =
            self.client().media().get_media_content(&request, true).await.context("could not load media")?;
        let ms = started.elapsed().as_millis();
        if ms > 300 {
            tracing::info!(target: "tessera::perf", ms, bytes = bytes.len(), "slow media load");
        }
        Ok(bytes)
    }
}
