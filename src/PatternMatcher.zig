const std = @import("std");

/// 主题段类型
const SegmentType = enum {
    EXACT,           // 精确匹配段
    WILDCARD,        // * 通配符（匹配任意一段）
    DOUBLE_WILDCARD, // ** 通配符（匹配所有后续段）
};

/// 编译后的模式段
const PatternSegment = struct {
    type: SegmentType,
    value: []const u8, // 对于 EXACT 类型，存储实际值
};

/// 编译后的模式
pub const CompiledPattern = struct {
    segments: []const PatternSegment,
    original: []const u8,

    /// 验证主题是否匹配此模式
    pub fn matches(self: *const CompiledPattern, topic: []const u8) bool {
        // 简单实现：对于精确匹配模式
        if (self.segments.len == 0) return topic.len == 0;

        var segment_index: usize = 0;
        var topic_start: usize = 0;

        while (segment_index < self.segments.len) {
            const segment = self.segments[segment_index];

            // 查找下一个分隔符
            const topic_end = std.mem.indexOfScalarPos(u8, topic, topic_start, '/') orelse topic.len;

            if (segment.type == .EXACT) {
                // 精确匹配
                const topic_segment = topic[topic_start..topic_end];
                if (!std.mem.eql(u8, segment.value, topic_segment)) {
                    return false;
                }
            } else if (segment.type == .WILDCARD) {
                // * 匹配任意一段
                if (topic_end == topic_start) {
                    return false; // 空段不匹配
                }
            } else if (segment.type == .DOUBLE_WILDCARD) {
                // ** 匹配所有后续段
                // ** 是模式的最后一段，所以只要主题不为空就匹配
                // 但如果当前已经没有主题内容了，则不匹配（需要至少一个段）
                if (topic_start >= topic.len) {
                    return false;
                }
                return true;
            }

            segment_index += 1;
            topic_start = topic_end + 1;

            // 如果主题已结束但模式还有段
            if (topic_start > topic.len + 1) {
                return segment_index == self.segments.len;
            }
        }

        // 模式结束，主题也应结束
        return topic_start >= topic.len;
    }
};

/// 模式匹配器
pub const PatternMatcher = struct {
    allocator: std.mem.Allocator,
    pattern_cache: std.StringHashMap(CompiledPattern),
    mutex: std.atomic.Mutex,

    /// 初始化模式匹配器
    pub fn init(allocator: std.mem.Allocator) !PatternMatcher {
        return PatternMatcher{
            .allocator = allocator,
            .pattern_cache = std.StringHashMap(CompiledPattern).init(allocator),
            .mutex = .unlocked,
        };
    }

    /// 清理资源
    pub fn deinit(self: *PatternMatcher) void {
        var iter = self.pattern_cache.iterator();
        while (iter.next()) |entry| {
            // 释放编译后的模式段中的 EXACT 类型的值
            for (entry.value_ptr.segments) |segment| {
                if (segment.type == .EXACT) {
                    self.allocator.free(segment.value);
                }
            }
            // 释放编译后的模式段数组
            self.allocator.free(entry.value_ptr.segments);
            // 释放缓存的模式字符串键
            self.allocator.free(entry.key_ptr.*);
        }
        self.pattern_cache.deinit();
    }

    /// 编译模式字符串
    pub fn compile(self: *PatternMatcher, pattern: []const u8) !CompiledPattern {
        // 验证模式长度限制
        if (pattern.len > 255) {
            return error.PatternTooLong;
        }

        // 检查缓存
        {
            while (!self.mutex.tryLock()) {
                std.atomic.spinLoopHint();
            }
            defer self.mutex.unlock();

            if (self.pattern_cache.get(pattern)) |compiled| {
                return compiled;
            }
        }

        // 分割模式
        var segment_list = try std.ArrayList([]const u8).initCapacity(self.allocator, 16);
        defer segment_list.deinit(self.allocator);

        var iter = std.mem.splitScalar(u8, pattern, '/');
        while (iter.next()) |segment| {
            try segment_list.append(self.allocator, segment);
        }

        // 验证段数限制
        if (segment_list.items.len > 32) {
            return error.TooManySegments;
        }

        // 验证模式语法
        for (segment_list.items) |segment| {
            // 不允许 "*user" 或 "user**" 这样的无效模式
            if (segment.len > 1) {
                if (segment[0] == '*' or segment[segment.len - 1] == '*') {
                    // 检查是否是 "*" 或 "**"
                    const is_single_wildcard = std.mem.eql(u8, segment, "*");
                    const is_double_wildcard = std.mem.eql(u8, segment, "**");

                    if (!is_single_wildcard and !is_double_wildcard) {
                        return error.InvalidPattern;
                    }
                }
            }
        }

        // 构建编译后的模式
        var compiled_segments = try self.allocator.alloc(PatternSegment, segment_list.items.len);
        errdefer self.allocator.free(compiled_segments);

        for (segment_list.items, 0..) |segment, i| {
            if (std.mem.eql(u8, segment, "*")) {
                compiled_segments[i] = PatternSegment{
                    .type = .WILDCARD,
                    .value = "",
                };
            } else if (std.mem.eql(u8, segment, "**")) {
                compiled_segments[i] = PatternSegment{
                    .type = .DOUBLE_WILDCARD,
                    .value = "",
                };
            } else {
                // 需要复制段值
                const value_copy = try self.allocator.dupe(u8, segment);
                compiled_segments[i] = PatternSegment{
                    .type = .EXACT,
                    .value = value_copy,
                };
            }
        }

        const compiled = CompiledPattern{
            .segments = compiled_segments,
            .original = pattern,
        };

        // 缓存编译结果
        {
            while (!self.mutex.tryLock()) {
                std.atomic.spinLoopHint();
            }
            defer self.mutex.unlock();

            // 再次检查（可能在等待锁时已被其他线程添加）
            if (self.pattern_cache.get(pattern)) |existing| {
                // 已存在，释放刚创建的并返回已存在的
                for (compiled_segments) |seg| {
                    if (seg.type == .EXACT) {
                        self.allocator.free(seg.value);
                    }
                }
                self.allocator.free(compiled_segments);
                return existing;
            }

            // 需要复制 pattern 字符串作为键
            const pattern_copy = try self.allocator.dupe(u8, pattern);
            try self.pattern_cache.put(pattern_copy, compiled);
        }

        return compiled;
    }

    /// 精确匹配（快速路径）
    pub fn matchExact(self: *PatternMatcher, pattern: []const u8, topic: []const u8) bool {
        _ = self;
        return std.mem.eql(u8, pattern, topic);
    }

    /// 通配符匹配
    pub fn matchWildcard(self: *PatternMatcher, compiled: CompiledPattern, topic: []const u8) !bool {
        _ = self;
        return compiled.matches(topic);
    }

    /// 清除缓存
    pub fn clearCache(self: *PatternMatcher) void {
        self.mutex.lock();
        defer self.mutex.unlock();

        var iter = self.pattern_cache.iterator();
        while (iter.next()) |entry| {
            // 释放段数组
            for (entry.value_ptr.segments) |segment| {
                if (segment.type == .EXACT) {
                    self.allocator.free(segment.value);
                }
            }
            self.allocator.free(entry.value_ptr.segments);
            // 释放键
            self.allocator.free(entry.key_ptr.*);
        }

        self.pattern_cache.clearRetainingCapacity();
    }
};

// 测试辅助函数
test "PatternMatcher - 基础初始化" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    try std.testing.expectEqual(@as(usize, 0), matcher.pattern_cache.count());
}

test "PatternMatcher - 编译简单模式" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("user/login");
    try std.testing.expectEqual(@as(usize, 2), compiled.segments.len);
    try std.testing.expectEqual(SegmentType.EXACT, compiled.segments[0].type);
    try std.testing.expectEqualStrings("user", compiled.segments[0].value);
}

test "PatternMatcher - 编译通配符模式" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("user/*");
    try std.testing.expectEqual(@as(usize, 2), compiled.segments.len);
    try std.testing.expectEqual(SegmentType.EXACT, compiled.segments[0].type);
    try std.testing.expectEqual(SegmentType.WILDCARD, compiled.segments[1].type);
}

test "PatternMatcher - 精确匹配" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const result = matcher.matchExact("user/login", "user/login");
    try std.testing.expectEqual(true, result);

    const result2 = matcher.matchExact("user/login", "user/logout");
    try std.testing.expectEqual(false, result2);
}

test "PatternMatcher - 通配符匹配" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("user/*");
    const result = try matcher.matchWildcard(compiled, "user/login");
    try std.testing.expectEqual(true, result);

    const result2 = try matcher.matchWildcard(compiled, "user/profile/settings");
    try std.testing.expectEqual(false, result2);
}

test "PatternMatcher - 双通配符匹配" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const compiled = try matcher.compile("log/**");
    const result = try matcher.matchWildcard(compiled, "log/error/db");
    try std.testing.expectEqual(true, result);

    const result2 = try matcher.matchWildcard(compiled, "log");
    try std.testing.expectEqual(false, result2);
}

test "PatternMatcher - 无效模式拒绝" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    // "*user" 无效
    try std.testing.expectError(error.InvalidPattern, matcher.compile("*user"));

    // "user**/login" 无效
    try std.testing.expectError(error.InvalidPattern, matcher.compile("user**/login"));
}

test "PatternMatcher - 模式长度限制" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    var long_pattern = try std.ArrayList(u8).initCapacity(std.testing.allocator, 300);
    defer long_pattern.deinit(std.testing.allocator);

    var i: usize = 0;
    while (i < 300) : (i += 1) {
        try long_pattern.append(std.testing.allocator, 'a');
    }

    try std.testing.expectError(error.PatternTooLong, matcher.compile(long_pattern.items));
}

test "PatternMatcher - 缓存功能" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const pattern = "sensor/*/temp/**";

    const compiled1 = try matcher.compile(pattern);
    const compiled2 = try matcher.compile(pattern);

    // 应该返回相同的编译结果
    try std.testing.expectEqual(compiled1.segments.len, compiled2.segments.len);
    try std.testing.expectEqual(@as(usize, 1), matcher.pattern_cache.count());
}
