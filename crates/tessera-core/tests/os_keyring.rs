//! Talks to the real OS credential store. Opt-in, because CI has none:
//! `cargo test -p tessera-core --test os_keyring -- --ignored`

#[test]
#[ignore = "needs a real OS keyring"]
fn platform_store_round_trip() {
    tessera_core::secrets::use_platform_store().expect("platform store");
    let entry = keyring_core::Entry::new("chat.tessera", "tessera-selftest").unwrap();
    entry.set_password("{\"probe\":true}").unwrap();
    assert_eq!(entry.get_password().unwrap(), "{\"probe\":true}");
    entry.delete_credential().unwrap();
    assert!(matches!(entry.get_password(), Err(keyring_core::Error::NoEntry)));
}
