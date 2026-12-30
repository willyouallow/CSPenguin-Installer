use memchr::memmem;
use memmap2::Mmap;
use rusqlite::{ffi, Connection};
use std::env;
use std::fs::{self, File};
use std::io::Read;
use std::path::Path;
use std::process;

const PNG_HEADER: &[u8] = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR";
const SQLITE_SIGNATURE: &[u8] = b"SQLite format 3\0";
const MAX_THUMB_SIZE: u32 = 256;
const MAX_DB_SIZE: usize = 256 * 1024 * 1024;

type Thumbnail = (u32, u32, Vec<u8>);

fn decode_preview(data: &[u8]) -> Result<Thumbnail, String> {
    // Let the decoder parse chunk lengths. The bytes "IEND" can also appear
    // inside a comment or compressed image data.
    let start = memmem::find(data, PNG_HEADER).ok_or("No PNG preview found")?;
    decode_png(&mut &data[start..])
}

fn decode_png(data: &mut dyn Read) -> Result<Thumbnail, String> {
    use png::{ColorType, Transformations};

    let mut decoder = png::Decoder::new(data);
    decoder.set_ignore_text_chunk(true);
    decoder.set_ignore_iccp_chunk(true);
    decoder.set_transformations(Transformations::EXPAND | Transformations::STRIP_16);
    let mut reader = decoder
        .read_info()
        .map_err(|e| format!("PNG header: {e}"))?;
    let (w, h) = reader.info().size();
    if u64::from(w) * u64::from(h) > 16 * 1024 * 1024 {
        return Err("PNG preview exceeds 64 MiB of RGBA pixels".into());
    }

    let (w, h) = reader
        .info()
        .frame_control
        .map_or((w, h), |f| (f.width, f.height));
    let color = reader.output_color_type().0;
    let scale = (MAX_THUMB_SIZE as f32 / w.max(h) as f32).min(1.0);
    let dst_w = ((w as f32 * scale) as u32).max(1);
    let dst_h = ((h as f32 * scale) as u32).max(1);

    // Keep the same nearest-neighbour coordinates, converting only sampled pixels.
    let columns: Vec<_> = (0..dst_w)
        .map(|x| ((x as f32 / scale) as u32).min(w - 1) as usize * color.samples())
        .collect();
    let mut rows = (0..dst_h)
        .map(|y| ((y as f32 / scale) as u32).min(h - 1))
        .peekable();
    let mut rgba = Vec::with_capacity((dst_w * dst_h * 4) as usize);
    let mut sample = |y, row: &[u8]| {
        if rows.peek() != Some(&y) {
            return;
        }
        rows.next();
        if color == ColorType::Rgba && dst_w == w {
            rgba.extend_from_slice(row);
            return;
        }
        for &offset in &columns {
            let p = &row[offset..];
            rgba.extend_from_slice(&match color {
                ColorType::Rgba => [p[0], p[1], p[2], p[3]],
                ColorType::Rgb => [p[0], p[1], p[2], 255],
                ColorType::Grayscale => [p[0], p[0], p[0], 255],
                ColorType::GrayscaleAlpha => [p[0], p[0], p[0], p[1]],
                ColorType::Indexed => unreachable!("EXPAND resolves palette entries"),
            });
        }
    };

    let decode_error = |e| format!("PNG decode: {e}");
    if reader.info().interlaced || reader.info().frame_control.is_some() {
        // Let png assemble Adam7 passes and handle APNG subframes as before.
        let mut pixels = vec![0; reader.output_buffer_size()];
        let frame = reader.next_frame(&mut pixels).map_err(decode_error)?;
        for (y, row) in pixels[..frame.buffer_size()]
            .chunks_exact(frame.line_size)
            .enumerate()
        {
            sample(y as u32, row);
        }
    } else {
        // Drain the complete frame, including unsampled rows and the final IDAT CRC.
        let mut y = 0;
        while let Some(row) = reader.next_row().map_err(decode_error)? {
            sample(y, row.data());
            y += 1;
        }
    }
    Ok((dst_w, dst_h, rgba))
}

fn encode_png(w: u32, h: u32, rgba: &[u8], output_path: &str) -> Result<(), String> {
    if let Some(parent) = Path::new(output_path).parent() {
        fs::create_dir_all(parent)
            .map_err(|e| format!("Failed to create output directory: {}", e))?;
    }
    let mut out =
        File::create(output_path).map_err(|e| format!("Failed to create output file: {}", e))?;
    let mut encoder = png::Encoder::new(&mut out, w, h);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    encoder.set_compression(png::Compression::Fast);
    let mut writer = encoder
        .write_header()
        .map_err(|e| format!("PNG header error: {}", e))?;
    writer
        .write_image_data(rgba)
        .and_then(|_| writer.finish())
        .map_err(|e| format!("PNG write error: {}", e))
}

// Other CLIP chunks can follow the database. Use the page count only when
// SQLite's change counter and version-valid-for number agree (file format §1.3.7).
fn decode_database(data: &[u8]) -> Result<Thumbnail, String> {
    if data.len() < 100 || data[24..28] != data[92..96] {
        return read_canvas_preview(data);
    }
    let page_size = match u16::from_be_bytes([data[16], data[17]]) {
        1 => 65536,
        size if size >= 512 && size.is_power_of_two() => usize::from(size),
        _ => return read_canvas_preview(data),
    };
    let pages = u32::from_be_bytes(data[28..32].try_into().unwrap()) as usize;
    if pages == 0 || pages > data.len() / page_size {
        return read_canvas_preview(data);
    }
    let sqlite = &data[..pages * page_size];
    // With just the schema and one data page there are no overflow pages or
    // other tables. Keep the direct path for small previews.
    if pages == 2 {
        return decode_preview(&sqlite[page_size..]);
    }
    read_canvas_preview(sqlite)
}

// Let SQLite locate the preview and follow overflow pages without scanning or
// copying the whole database.
fn read_canvas_preview(sqlite: &[u8]) -> Result<Thumbnail, String> {
    let conn = Connection::open_in_memory().map_err(|e| format!("Failed to open SQLite: {e}"))?;
    let size = sqlite.len().min(MAX_DB_SIZE) as i64;
    // SAFETY: the local connection closes before the mmap borrow ends. READONLY
    // without FREEONCLOSE or RESIZEABLE keeps SQLite from changing or freeing it.
    let rc = unsafe {
        ffi::sqlite3_deserialize(
            conn.handle(),
            std::ptr::null(),
            sqlite.as_ptr().cast_mut(),
            size,
            size,
            ffi::SQLITE_DESERIALIZE_READONLY,
        )
    };
    if rc != ffi::SQLITE_OK {
        return Err(format!("Failed to load SQLite: {}", ffi::Error::new(rc)));
    }
    // The mapped input has no guaranteed padding. Make SQLite copy each page
    // through its bounds-checked xRead instead of lending raw pages via xFetch.
    conn.execute_batch("PRAGMA mmap_size=0")
        .map_err(|e| format!("Failed to configure SQLite: {e}"))?;

    // Read PNGs directly through SQLite's incremental BLOB API. A positional
    // header check leaves the stream at byte zero for the decoder.
    let rowid = conn.query_row("SELECT rowid FROM CanvasPreview LIMIT 1", [], |row| {
        row.get(0)
    });
    if let Ok(mut blob) =
        rowid.and_then(|id| conn.blob_open("main", "CanvasPreview", "ImageData", id, true))
    {
        let mut header = [0; PNG_HEADER.len()];
        if blob.read_at_exact(&mut header, 0).is_ok() && header == PNG_HEADER {
            return decode_png(&mut blob);
        }
    }

    // Some BLOBs have a prefix; WITHOUT ROWID tables also need a regular query.
    conn.query_row("SELECT ImageData FROM CanvasPreview LIMIT 1", [], |row| {
        Ok(decode_preview(row.get_ref(0)?.as_blob()?))
    })
    // Preserve the contiguous PNG fallback for other schemas and unreadable databases.
    .unwrap_or_else(|_| decode_preview(sqlite))
}

fn extract_thumbnail(input_path: &str, output_path: &str) -> Result<(), String> {
    let file = File::open(input_path).map_err(|e| format!("Failed to open input file: {}", e))?;
    let mmap = unsafe { Mmap::map(&file) }.map_err(|e| format!("Failed to mmap file: {}", e))?;

    let sqlite_offset =
        memmem::find(&mmap, SQLITE_SIGNATURE).ok_or("No SQLite header found in clip file")?;

    let (w, h, pixels) = decode_database(&mmap[sqlite_offset..])?;
    encode_png(w, h, &pixels, output_path)
}

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() < 3 {
        eprintln!("Usage: clip-thumbnailer [input_file] [output_file]");
        process::exit(1);
    }
    if let Err(e) = extract_thumbnail(&args[1], &args[2]) {
        eprintln!("Error: {}", e);
        process::exit(1);
    }
}
