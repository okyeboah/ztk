const std = @import("std");
const compat = @import("../compat.zig");

/// Compress `wc` output by stripping the leading whitespace that wc uses
/// for right-aligned columns and the redundant file path at the end. Each
/// line becomes `<lines>L <words>W <bytes>B <path>`.
///
/// Single-file form: `"     118     759    5780 file.zig"` → `"118L 759W 5780B file.zig"`
/// Multi-file form: preserves the total line
pub fn filterWc(input: []const u8, allocator: std.mem.Allocator) error{OutOfMemory}![]const u8 {
    if (input.len == 0) return allocator.dupe(u8, "");

    var out: std.ArrayList(u8) = .empty;
    const w = compat.listWriter(&out, allocator);
    var it = std.mem.splitScalar(u8, input, '\n');
    var any = false;

    while (it.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;
        if (compactLine(trimmed, line, w) catch |err| {
            if (err == error.OutOfMemory) return err;
            continue;
        }) {
            any = true;
        }
    }

    if (!any) {
        out.deinit(allocator);
        return allocator.dupe(u8, input);
    }
    return out.toOwnedSlice(allocator);
}

/// Writes one line. Returns true only when the line was really compacted.
/// A line the filter does not understand is written back unchanged: wc
/// output is data, and a count is never dropped.
fn compactLine(trimmed: []const u8, original: []const u8, w: anytype) !bool {
    var nums: [3][]const u8 = undefined;
    var count: usize = 0;
    var pos: usize = 0;
    while (count < 3) {
        while (pos < trimmed.len and (trimmed[pos] == ' ' or trimmed[pos] == '\t')) pos += 1;
        if (pos == trimmed.len) break;
        const start = pos;
        while (pos < trimmed.len and trimmed[pos] != ' ' and trimmed[pos] != '\t') pos += 1;
        const field = trimmed[start..pos];
        var numeric = true;
        for (field) |c| if (!std.ascii.isDigit(c)) {
            numeric = false;
            break;
        };
        if (!numeric) {
            pos = start;
            break;
        }
        nums[count] = field;
        count += 1;
    }

    // `wc -c`, `wc -l`, `wc -w` and their combinations print fewer than three
    // counts. The unit is not in the output, so the line stays as it is.
    if (count < 3) {
        try w.print("{s}\n", .{original});
        return false;
    }

    const path = std.mem.trim(u8, trimmed[pos..], " \t");

    // Collapse "total" line to "Σ" to save bytes.
    if (std.mem.eql(u8, path, "total")) {
        try w.print("Σ {s}L {s}W {s}B\n", .{ nums[0], nums[1], nums[2] });
        return true;
    }

    try w.print("{s}L {s}W {s}B", .{ nums[0], nums[1], nums[2] });
    if (path.len > 0) {
        const is_numeric = blk: {
            for (path) |c| if (!std.ascii.isDigit(c)) break :blk false;
            break :blk path.len > 0;
        };
        if (!is_numeric) {
            // Strip directory prefix to save bytes: "src/main.zig" → "main.zig"
            const basename = std.fs.path.basename(path);
            try w.print(" {s}", .{basename});
        }
    }
    try w.writeByte('\n');
    return true;
}

test "wc single file strips directory" {
    const input = "     118     759    5780 src/filters/comptime.zig\n";
    const r = try filterWc(input, std.testing.allocator);
    defer std.testing.allocator.free(r);
    try std.testing.expectEqualStrings("118L 759W 5780B comptime.zig\n", r);
}

test "wc no path" {
    const input = "     118     759    5780\n";
    const r = try filterWc(input, std.testing.allocator);
    defer std.testing.allocator.free(r);
    try std.testing.expectEqualStrings("118L 759W 5780B\n", r);
}

test "wc multi file collapses total to sigma" {
    const input =
        \\     118     759    5780 a.zig
        \\      50     200    1000 b.zig
        \\     168     959    6780 total
    ;
    const r = try filterWc(input, std.testing.allocator);
    defer std.testing.allocator.free(r);
    try std.testing.expect(std.mem.indexOf(u8, r, "a.zig") != null);
    try std.testing.expect(std.mem.indexOf(u8, r, "Σ") != null);
    try std.testing.expect(r.len < input.len);
}

test "wc empty" {
    const r = try filterWc("", std.testing.allocator);
    defer std.testing.allocator.free(r);
    try std.testing.expectEqualStrings("", r);
}

test "wc -c single count keeps its output" {
    // `wc -c <file>` prints one count; it must never be dropped.
    const input = "     213 /etc/hosts\n";
    const r = try filterWc(input, std.testing.allocator);
    defer std.testing.allocator.free(r);
    try std.testing.expectEqualStrings(input, r);
}

test "wc -c from stdin keeps its count" {
    const r = try filterWc("3\n", std.testing.allocator);
    defer std.testing.allocator.free(r);
    try std.testing.expectEqualStrings("3\n", r);
}

test "wc -l -c two counts keep their output" {
    const input = "      12     213 /etc/hosts\n";
    const r = try filterWc(input, std.testing.allocator);
    defer std.testing.allocator.free(r);
    try std.testing.expectEqualStrings(input, r);
}

test "wc path with spaces is not truncated" {
    const input = "  10  20  30 my file.txt\n";
    const r = try filterWc(input, std.testing.allocator);
    defer std.testing.allocator.free(r);
    try std.testing.expectEqualStrings("10L 20W 30B my file.txt\n", r);
}

test "wc mixed lines keep every line" {
    const input =
        \\     118     759    5780 a.zig
        \\     213 /etc/hosts
    ;
    const r = try filterWc(input, std.testing.allocator);
    defer std.testing.allocator.free(r);
    try std.testing.expectEqualStrings("118L 759W 5780B a.zig\n     213 /etc/hosts\n", r);
}
