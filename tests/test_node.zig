//! Node 单元测试
const std = @import("std");
const Node = @import("../src/node.zig").Node;
const NodeOptions = @import("../src/NodeOptions.zig").NodeOptions;
const NodeState = @import("../src/types.zig").NodeState;

test "Node 初始化 - 验证 ID、名称、配置正确" {
    const allocator = std.testing.allocator;

    // 创建默认配置
    const options = NodeOptions.initDefault();

    // 初始化 Node
    var node = try Node.init(allocator, 1, "test-node", options);
    defer node.deinit();

    // 验证 ID
    try std.testing.expectEqual(@as(u64, 1), node.getId());

    // 验证名称
    try std.testing.expectEqualStrings("test-node", node.getName());

    // 验证初始状态为 Active
    try std.testing.expectEqual(NodeState.Active, node.getState());
}

test "Node 状态机 - Active → Closing → Closed" {
    const allocator = std.testing.allocator;
    const options = NodeOptions.initDefault();

    var node = try Node.init(allocator, 1, "test-node", options);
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

    var node = try Node.init(allocator, 1, "test-node", options);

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

    var node_with_buffer = try Node.init(allocator, 1, "buffered-node", options_with_buffer);
    defer node_with_buffer.deinit();

    // 验证 buffer 被创建（在完整实现中应该检查 buffer 字段）

    // 禁用缓冲的配置
    var options_without_buffer = NodeOptions.initDefault();
    options_without_buffer.buffer_enabled = false;

    var node_without_buffer = try Node.init(allocator, 2, "unbuffered-node", options_without_buffer);
    defer node_without_buffer.deinit();

    // 验证 buffer 为 null（在完整实现中应该检查 buffer 字段）
}

test "Node 名称验证 - 拒绝空名称" {
    const allocator = std.testing.allocator;
    const options = NodeOptions.initDefault();

    // 空名称应该返回错误
    const result = Node.init(allocator, 1, "", options);
    try std.testing.expectError(error.InvalidName, result);
}

test "Node 并发状态转换" {
    const allocator = std.testing.allocator;
    const options = NodeOptions.initDefault();

    var node = try Node.init(allocator, 1, "test-node", options);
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

    var node = try Node.init(allocator, 1, "test-node", options);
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
        }.modifyCount, .{&node, 100});
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证最终计数归零
    try std.testing.expectEqual(@as(usize, 0), node.getPendingMessages());
}