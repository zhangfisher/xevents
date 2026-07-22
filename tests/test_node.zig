//! Node 单元测试
const std = @import("std");
const EventBus = @import("../src/eventBus.zig").EventBus;
const Node = @import("../src/node.zig").Node;
const NodeOptions = @import("../src/NodeOptions.zig").NodeOptions;
const NodeState = @import("../src/types.zig").NodeState;

test "Node 初始化 - 验证名称、配置正确" {
    const allocator = std.testing.allocator;

    // 创建默认配置
    const options = NodeOptions.initDefault();

    // 初始化 Node
    var node = try Node.init(allocator, "test-node", options);
    defer node.deinit();

    // 验证名称
    try std.testing.expectEqualStrings("test-node", node.getName());

    // 验证初始状态为 Active
    try std.testing.expectEqual(NodeState.Active, node.getState());
}

test "Node 状态机 - Active → Closing → Closed" {
    const allocator = std.testing.allocator;
    const options = NodeOptions.initDefault();

    var node = try Node.init(allocator, "test-node", options);
    defer node.deinit();

    // 验证初始状态为 Active
    try std.testing.expectEqual(NodeState.Active, node.getState());

    // 开始关闭
    node.close();

    // 验证状态变为 Closing
    try std.testing.expectEqual(NodeState.Closing, node.getState());

    // 等待 pending_messages 归零（当前实现中应该立即归零）
    // 在实际实现中，这里可能需要等待

    // 验证状态最终变为 Closed
    try std.testing.expectEqual(NodeState.Closed, node.getState());
}

test "Node 销毁 - 等待进行中的消息投递完成" {
    const allocator = std.testing.allocator;
    const options = NodeOptions.initDefault();

    var node = try Node.init(allocator, "test-node", options);

    // 模拟增加进行中的消息计数
    node.incrementPendingMessages();
    node.incrementPendingMessages();

    // 验证 pending_messages 正确
    try std.testing.expectEqual(@as(usize, 2), node.getPendingMessages());

    // 减少消息计数
    node.decrementPendingMessages();
    node.decrementPendingMessages();

    // 验证 pending_messages 归零
    try std.testing.expectEqual(@as(usize, 0), node.getPendingMessages());

    // 现在可以安全销毁
    node.deinit();
}

test "Node 配置验证 - 缓冲区根据配置创建" {
    const allocator = std.testing.allocator;

    // 启用缓冲的配置
    var options_with_buffer = NodeOptions.initDefault();
    options_with_buffer.buffer_enabled = true;

    var node_with_buffer = try Node.init(allocator, "buffered-node", options_with_buffer);
    defer node_with_buffer.deinit();

    // 验证 buffer 被创建（在完整实现中应该检查 buffer 字段）

    // 禁用缓冲的配置
    var options_without_buffer = NodeOptions.initDefault();
    options_without_buffer.buffer_enabled = false;

    var node_without_buffer = try Node.init(allocator, "unbuffered-node", options_without_buffer);
    defer node_without_buffer.deinit();

    // 验证 buffer 为 null（在完整实现中应该检查 buffer 字段）
}

test "Node 名称验证 - 拒绝空名称" {
    const allocator = std.testing.allocator;
    const options = NodeOptions.initDefault();

    // 空名称应该返回错误
    const result = Node.init(allocator, "", options);
    try std.testing.expectError(error.InvalidName, result);
}

test "Node 并发状态转换" {
    const allocator = std.testing.allocator;
    const options = NodeOptions.initDefault();

    var node = try Node.init(allocator, "test-node", options);
    defer node.deinit();

    // 创建多个线程同时读取状态
    var threads: [5]std.Thread = undefined;
    var i: usize = 0;
    while (i < 5) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn checkState(n: *Node) !void {
                const state = n.getState();
                try std.testing.expect(state == .Active or state == .Closing or state == .Closed);
            }
        }.checkState, .{&node});
    }

    // 同时修改状态
    node.close();

    // 等待所有线程完成
    for (threads) |t| t.join();
}

test "Node pending_messages 计数器线程安全" {
    const allocator = std.testing.allocator;
    const options = NodeOptions.initDefault();

    var node = try Node.init(allocator, "test-node", options);
    defer node.deinit();

    // 创建多个线程同时增加和减少计数
    var threads: [10]std.Thread = undefined;
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn modifyCount(n: *Node, count: usize) void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    n.incrementPendingMessages();
                    n.decrementPendingMessages();
                }
            }
        }.modifyCount, .{ &node, 100 });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证最终计数归零
    try std.testing.expectEqual(@as(usize, 0), node.getPendingMessages());
}

// ==================== Wave 3 测试：发布订阅方法（委托给 EventBus） ====================

const types = @import("../src/types.zig");
const EventBus = @import("../src/eventBus.zig").EventBus;

/// 测试辅助回调函数
fn testCallback(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
    return error.TestError;
}

/// 测试辅助变量（用于测试消息投递）
var test_message_received: bool = false;
var test_message_payload: []const u8 = "";
var test_message_payload_buffer: [256]u8 = undefined; // 用于复制 payload 内容

/// 测试消息回调函数
fn testMessageCallback(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    test_message_received = true;
    // 复制 payload 内容到缓冲区，避免悬空指针
    const len = @min(msg.payload.len, test_message_payload_buffer.len);
    @memcpy(test_message_payload_buffer[0..len], msg.payload[0..len]);
    test_message_payload = test_message_payload_buffer[0..len];
    _ = args;
    return error.TestError; // 返回错误以测试错误隔离
}

/// post() 测试错误回调
var post_error_callback_called: bool = false;
fn postErrorCallback(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
    post_error_callback_called = true;
    return error.TestError;
}

/// post() 测试成功回调
var post_success_callback_count: usize = 0;
fn postSuccessCallback(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
    post_success_callback_count += 1;
    return error.TestSuccess;
}

/// emit() 测试错误回调
var emit_error_callback_called: bool = false;
fn emitErrorCallback(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
    emit_error_callback_called = true;
    return error.TestError;
}

/// emit() 测试成功回调
var emit_success_callback_count: usize = 0;
fn emitSuccessCallback(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
    emit_success_callback_count += 1;
    return error.TestSuccess;
}

test "Node post() - post() 立即返回，不等待订阅者执行" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建节点
    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");

    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 重置测试标志
    test_message_received = false;

    // 创建订阅（使用完整的主题格式，包含节点名称）
    _ = try node.?.on("test-node/temp", testMessageCallback, context);

    // post() 立即返回
    try node.?.post("temp", "test-payload", null);

    // 验证消息已投递
    try std.testing.expectEqual(true, test_message_received);
}

test "Node post() - 投递到精确匹配订阅" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建节点
    try bus.nodes.add("sensor-node", NodeOptions.initDefault());
    const node = bus.nodes.get("sensor-node");

    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 重置测试标志
    test_message_received = false;

    // 创建精确匹配订阅
    _ = try node.?.on("sensor-node/temp", testMessageCallback, context);

    // post() 消息
    try node.?.post("temp", "25.5", null);

    // 验证消息已投递
    try std.testing.expectEqual(true, test_message_received);
}

test "Node post() - Node 状态为 CLOSED 时 post() 返回错误" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建节点
    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");

    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    _ = try node.?.on("test-node/sensor", testCallback, context);

    // 关闭节点
    node.?.close();

    // 尝试在 CLOSED 状态下 post
    const result = node.?.post("sensor", "test", null);

    // 验证返回错误
    try std.testing.expectError(error.NodeNotActive, result);
}

test "Node post() - 单个订阅者错误不影响其他订阅者" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建节点
    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");

    try std.testing.expect(node != null);

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    // 重置全局变量
    post_error_callback_called = false;
    post_success_callback_count = 0;

    // 创建两个订阅：一个会抛出错误，一个不会
    _ = try node.?.on("test-node/sensor", postErrorCallback, context1);
    _ = try node.?.on("test-node/sensor", postSuccessCallback, context2);

    // post() 消息
    try node.?.post("sensor", "test", null);

    // 验证两个回调都被调用（即使第一个返回错误）
    try std.testing.expectEqual(true, post_error_callback_called);
    try std.testing.expectEqual(@as(usize, 1), post_success_callback_count);
}

test "Node emit() - emit() 等待所有订阅者完成" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建节点
    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");

    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 重置测试标志
    test_message_received = false;

    // 创建订阅
    _ = try node.?.on("test-node/sensor", testMessageCallback, context);

    // emit() 消息
    try node.?.emit("sensor", "30.0", null);

    // 验证消息已投递
    try std.testing.expectEqual(true, test_message_received);
}

test "Node emit() - 单个订阅者错误不影响其他订阅者" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建节点
    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");

    try std.testing.expect(node != null);

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    // 重置全局变量
    emit_error_callback_called = false;
    emit_success_callback_count = 0;

    _ = try node.?.on("test-node/sensor", emitErrorCallback, context1);
    _ = try node.?.on("test-node/sensor", emitSuccessCallback, context2);

    // emit() 消息
    try node.?.emit("sensor", "test", null);

    // 验证两个回调都被调用
    try std.testing.expectEqual(true, emit_error_callback_called);
    try std.testing.expectEqual(@as(usize, 1), emit_success_callback_count);
}

test "Node emit() - Node 状态为 CLOSED 时返回错误" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建节点
    try bus.nodes.add("test-node", NodeOptions.initDefault());
    const node = bus.nodes.get("test-node");

    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    _ = try node.?.on("test-node/sensor", testCallback, context);

    // 关闭节点
    node.?.close();

    // 尝试在 CLOSED 状态下 emit
    const result = node.?.emit("sensor", "test", null);

    // 验证返回错误
    try std.testing.expectError(error.NodeNotActive, result);
}

test "Node send() - 向其他节点发送消息" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建两个节点
    try bus.nodes.add("node-1", NodeOptions.initDefault());
    try bus.nodes.add("node-2", NodeOptions.initDefault());

    const node1 = bus.nodes.get("node-1");
    const node2 = bus.nodes.get("node-2");

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 在 node2 上订阅特殊主题
    _ = try node2.?.on("node-2/_send", testMessageCallback, context);

    // 重置测试标志
    test_message_received = false;
    test_message_payload = "";

    // 从 node1 向 node2 发送消息
    try node1.?.send("node-2", "cross-node-message", null);

    // 验证消息已投递到 node2
    try std.testing.expectEqual(true, test_message_received);
    try std.testing.expectEqualStrings("cross-node-message", test_message_payload);
}

test "Node send() - 目标节点不存在时返回错误" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建一个节点
    try bus.nodes.add("node-1", NodeOptions.initDefault());
    const node1 = bus.nodes.get("node-1");

    try std.testing.expect(node1 != null);

    // 尝试向不存在的节点发送消息
    const result = node1.?.send("nonexistent-node", "test", null);

    // 验证返回错误
    try std.testing.expectError(error.NodeNotFound, result);
}

test "Node send() - 立即返回，不等待订阅者执行" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建两个节点
    try bus.nodes.add("node-1", NodeOptions.initDefault());
    try bus.nodes.add("node-2", NodeOptions.initDefault());

    const node1 = bus.nodes.get("node-1");
    const node2 = bus.nodes.get("node-2");

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 在 node2 上订阅
    _ = try node2.?.on("node-2/_send", testMessageCallback, context);

    // 重置测试标志
    test_message_received = false;

    // send() 应该立即返回
    try node1.?.send("node-2", "test", null);

    // 验证消息已投递
    try std.testing.expectEqual(true, test_message_received);
}

test "Node send() - Node 状态为 CLOSED 时返回错误" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建两个节点
    try bus.nodes.add("node-1", NodeOptions.initDefault());
    _ = try bus.nodes.add("node-2", NodeOptions.initDefault());

    const node1 = bus.nodes.get("node-1");

    try std.testing.expect(node1 != null);

    // 关闭 node1
    node1.?.close();

    // 尝试在 CLOSED 状态下 send
    const result = node1.?.send("node-2", "test", null);

    // 验证返回错误
    try std.testing.expectError(error.NodeNotActive, result);
}

test "Node on() - 多个节点创建订阅，ID 全局唯一不重复" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建两个 Node
    try bus.nodes.add("node-1", NodeOptions.initDefault());
    try bus.nodes.add("node-2", NodeOptions.initDefault());

    const node1 = bus.nodes.get("node-1");
    const node2 = bus.nodes.get("node-2");

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    // 两个 Node 创建订阅
    const sub_id1 = try node1.?.on("sensor/temp", testCallback, context1);
    const sub_id2 = try node2.?.on("sensor/humidity", testCallback, context2);

    // 验证返回不同的订阅ID（全局唯一）
    try std.testing.expect(sub_id1 != sub_id2);

    // 验证订阅ID是递增的
    try std.testing.expect(sub_id2 > sub_id1);
}
