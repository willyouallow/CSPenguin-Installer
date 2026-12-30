use memchr::memmem;
use memmap2::Mmap;
use std::env;
use std::fs::{self, File};
use std::path::Path;
use std::process;

const PNG_HEADER: &[u8] = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR";
const SQLITE_SIGNATURE: &[u8] = b"SQLite format 3\0";
const MAX_THUMB_SIZE: u32 = 256;
const MAX_DB_SIZE: usize = 256 * 1024 * 1024;

fn decode_preview(data: &[u8]) -> Result<(u32, u32, Vec<u8>), String> {
    use png::{ColorType, Transformations};

    // Let the decoder parse chunk lengths. The bytes "IEND" can also appear
    // inside a comment or compressed image data.
    let start = memmem::find(data, PNG_HEADER).ok_or("No PNG preview found")?;
    let mut decoder = png::Decoder::new(&data[start..]);
    decoder.set_transformations(Transformations::EXPAND | Transformations::STRIP_16);
    let mut reader = decoder
        .read_info()
        .map_err(|e| format!("PNG header: {e}"))?;
    let (w, h) = reader.info().size();
    if u64::from(w) * u64::from(h) > 16 * 1024 * 1024 {
        return Err("PNG preview exceeds 64 MiB of RGBA pixels".into());
    }
    let mut pixels = vec![0; reader.output_buffer_size()];
    let frame = reader
        .next_frame(&mut pixels)
        .map_err(|e| format!("PNG decode: {e}"))?;
    pixels.truncate(frame.buffer_size());

    // normalize to RGBA
    let rgba = match frame.color_type {
        ColorType::Rgba => pixels,
        ColorType::Rgb => pixels
            .chunks_exact(3)
            .flat_map(|p| [p[0], p[1], p[2], 255])
            .collect(),
        ColorType::Grayscale => pixels.iter().flat_map(|&v| [v, v, v, 255]).collect(),
        ColorType::GrayscaleAlpha => pixels
            .chunks_exact(2)
            .flat_map(|p| [p[0], p[0], p[0], p[1]])
            .collect(),
        ColorType::Indexed => return Err("PNG palette was not expanded".into()),
    };

    Ok((frame.width, frame.height, rgba))
}

fn resize_nearest(src: &[u8], src_w: u32, src_h: u32) -> (u32, u32, Vec<u8>) {
    let scale = (MAX_THUMB_SIZE as f32 / src_w as f32)
        .min(MAX_THUMB_SIZE as f32 / src_h as f32)
        .min(1.0);

    let dst_w = ((src_w as f32 * scale) as u32).max(1);
    let dst_h = ((src_h as f32 * scale) as u32).max(1);

    let mut dst = vec![0u8; (dst_w * dst_h * 4) as usize];
    for dy in 0..dst_h {
        let sy = ((dy as f32 / scale) as u32).min(src_h - 1);
        for dx in 0..dst_w {
            let sx = ((dx as f32 / scale) as u32).min(src_w - 1);
            let src_idx = ((sy * src_w + sx) * 4) as usize;
            let dst_idx = ((dy * dst_w + dx) * 4) as usize;
            dst[dst_idx..dst_idx + 4].copy_from_slice(&src[src_idx..src_idx + 4]);
        }
    }
    (dst_w, dst_h, dst)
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
fn database_region(data: &[u8]) -> &[u8] {
    if data.len() < 100 || data[24..28] != data[92..96] {
        return data;
    }
    let page_size = match u16::from_be_bytes([data[16], data[17]]) {
        1 => 65536,
        size if size >= 512 && size.is_power_of_two() => usize::from(size),
        _ => return data,
    };
    let pages = u32::from_be_bytes(data[28..32].try_into().unwrap()) as usize;
    if pages > 0 && pages <= data.len() / page_size {
        &data[..pages * page_size]
    } else {
        data
    }
}

// SQLite may split a single preview across non-contiguous pages. Reassemble
// that row in memory without copying the document to a temporary database.
fn read_canvas_preview(sqlite: &[u8]) -> Result<Vec<u8>, String> {
    let mut conn = rusqlite::Connection::open_in_memory()
        .map_err(|e| format!("Failed to open SQLite: {e}"))?;
    conn.deserialize_read_exact("main", sqlite, sqlite.len().min(MAX_DB_SIZE), true)
        .map_err(|e| format!("Failed to load SQLite: {e}"))?;
    conn.query_row("SELECT ImageData FROM CanvasPreview LIMIT 1", [], |row| {
        row.get(0)
    })
    .map_err(|e| format!("Failed to query CanvasPreview: {e}"))
}

fn extract_thumbnail(input_path: &str, output_path: &str) -> Result<(), String> {
    let file = File::open(input_path).map_err(|e| format!("Failed to open input file: {}", e))?;
    let mmap = unsafe { Mmap::map(&file) }.map_err(|e| format!("Failed to mmap file: {}", e))?;

    let sqlite_offset =
        memmem::find(&mmap, SQLITE_SIGNATURE).ok_or("No SQLite header found in clip file")?;

    let sqlite = database_region(&mmap[sqlite_offset..]);
    let (w, h, pixels) = match decode_preview(sqlite) {
        Ok(image) => image,
        Err(_) => decode_preview(&read_canvas_preview(sqlite)?)?,
    };
    if w <= MAX_THUMB_SIZE && h <= MAX_THUMB_SIZE {
        encode_png(w, h, &pixels, output_path)
    } else {
        let (rw, rh, resized) = resize_nearest(&pixels, w, h);
        encode_png(rw, rh, &resized, output_path)
    }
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
