//! Offline preview worker. The host owns a ticket until it uploads the pixels
//! or closes the document. The worker never borrows memory from the host.
use merman::{
    OperationControl, Renderer,
    svg::RenderResourcePolicy,
    theme::{Appearance, BuiltinPreset},
};
use resvg::{tiny_skia, usvg};
use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    slice, str,
    sync::{Arc, OnceLock, mpsc},
    thread,
    time::Duration,
};

struct Raster {
    pixels: tiny_skia::Pixmap,
    width: i32,
    height: i32,
}

struct Backend {
    renderer: Renderer,
    options: usvg::Options<'static>,
}

impl Backend {
    fn new() -> Option<Self> {
        let renderer = Renderer::builder()
            .with_svg_pipeline(merman::svg::SvgPipeline::resvg_safe())
            .with_theme_preset(BuiltinPreset::Studio, Some(Appearance::Dark))
            .with_render_resource_policy(RenderResourcePolicy::constrained())
            .build()
            .ok()?;
        // Never resolve project URLs, data URIs, or filesystem references.
        let mut options = usvg::Options {
            font_family: "Noto Sans".into(),
            image_href_resolver: usvg::ImageHrefResolver {
                resolve_string: Box::new(|_, _| None),
                resolve_data: Box::new(|_, _, _| None),
            },
            ..Default::default()
        };
        options.fontdb_mut().load_font_data(
            include_bytes!("../../../src/desktop/fonts/NotoSans-Regular.ttf").to_vec(),
        );
        options.fontdb_mut().set_sans_serif_family("Noto Sans");
        options.font_resolver.select_font = Box::new(|_, db| db.faces().next().map(|f| f.id));
        Some(Self { renderer, options })
    }

    fn render(&self, source: &str, control: OperationControl) -> Option<Raster> {
        let output = self
            .renderer
            .render_svg_with(
                source,
                self.renderer.default_svg_request(),
                control.with_deadline(Duration::from_millis(750)),
            )
            .ok()?;
        let svg = output.svg();
        if svg.len() > 4 * 1024 * 1024 {
            return None;
        }
        let tree = usvg::Tree::from_str(svg, &self.options).ok()?;
        let (w, h) = (tree.size().width(), tree.size().height());
        if !(1.0..=8192.0).contains(&w) || !(1.0..=8192.0).contains(&h) {
            return None;
        }
        // Supersample small diagrams. Cap each upload at four megapixels.
        let scale = 1.5_f32
            .min(4096.0 / w.max(h))
            .min((4_000_000.0 / (w * h)).sqrt());
        if scale < 0.5 {
            return None;
        }
        let mut pixels =
            tiny_skia::Pixmap::new((w * scale).ceil() as u32, (h * scale).ceil() as u32)?;
        pixels.fill(tiny_skia::Color::from_rgba8(23, 31, 37, 255));
        resvg::render(
            &tree,
            tiny_skia::Transform::from_scale(scale, scale),
            &mut pixels.as_mut(),
        );
        Some(Raster {
            pixels,
            width: w.ceil() as i32,
            height: h.ceil() as i32,
        })
    }
}

pub struct Ticket {
    control: OperationControl,
    result: OnceLock<Option<Raster>>,
}
type Task = (String, Arc<Ticket>);

fn start() -> Option<mpsc::SyncSender<Task>> {
    let (tx, rx) = mpsc::sync_channel::<Task>(4);
    thread::Builder::new()
        .name("Mermaid preview".into())
        .stack_size(8 * 1024 * 1024)
        .spawn(move || {
            let backend = Backend::new();
            for (source, ticket) in rx {
                if Arc::strong_count(&ticket) == 1 {
                    continue;
                }
                let result = catch_unwind(AssertUnwindSafe(|| {
                    backend.as_ref()?.render(&source, ticket.control.clone())
                }))
                .ok()
                .flatten();
                let _ = ticket.result.set(result);
            }
        })
        .ok()?;
    Some(tx)
}

/// # Safety
/// The caller supplies len readable UTF-8 bytes, valid for this call only.
/// Returns 1 on submission, 0 for backpressure and -1 on failure.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn odviser_diagram_submit(
    data: *const u8,
    len: usize,
    out: *mut *const Ticket,
) -> i32 {
    static QUEUE: OnceLock<Option<mpsc::SyncSender<Task>>> = OnceLock::new();
    if data.is_null() || out.is_null() || len == 0 || len > 65536 {
        return -1;
    }
    let Ok(source) = str::from_utf8(unsafe { slice::from_raw_parts(data, len) }) else {
        return -1;
    };
    let Some(queue) = QUEUE.get_or_init(start) else {
        return -1;
    };
    let ticket = Arc::new(Ticket {
        control: OperationControl::new(),
        result: OnceLock::new(),
    });
    match queue.try_send((source.to_owned(), ticket.clone())) {
        Ok(()) => {
            unsafe { *out = Arc::into_raw(ticket) };
            1
        }
        Err(mpsc::TrySendError::Full(_)) => 0,
        Err(mpsc::TrySendError::Disconnected(_)) => -1,
    }
}

#[repr(C)]
pub struct Image {
    rgba: *const u8,
    width: i32,
    height: i32,
    pixel_width: i32,
    pixel_height: i32,
}

/// # Safety
/// Pass a live ticket and writable image descriptor. Pixels are valid until release.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn odviser_diagram_poll(ticket: &Ticket, out: &mut Image) -> i32 {
    match ticket.result.get() {
        None => 0,
        Some(None) => -1,
        Some(Some(raster)) => {
            *out = Image {
                rgba: raster.pixels.data().as_ptr(),
                width: raster.width,
                height: raster.height,
                pixel_width: raster.pixels.width() as i32,
                pixel_height: raster.pixels.height() as i32,
            };
            1
        }
    }
}

/// # Safety
/// Release each submitted ticket exactly once, even when the document closes early.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn odviser_diagram_release(ticket: *const Ticket) {
    let ticket = unsafe { Arc::from_raw(ticket) };
    ticket.control.cancel();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invalid_source_does_not_produce_an_image() {
        let backend = Backend::new().unwrap();
        for source in [
            "not-a-diagram",
            "sequenceDiagram\nA->>B: test\nalt missing end",
        ] {
            assert!(backend.render(source, OperationControl::new()).is_none());
        }
    }

    const DIAGRAMS: &str = include_str!("../tests/diagrams.md");

    fn diagram_sources(markdown: &str) -> Vec<String> {
        markdown
            .replace("\r\n", "\n")
            .split("~~~mermaid\n")
            .skip(1)
            .map(|fence| {
                let (source, _) = fence.split_once("\n~~~").expect("unclosed diagram");
                source.to_owned()
            })
            .collect()
    }

    #[test]
    fn diagram_fixtures_match_across_line_endings() {
        let lf = DIAGRAMS.replace("\r\n", "\n");
        let crlf = lf.replace('\n', "\r\n");
        assert_eq!(diagram_sources(&lf), diagram_sources(&crlf));
    }

    #[test]
    fn render_families() {
        let backend = Backend::new().unwrap();
        let mut failures = Vec::new();
        let sources = diagram_sources(DIAGRAMS);
        assert_eq!(sources.len(), 37);
        for source in &sources {
            let kind = source.lines().next().unwrap();
            let start = std::time::Instant::now();
            match backend.render(source, OperationControl::new()) {
                None => failures.push(kind),
                Some(raster) => {
                    let mut pixels = raster.pixels.data().chunks_exact(4);
                    let first = pixels.next().unwrap();
                    assert!(pixels.any(|p| p != first), "empty raster for {kind}");
                    eprintln!(
                        "{} {}x{} {:.3} ms",
                        kind,
                        raster.width,
                        raster.height,
                        start.elapsed().as_secs_f64() * 1000.0
                    );
                }
            }
        }
        assert!(failures.is_empty(), "{failures:?}");
    }
}
