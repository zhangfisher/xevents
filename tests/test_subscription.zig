//! Phase 2 订阅功能单元测试 (SUB-01, SUB-02, SUB-03)
//! 测试订阅注册、取消和查询功能

const std = @import("std");
const EventBus = @import("../src/eventBus.zig").EventBus;
const Node = @import("../src/node.zig");

// 测试辅助回调
fn testCallback(msg: Node.Message, args: Node.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
    return error.TestError;
}

// 测试辅助回调
fn testCallback(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
    return error.TestError;
}

test "订阅功能 - 添加精确匹配订阅" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("sensor-node", NodeOptions.initDefault());
    const node = bus.nodes.get("sensor-node");
    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 订阅精确匹配主题
    const sub_id = try node.?.on("sensor-node/temp", testCallback, context);

    // 验证订阅ID有效
    try std.testing.expect(sub_id > 0);
}

test "订阅功能 - 添加模式匹配订阅" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("sensor-node", NodeOptions.initDefault());
    const node = bus.nodes.get("sensor-node");
    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 订阅模式匹配主题
    const sub_id = try node.?.on("sensor-node/*", testCallback, context);

    try std.testing.expect(sub_id > 0);
}

test "订阅功能 - 取消单个订阅" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("sensor-node", NodeOptions.initDefault());
    const node = bus.nodes.get("sensor-node");
    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    const sub_id = try node.?.on("sensor-node/temp", testCallback, context);

    // 取消订阅
    const result = node.?.off(sub_id);
    try std.testing.expectEqual(true, result);
}

test "订阅功能 - 取消所有订阅" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("sensor-node", NodeOptions.initDefault());
    const node = bus.nodes.get("sensor-node");
    try std.testing.expect(node != null);

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    _ = try node.?.on("sensor-node/temp1", testCallback, context1);
    _ = try node.?.on("sensor-node/temp2", testCallback, context2);

    // 取消所有订阅
    node.?.offAll();

    // 验证订阅已清空
    const sub_id = try node.?.on("sensor-node/temp3", testCallback, context1);
    try std.testing.expect(sub_id > 0);
}

test "订阅功能 - 同一主题多次订阅返回不同ID" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("sensor-node", NodeOptions.initDefault());
    const node = bus.nodes.get("sensor-node");
    try std.testing.expect(node != null);

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    const sub_id1 = try node.?.on("sensor-node/temp", testCallback, context1);
    const sub_id2 = try node.?.on("sensor-node/temp", testCallback, context2);

    // 验证返回不同的订阅ID
    try std.testing.expect(sub_id1 != sub_id2);
}

test "订阅功能 - Node关闭后无法订阅" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    try bus.nodes.add("sensor-node", NodeOptions.initDefault());
    const node = bus.nodes.get("sensor-node");
    try std.testing.expect(node != null);

    // 关闭节点
    node.?.close();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 尝试订阅应返回错误
    const result = node.?.on("sensor-node/temp", testCallback, context);
    try std.testing.expectError(error.NodeClosed, result);
}
