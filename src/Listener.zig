//! 监听器结构体定义
//! 存储订阅的回调函数及其执行控制信息

const std = @import("std");
const types = @import("types.zig");

/// 监听器项结构体（5个字段）
pub const ListenerItem = struct {
    /// 监听器回调函数
    callback: types.Listener,
    /// 最大执行次数（0 表示无限制）
    max_executions: u16,
    /// 实际执行次数
    actual_executions: u16,
    /// 标签（扩展标识，允许为空）
    tag: ?[]const u8,
    /// 标志位（预留字段）
    flags: u8,
    /// 内存分配器
    allocator: std.mem.Allocator,

    /// 初始化监听器
    pub fn init(
        allocator: std.mem.Allocator,
        cb: types.Listener,
        max_exec: u16,
        t: ?[]const u8,
        f: u8,
    ) !ListenerItem {
        // 复制 tag 字符串（如果存在）
        const tag_copy = if (t) |tag_str| try allocator.dupe(u8, tag_str) else null;
        errdefer if (tag_copy) |tc| allocator.free(tc);

        return ListenerItem{
            .callback = cb,
            .max_executions = max_exec,
            .actual_executions = 0,
            .tag = tag_copy,
            .flags = f,
            .allocator = allocator,
        };
    }

    /// 释放资源
    pub fn deinit(self: *ListenerItem) void {
        if (self.tag) |tag_str| {
            self.allocator.free(tag_str);
        }
    }

    /// 检查是否已达到最大执行次数
    pub fn isExhausted(self: *const ListenerItem) bool {
        return self.max_executions > 0 and self.actual_executions >= self.max_executions;
    }

    /// 增加执行次数
    pub fn incrementExecution(self: *ListenerItem) void {
        if (self.max_executions > 0) {
            self.actual_executions += 1;
        }
    }

    /// 复制监听器（深拷贝）
    pub fn clone(self: *const ListenerItem, allocator: std.mem.Allocator) !ListenerItem {
        return ListenerItem.init(
            allocator,
            self.callback,
            self.max_executions,
            self.tag,
            self.flags,
        );
    }
};

// ==================== 单元测试 ====================

fn testCallback(msg: types.Message) anyerror!void {
    _ = msg;
}

test "Listener 初始化 - 无限制执行次数" {
    const allocator = std.testing.allocator;

    var listener = try ListenerItem.init(allocator, testCallback, 0, "test-tag", 0);
    defer listener.deinit();

    try std.testing.expectEqual(@as(u16, 0), listener.max_executions);
    try std.testing.expectEqual(@as(u16, 0), listener.actual_executions);
    try std.testing.expect(listener.tag != null);
    try std.testing.expectEqualStrings("test-tag", listener.tag.?);
    try std.testing.expectEqual(@as(u8, 0), listener.flags);
    try std.testing.expectEqual(false, listener.isExhausted());
}

test "Listener 初始化 - tag为空" {
    const allocator = std.testing.allocator;

    var listener = try ListenerItem.init(allocator, testCallback, 5, null, 0x01);
    defer listener.deinit();

    try std.testing.expectEqual(@as(u16, 5), listener.max_executions);
    try std.testing.expect(listener.tag == null);
    try std.testing.expectEqual(@as(u8, 0x01), listener.flags);
}

test "Listener 初始化 - 有限制执行次数和flags" {
    const allocator = std.testing.allocator;

    var listener = try ListenerItem.init(allocator, testCallback, 5, "limited", 0xFF);
    defer listener.deinit();

    try std.testing.expectEqual(@as(u16, 5), listener.max_executions);
    try std.testing.expect(listener.tag != null);
    try std.testing.expectEqualStrings("limited", listener.tag.?);
    try std.testing.expectEqual(@as(u8, 0xFF), listener.flags);
}

test "Listener 执行次数递增" {
    const allocator = std.testing.allocator;

    var listener = try ListenerItem.init(allocator, testCallback, 3, "tag", 0);
    defer listener.deinit();

    try std.testing.expectEqual(false, listener.isExhausted());

    listener.incrementExecution();
    try std.testing.expectEqual(@as(u16, 1), listener.actual_executions);
    try std.testing.expectEqual(false, listener.isExhausted());

    listener.incrementExecution();
    listener.incrementExecution();
    try std.testing.expectEqual(@as(u16, 3), listener.actual_executions);
    try std.testing.expectEqual(true, listener.isExhausted());

    // 超过限制后不再递增
    listener.incrementExecution();
    try std.testing.expectEqual(@as(u16, 3), listener.actual_executions);
}

test "Listener 克隆" {
    const allocator = std.testing.allocator;

    var original = try ListenerItem.init(allocator, testCallback, 10, "original", 0x42);
    defer original.deinit();

    var cloned = try original.clone(allocator);
    defer cloned.deinit();

    try std.testing.expectEqual(original.max_executions, cloned.max_executions);
    try std.testing.expect(cloned.tag != null);
    try std.testing.expectEqualStrings("original", cloned.tag.?);
    try std.testing.expectEqual(@as(u8, 0x42), cloned.flags);
}
