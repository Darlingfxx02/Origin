use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use regex::Regex;
use serde::Deserialize;
use std::{
    collections::{HashMap, HashSet},
    sync::LazyLock,
};
use unicode_normalization::UnicodeNormalization;

#[derive(Deserialize, Clone, Debug, Default)]
#[serde(default)]
pub struct Song {
    pub id: String,
    pub artist: String,
    pub title: String,
    pub album: String,
    pub ms: u32,
}
#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Track {
    pub id: String,
    pub oid: String,
    pub cover: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    #[serde(rename = "durationMs")]
    pub ms: u32,
    pub alt: String,
    pub version: String,
    pub bytes: u64,
    #[serde(skip)]
    pub key: String,
}
#[derive(Deserialize)]
pub struct Library {
    revision: String,
    pub rows: Vec<Track>,
    #[serde(skip)]
    pub ids: HashMap<String, usize>,
    #[serde(skip)]
    titles: HashMap<String, Vec<usize>>,
}
pub fn norm(v: &str) -> String {
    v.nfkc()
        .flat_map(char::to_lowercase)
        .filter(|c| c.is_alphanumeric())
        .map(|c| if c == 'ё' { 'е' } else { c })
        .collect()
}
static SPLIT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\s*(?:;|,|\s+&\s+|\s+(?:feat\.?|ft\.?|x|и)\s+)\s*").unwrap());
static EDITION: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)\b(?:remix|mix|live|acoustic|radio edit|instrumental|cover|sped[\s-]*up|slowed|remaster(?:ed)?|karaoke|demo|version|edit|reverb|nightcore)\b|ремикс|концертн|акустич|инструментал|кавер|ускоренн|замедленн|версия|лайв").unwrap()
});
static EXTRAS: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\s*[(\[]([^()\[\]]+)[)\]]|\s+[-–—]\s+(.+)$").unwrap());
static FEAT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^(?:feat\.?|ft\.?|prod\.?)\s+").unwrap());
fn parts(name: &str) -> (String, String) {
    let mut edition = String::new();
    let title = EXTRAS.replace_all(name, |m: &regex::Captures| {
        let v = m.get(1).or_else(|| m.get(2)).unwrap().as_str();
        if FEAT.is_match(v) {
            String::new()
        } else if EDITION.is_match(v) {
            edition = norm(v);
            String::new()
        } else {
            m[0].to_owned()
        }
    });
    (norm(&title), edition)
}
fn credits(artist: &str) -> HashSet<String> {
    SPLIT
        .split(artist)
        .map(norm)
        .filter(|s| !s.is_empty())
        .collect()
}
pub fn valid_id(id: &str) -> bool {
    id.len() == 22 && id.bytes().all(|c| c.is_ascii_alphanumeric())
}
impl Song {
    pub fn key(&self) -> String {
        format!("{}|{}", norm(&self.title), norm(&self.artist))
    }
    pub fn same(&self, other: &Song) -> bool {
        !norm(&self.title).is_empty()
            && !norm(&self.artist).is_empty()
            && self.key() == other.key()
            && (self.album.is_empty()
                || other.album.is_empty()
                || norm(&self.album) == norm(&other.album))
            && (self.ms == 0 || other.ms == 0 || self.ms.abs_diff(other.ms) <= 3500)
    }
}
#[derive(Clone, Debug)]
pub struct Hit {
    pub track: usize,
    pub old: String,
    pub reason: &'static str,
    pub check: bool,
    pub chosen: bool,
}
impl Library {
    pub fn load() -> Self {
        let mut lib: Self =
            serde_json::from_slice(include_bytes!("../../catalog/replacements.json"))
                .expect("catalog");
        for (i, t) in lib.rows.iter_mut().enumerate() {
            lib.ids.insert(t.id.clone(), i);
            t.key = norm(&format!("{} {} {} {}", t.artist, t.title, t.alt, t.album));
            for key in [parts(&t.title).0, parts(&t.alt).0] {
                if !key.is_empty() {
                    let ix = lib.titles.entry(key).or_default();
                    if ix.last() != Some(&i) {
                        ix.push(i)
                    }
                }
            }
        }
        lib
    }
    pub fn decode(&self, input: &str) -> Result<Vec<usize>, String> {
        let invalid = "Очередь не совпадает с каталогом. Скопируйте новый код на сайте.";
        if input.len() > 4096 {
            return Err(invalid.into());
        }
        let input = input.trim();
        let fields: Vec<_> = if let Some(s) = input.strip_prefix("Origin1.") {
            s.split('.').collect()
        } else if let Some(s) = input.strip_prefix("origin-import://queue/") {
            s.split('/').collect()
        } else {
            return Err("Вставьте код очереди с сайта Origin.".into());
        };
        let [version, n, code] = fields.as_slice() else {
            return Err(invalid.into());
        };
        if *version != self.revision || !n.bytes().all(|b| b.is_ascii_digit()) || n.starts_with('0')
        {
            return Err(invalid.into());
        }
        let expected = n.parse::<usize>().map_err(|_| invalid)?;
        let bits = URL_SAFE_NO_PAD.decode(code).map_err(|_| invalid)?;
        if bits.len() != self.rows.len().div_ceil(8)
            || bits.iter().map(|b| b.count_ones() as usize).sum::<usize>() != expected
        {
            return Err(invalid.into());
        }
        let picked: Vec<_> = (0..self.rows.len())
            .filter(|i| bits[i / 8] & (1 << (i % 8)) != 0)
            .collect();
        if expected == 0 || expected != picked.len() {
            return Err(invalid.into());
        }
        Ok(self.unique(picked))
    }
    pub fn unique(&self, tracks: Vec<usize>) -> Vec<usize> {
        let mut seen = HashSet::new();
        tracks
            .into_iter()
            .filter(|&i| seen.insert(&self.rows[i].oid))
            .collect()
    }
    pub fn match_likes(&self, songs: &[Song]) -> Vec<Hit> {
        let mut hits = HashMap::<usize, Hit>::new();
        let mut collisions = HashSet::new();
        for song in songs {
            if !valid_id(&song.id) {
                continue;
            }
            let (key, version) = parts(&song.title);
            let Some(options) = self.titles.get(&key) else {
                continue;
            };
            let names = credits(&song.artist);
            let mut candidates = Vec::new();
            for &i in options {
                let t = &self.rows[i];
                let cast = credits(&t.artist);
                let same_artist = norm(&song.artist) == norm(&t.artist) || cast == names;
                if names.is_empty() || (!same_artist && names.is_disjoint(&cast)) {
                    continue;
                }
                let mut edition = parts(&t.title).1;
                if edition.is_empty() && EDITION.is_match(&t.version) {
                    edition = norm(t.version.split(';').next().unwrap())
                }
                let album = !song.album.is_empty() && !t.album.is_empty();
                let same_album = album && norm(&song.album) == norm(&t.album);
                let diff = if song.ms > 0 && t.ms > 0 {
                    Some(song.ms.abs_diff(t.ms))
                } else {
                    None
                };
                let reason = if version != edition {
                    "Другая версия"
                } else if diff.is_some_and(|d| d > 3500) {
                    "Другая длительность"
                } else if !same_artist {
                    "Состав исполнителей"
                } else if album && !same_album {
                    "Другой альбом"
                } else {
                    ""
                };
                let score = 8 * (reason.is_empty() as u8)
                    + 4 * (same_album as u8)
                    + 2 * (diff.is_some_and(|d| d < 1800) as u8)
                    + same_artist as u8;
                candidates.push((score, i, reason));
            }
            let Some(top) = candidates.iter().map(|c| c.0).max() else {
                continue;
            };
            candidates.retain(|c| c.0 == top);
            let many = candidates.len() > 1;
            for (_, i, reason) in candidates {
                let check = many || !reason.is_empty();
                if let Some(prior) = hits.get(&i) {
                    if prior.old != song.id {
                        collisions.insert(i);
                    }
                    if !prior.check || check {
                        continue;
                    }
                }
                let reason = if many {
                    "Несколько изданий"
                } else if check {
                    reason
                } else {
                    "Совпадение"
                };
                hits.insert(
                    i,
                    Hit {
                        track: i,
                        old: song.id.clone(),
                        reason,
                        check,
                        chosen: !check,
                    },
                );
            }
        }
        for i in collisions {
            if let Some(hit) = hits.get_mut(&i) {
                hit.reason = "Несколько лайков";
                hit.check = true;
                hit.chosen = false
            }
        }
        let mut out: Vec<_> = hits.into_values().collect();
        out.sort_by_key(|h| (h.check, h.track));
        let mut seen = HashSet::new();
        out.retain(|h| seen.insert(&self.rows[h.track].oid));
        out
    }
    pub fn transfer(&self, mut s: Song, replace: bool) -> Row {
        let by_id = self.ids.get(&s.id).copied();
        let file = by_id.or_else(|| {
            let mut matches = self
                .titles
                .get(&norm(&s.title))?
                .iter()
                .filter(|&&i| norm(&self.rows[i].artist) == norm(&s.artist));
            let first = *matches.next()?;
            matches.next().is_none().then_some(first)
        });
        if let Some(i) = by_id {
            if s.title.is_empty() {
                s.title = self.rows[i].title.clone()
            }
            if s.artist.is_empty() {
                s.artist = self.rows[i].artist.clone()
            }
        }
        let exact = by_id.is_some();
        Row {
            song: s,
            file,
            exact,
            options: Vec::new(),
            pick: if exact && replace {
                Pick::File
            } else {
                Pick::Skip
            },
            known: false,
            searched: false,
        }
    }
}
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Pick {
    Skip,
    File,
    Spotify(usize),
}
pub struct Row {
    pub song: Song,
    pub file: Option<usize>,
    pub exact: bool,
    pub options: Vec<Song>,
    pub pick: Pick,
    pub known: bool,
    pub searched: bool,
}
impl Row {
    pub fn resolve(&mut self, options: Vec<Song>, saved: &HashSet<String>, replace: bool) {
        let mut seen = HashSet::new();
        self.options = options
            .into_iter()
            .filter(|s| valid_id(&s.id) && seen.insert(s.id.clone()))
            .collect();
        self.searched = true;
        self.choose(saved, replace);
    }
    pub fn choose(&mut self, saved: &HashSet<String>, replace: bool) {
        let matching: Vec<_> = self
            .options
            .iter()
            .enumerate()
            .filter(|(_, s)| s.same(&self.song))
            .collect();
        self.known = matching.iter().any(|(_, s)| saved.contains(&s.id));
        self.pick = if replace && self.exact {
            Pick::File
        } else if !self.known && matching.len() == 1 && (!replace || self.file.is_none()) {
            Pick::Spotify(matching[0].0)
        } else {
            Pick::Skip
        };
    }
    pub fn selection(&self) -> Option<&Song> {
        if let Pick::Spotify(i) = self.pick {
            self.options.get(i)
        } else {
            None
        }
    }
    pub fn review(&self) -> bool {
        !self.known && self.pick == Pick::Skip && (self.searched || self.file.is_some())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn matching() {
        let lib = Library::load();
        let mut song = Song {
            title: "CHILL".into(),
            artist: "GONE.Fludd".into(),
            album: "LIL CHILL".into(),
            ms: 126920,
            id: "A".repeat(22),
        };
        let one = lib.match_likes(&[song.clone()]);
        assert_eq!(one.len(), 1);
        assert!(!one[0].check);
        let mut other = song.clone();
        other.id = "B".repeat(22);
        assert!(lib.match_likes(&[song.clone(), other.clone()])[0].check);
        song.title = "CHILL (Live)".into();
        assert!(lib.match_likes(&[song])[0].check);
        let mut row = lib.transfer(
            Song {
                id: "78121932".into(),
                ..other.clone()
            },
            true,
        );
        assert_eq!(row.pick, Pick::File);
        row.resolve(vec![other.clone()], &HashSet::new(), false);
        assert_eq!(row.pick, Pick::Spotify(0));
        row.choose(&HashSet::from([other.id]), false);
        assert!(row.known && row.pick == Pick::Skip)
    }
    #[test]
    fn queue() {
        let lib = Library::load();
        let mut bytes = vec![0u8; lib.rows.len().div_ceil(8)];
        for i in 0..118 {
            bytes[i / 8] |= 1 << (i % 8)
        }
        let bits = URL_SAFE_NO_PAD.encode(bytes);
        let code = format!("Origin1.{}.118.{}", lib.revision, bits);
        assert_eq!(lib.decode(&code).unwrap().len(), 118);
        assert_eq!(
            lib.decode(&format!(
                "origin-import://queue/{}/118/{}",
                lib.revision, bits
            ))
            .unwrap()
            .len(),
            118
        );
        assert!(lib.decode(&code.replace(".118.", ".117.")).is_err());
        assert!(lib.decode(&format!("{}?x=1", code)).is_err());
    }
}
