//! RFC 5545 content lines: unfolding, splitting a line into name, parameters
//! and value, and grouping lines into components.
//!
//! The reader is lenient: lines it cannot split are skipped, names are
//! compared without regard to case, `LF` alone ends a line as `CRLF` does,
//! a tab folds as a space does, and components left open at the end of the
//! input are closed there.

/// How deeply components may nest. `VCALENDAR` > `VTIMEZONE` > `STANDARD`
/// is three; anything deeper than this is ignored with its content.
const MAX_DEPTH: usize = 8;

/// One parameter of a content line, such as `CN="Okafor, Chinedu"`.
#[derive(Debug, Clone)]
pub(crate) struct Param {
    /// The name, upper-cased.
    pub name: String,
    /// The values, unquoted and with RFC 6868 caret escapes decoded.
    pub values: Vec<String>,
}

/// One unfolded content line.
#[derive(Debug, Clone)]
pub(crate) struct Property {
    /// The name, upper-cased.
    pub name: String,
    /// The parameters in file order.
    pub params: Vec<Param>,
    /// The raw value after the first unquoted colon (still escaped).
    pub value: String,
    /// The whole unfolded line as it was in the file.
    pub raw: String,
}

impl Property {
    /// The first value of parameter `name` (upper-case), if present.
    pub fn param(&self, name: &str) -> Option<&str> {
        self.params.iter().find(|param| param.name == name).and_then(|param| param.values.first()).map(String::as_str)
    }
}

/// A component (`VCALENDAR`, `VEVENT`, `VTIMEZONE`, …) with its properties
/// and sub-components.
#[derive(Debug, Clone, Default)]
pub(crate) struct Component {
    /// The name, upper-cased.
    pub name: String,
    /// The component's own properties, in file order.
    pub properties: Vec<Property>,
    /// The sub-components, in file order.
    pub children: Vec<Component>,
    /// Every unfolded line from `BEGIN` to `END`, sub-components included,
    /// as in the file (an `END` is added when the input left it out).
    pub raw: Vec<String>,
}

impl Component {
    /// The first property named `name` (upper-case), if any.
    pub fn property(&self, name: &str) -> Option<&Property> {
        self.properties.iter().find(|property| property.name == name)
    }

    /// Every property named `name` (upper-case), in file order.
    pub fn properties_named<'a>(&'a self, name: &'a str) -> impl Iterator<Item = &'a Property> + 'a {
        self.properties.iter().filter(move |property| property.name == name)
    }

    /// Every sub-component named `name` (upper-case), in file order.
    pub fn children_named<'a>(&'a self, name: &'a str) -> impl Iterator<Item = &'a Component> + 'a {
        self.children.iter().filter(move |child| child.name == name)
    }
}

/// Split input into unfolded lines.
///
/// `input` is the raw iCalendar text. Lines end at `LF` (a `CR` before it is
/// dropped); a line that starts with a space or a tab continues the one
/// before it, without that first character. Unfolding works on bytes, so a
/// fold inside a UTF-8 sequence is joined before decoding; invalid UTF-8 is
/// replaced. A leading byte-order mark is skipped. Returns the lines, empty
/// ones left out.
pub(crate) fn unfold(input: &[u8]) -> Vec<String> {
    let input = input.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(input);
    let mut lines: Vec<Vec<u8>> = Vec::new();
    for physical in input.split(|&byte| byte == b'\n') {
        let physical = physical.strip_suffix(b"\r").unwrap_or(physical);
        match (physical.first(), lines.last_mut()) {
            (Some(b' ' | b'\t'), Some(previous)) => previous.extend_from_slice(&physical[1..]),
            (Some(_), _) => lines.push(physical.to_vec()),
            // An empty line, or a continuation with nothing to continue.
            (None, _) => {}
        }
    }
    lines.into_iter().map(|line| String::from_utf8_lossy(&line).into_owned()).collect()
}

/// Split one unfolded line into name, parameters and value.
///
/// `line` is an unfolded content line. Parameter values may be quoted
/// (quotes may hold `;`, `:` and `,`) and are caret-decoded (RFC 6868). A
/// parameter without `=` is kept with no values. Returns `None` for a line
/// with an empty or invalid name, an unterminated quote, or no colon.
pub(crate) fn parse_line(line: &str) -> Option<Property> {
    let name_end = line.find([';', ':'])?;
    let name = &line[..name_end];
    if name.is_empty() || !name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
        return None;
    }
    let mut params = Vec::new();
    let mut rest = &line[name_end..];
    loop {
        if let Some(value) = rest.strip_prefix(':') {
            return Some(Property {
                name: name.to_ascii_uppercase(),
                params,
                value: value.to_string(),
                raw: line.to_string(),
            });
        }
        // `rest` starts with ';': a parameter follows.
        rest = rest.get(1..)?;
        let (param, after) = parse_param(rest)?;
        params.push(param);
        rest = after;
    }
}

/// Read one parameter from the start of `text` (just after its `;`).
///
/// Returns the parameter and the text after it, which starts with `;` or
/// `:`; `None` when the parameter is malformed or the line ends inside it.
fn parse_param(text: &str) -> Option<(Param, &str)> {
    let name_end = text.find(['=', ';', ':'])?;
    let name = text[..name_end].to_ascii_uppercase();
    let mut rest = &text[name_end..];
    let mut values = Vec::new();
    if let Some(after_equals) = rest.strip_prefix('=') {
        rest = after_equals;
        loop {
            let (value, after) = if let Some(quoted) = rest.strip_prefix('"') {
                let close = quoted.find('"')?;
                (&quoted[..close], &quoted[close + 1..])
            } else {
                let end = rest.find([',', ';', ':'])?;
                (&rest[..end], &rest[end..])
            };
            values.push(decode_caret(value));
            match after.strip_prefix(',') {
                Some(next) => rest = next,
                None => {
                    rest = after;
                    break;
                }
            }
        }
    }
    if !(rest.starts_with(';') || rest.starts_with(':')) {
        return None;
    }
    Some((Param { name, values }, rest))
}

/// Decode RFC 6868 caret escapes in a parameter value.
///
/// `^n` and `^N` become a line feed, `^'` a double quote, `^^` a caret; any
/// other caret is kept as written. Returns the decoded value.
fn decode_caret(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    let mut chars = value.chars().peekable();
    while let Some(c) = chars.next() {
        if c != '^' {
            out.push(c);
            continue;
        }
        match chars.peek() {
            Some('n' | 'N') => {
                out.push('\n');
                chars.next();
            }
            Some('\'') => {
                out.push('"');
                chars.next();
            }
            Some('^') => {
                out.push('^');
                chars.next();
            }
            // Deliberate: any other character after a caret is not an
            // escape, so the caret stays.
            _ => out.push('^'),
        }
    }
    out
}

/// Read a whole document into its top-level components.
///
/// `input` is the raw iCalendar text. `BEGIN`/`END` lines open and close
/// components; an `END` that matches an outer component closes the ones
/// inside it too, an `END` that matches nothing is ignored, and components
/// still open at the end are closed. Lines outside any component are
/// ignored, as is anything nested deeper than [`MAX_DEPTH`]. Returns the
/// top-level components in file order.
pub(crate) fn parse_document(input: &[u8]) -> Vec<Component> {
    let mut top = Vec::new();
    let mut stack: Vec<Component> = Vec::new();
    // Components opened beyond MAX_DEPTH, by name, still waiting for END.
    let mut ignored: Vec<String> = Vec::new();
    for line in unfold(input) {
        let Some(property) = parse_line(&line) else {
            continue;
        };
        match property.name.as_str() {
            "BEGIN" => {
                let name = property.value.trim().to_ascii_uppercase();
                if stack.len() >= MAX_DEPTH || !ignored.is_empty() {
                    ignored.push(name);
                } else {
                    stack.push(Component { name, raw: vec![line], ..Component::default() });
                }
            }
            "END" => {
                let name = property.value.trim().to_ascii_uppercase();
                if let Some(position) = ignored.iter().rposition(|open| *open == name) {
                    ignored.truncate(position);
                    continue;
                }
                let Some(position) = stack.iter().rposition(|open| open.name == name) else {
                    continue;
                };
                ignored.clear();
                while stack.len() > position + 1 {
                    close_top(&mut stack, &mut top, None);
                }
                close_top(&mut stack, &mut top, Some(line));
            }
            // Deliberate: every other property name (an open set) is an
            // ordinary property of the current component.
            _ => {
                if !ignored.is_empty() {
                    continue;
                }
                if let Some(current) = stack.last_mut() {
                    current.raw.push(line);
                    current.properties.push(property);
                }
            }
        }
    }
    while !stack.is_empty() {
        close_top(&mut stack, &mut top, None);
    }
    top
}

/// Close the innermost open component and hand it to its parent (or to
/// `top` when it has none).
///
/// `end_line` is the `END` line as written, or `None` to add a canonical
/// one for a component the input never closed.
fn close_top(stack: &mut Vec<Component>, top: &mut Vec<Component>, end_line: Option<String>) {
    let Some(mut component) = stack.pop() else {
        return;
    };
    component.raw.push(end_line.unwrap_or_else(|| format!("END:{}", component.name)));
    match stack.last_mut() {
        Some(parent) => {
            parent.raw.extend(component.raw.iter().cloned());
            parent.children.push(component);
        }
        None => top.push(component),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn splits_quoted_parameters() {
        let property =
            parse_line("ATTENDEE;CN=\"Doe, J: x;y\";ROLE=CHAIR;DELEGATED-TO=\"a\",\"b\":mailto:j@x").expect("parses");
        assert_eq!(property.name, "ATTENDEE");
        assert_eq!(property.param("CN"), Some("Doe, J: x;y"));
        assert_eq!(property.value, "mailto:j@x");
        assert_eq!(property.param("ROLE"), Some("CHAIR"));
        assert_eq!(property.params[2].values, ["a", "b"]);
        // Text straight after a closing quote is not a valid continuation.
        assert!(parse_line("A;CN=\"x\"y:z").is_none());
    }

    #[test]
    fn value_may_contain_colons() {
        let property = parse_line("DESCRIPTION:a:b;c").expect("parses");
        assert_eq!(property.value, "a:b;c");
        assert!(property.params.is_empty());
    }

    #[test]
    fn rejects_bad_lines() {
        assert!(parse_line("no colon").is_none());
        assert!(parse_line(":value").is_none());
        assert!(parse_line("BAD NAME:x").is_none());
        assert!(parse_line("X;P=\"open:value").is_none());
    }

    #[test]
    fn parameter_without_value() {
        let property = parse_line("TEL;HOME:123").expect("parses");
        assert_eq!(property.params[0].name, "HOME");
        assert!(property.params[0].values.is_empty());
    }
}
