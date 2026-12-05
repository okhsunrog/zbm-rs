//! Bounded inspection of initramfs /init, without extracting or executing it.
use std::{
    collections::HashSet,
    fs,
    io::{self, Read},
    path::Path,
};
/// Applies to the file and to each decompressed archive. Both are held in
/// memory while inspecting, so this also bounds the privileged allocation.
const LIMIT: u64 = 512 * 1024 * 1024;
fn invalid() -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        "Unsupported or malformed initrd archive",
    )
}
/// Size is a supported-layout limit, not corruption: say so and name the limit.
fn too_large(what: &str, limit: u64) -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        format!(
            "{what} exceeds the {} MiB inspection limit",
            limit / (1024 * 1024)
        ),
    )
}
fn hex(bytes: &[u8]) -> io::Result<usize> {
    usize::from_str_radix(std::str::from_utf8(bytes).map_err(|_| invalid())?, 16)
        .map_err(|_| invalid())
}
fn align(value: usize) -> io::Result<usize> {
    value.checked_add(3).map(|v| v & !3).ok_or_else(invalid)
}
fn bounded(reader: impl Read, what: &str, limit: u64) -> io::Result<Vec<u8>> {
    let mut bytes = vec![];
    reader.take(limit + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > limit {
        return Err(too_large(what, limit));
    }
    Ok(bytes)
}
pub fn systemd(path: &Path) -> io::Result<bool> {
    Ok(features(path)?.0)
}
pub fn features(path: &Path) -> io::Result<(bool, bool)> {
    inspect(path, LIMIT)
}
fn inspect(path: &Path, limit: u64) -> io::Result<(bool, bool)> {
    let mut bytes = bounded(fs::File::open(path)?, "Initrd file", limit)?;
    let mut result = false;
    let mut root_generator = false;
    let mut marker_target = None;
    let mut marker_files = HashSet::new();
    // Early microcode may precede the compressed main cpio. Last /init wins.
    for _ in 0..16 {
        let mut position: usize = 0;
        if bytes.starts_with(b"\x1f\x8b") {
            bytes = bounded(
                flate2::read::MultiGzDecoder::new(bytes.as_slice()),
                "Decompressed initrd",
                limit,
            )?;
        } else if bytes.starts_with(b"\x28\xb5\x2f\xfd") {
            bytes = bounded(
                zstd::stream::read::Decoder::new(bytes.as_slice())?,
                "Decompressed initrd",
                limit,
            )?;
        } else if bytes.starts_with(b"\xfd7zXZ\0") {
            // Only streaming decoders are used: their output is bounded while
            // decoding, not after an attacker-sized buffer already exists.
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "xz-compressed initrd inspection is not supported; use zstd or gzip",
            ));
        }
        loop {
            let header = bytes
                .get(position..position.checked_add(110).ok_or_else(invalid)?)
                .ok_or_else(invalid)?;
            if !header.starts_with(b"070701") && !header.starts_with(b"070702") {
                return Err(invalid());
            }
            let size = hex(&header[54..62])?;
            let namesize = hex(&header[94..102])?;
            let name_end = position
                .checked_add(110)
                .and_then(|p| p.checked_add(namesize))
                .ok_or_else(invalid)?;
            let name = bytes.get(position + 110..name_end).ok_or_else(invalid)?;
            let name = name.strip_suffix(&[0]).ok_or_else(invalid)?;
            let data_start = align(name_end)?;
            let data_end = data_start.checked_add(size).ok_or_else(invalid)?;
            let data = bytes.get(data_start..data_end).ok_or_else(invalid)?;
            if name == b"init" || name == b"./init" {
                let mode = hex(&header[14..22])?;
                result = mode & 0xf000 == 0xa000
                    && (data.ends_with(b"/lib/systemd/systemd") || data.ends_with(b"/bin/systemd"));
            }
            let normalized = name.strip_prefix(b"./").unwrap_or(name);
            let mode = hex(&header[14..22])? & 0xf000;
            if mode == 0x8000 && data == b"zfs-pool-root-v1\n" {
                marker_files.insert(normalized.to_vec());
            } else {
                marker_files.remove(normalized);
            }
            if normalized == b"etc/zbm-rs/root-selection-v1" {
                root_generator = mode == 0x8000 && data == b"zfs-pool-root-v1\n";
                marker_target = if mode == 0xa000 && data.starts_with(b"/nix/store/") {
                    Some(data[1..].to_vec())
                } else {
                    None
                };
            }
            position = align(data_end)?;
            if name == b"TRAILER!!!" {
                break;
            }
        }
        let remainder = bytes.get(position..).ok_or_else(invalid)?;
        let Some(next) = remainder.iter().position(|b| *b != 0) else {
            return Ok((
                result,
                root_generator
                    || marker_target
                        .as_ref()
                        .is_some_and(|name| marker_files.contains(name)),
            ));
        };
        bytes = remainder[next..].to_vec();
    }
    Err(invalid())
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    pub(crate) fn archive(init: &str) -> Vec<u8> {
        entries(&[
            ("init", init.as_bytes(), 0xa1ffu32),
            ("TRAILER!!!", &[][..], 0),
        ])
    }
    fn entries(entries: &[(&str, &[u8], u32)]) -> Vec<u8> {
        let mut bytes = vec![];
        for &(name, data, mode) in entries {
            bytes.extend_from_slice(b"070701");
            for value in [
                1,
                mode,
                0,
                0,
                1,
                0,
                data.len() as u32,
                0,
                0,
                0,
                0,
                name.len() as u32 + 1,
                0,
            ] {
                bytes.extend_from_slice(format!("{value:08x}").as_bytes());
            }
            bytes.extend_from_slice(name.as_bytes());
            bytes.push(0);
            while bytes.len() % 4 != 0 {
                bytes.push(0);
            }
            bytes.extend_from_slice(data);
            while bytes.len() % 4 != 0 {
                bytes.push(0);
            }
        }
        bytes
    }
    #[test]
    fn native_nixos_marker_resolves_its_store_symlink_inside_archive() {
        let path = std::env::temp_dir().join(format!("zbm-native-marker-{}", std::process::id()));
        let archive = |content: &[u8]| {
            entries(&[
                ("init", b"/lib/systemd/systemd", 0xa1ff),
                ("etc/zbm-rs/root-selection-v1", b"/nix/store/marker", 0xa1ff),
                ("nix/store/marker", content, 0x81a4),
                ("TRAILER!!!", b"", 0),
            ])
        };
        fs::write(&path, archive(b"zfs-pool-root-v1\n")).unwrap();
        assert_eq!(features(&path).unwrap(), (true, true));
        fs::write(&path, archive(b"different-content")).unwrap();
        assert_eq!(features(&path).unwrap(), (true, false));
        fs::remove_file(path).unwrap();
    }
    #[test]
    fn recognizes_actual_init_and_rejects_malformed_archives() {
        let path = std::env::temp_dir().join(format!("zbm-initrd-{}", std::process::id()));
        fs::write(&path, archive("/usr/lib/systemd/systemd")).unwrap();
        assert!(systemd(&path).unwrap());
        fs::write(&path, archive("/bin/busybox")).unwrap();
        assert!(!systemd(&path).unwrap());
        let early = archive("/bin/busybox");
        let compressed = zstd::stream::encode_all(
            archive("/nix/store/hash-systemd/lib/systemd/systemd").as_slice(),
            1,
        )
        .unwrap();
        fs::write(&path, [early, compressed].concat()).unwrap();
        assert!(systemd(&path).unwrap());
        fs::write(&path, b"not an initrd").unwrap();
        assert!(systemd(&path).is_err());
        fs::remove_file(path).unwrap();
    }
    #[test]
    fn exceeding_the_limit_is_reported_as_a_limit_not_as_corruption() {
        let path = std::env::temp_dir().join(format!("zbm-initrd-limit-{}", std::process::id()));
        let limit = 1024 * 1024;
        let payload = vec![0u8; 2 * 1024 * 1024];
        let archive = entries(&[
            ("init", b"/lib/systemd/systemd", 0xa1ff),
            ("blob", payload.as_slice(), 0x81a4),
            ("TRAILER!!!", b"", 0),
        ]);
        // The usual case: a small file whose archive unpacks past the limit.
        let compressed = zstd::stream::encode_all(archive.as_slice(), 1).unwrap();
        assert!((compressed.len() as u64) < limit);
        fs::write(&path, &compressed).unwrap();
        assert_eq!(
            inspect(&path, limit).unwrap_err().to_string(),
            "Decompressed initrd exceeds the 1 MiB inspection limit"
        );
        assert_eq!(inspect(&path, 4 * limit).unwrap(), (true, false));
        fs::write(&path, &archive).unwrap();
        assert_eq!(
            inspect(&path, limit).unwrap_err().to_string(),
            "Initrd file exceeds the 1 MiB inspection limit"
        );
        fs::remove_file(path).unwrap();
    }
    #[test]
    fn xz_is_refused_explicitly_instead_of_being_decoded_unbounded() {
        let path = std::env::temp_dir().join(format!("zbm-initrd-xz-{}", std::process::id()));
        fs::write(&path, b"\xfd7zXZ\0\0\x04").unwrap();
        assert!(
            systemd(&path)
                .unwrap_err()
                .to_string()
                .contains("xz-compressed initrd inspection is not supported")
        );
        fs::remove_file(path).unwrap();
    }
}
