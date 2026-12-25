//! A tiny scripted SMTP server for tests.
//!
//! It speaks plain-text SMTP with `AUTH PLAIN`, records every accepted
//! message, refuses recipients at `refused.example` with 550 and defers
//! recipients at `busy.example` with 451. A recipient at `cut.example` makes
//! it hang up at RCPT (before any message data); one at `drop.example` makes
//! it keep the message and hang up before its final reply; one at
//! `gated.example` makes it keep the message and wait for the [`Gate`]
//! before replying. One at `asked.example` makes it wait for the [`Gate`]
//! before it asks for the data, and one at `halfway.example` after the first
//! 100 lines of it. How it takes the message data can be scripted too: at
//! `crawl.example` a little every 20 ms, at `stall.example` only the first
//! of it, at `large.example` the first of it before it answers 552 and hangs
//! up, and at `cutoff.example` the first of it before it hangs up. At
//! `late.example` it takes the data and replies after half a second, at
//! `silent.example` never. A recipient at `slammed.example` is refused with
//! 550 and one at `busyslam.example` deferred with 451, both followed by a hang-up; at
//! `toobig.example` it takes the data, answers 552 and hangs up at the RSET.
//! An address at `mail550.held.example` (a sender), `rcpt451.held.example`,
//! `data554.held.example` or `end552.held.example` (a recipient), with any
//! 4xx or 5xx code, gets that code at that point, and the RSET after it is
//! answered only once the [`Gate`] opens. At `body552.stuck.example`, with
//! any such code, it gives that code after the first line of the data, reads
//! nothing from then on and does not hang up.

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::net::TcpListener;
use tokio::sync::Notify;

/// One message the server accepted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Delivered {
    /// The name the client gave itself in EHLO.
    pub helo: String,
    /// Envelope sender.
    pub mail_from: String,
    /// Envelope recipients.
    pub rcpt_to: Vec<String>,
    /// Message data as received (dot-unstuffing is not needed by the tests).
    pub data: String,
}

/// Messages accepted so far.
pub type Mailbag = Arc<Mutex<Vec<Delivered>>>;

/// Holds one of the server's replies until the test lets it go.
#[derive(Debug, Default)]
pub struct Gate {
    /// Signalled once the client waits for that reply.
    pub arrived: Notify,
    /// Signal it to let the server send that reply.
    pub release: Notify,
}

/// Start the server on a free local port.
///
/// Input: the bag that collects accepted messages. Returns the address.
pub async fn start(bag: Mailbag) -> SocketAddr {
    start_gated(bag, Arc::new(Gate::default())).await
}

/// Start the server on a free local port with a gate for `gated.example`.
///
/// Inputs: the bag that collects accepted messages and the gate. Returns the address.
pub async fn start_gated(bag: Mailbag, gate: Arc<Gate>) -> SocketAddr {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        while let Ok((socket, _)) = listener.accept().await {
            serve_on(socket, bag.clone(), gate.clone());
        }
    });
    addr
}

/// Serve one connection in the background.
///
/// Inputs: the server's end of the connection (a socket, or a pipe whose
/// buffer the test chose), the bag and the gate.
pub fn serve_on<S>(connection: S, bag: Mailbag, gate: Arc<Gate>)
where
    S: AsyncRead + AsyncWrite + Send + 'static,
{
    tokio::spawn(serve(connection, bag, gate));
}

/// The address between `<` and `>` of a MAIL or RCPT line.
fn address_of(line: &str) -> String {
    line.split_once('<')
        .and_then(|(_, rest)| rest.split_once('>'))
        .map(|(addr, _)| addr.to_string())
        .unwrap_or_default()
}

/// The refusal scripted by an address at `held.example`.
///
/// Inputs: the address and the point the conversation is at: `mail`, `rcpt`,
/// `data` or `end`. Returns the reply line when the address asks for one there.
fn refusal_at(address: &str, point: &str) -> Option<String> {
    scripted(address, ".held.example", point)
}

/// The reply line scripted by an address under a domain.
///
/// Inputs: the address, the domain and the point the conversation is at.
/// Returns the line when the address asks for one there.
fn scripted(address: &str, domain: &str, point: &str) -> Option<String> {
    let code = address.split_once('@')?.1.strip_suffix(domain)?.strip_prefix(point)?;
    Some(format!("{code} {}.0.0 not now\r\n", &code[..1]))
}

/// Serve one connection until QUIT or disconnect.
///
/// Inputs: the connection, the bag for accepted messages and the gate for
/// `gated.example` recipients.
async fn serve<S: AsyncRead + AsyncWrite>(connection: S, bag: Mailbag, gate: Arc<Gate>) {
    let (read, mut write) = tokio::io::split(connection);
    let mut lines = BufReader::new(read).lines();
    write.write_all(b"220 fake ESMTP ready\r\n").await.unwrap();
    let (mut helo, mut mail_from, mut rcpt_to) = (String::new(), String::new(), Vec::new());
    let mut holds_reset = false;
    while let Ok(Some(line)) = lines.next_line().await {
        let upper = line.to_ascii_uppercase();
        let reply: String = if upper.starts_with("EHLO") {
            helo = line[4..].trim().to_string();
            "250-fake\r\n250 AUTH PLAIN LOGIN\r\n".into()
        } else if upper.starts_with("AUTH") {
            "235 2.7.0 authenticated\r\n".into()
        } else if upper.starts_with("MAIL FROM") {
            mail_from = address_of(&line);
            rcpt_to.clear();
            let refusal = refusal_at(&mail_from, "mail");
            holds_reset = refusal.is_some();
            refusal.unwrap_or_else(|| "250 2.1.0 ok\r\n".into())
        } else if upper.starts_with("RCPT TO") {
            let addr = address_of(&line);
            if addr.ends_with("@cut.example") {
                break;
            }
            let slammed: Option<&[u8]> = if addr.ends_with("@slammed.example") {
                Some(b"550 5.1.1 no such user\r\n")
            } else if addr.ends_with("@busyslam.example") {
                Some(b"451 4.3.0 try again later\r\n")
            } else {
                None
            };
            if let Some(reply) = slammed {
                let _ = write.write_all(reply).await;
                break;
            }
            if let Some(refusal) = refusal_at(&addr, "rcpt") {
                holds_reset = true;
                refusal
            } else if addr.ends_with("@refused.example") {
                "550 5.1.1 no such user\r\n".into()
            } else if addr.ends_with("@busy.example") {
                "451 4.3.0 try again later\r\n".into()
            } else {
                rcpt_to.push(addr);
                "250 2.1.5 ok\r\n".into()
            }
        } else if let Some(refusal) =
            rcpt_to.iter().find_map(|rcpt| refusal_at(rcpt, "data")).filter(|_| upper == "DATA")
        {
            holds_reset = true;
            refusal
        } else if upper == "DATA" {
            let is_at = |domain: &str| rcpt_to.iter().any(|rcpt| rcpt.ends_with(domain));
            if is_at("@asked.example") {
                gate.arrived.notify_one();
                gate.release.notified().await;
            }
            if write.write_all(b"354 go ahead\r\n").await.is_err() {
                break;
            }
            let mut data = String::new();
            let (mut line_count, mut ended) = (0, false);
            while let Ok(Some(body_line)) = lines.next_line().await {
                line_count += 1;
                if let Some(refusal) = rcpt_to.iter().find_map(|rcpt| scripted(rcpt, ".stuck.example", "body")) {
                    let _ = write.write_all(refusal.as_bytes()).await;
                    std::future::pending::<()>().await;
                }
                if line_count % 100 == 0 {
                    if is_at("@crawl.example") {
                        tokio::time::sleep(Duration::from_millis(20)).await;
                    } else if is_at("@stall.example") {
                        std::future::pending::<()>().await;
                    } else if is_at("@halfway.example") && line_count == 100 {
                        gate.arrived.notify_one();
                        gate.release.notified().await;
                    } else if is_at("@large.example") {
                        let _ = write.write_all(b"552 5.3.4 message too big\r\n").await;
                        return;
                    } else if is_at("@cutoff.example") {
                        return;
                    }
                }
                if body_line == "." {
                    ended = true;
                    break;
                }
                data.push_str(&body_line);
                data.push_str("\r\n");
            }
            if !ended {
                // The client hung up in the middle: no server keeps that.
                return;
            }
            if is_at("@toobig.example") {
                let _ = write.write_all(b"552 5.3.4 message too big\r\n").await;
                // The RSET that follows is never answered.
                let _ = lines.next_line().await;
                break;
            }
            if let Some(refusal) = rcpt_to.iter().find_map(|rcpt| refusal_at(rcpt, "end")) {
                holds_reset = true;
                if write.write_all(refusal.as_bytes()).await.is_err() {
                    break;
                }
                continue;
            }
            bag.lock().unwrap().push(Delivered {
                helo: helo.clone(),
                mail_from: mail_from.clone(),
                rcpt_to: rcpt_to.clone(),
                data,
            });
            if is_at("@drop.example") {
                break;
            }
            if is_at("@late.example") {
                tokio::time::sleep(Duration::from_millis(500)).await;
            }
            if is_at("@silent.example") {
                std::future::pending::<()>().await;
            }
            if is_at("@gated.example") {
                gate.arrived.notify_one();
                gate.release.notified().await;
            }
            "250 2.0.0 queued\r\n".into()
        } else if upper == "RSET" {
            if std::mem::take(&mut holds_reset) {
                gate.arrived.notify_one();
                gate.release.notified().await;
            }
            rcpt_to.clear();
            "250 2.0.0 reset\r\n".into()
        } else if upper == "QUIT" {
            let _ = write.write_all(b"221 2.0.0 bye\r\n").await;
            break;
        } else {
            "502 5.5.1 not implemented\r\n".into()
        };
        if write.write_all(reply.as_bytes()).await.is_err() {
            break;
        }
    }
}
