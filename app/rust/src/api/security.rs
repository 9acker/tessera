//! Confirming this session (recovery key or another session) for Dart.

use std::ops::ControlFlow;
use std::sync::Arc;

use anyhow::Result;
use flutter_rust_bridge::frb;
use tessera_core::security::{Recovery, SecurityStatus, Verification, VerificationStep};

use super::client::{on_runtime, TesseraClient};
use crate::frb_generated::StreamSink;

pub enum RecoveryState {
    Unknown,
    Ready,
    NeedsKey,
    NotSetUp,
}

pub struct SecurityInfo {
    /// Trusted by the user's identity. Until then old messages stay locked.
    pub verified: bool,
    pub recovery: RecoveryState,
    /// Show the "confirm it's you" prompt.
    pub needs_confirmation: bool,
    /// Confirmed, but the recovery key is needed to finish (backup access).
    pub needs_recovery_key: bool,
}

impl From<SecurityStatus> for SecurityInfo {
    fn from(s: SecurityStatus) -> Self {
        Self {
            verified: s.verified,
            needs_confirmation: s.needs_confirmation(),
            needs_recovery_key: s.needs_recovery_key(),
            recovery: match s.recovery {
                Recovery::Unknown => RecoveryState::Unknown,
                Recovery::Ready => RecoveryState::Ready,
                Recovery::NeedsKey => RecoveryState::NeedsKey,
                Recovery::NotSetUp => RecoveryState::NotSetUp,
            },
        }
    }
}

impl TesseraClient {
    /// Emits the current security status, then every change.
    pub async fn watch_security(&self, sink: StreamSink<SecurityInfo>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_security(move |s| match sink.add(s.into()) {
                    Ok(()) => ControlFlow::Continue(()),
                    Err(_) => ControlFlow::Break(()),
                })
                .await;
            Ok(())
        })
        .await
    }

    /// Unlocks this session with the recovery key or passphrase. Errors are worded
    /// for the user ("That recovery key or passphrase doesn't match").
    pub async fn recover(&self, key: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { Ok(inner.recover(&key).await?) }).await
    }

    /// Sets up recovery and returns the recovery key to show the user once.
    pub async fn enable_recovery(&self) -> Result<String> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.enable_recovery().await }).await
    }

    pub async fn has_other_sessions(&self) -> Result<bool> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.has_other_sessions().await }).await
    }

    /// Asks the user's other sessions to confirm this one.
    pub async fn verify_with_other_session(&self) -> Result<SessionVerification> {
        let inner = self.inner.clone();
        let v = on_runtime(async move { inner.verify_with_other_session().await }).await?;
        Ok(SessionVerification { inner: Arc::new(v) })
    }

    /// Starts verifying another person, in the direct chat with them.
    pub async fn verify_user(&self, user_id: String) -> Result<SessionVerification> {
        let inner = self.inner.clone();
        let v = on_runtime(async move { inner.verify_user(&user_id).await }).await?;
        Ok(SessionVerification { inner: Arc::new(v) })
    }

    /// Accepts a verified person's changed identity as unverified.
    pub async fn withdraw_verification(&self, user_id: String) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.withdraw_verification(&user_id).await }).await
    }

    /// Emits every verification request: from the user's other sessions, and
    /// from other people.
    pub async fn watch_verification_requests(&self, sink: StreamSink<SessionVerification>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch_verification_requests(move |v| {
                    match sink.add(SessionVerification { inner: Arc::new(v) }) {
                        Ok(()) => ControlFlow::Continue(()),
                        Err(_) => ControlFlow::Break(()),
                    }
                })
                .await;
            Ok(())
        })
        .await
    }
}

/// A running emoji verification with another of the user's sessions, or with
/// another person.
#[frb(opaque)]
pub struct SessionVerification {
    inner: Arc<Verification>,
}

pub enum VerificationStage {
    /// Another session asks; offer Accept / Decline.
    Incoming,
    Waiting,
    /// Show `emojis` and ask whether they match.
    Compare,
    /// Confirmed here; the other session still has to.
    Confirmed,
    Done,
    Cancelled,
}

pub struct VerificationEmoji {
    pub symbol: String,
    pub name: String,
}

pub struct VerificationUpdate {
    pub stage: VerificationStage,
    pub emojis: Vec<VerificationEmoji>,
    pub reason: Option<String>,
}

impl From<VerificationStep> for VerificationUpdate {
    fn from(step: VerificationStep) -> Self {
        let (stage, emojis, reason) = match step {
            VerificationStep::Incoming => (VerificationStage::Incoming, vec![], None),
            VerificationStep::Waiting => (VerificationStage::Waiting, vec![], None),
            VerificationStep::Compare(e) => (
                VerificationStage::Compare,
                e.into_iter().map(|e| VerificationEmoji { symbol: e.symbol, name: e.name }).collect(),
                None,
            ),
            VerificationStep::Confirmed => (VerificationStage::Confirmed, vec![], None),
            VerificationStep::Done => (VerificationStage::Done, vec![], None),
            VerificationStep::Cancelled(r) => (VerificationStage::Cancelled, vec![], Some(r)),
        };
        Self { stage, emojis, reason }
    }
}

impl SessionVerification {
    pub(crate) fn new(inner: Arc<Verification>) -> Self {
        Self { inner }
    }

    /// The person being verified; `None` for the user's own sessions.
    #[frb(sync)]
    pub fn other_user_id(&self) -> Option<String> {
        self.inner.other_user()
    }

    pub async fn watch(&self, sink: StreamSink<VerificationUpdate>) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move {
            inner
                .watch(move |step| match sink.add(step.into()) {
                    Ok(()) => ControlFlow::Continue(()),
                    Err(_) => ControlFlow::Break(()),
                })
                .await;
            Ok(())
        })
        .await
    }

    pub async fn accept(&self) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.accept().await }).await
    }

    pub async fn confirm(&self) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.confirm().await }).await
    }

    pub async fn mismatch(&self) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.mismatch().await }).await
    }

    pub async fn cancel(&self) -> Result<()> {
        let inner = self.inner.clone();
        on_runtime(async move { inner.cancel().await }).await
    }
}
