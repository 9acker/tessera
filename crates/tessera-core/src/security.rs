//! Proving that a new session belongs to the user, so it can read old messages; and
//! verifying other people (emoji, in the direct chat with them).
//!
//! Two ways in, both ending with this device trusted (cross-signed) and holding the
//! key to the server-side message backup, from which old room keys are fetched as
//! messages fail to decrypt:
//!
//! * **Recovery key / passphrase** unlocks the secrets kept in secret storage.
//! * **Another session** (e.g. a phone) verifies this one by comparing emoji; it then
//!   sends the secrets over.
//!
//! Accounts without recovery can set it up here and get a recovery key to keep.

use std::ops::ControlFlow;

use anyhow::{Context, Result};
use futures_util::StreamExt;
use matrix_sdk::Client;
use matrix_sdk::encryption::VerificationState;
use matrix_sdk::encryption::recovery::{RecoveryError, RecoveryState};
use matrix_sdk::encryption::secret_storage::SecretStorageError;
use matrix_sdk::encryption::verification::{
    CancelInfo, SasState, SasVerification, Verification as SdkVerification, VerificationRequest,
    VerificationRequestState,
};
use matrix_sdk::ruma::UserId;
use matrix_sdk::ruma::events::key::verification::VerificationMethod;
use matrix_sdk::ruma::events::key::verification::cancel::CancelCode;
use matrix_sdk::ruma::events::key::verification::request::ToDeviceKeyVerificationRequestEvent;
use matrix_sdk::ruma::events::room::message::{MessageType, OriginalSyncRoomMessageEvent};
use tokio::sync::{Mutex, mpsc};

use crate::Tessera;

/// What the app should offer about this session's security.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SecurityStatus {
    /// Trusted by the user's identity; `false` means old messages stay locked.
    pub verified: bool,
    pub recovery: Recovery,
    /// This session has the backup key and uses the server-side message backup.
    pub backup: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Recovery {
    /// Still starting up.
    Unknown,
    /// Set up, and this session holds all the secrets.
    Ready,
    /// Set up on the account, but this session still needs the recovery key.
    NeedsKey,
    /// The account has no recovery. Offer to set it up.
    NotSetUp,
}

impl SecurityStatus {
    /// Whether the user should be asked to confirm this session ("Confirm it's you").
    pub fn needs_confirmation(&self) -> bool {
        !self.verified
    }

    /// Confirmed, but the backup key didn't reach this session, so older messages
    /// can't be read from the backup. The recovery key completes it.
    ///
    /// Other missing secrets don't count: clients deliberately don't share the
    /// identity's master key when confirming a device, and it's rarely needed.
    pub fn needs_recovery_key(&self) -> bool {
        self.verified && self.recovery == Recovery::NeedsKey && !self.backup
    }
}

/// Why entering a recovery key failed, worded for the user.
#[derive(Debug, thiserror::Error)]
pub enum RecoverError {
    #[error("That recovery key or passphrase doesn't match")]
    WrongKey,
    #[error("This account has no recovery set up")]
    NotSetUp,
    #[error("{0:#}")]
    Other(anyhow::Error),
}

impl Tessera {
    /// Calls `on_change` with the current status and then whenever it changes.
    pub async fn watch_security(&self, mut on_change: impl FnMut(SecurityStatus) -> ControlFlow<()>) {
        let encryption = self.client().encryption();
        encryption.wait_for_e2ee_initialization_tasks().await;
        let mut verification = encryption.verification_state();
        let mut recovery = std::pin::pin!(encryption.recovery().state_stream());
        let mut backup = std::pin::pin!(encryption.backups().state_stream());
        let mut last = None;
        loop {
            let status = security_status(self.client()).await;
            if last != Some(status) {
                tracing::info!(
                    verified = status.verified,
                    recovery = ?status.recovery,
                    backup = status.backup,
                    "security status"
                );
                last = Some(status);
                if on_change(status).is_break() {
                    return;
                }
            }
            tokio::select! {
                v = verification.next() => if v.is_none() { return },
                r = recovery.next() => if r.is_none() { return },
                b = backup.next() => if b.is_none() { return },
            }
        }
    }

    /// Unlocks this session with the recovery key (or passphrase).
    pub async fn recover(&self, key: &str) -> Result<(), RecoverError> {
        recover(self.client(), key).await
    }

    /// Sets up recovery (and the message backup) and returns the new recovery key,
    /// which the user must keep somewhere safe.
    pub async fn enable_recovery(&self) -> Result<String> {
        enable_recovery(self.client()).await
    }

    /// Whether other sessions exist that could confirm this one.
    pub async fn has_other_sessions(&self) -> Result<bool> {
        Ok(!self.client().encryption().recovery().is_last_device().await?)
    }

    /// Asks the user's other sessions to confirm this one.
    pub async fn verify_with_other_session(&self) -> Result<Verification> {
        Verification::request_self(self.client()).await
    }

    /// Starts verifying another person: the request goes to the direct chat with
    /// them (made if there is none).
    pub async fn verify_user(&self, user_id: &str) -> Result<Verification> {
        let user = <&UserId>::try_from(user_id).context("not a Matrix ID")?;
        Verification::request_user(self.client(), user).await
    }

    /// Forgets that `user_id` was verified, after their identity changed: accepts
    /// the new identity as unverified (they can be verified again).
    pub async fn withdraw_verification(&self, user_id: &str) -> Result<()> {
        let user = <&UserId>::try_from(user_id).context("not a Matrix ID")?;
        let identity =
            self.client().encryption().get_user_identity(user).await?.context("they have no identity")?;
        Ok(identity.withdraw_verification().await?)
    }

    /// Calls `on_request` for every verification request: from the user's other
    /// sessions, and from other people, until it returns [`ControlFlow::Break`].
    pub async fn watch_verification_requests(&self, on_request: impl FnMut(Verification) -> ControlFlow<()>) {
        watch_requests(self.client(), on_request).await
    }
}

/// Exposed for tests that drive raw clients; the app uses [`Tessera::recover`].
pub async fn recover(client: &Client, key: &str) -> Result<(), RecoverError> {
    client.encryption().recovery().recover(key.trim()).await.map_err(|err| match err {
        RecoveryError::SecretStorage(SecretStorageError::SecretStorageKey(_)) => RecoverError::WrongKey,
        RecoveryError::SecretStorage(SecretStorageError::MissingKeyInfo { .. }) => RecoverError::NotSetUp,
        other => RecoverError::Other(other.into()),
    })
}

/// Exposed for tests that drive raw clients; the app uses [`Tessera::enable_recovery`].
pub async fn enable_recovery(client: &Client) -> Result<String> {
    client
        .encryption()
        .recovery()
        .enable()
        .wait_for_backups_to_upload()
        .await
        .context("could not set up recovery")
}

/// The current status, without waiting for changes.
pub async fn security_status(client: &Client) -> SecurityStatus {
    let encryption = client.encryption();
    SecurityStatus {
        verified: encryption.verification_state().get() == VerificationState::Verified,
        recovery: map_recovery(encryption.recovery().state()),
        backup: encryption.backups().are_enabled().await,
    }
}

fn map_recovery(state: RecoveryState) -> Recovery {
    match state {
        RecoveryState::Unknown => Recovery::Unknown,
        RecoveryState::Enabled => Recovery::Ready,
        RecoveryState::Incomplete => Recovery::NeedsKey,
        RecoveryState::Disabled => Recovery::NotSetUp,
    }
}

/// One emoji of the comparison.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerificationEmoji {
    pub symbol: String,
    /// The spec's English name, e.g. "Dog".
    pub name: String,
}

/// Where a verification stands, from this side's point of view.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum VerificationStep {
    /// Another session asks to verify; [`Verification::accept`] or `cancel`.
    Incoming,
    /// Waiting for the other session to respond.
    Waiting,
    /// Compare these with the other screen; then `confirm` or `mismatch`.
    Compare(Vec<VerificationEmoji>),
    /// Confirmed here, waiting for the other side.
    Confirmed,
    Done,
    Cancelled(String),
}

/// Emoji only, in both directions. Offering QR codes (the SDK's default) lets the
/// other app wait for a code scan Tessera never does: Element then shows "scan
/// this code" or keeps loading instead of going to the emoji.
const METHODS: &[VerificationMethod] = &[VerificationMethod::SasV1];

/// How long a request is valid (the spec's 10 minutes).
const REQUEST_TIMEOUT_MINUTES: u32 = 10;

/// A running verification with another of the user's sessions.
pub struct Verification {
    request: VerificationRequest,
    sas: Mutex<Option<SasVerification>>,
}

impl Verification {
    /// Exposed for tests that drive raw clients; the app uses [`Tessera`].
    pub async fn request_self(client: &Client) -> Result<Verification> {
        let user = client.user_id().context("not logged in")?;
        let identity = client
            .encryption()
            .request_user_identity(user)
            .await?
            .context("this account has no cross-signing identity yet")?;
        let request = identity.request_verification_with_methods(METHODS.to_vec()).await?;
        Ok(Self::new(request))
    }

    /// Exposed for tests that drive raw clients; the app uses [`Tessera::verify_user`].
    pub async fn request_user(client: &Client, user: &UserId) -> Result<Verification> {
        if Some(user) == client.user_id() {
            return Self::request_self(client).await;
        }
        let identity = client
            .encryption()
            .request_user_identity(user)
            .await?
            .context("they haven't set up secure messaging yet, so they can't be verified")?;
        // Emoji only: QR codes need a camera and aren't offered here.
        let request = identity.request_verification_with_methods(METHODS.to_vec()).await?;
        Ok(Self::new(request))
    }

    /// Exposed for tests; the app uses [`Tessera::verify_session`].
    pub async fn request_device(
        client: &Client,
        device_id: &matrix_sdk::ruma::DeviceId,
    ) -> Result<Verification> {
        let me = client.user_id().context("not logged in")?;
        let device = client.encryption().get_device(me, device_id).await?.context("unknown session")?;
        let request = device.request_verification_with_methods(METHODS.to_vec()).await?;
        Ok(Self::new(request))
    }

    /// The person being verified; `None` when it's one of the user's own sessions.
    pub fn other_user(&self) -> Option<String> {
        (!self.request.is_self_verification()).then(|| self.request.other_user_id().to_string())
    }

    fn is_self(&self) -> bool {
        self.request.is_self_verification()
    }

    fn new(request: VerificationRequest) -> Self {
        Self { request, sas: Mutex::new(None) }
    }

    /// Accepts an incoming request.
    pub async fn accept(&self) -> Result<()> {
        Ok(self.request.accept_with_methods(METHODS.to_vec()).await?)
    }

    /// The emoji match.
    pub async fn confirm(&self) -> Result<()> {
        let sas = self.sas.lock().await.clone().context("nothing to confirm yet")?;
        Ok(sas.confirm().await?)
    }

    /// The emoji don't match: stops, as someone may be interfering.
    pub async fn mismatch(&self) -> Result<()> {
        let sas = self.sas.lock().await.clone().context("nothing to compare yet")?;
        Ok(sas.mismatch().await?)
    }

    pub async fn cancel(&self) -> Result<()> {
        match self.sas.lock().await.clone() {
            Some(sas) => Ok(sas.cancel().await?),
            None => Ok(self.request.cancel().await?),
        }
    }

    /// Calls `on_step` with every step until the verification ends or `on_step`
    /// returns [`ControlFlow::Break`].
    pub async fn watch(&self, mut on_step: impl FnMut(VerificationStep) -> ControlFlow<()>) {
        let mut emit = |step: VerificationStep| on_step(step).is_break();
        let mut last: Option<VerificationStep> = None;
        let mut emit_new = |step: VerificationStep, last: &mut Option<VerificationStep>| {
            if last.as_ref() == Some(&step) {
                return false;
            }
            *last = Some(step.clone());
            emit(step)
        };

        // Phase 1: the request, until it turns into an emoji comparison.
        let sas = 'request: {
            let mut changes = std::pin::pin!(self.request.changes());
            let mut state = Some(self.request.state());
            loop {
                let Some(current) = state.take() else {
                    match changes.next().await {
                        Some(s) => state = Some(s),
                        None => return,
                    }
                    continue;
                };
                match current {
                    VerificationRequestState::Created { .. } | VerificationRequestState::Requested { .. } => {
                        let step = if self.request.we_started() {
                            VerificationStep::Waiting
                        } else {
                            VerificationStep::Incoming
                        };
                        if emit_new(step, &mut last) {
                            return;
                        }
                    }
                    VerificationRequestState::Ready { .. } => {
                        if self.request.we_started() {
                            // We asked, they accepted: we start the comparison.
                            match self.request.start_sas().await {
                                Ok(Some(sas)) => break 'request sas,
                                Ok(None) => {
                                    // They accepted without emoji (e.g. QR codes only).
                                    let _ = self.request.cancel().await;
                                    emit_new(
                                        VerificationStep::Cancelled(no_emoji(self.is_self())),
                                        &mut last,
                                    );
                                    return;
                                }
                                Err(err) => {
                                    tracing::warn!("could not start emoji verification: {err}");
                                    let _ = self.request.cancel().await;
                                    emit_new(
                                        VerificationStep::Cancelled(format!(
                                            "Couldn’t start the emoji comparison ({err}). Try again."
                                        )),
                                        &mut last,
                                    );
                                    return;
                                }
                            }
                        }
                        if emit_new(VerificationStep::Waiting, &mut last) {
                            return;
                        }
                    }
                    VerificationRequestState::Transitioned { verification } => {
                        if let SdkVerification::SasV1(sas) = verification {
                            break 'request sas;
                        }
                        let _ = self.request.cancel().await;
                        emit_new(VerificationStep::Cancelled(no_emoji(self.is_self())), &mut last);
                        return;
                    }
                    VerificationRequestState::Done => {
                        emit_new(VerificationStep::Done, &mut last);
                        return;
                    }
                    VerificationRequestState::Cancelled(info) => {
                        emit_new(VerificationStep::Cancelled(cancel_text(&info, self.is_self())), &mut last);
                        return;
                    }
                }
            }
        };

        // Phase 2: the emoji comparison.
        *self.sas.lock().await = Some(sas.clone());
        if !sas.we_started()
            && let Err(err) = sas.accept().await
        {
            tracing::warn!("could not accept emoji verification: {err}");
        }
        let mut changes = std::pin::pin!(sas.changes());
        let mut state = Some(sas.state());
        loop {
            let current = match state.take() {
                Some(s) => s,
                None => match changes.next().await {
                    Some(s) => s,
                    None => return,
                },
            };
            let step = match current {
                SasState::Created { .. } | SasState::Started { .. } | SasState::Accepted { .. } => {
                    VerificationStep::Waiting
                }
                SasState::KeysExchanged { .. } => match sas.emoji() {
                    Some(emoji) => VerificationStep::Compare(
                        emoji
                            .iter()
                            .map(|e| VerificationEmoji {
                                symbol: e.symbol.to_owned(),
                                name: e.description.to_owned(),
                            })
                            .collect(),
                    ),
                    None => {
                        let _ = sas.cancel().await;
                        VerificationStep::Cancelled(no_emoji(self.is_self()))
                    }
                },
                SasState::Confirmed => VerificationStep::Confirmed,
                SasState::Done { .. } => VerificationStep::Done,
                SasState::Cancelled(info) => VerificationStep::Cancelled(cancel_text(&info, self.is_self())),
            };
            let finished = matches!(step, VerificationStep::Done | VerificationStep::Cancelled(_));
            if emit_new(step, &mut last) || finished {
                return;
            }
        }
    }
}

fn no_emoji(own_device: bool) -> String {
    let other = if own_device { "Your other app" } else { "Their app" };
    format!(
        "{other} can’t compare emoji, and Tessera can’t use QR codes yet. Try it from another Matrix app."
    )
}

/// Why a verification stopped, worded for the user (the SDK's reasons are terse
/// and don't say who stopped it).
fn cancel_text(info: &CancelInfo, own_device: bool) -> String {
    tracing::info!(code = %info.cancel_code(), by_us = info.cancelled_by_us(), "verification cancelled: {}", info.reason());
    let by_us = info.cancelled_by_us();
    let other = if own_device { "your other device" } else { "they" };
    let other_app = if own_device { "your other device’s app" } else { "their app" };
    match info.cancel_code() {
        CancelCode::User if by_us => "You stopped the verification.".into(),
        CancelCode::User => {
            if own_device {
                "It was declined or closed on your other device.".into()
            } else {
                "They declined or closed the verification.".into()
            }
        }
        CancelCode::Timeout => format!(
            "No answer within {REQUEST_TIMEOUT_MINUTES} minutes. Start again while both apps are open and online."
        ),
        CancelCode::Accepted => "Another of your devices answered the request first.".into(),
        CancelCode::MismatchedSas | CancelCode::KeyMismatch | CancelCode::MismatchedCommitment => {
            "The emoji didn’t match, so nothing was confirmed. Try again; if they still differ, \
             someone may be interfering with the connection."
                .into()
        }
        CancelCode::UnknownMethod => no_emoji(own_device),
        CancelCode::UnknownTransaction | CancelCode::UnexpectedMessage | CancelCode::InvalidMessage => {
            format!(
                "The two apps got out of step ({by}: {code}). This usually happens when one side \
                 was restarted or answered an older request. Close the request on {other} and start again.",
                by = if by_us { "noticed here" } else { "reported by the other side" },
                code = info.cancel_code(),
            )
        }
        CancelCode::UserMismatch => format!(
            "The answer didn’t come from the expected account; {other_app} may be signed in to someone else."
        ),
        _ => format!("Stopped by {}: {}", if by_us { "Tessera" } else { other }, info.reason()),
    }
}

/// Exposed for tests that drive raw clients; the app uses [`Tessera`].
pub async fn watch_requests(client: &Client, mut on_request: impl FnMut(Verification) -> ControlFlow<()>) {
    let (tx, mut rx) = mpsc::unbounded_channel();
    // The user's own sessions ask over to-device messages…
    let own_tx = tx.clone();
    let own = client.add_event_handler(move |ev: ToDeviceKeyVerificationRequestEvent, client: Client| {
        let tx = own_tx.clone();
        async move {
            if Some(ev.sender.as_ref()) != client.user_id() {
                return;
            }
            if let Some(request) =
                client.encryption().get_verification_request(&ev.sender, &ev.content.transaction_id).await
            {
                let _ = tx.send(request);
            }
        }
    });
    // …other people in the direct chat. The SDK only keeps fresh requests, so old
    // ones in the history don't pop up again.
    let others = client.add_event_handler(move |ev: OriginalSyncRoomMessageEvent, client: Client| {
        let tx = tx.clone();
        async move {
            let MessageType::VerificationRequest(content) = &ev.content.msgtype else { return };
            if Some(content.to.as_ref()) != client.user_id() || Some(ev.sender.as_ref()) == client.user_id() {
                return;
            }
            if let Some(request) =
                client.encryption().get_verification_request(&ev.sender, ev.event_id.as_str()).await
                && !request.is_done()
                && !request.is_cancelled()
            {
                let _ = tx.send(request);
            }
        }
    });
    while let Some(request) = rx.recv().await {
        if on_request(Verification::new(request)).is_break() {
            break;
        }
    }
    client.remove_event_handler(own);
    client.remove_event_handler(others);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn confirmation_only_depends_on_verification() {
        let s = |verified, recovery| SecurityStatus { verified, recovery, backup: false };
        assert!(s(false, Recovery::NeedsKey).needs_confirmation());
        assert!(s(false, Recovery::NotSetUp).needs_confirmation());
        // Confirmed by another device that didn't share every secret: not "confirm it's
        // you" again, just the recovery key to finish.
        assert!(!s(true, Recovery::NeedsKey).needs_confirmation());
        assert!(s(true, Recovery::NeedsKey).needs_recovery_key());
        assert!(!s(false, Recovery::NeedsKey).needs_recovery_key());
        assert!(!s(true, Recovery::Ready).needs_confirmation());
        assert!(!s(true, Recovery::Ready).needs_recovery_key());
        // Only the master key missing (the usual case after confirming with another
        // device): the backup works, so no note.
        let with_backup = SecurityStatus { verified: true, recovery: Recovery::NeedsKey, backup: true };
        assert!(!with_backup.needs_recovery_key());
    }
}
