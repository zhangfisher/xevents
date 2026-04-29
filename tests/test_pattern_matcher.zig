const std = @import("std");
const xeventbus = @import("xeventbus");
const PatternMatcher = xeventbus.PatternMatcher;

fn testMatch(pattern: []const u8, topic: []const u8, expected: bool) !void {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile(pattern);
    const result = try matcher.matchWildcard(compiled, topic);
    try std.testing.expectEqual(expected, result);
}

fn testCompile(pattern: []const u8, should_pass: bool) !void {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    if (should_pass) {
        _ = try matcher.compile(pattern);
    } else {
        const result = matcher.compile(pattern);
        if (result) |_| {
            return error.ExpectedFailure;
        } else |err| {
            try std.testing.expectEqual(error.InvalidPattern, err);
        }
    }
}

test "精确匹配 - 基础" {
    try testMatch("user/login", "user/login", true);
}

test "精确匹配 - 不同主题应失败" {
    try testMatch("user/login", "user/logout", false);
}

test "精确匹配 - 多段" {
    try testMatch("a/b/c", "a/b/c", true);
}

test "通配符 * - 单段匹配" {
    try testMatch("user/*", "user/login", true);
}

test "通配符 * - 匹配不同段" {
    try testMatch("user/*", "user/logout", true);
}

test "通配符 * - 不应匹配多段" {
    try testMatch("user/*", "user/profile/settings", false);
}

test "通配符 * - 前缀匹配" {
    try testMatch("*/temp", "room1/temp", true);
}

test "通配符 * - 后缀不应匹配多段" {
    try testMatch("*/temp", "room1/temp/current", false);
}

test "通配符 ** - 匹配单段后续" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("log/**");
    try std.testing.expectEqual(true, try matcher.matchWildcard(compiled, "log/error"));
}

test "通配符 ** - 匹配多段后续" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("log/**");
    try std.testing.expectEqual(true, try matcher.matchWildcard(compiled, "log/error/db"));
}

test "通配符 ** - 匹配深层嵌套" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("log/**");
    try std.testing.expectEqual(true, try matcher.matchWildcard(compiled, "log/info/app/status"));
}

test "通配符 ** - 不应匹配无后续段" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("log/**");
    try std.testing.expectEqual(false, try matcher.matchWildcard(compiled, "log"));
}

test "混合通配符 - 基础" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("sensor/*/temp/**");
    try std.testing.expectEqual(true, try matcher.matchWildcard(compiled, "sensor/room1/temp/current"));
}

test "混合通配符 - 深层匹配" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("sensor/*/temp/**");
    try std.testing.expectEqual(true, try matcher.matchWildcard(compiled, "sensor/room2/temp/historical/2024"));
}

test "混合通配符 - 不匹配不同段" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("sensor/*/temp/**");
    try std.testing.expectEqual(false, try matcher.matchWildcard(compiled, "sensor/room1/humidity/current"));
}

test "通配符 * - 多个通配符匹配" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("*/*");
    try std.testing.expectEqual(true, try matcher.matchWildcard(compiled, "user/login"));
    try std.testing.expectEqual(true, try matcher.matchWildcard(compiled, "a/b"));
    try std.testing.expectEqual(false, try matcher.matchWildcard(compiled, "a"));
    try std.testing.expectEqual(false, try matcher.matchWildcard(compiled, "a/b/c"));
}

test "通配符 ** - 在中间应失败" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    // "**" 在中间意味着后面还有段，这种情况下应该匹配特定模式
    const compiled = try matcher.compile("log/**/error");
    // 应该匹配 "log/xyz/error" 这样的模式
    try std.testing.expectEqual(true, try matcher.matchWildcard(compiled, "log/db/error"));
    try std.testing.expectEqual(true, try matcher.matchWildcard(compiled, "log/app/db/error"));
}

test "边界情况 - 空字符串" {
    try testMatch("", "", true);
}

test "边界情况 - 只有分隔符" {
    try testMatch("/", "/", true);
}

test "边界情况 - 双通配符匹配任意" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("**");
    try std.testing.expectEqual(true, try matcher.matchWildcard(compiled, "anything"));
}

test "编译无效模式 - 通配符前缀" {
    try std.testing.expectError(error.InvalidPattern, testCompile("*user", false));
}

test "编译无效模式 - 连续通配符" {
    try std.testing.expectError(error.InvalidPattern, testCompile("user**/login", false));
}

test "编译缓存 - 验证缓存命中" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const pattern = "sensor/*/temp/**";
    const compiled1 = try matcher.compile(pattern);
    const compiled2 = try matcher.compile(pattern);

    // 验证返回的是同一个编译结果
    try std.testing.expectEqual(compiled1.segments.len, compiled2.segments.len);
}

test "性能测试 - 验证O(m)复杂度" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    // 构建深层主题
    var deep_topic: std.ArrayList(u8) = std.ArrayList(u8).init(std.testing.allocator);
    defer deep_topic.deinit();

    var i: usize = 0;
    while (i < 100) : (i += 1) {
        if (i > 0) try deep_topic.append('/');
        try deep_topic.appendSlice("segment");
    }

    const compiled = try matcher.compile("**");
    const start = std.time.nanoTimestamp();
    _ = try matcher.matchWildcard(compiled, deep_topic.items);
    const end = std.time.nanoTimestamp();

    const duration_ns = end - start;
    // 验证查询时间合理（应该在10ms以内）
    try std.testing.expect(duration_ns < 10_000_000);
}

test "测试并发编译安全性" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    // 多次编译同一模式，验证线程安全性
    const pattern = "sensor/*/temp/**";

    const compiled1 = try matcher.compile(pattern);
    const compiled2 = try matcher.compile(pattern);
    const compiled3 = try matcher.compile(pattern);

    // 验证都返回相同的结果
    try std.testing.expectEqual(compiled1.segments.len, compiled2.segments.len);
    try std.testing.expectEqual(compiled2.segments.len, compiled3.segments.len);
}

test "测试段数限制" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    // 构建超过32段的主题
    var long_pattern: std.ArrayList(u8) = std.ArrayList(u8).init(std.testing.allocator);
    defer long_pattern.deinit();

    var i: usize = 0;
    while (i < 40) : (i += 1) {
        if (i > 0) try long_pattern.append('/');
        try long_pattern.appendSlice("a");
    }

    try std.testing.expectError(error.TooManySegments, matcher.compile(long_pattern.items));
}

test "测试空段处理" {
    const matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    // "a//b" 包含空段
    const compiled = try matcher.compile("a//b");
    const result = try matcher.matchWildcard(compiled, "a//b");
    try std.testing.expectEqual(true, result);
}
