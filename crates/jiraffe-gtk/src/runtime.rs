use std::future::Future;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use gtk4::glib;
use tokio::runtime::{Builder, Runtime};
use tokio::sync::oneshot;
use tokio::task::AbortHandle;

/// Shared multi-thread Tokio runtime bridged cleanly to the GLib main loop.
///
/// All network, keyring, and filesystem I/O executes on Tokio worker/blocking threads.
/// Results are delivered back to the GTK/GLib main thread via runtime-agnostic
/// `tokio::sync::oneshot::Receiver` awaited inside `glib::MainContext::default().spawn_local`,
/// which wakes the GLib loop atomically with zero polling and zero blocking.
#[derive(Clone)]
pub struct AppRuntime {
    rt: Arc<Runtime>,
}

/// Handle for cancelling an in-flight background Tokio task (e.g. debounced search).
#[derive(Clone, Default)]
pub struct TaskHandle {
    abort: Option<AbortHandle>,
    cancelled: Arc<AtomicBool>,
}

impl TaskHandle {
    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::SeqCst);
        if let Some(abort) = &self.abort {
            abort.abort();
        }
    }

    #[cfg(test)]
    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst)
    }
}

impl AppRuntime {
    pub fn new() -> Result<Self, std::io::Error> {
        let rt = Builder::new_multi_thread()
            .worker_threads(4)
            .thread_name("jiraffe-tokio")
            .enable_all()
            .build()?;
        Ok(Self { rt: Arc::new(rt) })
    }

    /// Spawns `future` on the background Tokio runtime and invokes `on_complete` on the
    /// GLib main thread once it finishes (unless cancelled via the returned `TaskHandle`).
    pub fn spawn_ui<F, T, C>(&self, future: F, on_complete: C) -> TaskHandle
    where
        F: Future<Output = T> + Send + 'static,
        T: Send + 'static,
        C: FnOnce(T) + 'static,
    {
        let (tx, rx) = oneshot::channel();
        let cancelled = Arc::new(AtomicBool::new(false));
        let cancelled_for_ui = Arc::clone(&cancelled);

        let join = self.rt.spawn(async move {
            let value = future.await;
            let _ = tx.send(value);
        });
        let abort = join.abort_handle();

        glib::MainContext::default().spawn_local(async move {
            if let Ok(val) = rx.await {
                if !cancelled_for_ui.load(Ordering::SeqCst) {
                    on_complete(val);
                }
            }
        });

        TaskHandle {
            abort: Some(abort),
            cancelled,
        }
    }

    /// Spawns a debounced background task: sleeps `delay_ms` on Tokio before executing `future`.
    /// Cancelling the returned `TaskHandle` aborts both the timer and the in-flight request.
    pub fn spawn_debounced_ui<F, Fut, T, C>(
        &self,
        delay_ms: u64,
        make_future: F,
        on_complete: C,
    ) -> TaskHandle
    where
        F: FnOnce() -> Fut + Send + 'static,
        Fut: Future<Output = T> + Send + 'static,
        T: Send + 'static,
        C: FnOnce(T) + 'static,
    {
        let cancelled = Arc::new(AtomicBool::new(false));
        let cancelled_bg = Arc::clone(&cancelled);
        let cancelled_ui = Arc::clone(&cancelled);
        let (tx, rx) = oneshot::channel();

        let join = self.rt.spawn(async move {
            if delay_ms > 0 {
                tokio::time::sleep(Duration::from_millis(delay_ms)).await;
            }
            if cancelled_bg.load(Ordering::SeqCst) {
                return;
            }
            let value = make_future().await;
            if !cancelled_bg.load(Ordering::SeqCst) {
                let _ = tx.send(value);
            }
        });
        let abort = join.abort_handle();

        glib::MainContext::default().spawn_local(async move {
            if let Ok(val) = rx.await {
                if !cancelled_ui.load(Ordering::SeqCst) {
                    on_complete(val);
                }
            }
        });

        TaskHandle {
            abort: Some(abort),
            cancelled,
        }
    }

    /// Spawns a fire-and-forget async task on the Tokio runtime (e.g. background persistence).
    pub fn spawn_detached<F>(&self, future: F)
    where
        F: Future<Output = ()> + Send + 'static,
    {
        self.rt.spawn(future);
    }

    /// Executes a future to completion inside tests or CLI setup.
    #[cfg(test)]
    pub fn block_on<F: Future>(&self, future: F) -> F::Output {
        self.rt.block_on(future)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn runtime_executes_and_cancels_tasks() {
        let rt = AppRuntime::new().expect("tokio runtime");
        let val = rt.block_on(async {
            let (tx, rx) = oneshot::channel();
            tokio::spawn(async move {
                let _ = tx.send(42);
            });
            rx.await.unwrap()
        });
        assert_eq!(val, 42);

        let handle = TaskHandle::default();
        assert!(!handle.is_cancelled());
        handle.cancel();
        assert!(handle.is_cancelled());
    }
}
