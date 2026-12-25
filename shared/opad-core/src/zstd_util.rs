use std::fs::{File, OpenOptions};
use std::io::{BufReader, Read, Seek, SeekFrom, Write};

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum ZstdError {
    #[error("I/O error: {detail}")]
    Io { detail: String },
    #[error("Zstandard decode error: {detail}")]
    Decode { detail: String },
}

/// Streams a Zstandard (`.zst`) file directly to `dst_path` in constant memory (~256 KiB),
/// skipping all-zero 64 KiB chunks via `seek` so sparse ext4 rootfs images preserve sparse holes.
/// Returns the total uncompressed byte count written.
#[uniffi::export]
pub fn decompress_zstd_file(src_path: String, dst_path: String) -> Result<u64, ZstdError> {
    let src_file = File::open(&src_path).map_err(|e| ZstdError::Io {
        detail: format!("open {}: {}", src_path, e),
    })?;
    let mut reader = BufReader::with_capacity(128 * 1024, src_file);

    let mut dst_file = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(true)
        .open(&dst_path)
        .map_err(|e| ZstdError::Io {
            detail: format!("create {}: {}", dst_path, e),
        })?;

    let mut decoder = ruzstd::StreamingDecoder::new(&mut reader).map_err(|e| ZstdError::Decode {
        detail: format!("zstd header: {}", e),
    })?;

    let mut buf = vec![0u8; 64 * 1024];
    let mut total: u64 = 0;
    let mut trailing_hole = false;

    loop {
        let n = decoder.read(&mut buf).map_err(|e| ZstdError::Decode {
            detail: format!("zstd read: {}", e),
        })?;
        if n == 0 {
            break;
        }
        let chunk = &buf[..n];
        if chunk.iter().all(|&b| b == 0) {
            dst_file
                .seek(SeekFrom::Current(n as i64))
                .map_err(|e| ZstdError::Io {
                    detail: format!("seek {}: {}", dst_path, e),
                })?;
            trailing_hole = true;
        } else {
            dst_file.write_all(chunk).map_err(|e| ZstdError::Io {
                detail: format!("write {}: {}", dst_path, e),
            })?;
            trailing_hole = false;
        }
        total += n as u64;
    }

    if trailing_hole {
        dst_file.set_len(total).map_err(|e| ZstdError::Io {
            detail: format!("set_len {}: {}", dst_path, e),
        })?;
    }
    dst_file.flush().map_err(|e| ZstdError::Io {
        detail: format!("flush {}: {}", dst_path, e),
    })?;

    Ok(total)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn decompresses_valid_zstd_raw_frame() {
        // Minimal valid Zstandard frame containing a single raw block ("hello-opad\n", 11 bytes):
        // Magic: 28 b5 2f fd
        // FHD: 0x20 (Single_Segment_Flag=1, FCS_Field_Size=0 -> 1 byte FCS)
        // FCS: 0x0b (11 bytes)
        // Block_Header (24-bit LE): Last_Block=1, Block_Type=0 (Raw), Block_Size=11 -> (11<<3)|1 = 0x59 -> 59 00 00
        let mut frame: Vec<u8> = vec![0x28, 0xb5, 0x2f, 0xfd, 0x20, 0x0b, 0x59, 0x00, 0x00];
        frame.extend_from_slice(b"hello-opad\n");

        let dir = std::env::temp_dir().join(format!("opad-zstd-test-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let src = dir.join("sample.zst");
        let dst = dir.join("sample.out");
        fs::write(&src, &frame).unwrap();

        let n = decompress_zstd_file(
            src.to_string_lossy().into_owned(),
            dst.to_string_lossy().into_owned(),
        )
        .expect("zstd decompress should succeed");
        assert_eq!(n, 11);
        assert_eq!(fs::read(&dst).unwrap(), b"hello-opad\n");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn rejects_invalid_zstd_magic() {
        let dir = std::env::temp_dir().join(format!("opad-zstd-bad-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let src = dir.join("bad.zst");
        let dst = dir.join("bad.out");
        fs::write(&src, b"not-a-zstd-frame").unwrap();

        let err = decompress_zstd_file(
            src.to_string_lossy().into_owned(),
            dst.to_string_lossy().into_owned(),
        );
        assert!(matches!(err, Err(ZstdError::Decode { .. })));

        let _ = fs::remove_dir_all(&dir);
    }
}
