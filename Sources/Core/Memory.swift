import Darwin

public enum Memory {
    /// Asks malloc to hand freed pages back to macOS. Recent macOS versions ignore this for large blocks, so big
    /// short-lived buffers should use mmap instead (see ContentSearch).
    public static func release() { malloc_zone_pressure_relief(nil, 0) }
}
