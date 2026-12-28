//! How commands print: JSON with `--json`, otherwise lines and tables.

use ainkrad_protocol::api::SessionState;
use serde::Serialize;

pub fn print_json<T: Serialize>(value: &T) {
    println!(
        "{}",
        serde_json::to_string_pretty(value).unwrap_or_default()
    );
}

/// Prints `value` as JSON, or the lines `human` makes of it.
pub fn show<T: Serialize>(json: bool, value: &T, human: impl FnOnce(&T) -> Vec<String>) {
    if json {
        print_json(value);
    } else {
        for line in human(value) {
            println!("{line}");
        }
    }
}

/// A header and rows, in columns padded to their widest cell.
pub fn table(head: &[&str], rows: impl IntoIterator<Item = Vec<String>>) -> Vec<String> {
    let head = head.iter().map(ToString::to_string).collect();
    let rows: Vec<Vec<String>> = std::iter::once(head).chain(rows).collect();
    let widths: Vec<usize> = (0..rows[0].len())
        .map(|i| rows.iter().map(|r| r[i].chars().count()).max().unwrap_or(0))
        .collect();
    rows.iter()
        .map(|row| {
            let cells: Vec<String> = row
                .iter()
                .zip(&widths)
                .map(|(cell, width)| format!("{cell:<width$}"))
                .collect();
            cells.join("  ").trim_end().to_owned()
        })
        .collect()
}

/// `working`, `asking`, … as Core spells them.
pub fn state_name(state: &SessionState) -> String {
    serde_json::to_value(state)
        .ok()
        .and_then(|v| v.as_str().map(str::to_owned))
        .unwrap_or_else(|| "unknown".into())
}

#[cfg(test)]
mod tests {
    #[test]
    fn tables_line_up() {
        let rows = [vec!["MacBookPro".to_owned(), "online".to_owned()]];
        assert_eq!(
            super::table(&["NAME", "STATUS"], rows),
            ["NAME        STATUS", "MacBookPro  online"]
        );
    }
}
