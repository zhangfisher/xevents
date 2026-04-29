//! 消息结构体定义
const std = @import("std");

/// 消息元数据
pub const MessageMeta = struct {
    source: ?[]const u8 = null,
    priority: Priority = .normal,
    timestamp: i64 = 0,
};

/// 消息优先级
pub const Priority = enum {
    low,
    normal,
    high,
};

/// 消息结构体
pub const Message = struct {
    type: []const u8,
    payload: []const u8,
    meta: MessageMeta,

    /// 创建新消息
    pub fn init(allocator: std.mem.Allocator, msg_type: []const u8, payload: []const u8, meta: MessageMeta) !Message {
        const type_copy = try allocator.dupe(u8, msg_type);
        const payload_copy = try allocator.dupe(u8, payload);
        return .{
            .type = type_copy,
            .payload = payload_copy,
            .meta = meta,
        };
    }

    /// 释放消息资源
    pub fn deinit(self: *Message, allocator: std.mem.Allocator) void {
        allocator.free(self.type);
        allocator.free(self.payload);
    }
};
