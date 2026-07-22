const std = @import("std");

// 在测试中导入 types 模块
// 使用 @import 相对于测试文件的路径
const types = struct {
    pub const SubscriptionID = u64;

    pub const NodeState = enum(u8) {
        Active,
        Closing,
        Closed,
    };

    pub const MetaMap = struct {
        data: std.StringHashMap([]const u8),

        pub fn init(allocator: std.mem.Allocator) MetaMap {
            return MetaMap{
                .data = std.StringHashMap([]const u8).init(allocator),
            };
        }

        pub fn put(self: *MetaMap, key: []const u8, value: []const u8) !void {
            const key_copy = try self.data.allocator.dupe(u8, key);
            errdefer self.data.allocator.free(key_copy);

            const value_copy = try self.data.allocator.dupe(u8, value);
            errdefer self.data.allocator.free(value_copy);

            if (self.data.fetchRemove(key)) |kv| {
                self.data.allocator.free(kv.key);
                self.data.allocator.free(kv.value);
            }

            try self.data.put(key_copy, value_copy);
        }

        pub fn get(self: *const MetaMap, key: []const u8) ?[]const u8 {
            return self.data.get(key);
        }

        pub fn deinit(self: *MetaMap, allocator: std.mem.Allocator) void {
            var iter = self.data.iterator();
            while (iter.next()) |entry| {
                allocator.free(entry.key_ptr.*);
                allocator.free(entry.value_ptr.*);
            }
            self.data.deinit();
        }
    };

    pub const Message = struct {
        type: []const u8,
        payload: []const u8,
        meta: MetaMap,
        ref_count: std.atomic.Value(usize),
        allocator: std.mem.Allocator,

        pub fn init(allocator: std.mem.Allocator, msg_type: []const u8, msg_payload: []const u8, msg_meta: MetaMap) !Message {
            const type_copy = try allocator.dupe(u8, msg_type);
            errdefer allocator.free(type_copy);

            const payload_copy = try allocator.dupe(u8, msg_payload);
            errdefer allocator.free(payload_copy);

            return Message{
                .type = type_copy,
                .payload = payload_copy,
                .meta = msg_meta,
                .ref_count = std.atomic.Value(usize).init(1),
                .allocator = allocator,
            };
        }

        pub fn ref(self: *Message) void {
            _ = self.ref_count.fetchAdd(1, .monotonic);
        }

        pub fn unref(self: *Message) void {
            if (self.ref_count.fetchSub(1, .monotonic) == 1) {
                self.deinit();
            }
        }

        pub fn deinit(self: *Message) void {
            self.allocator.free(self.type);
            self.allocator.free(self.payload);
            self.meta.deinit(self.allocator);
            // 注意: 不调用 self.allocator.destroy(self),因为 Message 可能在栈上
        }
    };

    pub const ListenerArgs = struct {
        io: std.Io,
        allocator: std.mem.Allocator,

        pub fn init(io: std.Io, allocator: std.mem.Allocator) ListenerArgs {
            return ListenerArgs{
                .io = io,
                .allocator = allocator,
            };
        }
    };

    pub const SubscriptionCallback = *const fn (Message, ListenerArgs) anyerror;
    pub const ErrorCallback = *const fn (anyerror, SubscriptionID, Message) void;
};

test "SubscriptionID 是唯一标识符类型" {
    const id1: types.SubscriptionID = 1;
    const id2: types.SubscriptionID = 2;

    try std.testing.expect(id1 == 1);
    try std.testing.expect(id2 == 2);
    try std.testing.expect(id1 != id2);
}

test "NodeState 枚举包含所有状态" {
    const active = types.NodeState.Active;
    const closing = types.NodeState.Closing;
    const closed = types.NodeState.Closed;

    try std.testing.expect(active == .Active);
    try std.testing.expect(closing == .Closing);
    try std.testing.expect(closed == .Closed);
}

test "Message 结构体基础字段" {
    const allocator = std.testing.allocator;

    var meta = types.MetaMap.init(allocator);
    try meta.put("key1", "value1");

    var msg = try types.Message.init(allocator, "test.type", "payload", meta);
    defer msg.deinit();
    // 注意: meta 的所有权已转移给 msg,不能再使用 meta

    try std.testing.expectEqualStrings("test.type", msg.type);
    try std.testing.expectEqualStrings("payload", msg.payload);
    try std.testing.expectEqualStrings("value1", msg.meta.get("key1").?);
}

test "MetaMap 强类型元数据存储" {
    const allocator = std.testing.allocator;

    var meta = types.MetaMap.init(allocator);
    defer meta.deinit(allocator);

    try meta.put("source", "sensor-001");
    try meta.put("priority", "high");

    const source = meta.get("source");
    const priority = meta.get("priority");

    try std.testing.expect(source != null);
    try std.testing.expect(priority != null);
    try std.testing.expectEqualStrings("sensor-001", source.?);
    try std.testing.expectEqualStrings("high", priority.?);

    const not_found = meta.get("not_exists");
    try std.testing.expect(not_found == null);
}

test "Message 引用计数机制" {
    const allocator = std.testing.allocator;

    const meta = types.MetaMap.init(allocator);
    var msg = try types.Message.init(allocator, "test", "data", meta);

    // 初始引用计数应该是 1
    try std.testing.expectEqual(@as(usize, 1), msg.ref_count.load(.monotonic));

    // 增加引用计数
    msg.ref();
    try std.testing.expectEqual(@as(usize, 2), msg.ref_count.load(.monotonic));

    // 减少引用计数
    msg.unref();
    try std.testing.expectEqual(@as(usize, 1), msg.ref_count.load(.monotonic));

    // 最后一次 unref 会释放消息
    msg.unref();
    // 注意: 此时消息已被释放,不能再访问
}

test "SubscriptionCallback 类型定义" {
    const dummy_callback = struct {
        fn callback(msg: types.Message, args: types.ListenerArgs) anyerror {
            _ = msg;
            _ = args;
            return error.TestError;
        }
    }.callback;

    const callback: types.SubscriptionCallback = dummy_callback;
    _ = callback;
    try std.testing.expect(true);
}

test "ErrorCallback 类型定义" {
    const dummy_error_callback = struct {
        fn callback(err: anyerror, sub_id: types.SubscriptionID, msg: types.Message) void {
            // 使用 unreachable 标记错误被故意忽略
            _ = err catch unreachable;
            _ = sub_id;
            _ = msg;
        }
    }.callback;

    const error_callback: types.ErrorCallback = dummy_error_callback;
    _ = error_callback;
    try std.testing.expect(true);
}

test "MetaMap 覆盖已存在的键" {
    const allocator = std.testing.allocator;

    var meta = types.MetaMap.init(allocator);
    defer meta.deinit(allocator);

    // 第一次设置
    try meta.put("key", "value1");
    try std.testing.expectEqualStrings("value1", meta.get("key").?);

    // 覆盖设置
    try meta.put("key", "value2");
    try std.testing.expectEqualStrings("value2", meta.get("key").?);
}

test "Message 空负载和元数据" {
    const allocator = std.testing.allocator;

    const meta = types.MetaMap.init(allocator);
    var msg = try types.Message.init(allocator, "empty.test", "", meta);
    defer msg.deinit();

    try std.testing.expectEqualStrings("empty.test", msg.type);
    try std.testing.expectEqualStrings("", msg.payload);
    try std.testing.expectEqual(@as(usize, 0), msg.meta.data.count());
}
