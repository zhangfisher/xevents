//! 订阅数据结构定义 (SUB-01, SUB-02, SUB-03)
//! 定义了订阅的核心数据结构，包含唯一标识符、主题模式、回调和上下文

const std = @import("std");
const types = @import("types.zig");

/// 订阅类型（实现决策 D-04）
pub const SubscriptionType = enum {
    /// 精确匹配订阅
    Exact,
    /// 模式匹配订阅（使用 * 和 ** 通配符）
    Pattern,
};

/// 订阅结构体（SUB-01, SUB-02, SUB-03）
pub const Subscription = struct {
    /// 订阅唯一标识符
    id: types.SubscriptionID,
    /// 订阅类型（精确匹配或模式匹配）
    sub_type: SubscriptionType,
    /// 主题模式（精确匹配时为完整主题，模式匹配时包含通配符）
    topic_pattern: []const u8,
    /// 订阅回调函数（实现决策 D-05）
    callback: types.SubscriptionCallback,
    /// 订阅上下文（实现决策 D-06）
    context: std.StringHashMap([]const u8),
    /// 所属 Node 名称
    node_name: []const u8,
    /// 内存分配器
    allocator: std.mem.Allocator,

    /// 初始化订阅
    pub fn init(
        allocator: std.mem.Allocator,
        sub_id: types.SubscriptionID,
        pattern: []const u8,
        cb: types.SubscriptionCallback,
        ctx: std.StringHashMap([]const u8),
        node_name: []const u8
    ) !Subscription {
        // 复制 topic_pattern 字符串
        const pattern_copy = try allocator.dupe(u8, pattern);
        errdefer allocator.free(pattern_copy);

        // 复制 node_name 字符串
        const node_name_copy = try allocator.dupe(u8, node_name);
        errdefer allocator.free(node_name_copy);

        // 深拷贝 context（复制所有键值对）
        var context_copy = std.StringHashMap([]const u8).init(allocator);
        errdefer {
            var iter = context_copy.iterator();
            while (iter.next()) |entry| {
                allocator.free(entry.key_ptr.*);
                allocator.free(entry.value_ptr.*);
            }
            context_copy.deinit();
        }

        var ctx_iter = ctx.iterator();
        while (ctx_iter.next()) |entry| {
            const key_copy = try allocator.dupe(u8, entry.key_ptr.*);
            errdefer allocator.free(key_copy);

            const value_copy = try allocator.dupe(u8, entry.value_ptr.*);
            errdefer allocator.free(value_copy);

            try context_copy.put(key_copy, value_copy);
        }

        // 确定订阅类型（根据是否包含通配符）
        const sub_type = if (std.mem.indexOfScalar(u8, pattern, '*') != null)
            SubscriptionType.Pattern
        else
            SubscriptionType.Exact;

        return Subscription{
            .id = sub_id,
            .sub_type = sub_type,
            .topic_pattern = pattern_copy,
            .callback = cb,
            .context = context_copy,
            .node_name = node_name_copy,
            .allocator = allocator,
        };
    }

    /// 释放订阅资源
    pub fn deinit(self: *Subscription) void {
        // 释放 topic_pattern
        self.allocator.free(self.topic_pattern);
        // 释放 node_name
        self.allocator.free(self.node_name);
        // 释放 context 中的所有字符串
        var iter = self.context.iterator();
        while (iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.context.deinit();
    }
};

// ==================== 测试辅助函数 ====================

fn emptyCallback(msg: types.Message) anyerror!void {
    _ = msg;
    return error.TestError;
}

/// 清理 StringHashMap 中的所有字符串和结构
/// 注意：StringHashMap 的 put() 方法会复制字符串，所以我们需要手动释放
fn cleanupStringHashMap(map: *std.StringHashMap([]const u8), allocator: std.mem.Allocator) void {
    var iter = map.iterator();
    while (iter.next()) |entry| {
        // 释放键和值（put() 方法分配的副本）
        allocator.free(entry.key_ptr.*);
        allocator.free(entry.value_ptr.*);
    }
    map.deinit();
}

// ==================== 单元测试 ====================

test "Subscription 初始化 - 精确匹配订阅" {
    const allocator = std.testing.allocator;

    // 创建上下文
    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 创建订阅
    var sub = try Subscription.init(
        allocator,
        1,
        "sensor/temp",
        emptyCallback,
        context,
        "sensor-node"
    );
    defer sub.deinit();

    // 验证字段
    try std.testing.expectEqual(@as(u64, 1), sub.id);
    try std.testing.expectEqual(SubscriptionType.Exact, sub.sub_type);
    try std.testing.expectEqualStrings("sensor/temp", sub.topic_pattern);
    try std.testing.expectEqualStrings("sensor-node", sub.node_name);
}

test "Subscription 初始化 - 模式匹配订阅" {
    const allocator = std.testing.allocator;

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 创建模式匹配订阅
    var sub = try Subscription.init(
        allocator,
        2,
        "sensor/*",
        emptyCallback,
        context,
        "sensor-node"
    );
    defer sub.deinit();

    // 验证类型
    try std.testing.expectEqual(SubscriptionType.Pattern, sub.sub_type);
    try std.testing.expectEqualStrings("sensor/*", sub.topic_pattern);
}

test "Subscription 初始化 - 双通配符订阅" {
    const allocator = std.testing.allocator;

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 创建双通配符订阅
    var sub = try Subscription.init(
        allocator,
        3,
        "log/**",
        emptyCallback,
        context,
        "logger-node"
    );
    defer sub.deinit();

    // 验证类型
    try std.testing.expectEqual(SubscriptionType.Pattern, sub.sub_type);
    try std.testing.expectEqualStrings("log/**", sub.topic_pattern);
}

test "Subscription 资源清理" {
    const allocator = std.testing.allocator;

    // 创建包含数据的上下文
    var context = std.StringHashMap([]const u8).init(allocator);
    try context.put("location", "客厅");
    try context.put("type", "温度显示器");

    // 创建订阅
    var sub = try Subscription.init(
        allocator,
        1,
        "sensor/temp",
        emptyCallback,
        context,
        "sensor-node"
    );

    // 验证字符串已复制（原始字符串仍在）
    try std.testing.expectEqualStrings("客厅", context.get("location").?);

    // 清理资源
    sub.deinit();

    // 如果没有内存泄漏，测试通过
}

test "Subscription 上下文传递" {
    const allocator = std.testing.allocator;

    var context = std.StringHashMap([]const u8).init(allocator);
    try context.put("key1", "value1");
    try context.put("key2", "value2");

    var sub = try Subscription.init(
        allocator,
        1,
        "test/topic",
        emptyCallback,
        context,
        "test-node"
    );
    defer sub.deinit();

    // 验证上下文正确传递
    try std.testing.expectEqualStrings("value1", sub.context.get("key1").?);
    try std.testing.expectEqualStrings("value2", sub.context.get("key2").?);
}

test "Subscription 自动检测订阅类型" {
    const allocator = std.testing.allocator;

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 精确匹配
    var sub1 = try Subscription.init(allocator, 1, "exact/match", emptyCallback, context, "node");
    defer sub1.deinit();
    try std.testing.expectEqual(SubscriptionType.Exact, sub1.sub_type);

    // 单通配符
    var sub2 = try Subscription.init(allocator, 2, "wild/*", emptyCallback, context, "node");
    defer sub2.deinit();
    try std.testing.expectEqual(SubscriptionType.Pattern, sub2.sub_type);

    // 双通配符
    var sub3 = try Subscription.init(allocator, 3, "double/**", emptyCallback, context, "node");
    defer sub3.deinit();
    try std.testing.expectEqual(SubscriptionType.Pattern, sub3.sub_type);
}
