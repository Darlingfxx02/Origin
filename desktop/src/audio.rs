// One filter for the macOS and Windows adapters. The input is an immutable
// catalog blob on stdin. The output is a private copy for Spotify on stdout.
use crate::{
    covers,
    music::{Library, Track},
};
use audio2mp3_core::{Bitrate, EncoderConfig, Mp3Encoder};
use id3::{
    frame::{Picture, PictureType},
    Tag, TagLike, Version,
};
use sha1::{Digest, Sha1};
use std::io::{self, Cursor, Read, Write};
use symphonia::core::{audio::SampleBuffer, errors::Error, io::MediaSourceStream, probe::Hint};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

fn mp3_from_aac(input: Vec<u8>) -> Result<(Vec<u8>, Tag)> {
    let source = MediaSourceStream::new(Box::new(Cursor::new(input)), Default::default());
    let mut format = symphonia::default::get_probe()
        .format(
            &Hint::new().with_extension("m4a"),
            source,
            &Default::default(),
            &Default::default(),
        )?
        .format;
    // Files with an MP4 container sometimes put the video stream first.
    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec == symphonia::core::codecs::CODEC_TYPE_AAC)
        .ok_or("no AAC track")?;
    let id = track.id;
    let mut decoder =
        symphonia::default::get_codecs().make(&track.codec_params, &Default::default())?;
    let mut tag = Tag::new();
    if let Some(meta) = format.metadata().current() {
        if let Some(pic) = meta
            .visuals()
            .iter()
            .find(|pic| matches!(pic.media_type.as_str(), "image/jpeg" | "image/png"))
        {
            tag.add_frame(Picture {
                mime_type: pic.media_type.clone(),
                picture_type: PictureType::CoverFront,
                description: String::new(),
                data: pic.data.to_vec(),
            });
        }
        use symphonia::core::meta::StandardTagKey::*;
        for item in meta.tags() {
            let value = item.value.to_string();
            match item.std_key {
                Some(TrackTitle) => tag.set_title(value),
                Some(Artist) => tag.set_artist(value),
                Some(Album) => tag.set_album(value),
                _ => {}
            }
        }
    }
    let mut encoded = Vec::new();
    let mut encoder = None;
    let mut frames = 0u64;
    let mut spec = None;
    loop {
        let packet = match format.next_packet() {
            Ok(p) if p.track_id() == id => p,
            Ok(_) => continue,
            Err(Error::IoError(e)) if e.kind() == io::ErrorKind::UnexpectedEof => break,
            Err(e) => return Err(e.into()),
        };
        let pcm = decoder.decode(&packet)?;
        let current = *pcm.spec();
        if encoder.is_none() {
            let mut mp3 = Mp3Encoder::new(EncoderConfig {
                sample_rate: current.rate,
                channels: current.channels.count() as u8,
                bitrate: Bitrate::Kbps320,
            })?;
            mp3.enable_info_frame()?;
            encoder = Some(mp3);
            spec = Some(current);
        }
        frames += pcm.frames() as u64;
        if Some(current) != spec || frames > current.rate as u64 * 3600 {
            return Err("unexpected audio stream".into());
        }
        let mut buf = SampleBuffer::<i16>::new(pcm.capacity() as u64, current);
        buf.copy_interleaved_ref(pcm);
        encoder
            .as_mut()
            .unwrap()
            .encode(buf.samples(), &mut encoded)?;
    }
    let mut mp3 = encoder.ok_or("no audio frames")?;
    mp3.flush(&mut encoded)?;
    mp3.info_frame_into(&mut encoded[..mp3.info_frame_size()])?;
    Ok((encoded, tag))
}

// Some ID3 frames have an inverted byte order marker. Only repair them if
// swapping the UTF-16 units recovers the actual catalog text.
fn repair_byte_order(field: Option<&str>, expected: &str) -> Option<String> {
    let value = field?;
    let expected = expected.trim();
    if expected.chars().count() < 2 || value == expected || value.is_ascii() {
        return None;
    }
    let units: Vec<_> = value.encode_utf16().map(u16::swap_bytes).collect();
    let decoded = String::from_utf16(&units).ok()?;
    let tail = decoded.strip_prefix(expected)?;
    (tail.is_empty() || tail.starts_with(" (") || tail.starts_with(" [")).then_some(decoded)
}

fn enrich(
    track: &Track,
    audio: Vec<u8>,
    mut tag: Tag,
    fetch: impl FnOnce() -> Option<Vec<u8>>,
) -> Result<Vec<u8>> {
    let mut changed = false;
    if let Some(title) = repair_byte_order(tag.title(), &track.title) {
        tag.set_title(title);
        changed = true;
    }
    if let Some(artist) = repair_byte_order(tag.artist(), &track.artist) {
        tag.set_artist(artist);
        changed = true;
    }
    if let Some(album) = repair_byte_order(tag.album(), &track.album) {
        tag.set_album(album);
        changed = true;
    }
    if tag.title().unwrap_or("").trim().is_empty() {
        tag.set_title(&track.title);
        changed = true;
    }
    if tag.artist().unwrap_or("").trim().is_empty() {
        tag.set_artist(&track.artist);
        changed = true;
    }
    if tag.album().is_none() && !track.album.is_empty() {
        tag.set_album(&track.album);
        changed = true;
    }
    if tag.pictures().next().is_none() && !track.cover.is_empty() {
        if let Some(data) = fetch() {
            let mime = if data.starts_with(b"\x89PNG") {
                "image/png"
            } else {
                "image/jpeg"
            };
            tag.add_frame(Picture {
                mime_type: mime.into(),
                picture_type: PictureType::CoverFront,
                description: String::new(),
                data,
            });
            changed = true;
        }
    }
    if !changed && audio.starts_with(b"ID3") {
        return Ok(audio);
    }
    let mut out = Cursor::new(audio);
    tag.write_to_file(&mut out, Version::Id3v23)?;
    Ok(out.into_inner())
}

pub fn prepare() -> Result<()> {
    let id = std::env::args().nth(2).ok_or("no id")?;
    let catalog: Library =
        serde_json::from_slice(include_bytes!("../../catalog/replacements.json"))?;
    let t = catalog
        .rows
        .iter()
        .find(|t| t.id == id)
        .ok_or("unknown catalog id")?;
    let mut data = Vec::new();
    io::stdin()
        .lock()
        .take(t.bytes + 1)
        .read_to_end(&mut data)?;
    let hash = Sha1::new()
        .chain_update(format!("blob {}\0", t.bytes))
        .chain_update(&data)
        .finalize();
    if data.len() as u64 != t.bytes || format!("{hash:x}") != t.oid {
        return Err("source mismatch".into());
    }
    let (music, tag) = if data.get(4..8) == Some(b"ftyp")
        || data.len() > 1 && data[0] == 255 && data[1] & 246 == 240
    {
        mp3_from_aac(data)?
    } else {
        let tag = if data.starts_with(b"ID3") {
            Tag::read_from2(Cursor::new(&data))?
        } else if data.len() > 1 && data[0] == 255 && data[1] & 224 == 224 {
            Tag::new()
        } else {
            return Err("not an MP3 or AAC file".into());
        };
        (data, tag)
    };
    let copy = enrich(t, music, tag, || {
        covers::fetch(&covers::client()?, &t.cover, 400)
    })?;
    io::stdout().lock().write_all(&copy)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn inverted_id3_bom_requires_catalog_confirmation() {
        for (original, expected) in [("Тик так", "Тик так"), ("FAX (Prod. by DJ)", "FAX")]
        {
            let units: Vec<_> = original.encode_utf16().map(u16::swap_bytes).collect();
            let wrong = String::from_utf16(&units).unwrap();
            assert_eq!(
                repair_byte_order(Some(&wrong), expected).as_deref(),
                Some(original)
            );
            assert_eq!(repair_byte_order(Some(&wrong), "Другой трек"), None);
            assert_eq!(repair_byte_order(Some(original), expected), None);
        }
        assert_eq!(repair_byte_order(Some("音乐"), "Music"), None);
    }
    #[test]
    fn only_fills_missing_fields() {
        let t = Track {
            title: "Звук".into(),
            artist: "Origin".into(),
            cover: "1/test".into(),
            ..Default::default()
        };
        let frames = vec![0xff, 0xfb, 0x90, 0x44, 1, 2, 3, 4];
        let first = enrich(&t, frames.clone(), Tag::new(), || {
            Some(vec![0xff, 0xd8, 0xff, 0xd9])
        })
        .unwrap();
        assert!(first.ends_with(&frames));
        let tag = Tag::read_from2(Cursor::new(&first)).unwrap();
        assert_eq!(tag.title(), Some("Звук"));
        assert_eq!(tag.artist(), Some("Origin"));
        assert_eq!(tag.pictures().count(), 1);
        assert_eq!(enrich(&t, first.clone(), tag, || panic!()).unwrap(), first);
    }
}
