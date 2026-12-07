//! 装置の選び方（MIDI と音声の装置に共通）：`--midi-list`・`--audio-list` の番号か、名前の一部。
//!
//! 番号は装置を足し引きすると変わるので、上演のように同じ配線で何度も起動するときは名前の一部で選ぶ。

/// `names` の中から `sel` に当たる装置の番号を返す。数なら番号（範囲の外なら `None`）、そうでなければ
/// 名前にその文字列を含む最初の装置（大文字と小文字は区別しない）。
pub fn choose(names: &[String], sel: &str) -> Option<usize> {
    if let Ok(n) = sel.parse::<usize>() {
        return (n < names.len()).then_some(n);
    }
    let want = sel.to_lowercase();
    if want.is_empty() {
        return None;
    }
    names.iter().position(|n| n.to_lowercase().contains(&want))
}

#[cfg(test)]
mod tests {
    use super::choose;

    #[test]
    fn by_number_or_part_of_the_name() {
        let names: Vec<String> = [
            "orb 4",
            "loopMIDI Port",
            "スピーカー (Steam Streaming Speakers)",
        ]
        .iter()
        .map(|s| s.to_string())
        .collect();
        assert_eq!(choose(&names, "1"), Some(1));
        assert_eq!(choose(&names, "3"), None);
        assert_eq!(choose(&names, "loopmidi"), Some(1));
        assert_eq!(choose(&names, "Steam Streaming Speakers"), Some(2));
        assert_eq!(choose(&names, "orb"), Some(0));
        assert_eq!(choose(&names, "none"), None);
        assert_eq!(choose(&names, ""), None);
    }
}
