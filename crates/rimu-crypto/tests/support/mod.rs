//! Watching a local port for the S/MIME tests that must see no network
//! use: a sample certificate names an address on this machine for its
//! issuer or its revocation state, a test listens there, and nobody may
//! come.

use std::io::ErrorKind;
use std::net::{Ipv4Addr, TcpListener};

/// A port on this machine that a test is listening on.
pub struct WatchedPort {
    /// The listener; it does not block, so asking it who came returns at
    /// once.
    listener: TcpListener,
    /// The port, for messages.
    port: u16,
}

/// Start listening on a port of 127.0.0.1.
///
/// Input: the port (a sample certificate carries it, so it is fixed).
/// Returns the watched port, or the reason it cannot be watched: the port
/// is taken by another listener, or the listener cannot be made
/// nonblocking. A test that got an error here has observed nothing and
/// must fail.
pub fn watch_port(port: u16) -> Result<WatchedPort, String> {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, port))
        .map_err(|error| format!("cannot listen on 127.0.0.1:{port}, so nothing can be observed there: {error}"))?;
    listener
        .set_nonblocking(true)
        .map_err(|error| format!("cannot make the listener on 127.0.0.1:{port} nonblocking: {error}"))?;
    Ok(WatchedPort { listener, port })
}

impl WatchedPort {
    /// Whether nobody has connected to the port since it was watched (or
    /// since the last connection this reported).
    ///
    /// Returns `Ok` only when the listener says there is no connection
    /// waiting (`ErrorKind::WouldBlock`). A connection is an error that
    /// names the peer, and any other answer of the listener is an error
    /// too: it is not an observation of silence.
    pub fn nobody_came(&self) -> Result<(), String> {
        let port = self.port;
        match self.listener.accept() {
            Ok((_, peer)) => Err(format!("{peer} connected to 127.0.0.1:{port}")),
            Err(error) if error.kind() == ErrorKind::WouldBlock => Ok(()),
            Err(error) => Err(format!("the listener on 127.0.0.1:{port} failed, so nothing was observed: {error}")),
        }
    }
}
