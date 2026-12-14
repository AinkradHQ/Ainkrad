//! A terminal's recent output, by absolute byte offset: the newest [`RING`] bytes are kept,
//! the oldest dropped as new ones arrive. In memory only.

use std::collections::VecDeque;

use ainkrad_protocol::link::term::RING;

#[derive(Default)]
pub(crate) struct Ring {
    bytes: VecDeque<u8>,
    /// The offset of `bytes[0]`.
    start: u64,
    cap: usize,
}

impl Ring {
    pub(crate) fn new() -> Self {
        Self::with_cap(RING)
    }

    fn with_cap(cap: usize) -> Self {
        Self {
            cap,
            ..Self::default()
        }
    }

    /// The offset after the newest byte.
    pub(crate) fn head(&self) -> u64 {
        self.start + self.bytes.len() as u64
    }

    pub(crate) fn push(&mut self, data: &[u8]) {
        self.bytes.extend(data);
        let over = self.bytes.len().saturating_sub(self.cap);
        self.bytes.drain(..over);
        self.start += over as u64;
    }

    /// The bytes from `from` (raised to the oldest kept) up to `to`, and where they start.
    pub(crate) fn read(&self, from: u64, to: u64) -> (u64, Vec<u8>) {
        let from = from.clamp(self.start, self.head());
        let to = to.clamp(from, self.head());
        let at = |offset: u64| usize::try_from(offset - self.start).unwrap_or(usize::MAX);
        (from, self.bytes.range(at(from)..at(to)).copied().collect())
    }

    /// Where a replay for a viewer holding output up to `after` starts: there, while the ring
    /// still holds it and it isn't past `sent`; else the ring's start (the viewer resets).
    pub(crate) fn replay_from(&self, after: Option<u64>, sent: u64) -> u64 {
        match after {
            Some(after) if after >= self.start && after <= sent => after,
            _ => self.start,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_the_newest_bytes_by_absolute_offset() {
        let mut ring = Ring::with_cap(4);
        ring.push(b"abc");
        assert_eq!(ring.read(0, 3), (0, b"abc".to_vec()));
        ring.push(b"def");
        assert_eq!(ring.head(), 6);
        assert_eq!(
            ring.read(0, 6),
            (2, b"cdef".to_vec()),
            "an old offset starts at the oldest kept"
        );
        assert_eq!(ring.read(4, 5), (4, b"e".to_vec()));
        assert_eq!(ring.read(9, 12), (6, vec![]), "past the head is empty");
    }

    #[test]
    fn a_replay_resumes_or_starts_over() {
        let mut ring = Ring::with_cap(4);
        ring.push(b"abcdef");
        assert_eq!(ring.replay_from(Some(3), 6), 3);
        assert_eq!(ring.replay_from(Some(1), 6), 2, "gone: from the start");
        assert_eq!(
            ring.replay_from(Some(9), 6),
            2,
            "from another life: from the start"
        );
        assert_eq!(ring.replay_from(None, 6), 2);
    }
}
