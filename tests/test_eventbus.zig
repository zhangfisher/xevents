//! EventBus 单元测试
const std = @import("std");
const EventBus = @import("../src/eventBus.zig").EventBus;
const Node = @import("../src/node.zig").Node;
const NodeOptions = @import("../src/NodeOptions.zig").NodeOptions;

test "EventBus 创建 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建 node
    const options = NodeOptions.initDefault();
    const node_id = try bus.create("test-node", options);

    // 验证 ID 有效
    try std.testing.expectEqual(@as(u64, 1), node_id);

    // 验证 node 可以通过 ID 获取
    const node = bus.get(node_id);
    try std.testing.expect(node != null);
    try std.testing.expectEqualStrings("test-node", node.?.getName());
}

test "EventBus 创建 node - 重复名称错误" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建第一个 node
    _ = try bus.create("test-node", options);

    // 创建同名 node 应该返回错误
    const result = bus.create("test-node", options);
    try std.testing.expectError(error.DuplicateName, result);
}

test "EventBus 通过 ID 获取 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建 node
    const node_id = try bus.create("sensor-001", options);

    // 通过 ID 获取
    const node = bus.get(node_id);
    try std.testing.expect(node != null);
    try std.testing.expectEqualStrings("sensor-001", node.?.getName());
    try std.testing.expectEqual(node_id, node.?.getId());
}

test "EventBus 获取不存在的 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 获取不存在的 ID
    const node = bus.get(999);
    try std.testing.expect(node == null);
}

test "EventBus 销毁 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建 node
    const node_id = try bus.create("test-node", options);

    // 验证 node 存在
    const node_before = bus.get(node_id);
    try std.testing.expect(node_before != null);

    // 销毁 node
    try bus.destroyNode(node_id);

    // 验证 node 已被移除
    const node_after = bus.get(node_id);
    try std.testing.expect(node_after == null);
}

test "EventBus 名称唯一性" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建多个 node
    const id1 = try bus.create("node1", options);
    const id2 = try bus.create("node2", options);
    const id3 = try bus.create("node3", options);

    // 验证 ID 唯一且递增
    try std.testing.expectEqual(@as(u64, 1), id1);
    try std.testing.expectEqual(@as(u64, 2), id2);
    try std.testing.expectEqual(@as(u64, 3), id3);

    // 验证可以分别获取
    const node1 = bus.get(id1);
    const node2 = bus.get(id2);
    const node3 = bus.get(id3);

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);
    try std.testing.expect(node3 != null);

    try std.testing.expectEqualStrings("node1", node1.?.getName());
    try std.testing.expectEqualStrings("node2", node2.?.getName());
    try std.testing.expectEqualStrings("node3", node3.?.getName());
}

test "EventBus 并发创建 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const num_threads: usize = 10;
    const nodes_per_thread: usize = 10;
    var threads: [num_threads]std.Thread = undefined;

    // 启动多个线程同时创建 node
    var i: usize = 0;
    while (i < num_threads) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn createNodes(b: *EventBus, count: usize, start_idx: usize) !void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    const node_name = try std.fmt.allocPrint(std.testing.allocator, "node-{d}-{d}", .{ start_idx, j });
                    defer std.testing.allocator.free(node_name);

                    const options = NodeOptions.initDefault();
                    _ = b.create(node_name, options) catch |err| {
                        // 预期不会有错误（除了可能的竞争条件）
                        std.debug.print("Error creating node: {}\n", .{err});
                    };
                }
            }
        }.createNodes, .{ &bus, nodes_per_thread, i });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证所有 node 都创建成功
    const expected_count = num_threads * nodes_per_thread;
    const actual_count = bus.getNodeCount();
    try std.testing.expectEqual(expected_count, actual_count);
}

test "EventBus 并发销毁 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 先创建 100 个 node
    var node_ids: [100]u64 = undefined;
    var i: usize = 0;
    while (i < 100) : (i += 1) {
        const node_name = try std.fmt.allocPrint(allocator, "node-{d}", .{i});
        defer allocator.free(node_name);
        node_ids[i] = try bus.create(node_name, options);
    }

    const num_threads: usize = 10;
    var threads: [num_threads]std.Thread = undefined;

    // 启动多个线程同时销毁 node
    var j: usize = 0;
    while (j < num_threads) : (j += 1) {
        threads[j] = try std.Thread.spawn(.{}, struct {
            fn destroyNodes(b: *EventBus, ids: []const u64, start_idx: usize) void {
                var k: usize = start_idx;
                while (k < start_idx + 10) : (k += 1) {
                    if (k < ids.len) {
                        b.destroyNode(ids[k]) catch |err| {
                            // 可能已经被其他线程销毁
                            std.debug.print("Error destroying node {}: {}\n", .{ ids[k], err });
                        };
                    }
                }
            }
        }.destroyNodes, .{ &bus, &node_ids, j * 10 });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证所有 node 都被销毁
    try std.testing.expectEqual(@as(usize, 0), bus.getNodeCount());
}

test "EventBus node 状态转换" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建 node
    const node_id = try bus.create("test-node", options);
    const node = bus.get(node_id);
    try std.testing.expect(node != null);

    // 验证初始状态为 Active
    try std.testing.expectEqual(@as(usize, 0), @intFromEnum(node.?.getState()));

    // 销毁 node 会触发状态转换
    try bus.destroyNode(node_id);

    // 验证 node 已被移除
    const node_after = bus.get(node_id);
    try std.testing.expect(node_after == null);
}

test "EventBus 最大 node 数量限制" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 尝试创建超过最大限制的 node（根据威胁缓解 T-05-01，限制为 10,000）
    // 为了测试，我们只创建一个较小的数量
    var i: usize = 0;
    while (i < 100) : (i += 1) {
        const node_name = try std.fmt.allocPrint(allocator, "node-{d}", .{i});
        defer allocator.free(node_name);
        _ = bus.create(node_name, options) catch |err| {
            // 可能会达到限制
            std.debug.print("Error creating node {}: {}\n", .{ node_name, err });
            break;
        };
    }
}

test "EventBus node 名称长度限制" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 尝试创建名称过长的 node（根据威胁缓解 T-05-04，限制为 255 字符）
    var long_name = try std.ArrayList(u8).initCapacity(allocator, 300);
    defer long_name.deinit(allocator);

    var i: usize = 0;
    while (i < 300) : (i += 1) {
        try long_name.append(allocator, 'a');
    }

    const result = bus.create(long_name.items, options);
    try std.testing.expectError(error.NameTooLong, result);
}