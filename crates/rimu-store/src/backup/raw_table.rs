//! Reading whole tables row by row, from a database that may be of an
//! older schema or damaged.
//!
//! No joins and no indexes: each table is read on its own, in the order of
//! its key, and put together by the caller. A column an older schema does
//! not have reads as absent. Where a page cannot be read, the table is read
//! from its other end as well, so one bad page costs the rows on it and not
//! the table.

use std::collections::{HashMap, HashSet};

use rusqlite::types::{Value, ValueRef};
use rusqlite::Connection;

/// A table to read: its name, the columns wanted and the key it is stored by.
#[derive(Debug, Clone, Copy)]
pub(super) struct Table {
    /// The table.
    pub name: &'static str,
    /// The columns to read.
    pub columns: &'static [&'static str],
    /// The columns of its primary key, which are among `columns`.
    pub key: &'static [&'static str],
}

/// One row: its values by column. A column the table does not have is absent.
#[derive(Debug, Clone, Default)]
pub(super) struct RawRow(HashMap<&'static str, Value>);

/// The rows of a table that could be read.
#[derive(Debug, Default)]
pub(super) struct RawTable {
    /// The rows, in the order of the key.
    pub rows: Vec<RawRow>,
    /// Whether these are all of them.
    pub complete: bool,
    /// How many of them were read from the start of the table. Between these and
    /// the others some are missing, if any are.
    pub from_start: usize,
}

impl RawRow {
    /// A text column; `None` when it is NULL or absent.
    ///
    /// Bytes or a number are there only through damage. They read as in SQLite's
    /// own conversion to text, with bytes that are no UTF-8 replaced: what the
    /// user wrote may be in them, and what makes no sense is for the caller to
    /// find out ([`RawRow::is_garbled`]).
    pub fn text(&self, column: &str) -> Option<String> {
        match self.0.get(column)? {
            Value::Text(text) => Some(text.clone()),
            Value::Blob(bytes) => Some(String::from_utf8_lossy(bytes).into_owned()),
            Value::Integer(number) => Some(number.to_string()),
            Value::Real(number) => Some(number.to_string()),
            Value::Null => None,
        }
    }

    /// Whether a text column has something else than text that is UTF-8.
    pub fn is_garbled(&self, column: &str) -> bool {
        match self.0.get(column) {
            Some(Value::Blob(_) | Value::Integer(_) | Value::Real(_)) => true,
            Some(Value::Text(_) | Value::Null) | None => false,
        }
    }

    /// Whether a column is NULL or absent.
    pub fn is_null(&self, column: &str) -> bool {
        matches!(self.0.get(column), Some(Value::Null) | None)
    }

    /// Whether an integer column has something else than a number or NULL.
    pub fn is_no_int(&self, column: &str) -> bool {
        match self.0.get(column) {
            Some(Value::Blob(_) | Value::Text(_) | Value::Real(_)) => true,
            Some(Value::Integer(_) | Value::Null) | None => false,
        }
    }

    /// A text column that is never NULL; empty when it is absent.
    pub fn text_or_empty(&self, column: &str) -> String {
        self.text(column).unwrap_or_default()
    }

    /// An integer column; `None` when it is NULL, absent or no integer.
    pub fn int(&self, column: &str) -> Option<i64> {
        match self.0.get(column) {
            Some(Value::Integer(number)) => Some(*number),
            Some(Value::Null | Value::Real(_) | Value::Text(_) | Value::Blob(_)) | None => None,
        }
    }

    /// A yes/no column. Inputs: the column and what it means when absent.
    pub fn flag(&self, column: &str, absent: bool) -> bool {
        self.int(column).map_or(absent, |number| number != 0)
    }

    /// A column of bytes, which damage may have marked as text; `None` when it is
    /// NULL, absent or a number.
    pub fn bytes(&self, column: &str) -> Option<&[u8]> {
        match self.0.get(column)? {
            Value::Blob(bytes) => Some(bytes),
            Value::Text(text) => Some(text.as_bytes()),
            Value::Null | Value::Integer(_) | Value::Real(_) => None,
        }
    }

    /// The values of the key, to know a row again.
    fn key(&self, table: &Table) -> Vec<String> {
        table.key.iter().map(|column| format!("{:?}", self.0.get(column))).collect()
    }
}

/// Read a table.
///
/// Inputs: the connection and the table. A table the database does not have
/// (an older schema) is empty and complete. Returns what could be read.
pub(super) fn read(conn: &Connection, table: &Table) -> RawTable {
    let unreadable = || RawTable { rows: Vec::new(), complete: false, from_start: 0 };
    let Ok(present) = columns_of(conn, table.name) else { return unreadable() };
    if present.is_empty() {
        return RawTable { rows: Vec::new(), complete: true, from_start: 0 };
    }
    let columns: Vec<&'static str> = table.columns.iter().copied().filter(|c| present.contains(*c)).collect();
    let mut forward = Vec::new();
    if scan(conn, table, &columns, false, &HashSet::new(), &mut forward).is_ok() {
        return RawTable { from_start: forward.len(), rows: forward, complete: true };
    }
    let seen: HashSet<Vec<String>> = forward.iter().map(|row| row.key(table)).collect();
    let mut backward = Vec::new();
    // Its error is the one above: the table is incomplete either way.
    let _ = scan(conn, table, &columns, true, &seen, &mut backward);
    backward.reverse();
    let from_start = forward.len();
    forward.append(&mut backward);
    RawTable { rows: forward, complete: false, from_start }
}

/// Whether the database has a table. Inputs: the connection and its name.
/// Returns false also when that cannot be read.
pub(super) fn exists(conn: &Connection, table: &str) -> bool {
    columns_of(conn, table).is_ok_and(|columns| !columns.is_empty())
}

/// The names of a table's columns. Returns none for a table that is not there.
fn columns_of(conn: &Connection, table: &str) -> rusqlite::Result<HashSet<String>> {
    let mut stmt = conn.prepare("SELECT name FROM pragma_table_info(?1)")?;
    let rows = stmt.query_map([table], |row| row.get(0))?;
    rows.collect()
}

/// Read rows from one end of a table until its other end, a row of `stop`
/// or the first error.
///
/// Inputs: the connection, the table, the columns it has, whether to start
/// at the end, the keys to stop at and where the rows go. Returns the error
/// that ended it, if one did; the rows read before it are kept.
fn scan(
    conn: &Connection,
    table: &Table,
    columns: &[&'static str],
    backward: bool,
    stop: &HashSet<Vec<String>>,
    rows: &mut Vec<RawRow>,
) -> rusqlite::Result<()> {
    let direction = if backward { " DESC" } else { "" };
    let order: Vec<String> = table.key.iter().map(|column| format!("\"{column}\"{direction}")).collect();
    let mut stmt = conn.prepare(&format!(
        "SELECT \"{}\" FROM \"{}\" NOT INDEXED ORDER BY {}",
        columns.join("\", \""),
        table.name,
        order.join(", ")
    ))?;
    let mut found = stmt.query([])?;
    while let Some(row) = found.next()? {
        let mut values = HashMap::with_capacity(columns.len());
        for (at, column) in columns.iter().enumerate() {
            values.insert(*column, owned(row.get_ref(at)?));
        }
        let row = RawRow(values);
        if stop.contains(&row.key(table)) {
            break;
        }
        rows.push(row);
    }
    Ok(())
}

/// Copy a value out of a row. Text that is not UTF-8 (a damaged page) stays as
/// its bytes.
fn owned(value: ValueRef<'_>) -> Value {
    match value {
        ValueRef::Null => Value::Null,
        ValueRef::Integer(number) => Value::Integer(number),
        ValueRef::Real(number) => Value::Real(number),
        ValueRef::Text(text) => match std::str::from_utf8(text) {
            Ok(text) => Value::Text(text.to_string()),
            Err(_) => Value::Blob(text.to_vec()),
        },
        ValueRef::Blob(bytes) => Value::Blob(bytes.to_vec()),
    }
}
