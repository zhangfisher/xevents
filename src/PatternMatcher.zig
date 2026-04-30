const std = @import("std");

// 导入 SubscriptionID 类型
const SubscriptionID = u64;

/// 主题段类型
const SegmentType = enum {
    EXACT,           // 精确匹配段
    WILDCARD,        // * 通配符（匹配任意一段）
    DOUBLE_WILDCARD, // ** 通配符（匹配所有后续段）
};

/// Trie 索引节点（D-03: 混合索引设计）
/// 支持精确匹配、单通配符和双通配符在同一 Trie 结构中
const TrieNode = struct {
    /// 精确匹配子节点（段值 → 子节点）
    exact_children: std.StringHashMap(*TrieNode),
    /// 单通配符子节点（*）
    wildcard_child: ?*TrieNode,
    /// 双通配符子节点（**）
    double_wildcard_child: ?*TrieNode,
    /// 匹配到此节点的订阅 ID 列表
    subscription_ids: std.ArrayList(SubscriptionID),

    /// 创建 Trie 节点
    fn init(allocator: std.mem.Allocator) !*TrieNode {
        const node = try allocator.create(TrieNode);
        node.* = TrieNode{
            .exact_children = std.StringHashMap(*TrieNode).init(allocator),
            .wildcard_child = null,
            .double_wildcard_child = null,
            .subscription_ids = std.ArrayList(SubscriptionID).initCapacity(allocator, 0) catch unreachable,
        };
        return node;
    }

    /// 释放 Trie 节点及其子节点
    fn deinit(self: *TrieNode, allocator: std.mem.Allocator) void {
        // 释放所有精确匹配子节点
        var iter = self.exact_children.iterator();
        while (iter.next()) |entry| {
            entry.value_ptr.*.deinit(allocator);
            allocator.destroy(entry.value_ptr.*);
            // 释放键（段值字符串）
            allocator.free(entry.key_ptr.*);
        }
        self.exact_children.deinit();

        // 释放通配符子节点
        if (self.wildcard_child) |child| {
            child.deinit(allocator);
            allocator.destroy(child);
        }

        if (self.double_wildcard_child) |child| {
            child.deinit(allocator);
            allocator.destroy(child);
        }

        // 释放订阅 ID 列表
        self.subscription_ids.deinit(allocator);
    }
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
    trie_root: *TrieNode,
    mutex: std.atomic.Mutex,

    /// 初始化模式匹配器
    pub fn init(allocator: std.mem.Allocator) !PatternMatcher {
        const root = try TrieNode.init(allocator);
        return PatternMatcher{
            .allocator = allocator,
            .pattern_cache = std.StringHashMap(CompiledPattern).init(allocator),
            .trie_root = root,
            .mutex = .unlocked,
        };
    }

    /// 清理资源
    pub fn deinit(self: *PatternMatcher) void {
        // 释放 Trie 索引
        self.trie_root.deinit(self.allocator);
        self.allocator.destroy(self.trie_root);

        // 释放模式缓存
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

    /// 构建 Trie 索引（D-08: O(m) 复杂度，m 为主题段数）
    /// 将编译后的模式添加到 Trie 中，用于高效的订阅查询
    pub fn buildTrie(self: *PatternMatcher, compiled: CompiledPattern, sub_id: SubscriptionID) !void {
        // 获取互斥锁保护 Trie 修改
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        var current = self.trie_root;

        // 遍历编译后的模式段，构建 Trie 路径
        for (compiled.segments) |segment| {
            switch (segment.type) {
                .EXACT => {
                    // 精确匹配：在 exact_children 中查找或创建节点
                    const entry = try current.exact_children.getOrPut(segment.value);
                    if (!entry.found_existing) {
                        // 需要复制键（段值）
                        const key_copy = try self.allocator.dupe(u8, segment.value);
                        entry.key_ptr.* = key_copy;

                        // 创建新节点
                        const new_node = try TrieNode.init(self.allocator);
                        entry.value_ptr.* = new_node;
                    }
                    current = entry.value_ptr.*;
                },
                .WILDCARD => {
                    // 单通配符：设置 wildcard_child
                    if (current.wildcard_child == null) {
                        current.wildcard_child = try TrieNode.init(self.allocator);
                    }
                    current = current.wildcard_child.?;
                },
                .DOUBLE_WILDCARD => {
                    // 双通配符：设置 double_wildcard_child
                    if (current.double_wildcard_child == null) {
                        current.double_wildcard_child = try TrieNode.init(self.allocator);
                    }
                    current = current.double_wildcard_child.?;
                },
            }
        }

        // 在最终节点添加订阅 ID
        try current.subscription_ids.append(self.allocator, sub_id);
    }

    /// 从 Trie 中移除订阅 ID
    pub fn removeFromTrie(self: *PatternMatcher, pattern: []const u8, sub_id: SubscriptionID) !bool {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 编译模式（使用缓存）
        const compiled = try self.compile(pattern);

        // 记录路径以便可能的清理
        var path = std.ArrayList(*TrieNode).initCapacity(self.allocator, 0) catch unreachable;
        defer path.deinit(self.allocator);

        var current = self.trie_root;
        try path.append(self.allocator, current);

        // 遍历 Trie 找到目标节点
        for (compiled.segments) |segment| {
            switch (segment.type) {
                .EXACT => {
                    if (current.exact_children.get(segment.value)) |child| {
                        current = child;
                        try path.append(self.allocator, current);
                    } else {
                        return false; // 路径不存在
                    }
                },
                .WILDCARD => {
                    if (current.wildcard_child) |child| {
                        current = child;
                        try path.append(self.allocator, current);
                    } else {
                        return false;
                    }
                },
                .DOUBLE_WILDCARD => {
                    if (current.double_wildcard_child) |child| {
                        current = child;
                        try path.append(self.allocator, current);
                    } else {
                        return false;
                    }
                },
            }
        }

        // 从目标节点的订阅列表中删除指定 ID
        var found = false;
        for (current.subscription_ids.items, 0..) |id, i| {
            if (id == sub_id) {
                _ = current.subscription_ids.orderedRemove(i);
                found = true;
                break;
            }
        }

        // TODO: 可选优化：清理空节点
        // 如果节点没有订阅 ID 且没有子节点，可以删除它
        // 这需要反向遍历路径

        return found;
    }

    /// 查询 Trie 获取匹配的订阅 ID（D-08: O(m) 复杂度）
    pub fn queryTrie(self: *PatternMatcher, topic: []const u8) !std.ArrayList(SubscriptionID) {
        // 获取互斥锁（读操作也可以用读锁，但 Zig 的 Mutex 不支持）
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        var result = std.ArrayList(SubscriptionID).initCapacity(self.allocator, 0) catch unreachable;
        var seen = std.AutoHashMap(SubscriptionID, void).init(self.allocator);
        defer seen.deinit();

        // 分割主题为段
        var segments = std.ArrayList([]const u8).initCapacity(self.allocator, 0) catch unreachable;
        defer {
            for (segments.items) |seg| {
                self.allocator.free(seg);
            }
            segments.deinit(self.allocator);
        }

        var iter = std.mem.splitScalar(u8, topic, '/');
        while (iter.next()) |segment| {
            const seg_copy = try self.allocator.dupe(u8, segment);
            try segments.append(self.allocator, seg_copy);
        }

        // 递归查询 Trie
        try self.queryTrieRecursive(self.trie_root, segments.items, 0, &result, &seen);

        return result;
    }

    /// Trie 查询的递归辅助方法
    fn queryTrieRecursive(
        self: *PatternMatcher,
        node: *TrieNode,
        segments: []const []const u8,
        segment_index: usize,
        result: *std.ArrayList(SubscriptionID),
        seen: *std.AutoHashMap(SubscriptionID, void)
    ) !void {
        // 收集当前节点的订阅 ID（去重）
        for (node.subscription_ids.items) |sub_id| {
            if (!seen.contains(sub_id)) {
                try seen.put(sub_id, {});
                try result.append(self.allocator, sub_id);
            }
        }

        // 如果已经处理完所有段，停止
        if (segment_index >= segments.len) {
            return;
        }

        const current_segment = segments[segment_index];

        // 1. 尝试精确匹配
        if (node.exact_children.get(current_segment)) |exact_child| {
            try self.queryTrieRecursive(exact_child, segments, segment_index + 1, result, seen);
        }

        // 2. 尝试单通配符匹配（匹配当前段，继续到下一段）
        if (node.wildcard_child) |wildcard_child| {
            try self.queryTrieRecursive(wildcard_child, segments, segment_index + 1, result, seen);
        }

        // 3. 尝试双通配符匹配（匹配所有剩余段）
        if (node.double_wildcard_child) |double_wildcard_child| {
            // 双通配符匹配当前段和所有后续段
            // 收集双通配符节点及其所有子节点的订阅
            try self.collectAllSubscriptions(double_wildcard_child, result, seen);
        }
    }

    /// 收集节点及其所有子节点的订阅 ID（用于双通配符）
    fn collectAllSubscriptions(
        self: *PatternMatcher,
        node: *TrieNode,
        result: *std.ArrayList(SubscriptionID),
        seen: *std.AutoHashMap(SubscriptionID, void)
    ) !void {
        // 收集当前节点的订阅 ID
        for (node.subscription_ids.items) |sub_id| {
            if (!seen.contains(sub_id)) {
                try seen.put(sub_id, {});
                try result.append(self.allocator, sub_id);
            }
        }

        // 递归收集所有子节点的订阅
        var iter = node.exact_children.iterator();
        while (iter.next()) |entry| {
            try self.collectAllSubscriptions(entry.value_ptr.*, result, seen);
        }

        if (node.wildcard_child) |child| {
            try self.collectAllSubscriptions(child, result, seen);
        }

        if (node.double_wildcard_child) |child| {
            try self.collectAllSubscriptions(child, result, seen);
        }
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

// ==================== Trie 索引测试 ====================

test "PatternMatcher - 构建 Trie 索引（精确匹配）" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const pattern = "sensor/temp";
    const compiled = try matcher.compile(pattern);

    // 将模式添加到 Trie
    try matcher.buildTrie(compiled, 1);

    // 验证 Trie 根节点有精确匹配子节点
    try std.testing.expectEqual(@as(usize, 1), matcher.trie_root.exact_children.count());
}

test "PatternMatcher - 构建 Trie 索引（通配符匹配）" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const pattern = "sensor/*";
    const compiled = try matcher.compile(pattern);

    try matcher.buildTrie(compiled, 1);

    // 验证 Trie 结构
    try std.testing.expect(matcher.trie_root.exact_children.get("sensor") != null);
    const sensor_node = matcher.trie_root.exact_children.get("sensor").?;
    try std.testing.expect(sensor_node.wildcard_child != null);
}

test "PatternMatcher - 构建 Trie 索引（双通配符匹配）" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const pattern = "log/**";
    const compiled = try matcher.compile(pattern);

    try matcher.buildTrie(compiled, 1);

    // 验证 Trie 结构
    try std.testing.expect(matcher.trie_root.exact_children.get("log") != null);
    const log_node = matcher.trie_root.exact_children.get("log").?;
    try std.testing.expect(log_node.double_wildcard_child != null);
}

test "PatternMatcher - 查询 Trie（精确匹配）" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    // 添加订阅
    const pattern = "sensor/temp";
    const compiled = try matcher.compile(pattern);
    try matcher.buildTrie(compiled, 1);

    // 查询匹配的主题
    var results = try matcher.queryTrie("sensor/temp");
    defer results.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), results.items.len);
    try std.testing.expectEqual(@as(SubscriptionID, 1), results.items[0]);
}

test "PatternMatcher - 查询 Trie（单通配符匹配）" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    // 添加通配符订阅
    const pattern = "sensor/*";
    const compiled = try matcher.compile(pattern);
    try matcher.buildTrie(compiled, 1);

    // 查询应该匹配的主题
    var results1 = try matcher.queryTrie("sensor/temp");
    defer results1.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), results1.items.len);

    var results2 = try matcher.queryTrie("sensor/humidity");
    defer results2.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), results2.items.len);

    // 不匹配的主题
    var results3 = try matcher.queryTrie("log/error");
    defer results3.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), results3.items.len);
}

test "PatternMatcher - 查询 Trie（双通配符匹配）" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    // 添加双通配符订阅
    const pattern = "log/**";
    const compiled = try matcher.compile(pattern);
    try matcher.buildTrie(compiled, 1);

    // 查询应该匹配的主题
    var results1 = try matcher.queryTrie("log/error");
    defer results1.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), results1.items.len);

    var results2 = try matcher.queryTrie("log/error/db");
    defer results2.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), results2.items.len);

    var results3 = try matcher.queryTrie("log/info/app/test");
    defer results3.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), results3.items.len);
}

test "PatternMatcher - 查询 Trie（混合订阅）" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    // 添加多个订阅
    const pattern1 = "sensor/temp";
    const compiled1 = try matcher.compile(pattern1);
    try matcher.buildTrie(compiled1, 1);

    const pattern2 = "sensor/*";
    const compiled2 = try matcher.compile(pattern2);
    try matcher.buildTrie(compiled2, 2);

    // 查询应该返回两个匹配
    var results = try matcher.queryTrie("sensor/temp");
    defer results.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), results.items.len);

    // 验证去重（虽然这里 ID 不同）
    try std.testing.expect(results.items[0] != results.items[1]);
}

test "PatternMatcher - 从 Trie 移除订阅" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    const pattern = "sensor/temp";
    const compiled = try matcher.compile(pattern);
    try matcher.buildTrie(compiled, 1);

    // 验证订阅存在
    var results1 = try matcher.queryTrie("sensor/temp");
    defer results1.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), results1.items.len);

    // 移除订阅
    const removed = try matcher.removeFromTrie(pattern, 1);
    try std.testing.expectEqual(true, removed);

    // 验证订阅已移除
    var results2 = try matcher.queryTrie("sensor/temp");
    defer results2.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), results2.items.len);
}

test "PatternMatcher - 嵌套通配符查询" {
    var matcher = try PatternMatcher.init(std.testing.allocator);
    defer matcher.deinit();

    // 添加嵌套通配符订阅
    const pattern = "sensor/*/temp/**";
    const compiled = try matcher.compile(pattern);
    try matcher.buildTrie(compiled, 1);

    // 验证匹配
    var results1 = try matcher.queryTrie("sensor/room1/temp");
    defer results1.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), results1.items.len);

    var results2 = try matcher.queryTrie("sensor/room2/temp/sensor1");
    defer results2.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), results2.items.len);

    var results3 = try matcher.queryTrie("sensor/room2/temp/data/verbose");
    defer results3.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), results3.items.len);
}
