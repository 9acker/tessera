//! Starting chats, creating groups, joining rooms and answering invitations.

use crate::common;

use common::server_with_sliding_sync;
use matrix_sdk::ruma::{RoomId, UserId};
use matrix_sdk::test_utils::mocks::MatrixMockServer;
use matrix_sdk_test::{InvitedRoomBuilder, JoinedRoomBuilder};
use serde_json::json;
use tessera_core::Tessera;

async fn logged_in() -> (MatrixMockServer, Tessera, tempfile::TempDir) {
    let server = server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();
    (server, tessera, dir)
}

fn room(id: &str) -> &RoomId {
    <&RoomId>::try_from(id).unwrap()
}

fn user(id: &str) -> &UserId {
    <&UserId>::try_from(id).unwrap()
}

#[tokio::test]
async fn people_search_skips_me_and_offers_typed_ids() {
    let (server, tessera, _dir) = logged_in().await;
    wiremock::Mock::given(wiremock::matchers::method("POST"))
        .and(wiremock::matchers::path("/_matrix/client/v3/user_directory/search"))
        .respond_with(wiremock::ResponseTemplate::new(200).set_body_json(json!({
            "limited": false,
            "results": [
                { "user_id": "@alice:localhost", "display_name": "Alice", "avatar_url": "mxc://localhost/a" },
                { "user_id": "@example:localhost", "display_name": "Me" },
            ],
        })))
        .mount(server.server())
        .await;
    server
        .mock_get_profile(user("@carol:other.net"))
        .ok_json(json!({ "displayname": "Carol" }))
        .mount()
        .await;

    let found = tessera.search_people("ali").await.unwrap();
    assert_eq!(found.len(), 1, "the user is not offered to themselves");
    assert_eq!(found[0].display_name.as_deref(), Some("Alice"));
    assert_eq!(found[0].avatar_url.as_deref(), Some("mxc://localhost/a"));

    let typed = tessera.search_people("@carol:other.net").await.unwrap();
    assert_eq!(typed[0].user_id, "@carol:other.net", "a full ID comes first");
    assert_eq!(typed[0].display_name.as_deref(), Some("Carol"));
    assert!(tessera.search_people("  ").await.unwrap().is_empty());
}

#[tokio::test]
async fn direct_chats_are_reused_or_created_encrypted() {
    let (server, tessera, _dir) = logged_in().await;
    server
        .mock_create_room()
        .body_matches_partial_json(json!({
            "is_direct": true,
            "invite": ["@bob:localhost"],
            "initial_state": [{ "type": "m.room.encryption" }],
        }))
        .ok_json(json!({ "room_id": "!dm:localhost" }))
        .expect(1)
        .mount()
        .await;
    // `create_dm` records the room in m.direct account data.
    let _data = common::stateful_account_data(&server).await;

    let id = tessera.open_direct_chat("@bob:localhost").await.unwrap();
    assert_eq!(id, "!dm:localhost");

    // Known as a DM now (m.direct): reused, not created again (`expect(1)`).
    server
        .mock_sync()
        .ok_and_run(tessera.client(), |b| {
            b.add_joined_room(JoinedRoomBuilder::new(room("!dm:localhost")));
            b.add_custom_global_account_data(json!({
                "type": "m.direct",
                "content": { "@bob:localhost": ["!dm:localhost"] },
            }));
        })
        .await;
    assert_eq!(tessera.open_direct_chat("@bob:localhost").await.unwrap(), "!dm:localhost");
    assert!(tessera.open_direct_chat("bob").await.is_err());
}

#[tokio::test]
async fn groups_are_private_encrypted_and_invite_people() {
    let (server, tessera, _dir) = logged_in().await;
    server
        .mock_create_room()
        .body_matches_partial_json(json!({
            "name": "Climbing",
            "topic": "Tuesdays",
            "preset": "private_chat",
            "invite": ["@alice:localhost", "@bob:localhost"],
            "initial_state": [{ "type": "m.room.encryption", "content": { "algorithm": "m.megolm.v1.aes-sha2" } }],
            "power_level_content_override": { "events": { "org.matrix.msc3401.call.member": 0 } },
        }))
        .ok_json(json!({ "room_id": "!group:localhost" }))
        .expect(1)
        .mount()
        .await;

    let people = ["@alice:localhost".to_owned(), "@bob:localhost".to_owned()];
    let id = tessera.create_group(" Climbing ", Some("Tuesdays"), &people, true).await.unwrap();
    assert_eq!(id, "!group:localhost");
    assert!(tessera.create_group("  ", None, &[], true).await.is_err(), "groups need a name");
    assert!(tessera.create_group("x", None, &["bob".into()], true).await.is_err());
}

#[tokio::test]
async fn rooms_can_be_joined_by_link() {
    let (server, tessera, _dir) = logged_in().await;
    // The SDK first resolves the alias, then joins.
    wiremock::Mock::given(wiremock::matchers::method("GET"))
        .and(wiremock::matchers::path_regex(
            r"^/_matrix/client/v3/directory/room/(%23|#)tessera(%3A|:)other\.net$",
        ))
        .respond_with(
            wiremock::ResponseTemplate::new(200)
                .set_body_json(json!({ "room_id": "!public:other.net", "servers": ["other.net"] })),
        )
        .mount(server.server())
        .await;
    wiremock::Mock::given(wiremock::matchers::method("POST"))
        .and(wiremock::matchers::path_regex(r"^/_matrix/client/v3/join/"))
        .respond_with(
            wiremock::ResponseTemplate::new(200).set_body_json(json!({ "room_id": "!public:other.net" })),
        )
        .expect(1)
        .mount(server.server())
        .await;
    let id = tessera.join_room("https://matrix.to/#/%23tessera%3Aother.net?via=other.net").await.unwrap();
    assert_eq!(id, "!public:other.net");
    assert!(tessera.join_room("not a room").await.is_err());
}

#[tokio::test]
async fn invitations_can_be_accepted_or_declined() {
    let (server, tessera, _dir) = logged_in().await;
    server.sync_room(tessera.client(), InvitedRoomBuilder::new(room("!inv1:localhost"))).await;
    server.sync_room(tessera.client(), InvitedRoomBuilder::new(room("!inv2:localhost"))).await;
    server.mock_room_join(room("!inv1:localhost")).ok().expect(1).mount().await;
    server.mock_room_leave().ok(room("!inv2:localhost")).expect(1).mount().await;

    tessera.accept_invite("!inv1:localhost").await.unwrap();
    tessera.decline_invite("!inv2:localhost").await.unwrap();
}
