// Window state is saved in physical pixels. Keep the restored monitor origin,
// including negative coordinates, and exclude the taskbar.
pub(crate) fn fit_axis(position: i32, size: u32, origin: i32, available: u32) -> (i32, u32) {
    if available == 0 {
        return (position, size);
    }
    let size = size.min(available);
    let last = origin.saturating_add_unsigned(available - size);
    (position.clamp(origin, last), size)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bottom_taskbar() {
        assert_eq!(fit_axis(224, 1920, 0, 2072), (152, 1920));
    }
    #[test]
    fn left_monitor() {
        assert_eq!(fit_axis(-3000, 2400, -1920, 1920), (-1920, 1920));
    }
    #[test]
    fn preserved() {
        assert_eq!(fit_axis(-1800, 1200, -1920, 1920), (-1800, 1200));
    }
    #[test]
    fn top_taskbar() {
        assert_eq!(fit_axis(0, 680, 48, 720), (48, 680));
    }
}
