//! A tiny scripted SMTP server for tests.
//!
//! It speaks plain-text SMTP with `AUTH PLAIN`, records every accepted
//! message, refuses recipients at `refused.example` with 550 and defers
//! recipients at `busy.example` with 451.

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};

use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};

/// One message the server accepted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Delivered {
    /// Envelope sender.
    pub mail_from: String,
    /// Envelope recipients.
    pub rcpt_to: Vec<String>,
    /// Message data as received (dot-unstuffing is not needed by the tests).
    pub data: String,
}

/// Messages accepted so far.
pub type Mailbag = Arc<Mutex<Vec<Delivered>>>;

/// Start the server on a free local port.
///
/// Input: the bag that collects accepted messages. Returns the address.
pub async fn start(bag: Mailbag) -> SocketAddr {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        while let Ok((socket, _)) = listener.accept().await {
            tokio::spawn(serve(socket, bag.clone()));
        }
    });
    addr
}

/// The address between `<` and `>` of a MAIL or RCPT line.
fn address_of(line: &str) -> String {
    line.split_once('<')
        .and_then(|(_, rest)| rest.split_once('>'))
        .map(|(addr, _)| addr.to_string())
        .unwrap_or_default()
}

/// Serve one connection until QUIT or disconnect.
async fn serve(socket: TcpStream, bag: Mailbag) {
    let (read, mut write) = socket.into_split();
    let mut lines = BufReader::new(read).lines();
    write.write_all(b"220 fake ESMTP ready\r\n").await.unwrap();
    let (mut mail_from, mut rcpt_to) = (String::new(), Vec::new());
    while let Ok(Some(line)) = lines.next_line().await {
        let upper = line.to_ascii_uppercase();
        let reply: String = if upper.starts_with("EHLO") {
            "250-fake\r\n250 AUTH PLAIN LOGIN\r\n".into()
        } else if upper.starts_with("AUTH") {
            "235 2.7.0 authenticated\r\n".into()
        } else if upper.starts_with("MAIL FROM") {
            mail_from = address_of(&line);
            rcpt_to.clear();
            "250 2.1.0 ok\r\n".into()
        } else if upper.starts_with("RCPT TO") {
            let addr = address_of(&line);
            if addr.ends_with("@refused.example") {
                "550 5.1.1 no such user\r\n".into()
            } else if addr.ends_with("@busy.example") {
                "451 4.3.0 try again later\r\n".into()
            } else {
                rcpt_to.push(addr);
                "250 2.1.5 ok\r\n".into()
            }
        } else if upper == "DATA" {
            write.write_all(b"354 go ahead\r\n").await.unwrap();
            let mut data = String::new();
            while let Ok(Some(body_line)) = lines.next_line().await {
                if body_line == "." {
                    break;
                }
                data.push_str(&body_line);
                data.push_str("\r\n");
            }
            bag.lock().unwrap().push(Delivered { mail_from: mail_from.clone(), rcpt_to: rcpt_to.clone(), data });
            "250 2.0.0 queued\r\n".into()
        } else if upper == "RSET" {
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
