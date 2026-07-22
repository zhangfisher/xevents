//! Phase 2 消息投递单元测试 (CHAN-04, CHAN-05, CHAN-06)
//! 测试 post/emit/send 三种发送语义

const std = @import("std");
const EventBus = @import("../src/eventBus.zig").EventBus;
const Node = @import("node.zig");

// 测试辅助变量
var delivery_count: usize = 0;
var delivery_payload_buffer: [256]u8 = undefined;

fn deliveryCallback(msg: Node.Message, args: Node.ListenerArgs) anyerror!void {
    delivery_count += 1;
    const len = @min(msg.payload.len, delivery_payload_buffer.len);
    @memcpy(delivery_payload_buffer[0..len], msg.payload[0..len]);
    delivery_payload_buffer[len] = 0;
    _ = args;
}

test "消息投递 - post() 异步发布立即返回" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 重置计数
    delivery_count = 0;

    _ = try node.?.on("test-node/data", deliveryCallback, context);

    // post() 应该立即返回
    try node.?.post("data", "test-payload", null);

    // 验证消息已投递
    try std.testing.expectEqual(@as(usize, 1), delivery_count);
}

test "消息投递 - emit() 同步发布等待完成" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 重置计数
    delivery_count = 0;

    _ = try node.?.on("test-node/data", deliveryCallback, context);

    // emit() 等待所有订阅者完成
    try node.?.emit("data", "test-payload", null);

    // 验证消息已投递
    try std.testing.expectEqual(@as(usize, 1), delivery_count);
}

test "消息投递 - send() 跨节点发送" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("node-1", NodeOptions.initDefault());
    try bus.nodes.add("node-2", NodeOptions.initDefault());

    const node1 = bus.nodes.get("node-1");
    const node2 = bus.nodes.get("node-2");

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 重置计数
    delivery_count = 0;

    // node2 订阅特殊主题
    _ = try node2.?.on("node-2/_send", deliveryCallback, context);

    // 从 node1 向 node2 发送消息
    try node1.?.send("node-2", "cross-node-payload", null);

    // 验证消息已投递到 node2
    try std.testing.expectEqual(@as(usize, 1), delivery_count);
}

test "消息投递 - 多订阅者并发接收" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    // 重置计数
    delivery_count = 0;

    // 添加两个订阅者
    _ = try node.?.on("test-node/data", deliveryCallback, context1);
    _ = try node.?.on("test-node/data", deliveryCallback, context2);

    // post() 消息
    try node.?.post("data", "test-payload", null);

    // 验证两个订阅者都收到了消息
    try std.testing.expectEqual(@as(usize, 2), delivery_count);
}

test "消息投递 - 单个订阅者错误不影响其他订阅者" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    var error_count: usize = 0;
    var success_count: usize = 0;

    fn errorCallback(msg: types.Message) anyerror!void {
        _ = msg;
        error_count += 1;
        return error.TestError;
    }

    fn successCallback(msg: types.Message) anyerror!void {
        _ = msg;
        success_count += 1;
    }

    // 添加两个订阅：一个会抛出错误
    _ = try node.?.on("test-node/data", errorCallback, context1);
    _ = try node.?.on("test-node/data", successCallback, context2);

    // post() 消息
    try node.?.post("data", "test-payload", null);

    // 验证两个回调都被调用（错误隔离）
    try std.testing.expectEqual(@as(usize, 1), error_count);
    try std.testing.expectEqual(@as(usize, 1), success_count);
}

test "消息投递 - 无订阅者时直接返回" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);

    // post() 到没有订阅者的主题
    try node.?.post("nonexistent", "test", null);

    // 如果没有崩溃，测试通过
}

test "消息投递 - Node非Active状态返回错误" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);

    // 关闭节点
    node.?.close();

    // 尝试 post() 应返回错误
    const result = node.?.post("data", "test", null);
    try std.testing.expectError(error.NodeNotActive, result);
}
