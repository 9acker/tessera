//! Sending photos and files, and saving received ones.
//!
//! Photos lose their metadata before upload (EXIF with GPS position, camera serial,
//! XMP, IPTC), and get their dimensions and a thumbnail so other clients can lay
//! them out and preview them without downloading the full file.

use std::io::Cursor;
use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use image::codecs::jpeg::JpegEncoder;
use image::metadata::Orientation;
use image::{DynamicImage, ImageDecoder, ImageFormat, ImageReader};
use img_parts::{Bytes, ImageEXIF};
use matrix_sdk::attachment::{
    AttachmentInfo, BaseAudioInfo, BaseFileInfo, BaseImageInfo, BaseVideoInfo, Thumbnail,
};
use matrix_sdk::ruma::UInt;
use mime::Mime;

use crate::Tessera;

/// Longest side of generated thumbnails, in pixels.
pub const THUMBNAIL_SIZE: u32 = 800;

/// Longest side of photos sent in standard quality: sharp on any phone, a few
/// hundred KB instead of several MB.
pub const STANDARD_SIZE: u32 = 2048;

/// JPEG quality of photos sent in standard quality.
pub const STANDARD_JPEG_QUALITY: u8 = 82;

/// How photos are sent.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum Quality {
    /// At most [`STANDARD_SIZE`], JPEG unless transparent; the original if
    /// that's smaller already. GIFs stay as they are (animation).
    #[default]
    Standard,
    /// The pixels as they are (only the metadata goes; rotated JPEGs are
    /// re-encoded upright).
    Original,
}

/// A file ready for upload.
#[derive(Debug)]
pub struct Prepared {
    pub bytes: Vec<u8>,
    pub filename: String,
    pub mime: Mime,
    pub info: AttachmentInfo,
    pub thumbnail: Option<Thumbnail>,
}

impl Prepared {
    pub fn is_image(&self) -> bool {
        matches!(self.info, AttachmentInfo::Image(_))
    }
}

/// What the app found out about a video or audio file it sends (Rust has no
/// video decoder; the app's player does).
#[derive(Clone, Debug, Default)]
pub struct MediaPreview {
    /// A frame of the video, in any format [`image`] reads (JPEG from the app).
    pub thumbnail: Option<Vec<u8>>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub duration_ms: Option<u64>,
}

impl Prepared {
    /// Adds size, length and (scaled, re-encoded) preview frame to a video, or the
    /// length to audio. A frame that can't be read is left out.
    pub fn with_preview(mut self, preview: MediaPreview) -> Self {
        let duration = preview.duration_ms.map(std::time::Duration::from_millis);
        match &mut self.info {
            AttachmentInfo::Video(v) => {
                v.width = preview.width.map(UInt::from);
                v.height = preview.height.map(UInt::from);
                v.duration = duration;
                let frame = |bytes: Vec<u8>| thumbnail(&image::load_from_memory(&bytes)?);
                self.thumbnail = match preview.thumbnail.map(frame) {
                    Some(Ok(t)) => Some(t),
                    Some(Err(e)) => {
                        tracing::warn!("video preview left out: {e:#}");
                        None
                    }
                    None => None,
                };
            }
            AttachmentInfo::Audio(a) => a.duration = duration,
            _ => {}
        }
        self
    }
}

/// Works out what `bytes` (named `filename`) are and readies them for upload.
/// Photos are cleaned of metadata, made smaller unless `quality` says original,
/// and get a thumbnail; anything else is sent as is.
/// CPU heavy for big photos: call off the async runtime.
pub fn prepare(bytes: Vec<u8>, filename: &str, quality: Quality) -> Result<Prepared> {
    let mut filename = filename.to_owned();
    let size = |b: &[u8]| UInt::try_from(b.len() as u64).ok();
    if let Some(format) = image_format(&bytes) {
        match prepare_image(&bytes, format, quality) {
            Ok(PreparedImage { bytes, format: sent, width, height, thumbnail }) => {
                if sent != format {
                    filename = with_extension(&filename, sent.extensions_str()[0]);
                }
                let info = AttachmentInfo::Image(BaseImageInfo {
                    width: Some(width.into()),
                    height: Some(height.into()),
                    size: size(&bytes),
                    is_animated: (format == ImageFormat::Gif).then_some(true),
                    ..Default::default()
                });
                let mime = sent.to_mime_type().parse().unwrap_or(mime::IMAGE_STAR);
                return Ok(Prepared { bytes, filename, mime, info, thumbnail });
            }
            // A broken or exotic image still goes out, as a file.
            Err(e) => tracing::warn!("sending {filename} as a file: {e:#}"),
        }
    }

    let mime = mime_guess::from_path(&filename).first_or_octet_stream();
    let info = match mime.type_() {
        mime::VIDEO => AttachmentInfo::Video(BaseVideoInfo { size: size(&bytes), ..Default::default() }),
        mime::AUDIO => AttachmentInfo::Audio(BaseAudioInfo { size: size(&bytes), ..Default::default() }),
        _ => AttachmentInfo::File(BaseFileInfo { size: size(&bytes) }),
    };
    // An image we couldn't read must not be labelled as one, or clients try to show it.
    let mime = if mime.type_() == mime::IMAGE { mime::APPLICATION_OCTET_STREAM } else { mime };
    Ok(Prepared { bytes, filename, mime, info, thumbnail: None })
}

/// Formats we can read, and that every client can show.
/// Longest side of uploaded avatars, in pixels.
pub const AVATAR_SIZE: u32 = 512;

/// A picture as an avatar: upright, cropped to a centred square, at most
/// [`AVATAR_SIZE`], re-encoded (so without metadata). PNG if it has transparency.
/// Returns bytes, MIME type and side length. CPU heavy: call off the runtime.
pub fn prepare_avatar(bytes: &[u8]) -> Result<(Vec<u8>, Mime, u32)> {
    let format = image_format(bytes).context("that's not a picture Tessera can use")?;
    let mut decoder = ImageReader::with_format(Cursor::new(bytes), format).into_decoder()?;
    let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);
    let mut image = DynamicImage::from_decoder(decoder)?;
    image.apply_orientation(orientation);
    let side = image.width().min(image.height());
    let image = image
        .crop_imm((image.width() - side) / 2, (image.height() - side) / 2, side, side)
        .thumbnail(AVATAR_SIZE, AVATAR_SIZE);
    if image.color().has_alpha() {
        let mut out = Vec::new();
        image.write_to(&mut Cursor::new(&mut out), ImageFormat::Png)?;
        Ok((out, mime::IMAGE_PNG, image.width()))
    } else {
        Ok((encode_jpeg(&image, 88)?, mime::IMAGE_JPEG, image.width()))
    }
}

fn image_format(bytes: &[u8]) -> Option<ImageFormat> {
    image::guess_format(bytes)
        .ok()
        .filter(|f| matches!(f, ImageFormat::Jpeg | ImageFormat::Png | ImageFormat::Gif | ImageFormat::WebP))
}

struct PreparedImage {
    bytes: Vec<u8>,
    /// May differ from the original's (a PNG photo sent as JPEG).
    format: ImageFormat,
    width: u32,
    height: u32,
    thumbnail: Option<Thumbnail>,
}

fn prepare_image(bytes: &[u8], format: ImageFormat, quality: Quality) -> Result<PreparedImage> {
    let mut decoder = ImageReader::with_format(Cursor::new(bytes), format).into_decoder()?;
    let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);
    let (mut width, mut height) = decoder.dimensions();
    let big = width.max(height) > THUMBNAIL_SIZE;
    let rotate = orientation != Orientation::NoTransforms;
    // GIFs keep their animation, so they're never re-encoded.
    let shrink = quality == Quality::Standard && format != ImageFormat::Gif;

    let mut image = if big || rotate || shrink {
        let mut image = DynamicImage::from_decoder(decoder)?;
        image.apply_orientation(orientation);
        Some(image)
    } else {
        None
    };

    let mut sent = format;
    let cleaned = match &mut image {
        Some(image) if shrink => {
            let resized = image.width().max(image.height()) > STANDARD_SIZE;
            if resized {
                *image = image.resize(STANDARD_SIZE, STANDARD_SIZE, image::imageops::FilterType::CatmullRom);
            }
            if is_transparent(image) {
                // JPEG has no transparency: PNG, smaller only by size.
                if resized {
                    sent = ImageFormat::Png;
                    let mut out = Vec::new();
                    image.write_to(&mut Cursor::new(&mut out), ImageFormat::Png)?;
                    out
                } else {
                    strip_metadata(bytes, format)?
                }
            } else {
                let jpeg = encode_jpeg(image, STANDARD_JPEG_QUALITY)?;
                // Already compact (a compressed JPEG, a tiny PNG): keep its pixels
                // unless re-encoding saves at least a fifth.
                let original = (!resized && !rotate).then(|| strip_metadata(bytes, format)).transpose()?;
                match original {
                    Some(original) if original.len() * 4 <= jpeg.len() * 5 => original,
                    _ => {
                        sent = ImageFormat::Jpeg;
                        jpeg
                    }
                }
            }
        }
        // A rotated photo is re-encoded upright, which also drops its metadata;
        // other images keep their exact pixels, only the metadata goes.
        Some(image) if rotate && format == ImageFormat::Jpeg => encode_jpeg(image, 92)?,
        _ => strip_metadata(bytes, format)?,
    };
    if let Some(image) = &image {
        (width, height) = (image.width(), image.height());
    }
    let thumbnail = match &image {
        Some(image) if image.width().max(image.height()) > THUMBNAIL_SIZE => Some(thumbnail(image)?),
        _ => None,
    };
    Ok(PreparedImage { bytes: cleaned, format: sent, width, height, thumbnail })
}

/// Whether any pixel is see-through (many opaque PNGs still have an alpha channel).
fn is_transparent(image: &DynamicImage) -> bool {
    image.color().has_alpha() && image.to_rgba8().pixels().any(|p| p[3] < 255)
}

/// `IMG_1.png` → `IMG_1.jpg`.
fn with_extension(filename: &str, ext: &str) -> String {
    let stem = match filename.rsplit_once('.') {
        Some((stem, _)) if !stem.is_empty() => stem,
        _ => filename,
    };
    format!("{stem}.{ext}")
}

/// A crop (and turn) chosen in the app's editor.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ImageEdit {
    /// Quarter turns clockwise, applied to the upright photo before cropping.
    pub quarter_turns: u8,
    /// The kept area as fractions (0..1) of the turned photo.
    pub left: f64,
    pub top: f64,
    pub width: f64,
    pub height: f64,
}

/// Applies `edit` to the photo at `src` and writes the result into `dir` under
/// the same name (`.png` unless it was a JPEG); returns its path. JPEGs stay JPEG (quality 95),
/// everything else becomes PNG (lossless). Animated GIFs would lose their
/// animation: the app doesn't offer editing for them.
pub fn edit_image_file(src: &Path, dir: &Path, edit: ImageEdit) -> Result<PathBuf> {
    let bytes = std::fs::read(src).with_context(|| format!("could not read {}", src.display()))?;
    let format = image_format(&bytes).context("not a photo")?;
    let mut decoder = ImageReader::with_format(Cursor::new(&bytes), format).into_decoder()?;
    let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);
    let mut image = DynamicImage::from_decoder(decoder)?;
    image.apply_orientation(orientation);
    image = match edit.quarter_turns % 4 {
        1 => image.rotate90(),
        2 => image.rotate180(),
        3 => image.rotate270(),
        _ => image,
    };
    let fraction = |v: f64| if v.is_finite() { v.clamp(0.0, 1.0) } else { 0.0 };
    // Start and length in pixels along one side, at least one pixel, inside it.
    let span = |start: f64, len: f64, side: u32| {
        let (start, len) = (fraction(start), fraction(len));
        let first = ((start * f64::from(side)).round() as u32).min(side - 1);
        let len = ((len.min(1.0 - start) * f64::from(side)).round() as u32).clamp(1, side - first);
        (first, len)
    };
    let (x, cw) = span(edit.left, edit.width, image.width());
    let (y, ch) = span(edit.top, edit.height, image.height());
    let image = image.crop_imm(x, y, cw, ch);

    let stem = src.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_else(|| "photo".into());
    let (data, ext) = if format == ImageFormat::Jpeg {
        (encode_jpeg(&image, 95)?, "jpg")
    } else {
        let mut out = Vec::new();
        image.write_to(&mut Cursor::new(&mut out), ImageFormat::Png)?;
        (out, "png")
    };
    std::fs::create_dir_all(dir)?;
    let target = unused_path(dir, &safe_filename(&format!("{stem}.{ext}")));
    std::fs::write(&target, data).with_context(|| format!("could not write {}", target.display()))?;
    Ok(target)
}

fn encode_jpeg(image: &DynamicImage, quality: u8) -> Result<Vec<u8>> {
    let mut out = Vec::new();
    JpegEncoder::new_with_quality(&mut out, quality).encode_image(&image.to_rgb8())?;
    Ok(out)
}

fn thumbnail(image: &DynamicImage) -> Result<Thumbnail> {
    let small = image.thumbnail(THUMBNAIL_SIZE, THUMBNAIL_SIZE);
    let (data, content_type) = if small.color().has_alpha() {
        let mut out = Vec::new();
        small.write_to(&mut Cursor::new(&mut out), ImageFormat::Png)?;
        (out, mime::IMAGE_PNG)
    } else {
        (encode_jpeg(&small, 80)?, mime::IMAGE_JPEG)
    };
    Ok(Thumbnail {
        size: UInt::try_from(data.len() as u64)?,
        width: small.width().into(),
        height: small.height().into(),
        data,
        content_type,
    })
}

/// Drops EXIF, XMP, IPTC and text chunks, keeping pixels and colour profiles.
fn strip_metadata(bytes: &[u8], format: ImageFormat) -> Result<Vec<u8>> {
    let input = Bytes::copy_from_slice(bytes);
    let out = match format {
        ImageFormat::Jpeg => {
            use img_parts::jpeg::{Jpeg, markers};
            let mut jpeg = Jpeg::from_bytes(input).context("unreadable JPEG")?;
            // APP1: EXIF and XMP. APP13: Photoshop/IPTC. COM: comments.
            jpeg.segments_mut()
                .retain(|s| !matches!(s.marker(), markers::APP1 | markers::APP13 | markers::COM));
            jpeg.encoder().bytes()
        }
        ImageFormat::Png => {
            use img_parts::png::Png;
            let mut png = Png::from_bytes(input).context("unreadable PNG")?;
            png.chunks_mut()
                .retain(|c| !matches!(&c.kind(), b"eXIf" | b"tEXt" | b"iTXt" | b"zTXt" | b"tIME"));
            png.encoder().bytes()
        }
        ImageFormat::WebP => {
            use img_parts::webp::WebP;
            let mut webp = WebP::from_bytes(input).context("unreadable WebP")?;
            webp.set_exif(None);
            webp.remove_chunks_by_id(*b"XMP ");
            webp.encoder().bytes()
        }
        // GIFs carry no location or camera data.
        _ => input,
    };
    Ok(out.to_vec())
}

/// A file name that is safe to create in a folder: no path parts, never empty.
pub fn safe_filename(name: &str) -> String {
    let name: String = name
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or_default()
        .chars()
        .map(|c| if c.is_control() || matches!(c, ':' | '*' | '?' | '"' | '<' | '>' | '|') { '_' } else { c })
        .collect();
    let name = name.trim().trim_start_matches('.').trim();
    if name.is_empty() { "file".into() } else { name.to_owned() }
}

/// `dir/name`, or `dir/name (2).ext` etc. if that exists already.
fn unused_path(dir: &Path, name: &str) -> PathBuf {
    let path = dir.join(name);
    if !path.exists() {
        return path;
    }
    let (stem, ext) = match name.rsplit_once('.') {
        Some((stem, ext)) if !stem.is_empty() => (stem, format!(".{ext}")),
        _ => (name, String::new()),
    };
    (2..).map(|n| dir.join(format!("{stem} ({n}){ext}"))).find(|p| !p.exists()).expect("some number is free")
}

impl Tessera {
    /// Downloads the media behind `handle` into `dir` as `filename` (made safe and
    /// unique). Returns where it was saved.
    pub async fn save_media(&self, handle: &str, dir: &Path, filename: &str) -> Result<PathBuf> {
        let bytes = self.media(handle, None, false).await?;
        tokio::fs::create_dir_all(dir).await.context("could not create the folder")?;
        let path = unused_path(dir, &safe_filename(filename));
        tokio::fs::write(&path, bytes).await.context("could not save the file")?;
        Ok(path)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{Rgb, RgbImage, Rgba, RgbaImage};

    fn jpeg(width: u32, height: u32) -> Vec<u8> {
        encode_jpeg(&DynamicImage::ImageRgb8(RgbImage::from_pixel(width, height, Rgb([200, 30, 30]))), 90)
            .unwrap()
    }

    /// An EXIF block saying `orientation` and holding a (fake) GPS tag.
    fn exif(orientation: u16) -> Bytes {
        let mut tiff = b"MM\0\x2a\0\0\0\x08".to_vec();
        tiff.extend([0, 2]); // two entries
        tiff.extend([0x01, 0x12, 0, 3, 0, 0, 0, 1]); // Orientation, SHORT, 1
        tiff.extend(orientation.to_be_bytes());
        tiff.extend([0, 0]);
        tiff.extend([0x88, 0x25, 0, 4, 0, 0, 0, 1, 0, 0, 0, 0]); // GPSInfo IFD pointer
        tiff.extend([0, 0, 0, 0]);
        Bytes::from(tiff)
    }

    fn with_exif(bytes: Vec<u8>, orientation: u16) -> Vec<u8> {
        let mut jpeg = img_parts::jpeg::Jpeg::from_bytes(bytes.into()).unwrap();
        jpeg.set_exif(Some(exif(orientation)));
        jpeg.encoder().bytes().to_vec()
    }

    fn has_exif(bytes: &[u8]) -> bool {
        img_parts::jpeg::Jpeg::from_bytes(Bytes::copy_from_slice(bytes)).unwrap().exif().is_some()
    }

    fn dims(info: &AttachmentInfo) -> (Option<UInt>, Option<UInt>) {
        match info {
            AttachmentInfo::Image(i) => (i.width, i.height),
            other => panic!("not an image: {other:?}"),
        }
    }

    #[test]
    fn small_photos_lose_metadata_but_keep_their_pixels() {
        let plain = jpeg(40, 30);
        let tagged = with_exif(plain.clone(), 1);
        assert!(has_exif(&tagged));
        let p = prepare(tagged, "IMG_1.jpg", Quality::Original).unwrap();
        assert_eq!(p.mime, mime::IMAGE_JPEG);
        assert!(!has_exif(&p.bytes), "EXIF (with GPS) is gone");
        assert_eq!(p.bytes, plain, "losslessly: only the metadata segment was removed");
        assert_eq!(dims(&p.info), (Some(40u32.into()), Some(30u32.into())));
        assert!(p.thumbnail.is_none(), "small enough to be its own preview");
    }

    #[test]
    fn rotated_photos_are_sent_upright() {
        // Stored landscape, EXIF says "rotate 90° clockwise" (6).
        let p = prepare(with_exif(jpeg(60, 20), 6), "IMG_2.jpg", Quality::Original).unwrap();
        assert!(!has_exif(&p.bytes));
        assert_eq!(dims(&p.info), (Some(20u32.into()), Some(60u32.into())));
        let decoded = image::load_from_memory(&p.bytes).unwrap();
        assert_eq!((decoded.width(), decoded.height()), (20, 60));
    }

    #[test]
    fn videos_get_their_preview_frame_size_and_length() {
        let preview = MediaPreview {
            thumbnail: Some(jpeg(1920, 1080)),
            width: Some(1920),
            height: Some(1080),
            duration_ms: Some(12_500),
        };
        let p = prepare(vec![0; 10], "clip.mp4", Quality::Original).unwrap().with_preview(preview.clone());
        let AttachmentInfo::Video(v) = &p.info else { panic!("not a video") };
        assert_eq!((v.width, v.height), (Some(1920u32.into()), Some(1080u32.into())));
        assert_eq!(v.duration, Some(std::time::Duration::from_millis(12_500)));
        let t = p.thumbnail.expect("preview frame");
        assert_eq!((t.width, t.height), (800u32.into(), 450u32.into()), "scaled down");

        let audio = prepare(vec![0; 10], "note.ogg", Quality::Original).unwrap().with_preview(preview);
        let AttachmentInfo::Audio(a) = &audio.info else { panic!("not audio") };
        assert_eq!(a.duration, Some(std::time::Duration::from_millis(12_500)));
        assert!(audio.thumbnail.is_none());
    }

    #[test]
    fn avatars_are_square_small_and_clean() {
        let (bytes, mime, side) = prepare_avatar(&with_exif(jpeg(1200, 800), 1)).unwrap();
        assert_eq!((mime, side), (mime::IMAGE_JPEG, AVATAR_SIZE));
        assert!(!has_exif(&bytes));
        let decoded = image::load_from_memory(&bytes).unwrap();
        assert_eq!((decoded.width(), decoded.height()), (512, 512), "centre-cropped");
        assert!(prepare_avatar(b"not a picture").is_err());
    }

    #[test]
    fn big_photos_get_a_thumbnail() {
        let p = prepare(jpeg(2000, 1000), "big.jpg", Quality::Original).unwrap();
        let t = p.thumbnail.expect("thumbnail");
        assert_eq!((t.width, t.height), (800u32.into(), 400u32.into()));
        assert_eq!(t.content_type, mime::IMAGE_JPEG);
        assert_eq!(dims(&p.info), (Some(2000u32.into()), Some(1000u32.into())));

        let mut png = Vec::new();
        DynamicImage::ImageRgba8(RgbaImage::from_pixel(1000, 1000, Rgba([0, 0, 0, 0])))
            .write_to(&mut Cursor::new(&mut png), ImageFormat::Png)
            .unwrap();
        let p = prepare(png, "clear.png", Quality::Original).unwrap();
        assert_eq!(p.mime, mime::IMAGE_PNG);
        assert_eq!(p.thumbnail.unwrap().content_type, mime::IMAGE_PNG, "transparency is kept");
    }

    #[test]
    fn standard_quality_makes_photos_smaller() {
        // Big photo: at most STANDARD_SIZE, JPEG.
        let p = prepare(with_exif(jpeg(2560, 1920), 1), "IMG_3.jpg", Quality::Standard).unwrap();
        assert_eq!(dims(&p.info), (Some(2048u32.into()), Some(1536u32.into())));
        assert!(!has_exif(&p.bytes));
        assert_eq!(p.thumbnail.unwrap().width, UInt::from(800u32));

        // An opaque PNG (not small) becomes a JPEG (and its name says so).
        let mut png = Vec::new();
        let noisy = RgbImage::from_fn(1200, 400, |x, y| Rgb([(x * 7) as u8, (y * 13) as u8, (x ^ y) as u8]));
        DynamicImage::ImageRgb8(noisy).write_to(&mut Cursor::new(&mut png), ImageFormat::Png).unwrap();
        let p = prepare(png.clone(), "shot.png", Quality::Standard).unwrap();
        assert_eq!((p.mime.clone(), p.filename.as_str()), (mime::IMAGE_JPEG, "shot.jpg"));
        assert!(p.bytes.len() < png.len() / 2);
        // In original quality it stays as it is.
        let p = prepare(png.clone(), "shot.png", Quality::Original).unwrap();
        assert_eq!((p.mime, p.filename.as_str(), p.bytes.len()), (mime::IMAGE_PNG, "shot.png", png.len()));

        // Small and already compact: its own pixels, only the metadata goes.
        let small = jpeg(40, 30);
        let p = prepare(with_exif(small.clone(), 1), "IMG_4.jpg", Quality::Standard).unwrap();
        assert_eq!(p.bytes, small);

        // Transparent: stays PNG, only scaled.
        let mut png = Vec::new();
        DynamicImage::ImageRgba8(RgbaImage::from_pixel(2200, 1100, Rgba([0, 0, 0, 0])))
            .write_to(&mut Cursor::new(&mut png), ImageFormat::Png)
            .unwrap();
        let p = prepare(png, "clear.png", Quality::Standard).unwrap();
        assert_eq!((p.mime, dims(&p.info)), (mime::IMAGE_PNG, (Some(2048u32.into()), Some(1024u32.into()))));
    }

    #[test]
    fn edited_photos_are_turned_and_cropped() {
        let dir = std::env::temp_dir().join(format!("tessera-edit-{}", std::process::id()));
        let src = dir.join("photo.jpg");
        std::fs::create_dir_all(&dir).unwrap();
        // 400×200 stored, EXIF "rotate 90° clockwise": upright 200×400.
        std::fs::write(&src, with_exif(jpeg(400, 200), 6)).unwrap();
        let edit = ImageEdit { quarter_turns: 1, left: 0.25, top: 0.0, width: 0.5, height: 0.5 };
        let out = edit_image_file(&src, &dir.join("out"), edit).unwrap();
        assert_eq!(out.file_name().unwrap(), "photo.jpg", "the name stays");
        let bytes = std::fs::read(&out).unwrap();
        assert!(!has_exif(&bytes));
        // Turned once more: 400×200; a quarter-wide, half-high window of it.
        let image = image::load_from_memory(&bytes).unwrap();
        assert_eq!((image.width(), image.height()), (200, 100));
        // Out-of-range values stay inside the photo.
        let edit = ImageEdit { quarter_turns: 0, left: 0.9, top: -1.0, width: 5.0, height: f64::NAN };
        let image = image::open(edit_image_file(&src, &dir, edit).unwrap()).unwrap();
        assert_eq!((image.width(), image.height()), (20, 1));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn other_files_go_as_they_are() {
        let p = prepare(b"%PDF-1.7 hello".to_vec(), "report.pdf", Quality::Original).unwrap();
        assert_eq!(p.mime.essence_str(), "application/pdf");
        assert!(
            matches!(p.info, AttachmentInfo::File(BaseFileInfo { size: Some(s) }) if s == UInt::from(14u32))
        );
        assert_eq!(p.bytes, b"%PDF-1.7 hello");

        let p = prepare(vec![0; 10], "clip.mp4", Quality::Original).unwrap();
        assert!(matches!(p.info, AttachmentInfo::Video(_)));
        let p = prepare(vec![0; 10], "broken.jpg", Quality::Original).unwrap();
        assert!(matches!(p.info, AttachmentInfo::File(_)), "not really an image");
        assert_eq!(p.mime, mime::APPLICATION_OCTET_STREAM);
    }

    #[test]
    fn saved_files_get_safe_unique_names() {
        assert_eq!(safe_filename("../../etc/passwd"), "passwd");
        assert_eq!(safe_filename("C:\\x\\a:b.txt"), "a_b.txt");
        assert_eq!(safe_filename(".."), "file");
        assert_eq!(safe_filename(".bashrc"), "bashrc");
        let dir = tempfile::tempdir().unwrap();
        assert_eq!(unused_path(dir.path(), "a.txt"), dir.path().join("a.txt"));
        std::fs::write(dir.path().join("a.txt"), "").unwrap();
        assert_eq!(unused_path(dir.path(), "a.txt"), dir.path().join("a (2).txt"));
        std::fs::write(dir.path().join("a (2).txt"), "").unwrap();
        assert_eq!(unused_path(dir.path(), "a.txt"), dir.path().join("a (3).txt"));
    }
}
