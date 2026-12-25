//! Uploading a message under a limit on standing still.
//!
//! A large message over a slow line takes as long as it takes, so an upload
//! has no limit on its whole duration: [`Upload`] fails it only when the
//! connection takes nothing more for a while. What the server does with the
//! message afterwards has its own limit, kept by the caller.

use std::future::Future;
use std::io;
use std::pin::Pin;
use std::task::{Context, Poll};
use std::time::Duration;

use tokio::io::{AsyncRead, AsyncWrite, AsyncWriteExt, ReadBuf};
use tokio::time::Sleep;

/// The line that ends the data of an SMTP message, and the end of the line
/// before it.
const END_OF_DATA: &[u8] = b"\r\n.\r\n";

/// Send the data of an SMTP message without its end.
///
/// Inputs: the connection, after the server asked for the data, and the raw
/// message. A dot at the start of a line goes out doubled (RFC 5321, 4.5.2),
/// also after a CR or LF alone, as mail-send's `write_message` does it; that
/// call sends the end too, and has no place to do something before. Returns
/// once the connection took everything, or its error. The server cannot have
/// the message until [`write_end`].
pub(crate) async fn write_body<S: AsyncWrite + Unpin>(stream: &mut S, message: &[u8]) -> io::Result<()> {
    let mut written = 0;
    let mut starts_line = false;
    for (at, byte) in message.iter().enumerate() {
        if *byte == b'.' && starts_line {
            stream.write_all(&message[written..at]).await?;
            stream.write_all(b".").await?;
            written = at;
        }
        starts_line = matches!(byte, b'\r' | b'\n');
    }
    stream.write_all(&message[written..]).await?;
    stream.flush().await
}

/// Send the end of an SMTP message whose data went out with [`write_body`].
///
/// Input: the connection. Returns once it took the end, or its error, after
/// which the server may have the message or not ([`Upload::took_final_dot`]).
pub(crate) async fn write_end<S: AsyncWrite + Unpin>(stream: &mut S) -> io::Result<()> {
    stream.write_all(END_OF_DATA).await?;
    stream.flush().await
}

/// A connection borrowed for uploading one message.
///
/// Writes and flushes go through to the connection. One that makes no
/// progress within the limit fails with [`io::ErrorKind::TimedOut`]; each
/// one that does starts the limit anew. Reads go through without a limit.
/// A TLS connection holds up to 64 KB back until the network takes them,
/// and a flush counts as one step, so an upload slower than about 1 KB/s
/// can still fail.
pub(crate) struct Upload<'a, S> {
    /// The connection.
    stream: &'a mut S,
    /// How long it may take nothing.
    limit: Duration,
    /// Runs while a write or flush waits for the connection.
    waiting: Option<Pin<Box<Sleep>>>,
    /// The last bytes the connection took, oldest first.
    tail: [u8; 5],
}

impl<'a, S> Upload<'a, S> {
    /// Borrow a connection for an upload.
    ///
    /// Inputs: the connection and how long it may take nothing before the
    /// upload fails. Returns the wrapper to write through.
    pub(crate) fn new(stream: &'a mut S, limit: Duration) -> Self {
        Upload { stream, limit, waiting: None, tail: [0; 5] }
    }

    /// Whether the connection took the end of an SMTP message.
    ///
    /// Returns true once the last bytes it took are the line with only a dot
    /// that ends DATA. A dot at the start of a line of the message goes out
    /// doubled, so nothing before the end reads like this, and while it is
    /// false the server cannot have the whole message.
    pub(crate) fn took_final_dot(&self) -> bool {
        self.tail == *END_OF_DATA
    }

    /// Hold one step of the connection to the limit.
    ///
    /// Inputs: the task's context and what the step returned. Returns it as
    /// it is, or a timeout once the steps have been pending for the limit.
    fn limited<T>(&mut self, cx: &mut Context<'_>, step: Poll<io::Result<T>>) -> Poll<io::Result<T>> {
        if step.is_ready() {
            self.waiting = None;
            return step;
        }
        let limit = self.limit;
        let waiting = self.waiting.get_or_insert_with(|| Box::pin(tokio::time::sleep(limit)));
        match waiting.as_mut().poll(cx) {
            Poll::Ready(()) => Poll::Ready(Err(io::ErrorKind::TimedOut.into())),
            Poll::Pending => Poll::Pending,
        }
    }
}

impl<S: AsyncWrite + Unpin> AsyncWrite for Upload<'_, S> {
    fn poll_write(self: Pin<&mut Self>, cx: &mut Context<'_>, buf: &[u8]) -> Poll<io::Result<usize>> {
        let this = self.get_mut();
        let step = Pin::new(&mut *this.stream).poll_write(cx, buf);
        if let Poll::Ready(Ok(taken)) = &step {
            let last = &buf[taken.saturating_sub(this.tail.len())..*taken];
            this.tail.rotate_left(last.len());
            let kept = this.tail.len() - last.len();
            this.tail[kept..].copy_from_slice(last);
        }
        this.limited(cx, step)
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        let step = Pin::new(&mut *this.stream).poll_flush(cx);
        this.limited(cx, step)
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        let step = Pin::new(&mut *this.stream).poll_shutdown(cx);
        this.limited(cx, step)
    }
}

impl<S: AsyncRead + Unpin> AsyncRead for Upload<'_, S> {
    fn poll_read(self: Pin<&mut Self>, cx: &mut Context<'_>, buf: &mut ReadBuf<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut *self.get_mut().stream).poll_read(cx, buf)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use mail_send::SmtpClient;
    use tokio::io::AsyncReadExt;
    use tokio::time::Instant;

    /// The limit the tests upload under.
    const LIMIT: Duration = Duration::from_secs(60);

    /// Body and end together are what mail-send writes for the message.
    #[tokio::test]
    async fn the_body_and_the_end_are_the_message_as_smtp_wants_it() {
        for message in ["", ".", "Hi", "..", ".a\r\n.\r\n", "a\r\n.b\r\n..c\n.d\r.e.\r\n", "\r\n.\r\n.", "a.b\r\n"] {
            let (mut near, mut far) = tokio::io::duplex(1000);
            write_body(&mut near, message.as_bytes()).await.unwrap();
            write_end(&mut near).await.unwrap();
            drop(near);
            let (mut ours, mut theirs) = (Vec::new(), Vec::new());
            far.read_to_end(&mut ours).await.unwrap();
            let (near, mut far) = tokio::io::duplex(1000);
            let mut client = SmtpClient { stream: near, timeout: LIMIT };
            client.write_message(message.as_bytes()).await.unwrap();
            drop(client);
            far.read_to_end(&mut theirs).await.unwrap();
            assert_eq!(ours.escape_ascii().to_string(), theirs.escape_ascii().to_string(), "{message:?}");
        }
    }

    #[tokio::test(start_paused = true)]
    async fn a_slow_upload_passes_however_long_it_takes() {
        let (mut near, mut far) = tokio::io::duplex(1000);
        let reader = tokio::spawn(async move {
            let mut read = 0;
            let mut buffer = [0; 1000];
            while read < 20_000 {
                tokio::time::sleep(LIMIT - Duration::from_secs(1)).await;
                read += far.read(&mut buffer).await.unwrap();
            }
        });
        let started = Instant::now();
        let mut upload = Upload::new(&mut near, LIMIT);
        upload.write_all(&[b'a'; 20_000]).await.unwrap();
        upload.flush().await.unwrap();
        assert!(started.elapsed() > LIMIT * 15, "{:?}", started.elapsed());
        reader.await.unwrap();
    }

    #[tokio::test(start_paused = true)]
    async fn an_upload_that_stands_still_fails_after_the_limit() {
        let (mut near, _far) = tokio::io::duplex(1000);
        let started = Instant::now();
        let failed = Upload::new(&mut near, LIMIT).write_all(&[b'a'; 20_000]).await.unwrap_err();
        assert_eq!(failed.kind(), io::ErrorKind::TimedOut);
        assert_eq!(started.elapsed().as_secs(), LIMIT.as_secs());
    }

    #[tokio::test]
    async fn the_final_dot_counts_only_once_it_was_taken_whole() {
        let (mut near, _far) = tokio::io::duplex(8);
        let mut upload = Upload::new(&mut near, Duration::from_millis(20));
        upload.write_all(b"Hi").await.unwrap();
        assert!(!upload.took_final_dot());
        upload.write_all(b"\r\n.\r").await.unwrap();
        assert!(!upload.took_final_dot());
        upload.write_all(b"\n").await.unwrap();
        assert!(upload.took_final_dot());

        // One byte short: the connection has no room for the last one.
        let (mut near, _far) = tokio::io::duplex(8);
        let mut upload = Upload::new(&mut near, Duration::from_millis(20));
        upload.write_all(b"Good\r\n.\r\n").await.unwrap_err();
        assert!(!upload.took_final_dot());
    }
}
