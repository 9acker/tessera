//! Chat details, members, profiles and moderation.

use crate::common;

use matrix_sdk::ruma::RoomId;
use matrix_sdk::ruma::events::AnySyncStateEvent;
use matrix_sdk::ruma::serde::Raw;
use matrix_sdk_test::JoinedRoomBuilder;
use serde_json::{Value, json};
use tessera_core::Tessera;
use tessera_core::members::Role;

fn state(kind: &str, key: &str, content: Value) -> Value {
    json!({
        "type": kind, "state_key": key, "content": content, "sender": "@example:localhost",
        "event_id": format!("${kind}{key}"), "origin_server_ts": 1,
    })
}

fn raw(v: Value) -> Raw<AnySyncStateEvent> {
    serde_json::from_value(v).unwrap()
}

fn member(user: &str, membership: &str, name: Option<&str>) -> Value {
    state("m.room.member", user, json!({ "membership": membership, "displayname": name }))
}

#[tokio::test]
async fn group_details_members_and_moderation() {
    let server = common::server_with_sliding_sync().await;
    server.mock_login().ok().mount().await;
    let dir = tempfile::tempdir().unwrap();
    let tessera = Tessera::login_password(dir.path(), &server.uri(), "example", "pw").await.unwrap();

    let id = <&RoomId>::try_from("!g:localhost").unwrap();
    let members = [
        member("@example:localhost", "join", Some("Me")),
        member("@mod:localhost", "join", Some("Zed")),
        member("@alice:localhost", "join", Some("alice")),
        member("@bob:localhost", "invite", Some("Bob")),
    ];
    let mut room = JoinedRoomBuilder::new(id)
        .add_state_event(raw(state("m.room.create", "", json!({ "room_version": "11" }))))
        .add_state_event(raw(state("m.room.name", "", json!({ "name": "Climbing" }))))
        .add_state_event(raw(state("m.room.topic", "", json!({ "topic": "Tuesdays" }))))
        .add_state_event(raw(state(
            "m.room.power_levels",
            "",
            json!({ "users": { "@example:localhost": 100, "@mod:localhost": 50 } }),
        )));
    for m in &members {
        room = room.add_state_event(raw(m.clone()));
    }
    server.sync_room(tessera.client(), room).await;
    server.mock_get_members().ok_json(json!({ "chunk": members })).mount().await;

    let details = tessera.room_details("!g:localhost").await.unwrap();
    assert_eq!((details.name.as_str(), details.topic.as_deref()), ("Climbing", Some("Tuesdays")));
    assert!(details.can_edit && details.can_invite, "admins may edit and invite: {details:?}");

    let list = tessera.room_members("!g:localhost").await.unwrap();
    let order: Vec<_> = list.iter().map(|m| (m.user_id.as_str(), m.role, m.invited)).collect();
    assert_eq!(
        order,
        [
            ("@example:localhost", Role::Admin, false),
            ("@mod:localhost", Role::Moderator, false),
            ("@alice:localhost", Role::Member, false),
            ("@bob:localhost", Role::Member, true),
        ],
        "by role, then name; invited people last"
    );

    let alice = tessera.user_profile("@alice:localhost", Some("!g:localhost")).await.unwrap();
    assert_eq!(alice.display_name.as_deref(), Some("alice"));
    assert_eq!(alice.role, Some(Role::Member));
    assert!(alice.can_remove && alice.can_ban && !alice.is_me && !alice.verified);
    let me = tessera.user_profile("@example:localhost", Some("!g:localhost")).await.unwrap();
    assert!(me.is_me && !me.can_remove, "nobody removes themselves");

    server.mock_kick_user().ok().expect(1).mount().await;
    tessera.remove_member("!g:localhost", "@alice:localhost", None).await.unwrap();
    server.mock_invite_user_by_id().ok().expect(1).mount().await;
    tessera.invite("!g:localhost", "@carol:localhost").await.unwrap();
    assert!(tessera.invite("!g:localhost", "carol").await.is_err());
}
