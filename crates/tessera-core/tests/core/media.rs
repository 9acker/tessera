//! Media downloads against a mocked homeserver (authenticated media, Matrix v1.11).

use crate::common;

use std::io::Read;

use common::server_with_sliding_sync;
use matrix_sdk::ruma::media::Method;
use matrix_sdk::test_utils::mocks::MatrixMockServer;
use matrix_sdk_crypto::AttachmentEncryptor;
use tessera_core::Tessera;

async fn logged_in() -> (MatrixMockServer, Tessera, tempfile::TempDir) {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    (server, tessera, dir)
}

#[tokio::test]
async fn full_downloads_are_cached() {
    let (server, tessera, _dir) = logged_in().await;
    server.mock_authed_media_download().ok_bytes(b"png bytes".to_vec()).expect(1).mount().await;

    let first = tessera.media("mxc://localhost/photo", None, false).await.unwrap();
    let second = tessera.media("mxc://localhost/photo", None, false).await.unwrap();
    assert_eq!(first, b"png bytes");
    assert_eq!(second, first, "second load comes from the store");
}

#[tokio::test]
async fn thumbnails_use_fixed_sizes() {
    let (server, tessera, _dir) = logged_in().await;
    // 100 px rounds up to the 128 px bucket, so nearby sizes share one cached thumbnail.
    server.mock_authed_media_thumbnail(Method::Scale, 128, 128, false).ok().expect(1).mount().await;
    tessera.media("mxc://localhost/avatar", Some(100), false).await.unwrap();
    tessera.media("mxc://localhost/avatar", Some(120), false).await.unwrap();
}

#[tokio::test]
async fn sticker_thumbnails_stay_animated() {
    let (server, tessera, _dir) = logged_in().await;
    server.mock_authed_media_thumbnail(Method::Scale, 320, 320, true).ok().expect(1).mount().await;
    tessera.media("mxc://localhost/party-parrot", Some(300), true).await.unwrap();
}

#[tokio::test]
async fn encrypted_media_is_decrypted() {
    let (server, tessera, _dir) = logged_in().await;
    let plain = b"a secret holiday photo".to_vec();
    let mut reader = plain.as_slice();
    let mut encryptor = AttachmentEncryptor::new(&mut reader);
    let mut cipher = Vec::new();
    encryptor.read_to_end(&mut cipher).unwrap();
    let info = encryptor.finish();
    assert_ne!(cipher, plain);

    let mut handle = serde_json::to_value(&info).unwrap();
    handle["url"] = "mxc://localhost/encrypted".into();
    server.mock_authed_media_download().ok_bytes(cipher).mount().await;

    // Even when a thumbnail is asked for: servers can't thumbnail ciphertext.
    let got = tessera.media(&handle.to_string(), Some(64), false).await.unwrap();
    assert_eq!(got, plain);
}

#[tokio::test]
async fn bad_handles_are_errors() {
    let (_server, tessera, _dir) = logged_in().await;
    assert!(tessera.media("https://example.org/cat.png", None, false).await.is_err());
    assert!(tessera.media("mxc://no-media-id", None, false).await.is_err());
}

#[tokio::test]
async fn received_files_are_saved_under_a_safe_unique_name() {
    let (server, tessera, dir) = logged_in().await;
    server.mock_authed_media_download().ok_bytes(b"report".to_vec()).mount().await;
    let downloads = dir.path().join("Downloads");

    let first = tessera.save_media("mxc://localhost/r", &downloads, "../report.pdf").await.unwrap();
    assert_eq!(first, downloads.join("report.pdf"));
    assert_eq!(std::fs::read(&first).unwrap(), b"report");
    let second = tessera.save_media("mxc://localhost/r", &downloads, "report.pdf").await.unwrap();
    assert_eq!(second, downloads.join("report (2).pdf"), "never overwrites");
}
