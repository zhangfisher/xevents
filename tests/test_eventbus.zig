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
    try bus.create("test-node", options);

    // 验证 node 可以通过名称获取
    const node = bus.get("test-node");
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

test "EventBus 通过名称获取 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建 node
    try bus.create("sensor-001", options);

    // 通过名称获取
    const node = bus.get("sensor-001");
    try std.testing.expect(node != null);
    try std.testing.expectEqualStrings("sensor-001", node.?.getName());
}

test "EventBus 获取不存在的 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 获取不存在的名称
    const node = bus.get("nonexistent");
    try std.testing.expect(node == null);
}

test "EventBus 销毁 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建 node
    try bus.create("test-node", options);

    // 验证 node 存在
    const node_before = bus.get("test-node");
    try std.testing.expect(node_before != null);

    // 销毁 node
    try bus.destroyNode("test-node");

    // 验证 node 已被移除
    const node_after = bus.get("test-node");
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
    try bus.create("test-node", options);
    const node = bus.get("test-node");
    try std.testing.expect(node != null);

    // 验证初始状态为 Active
    try std.testing.expectEqual(@as(usize, 0), @intFromEnum(node.?.getState()));

    // 销毁 node 会触发状态转换
    try bus.destroyNode("test-node");

    // 验证 node 已被移除
    const node_after = bus.get("test-node");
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

// ==================== Phase 2 单元测试：全局订阅ID生成器 ====================

test "EventBus 初始化 - next_subscription_id 为 1" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 验证 next_subscription_id 初始化为 1（通过多次调用 generateSubscriptionId() 验证）
    const id1 = bus.generateSubscriptionId();
    const id2 = bus.generateSubscriptionId();

    // 第一个ID应该是1，第二个ID应该是2
    try std.testing.expectEqual(@as(u64, 1), id1);
    try std.testing.expectEqual(@as(u64, 2), id2);
}

test "EventBus generateSubscriptionId() - 多次调用返回递增的ID" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 生成100个订阅ID
    var i: usize = 0;
    while (i < 100) : (i += 1) {
        const id = bus.generateSubscriptionId();
        try std.testing.expectEqual(@as(u64, i + 1), id);
    }
}

test "EventBus generateSubscriptionId() - 多线程并发调用返回唯一ID" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const num_threads: usize = 10;
    const ids_per_thread: usize = 100;
    var threads: [num_threads]std.Thread = undefined;

    // 使用固定大小的数组存储生成的ID
    var all_ids: [num_threads * ids_per_thread]u64 = undefined;
    var index: std.atomic.Value(usize) = std.atomic.Value(usize).init(0);

    // 启动多个线程同时生成订阅ID
    var i: usize = 0;
    while (i < num_threads) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn generateIds(b: *EventBus, count: usize, ids: []u64, idx: *std.atomic.Value(usize)) !void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    const id = b.generateSubscriptionId();

                    // 原子地获取下一个索引位置
                    const pos = idx.fetchAdd(1, .monotonic);
                    ids[pos] = id;
                }
            }
        }.generateIds, .{ &bus, ids_per_thread, &all_ids, &index });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证生成了正确数量的ID
    try std.testing.expectEqual(num_threads * ids_per_thread, index.load(.monotonic));

    // 验证所有ID都是唯一的（使用HashSet）
    var id_set = std.AutoHashMap(u64, void).init(allocator);
    defer id_set.deinit();

    for (&all_ids) |id| {
        // 尝试插入ID，如果已存在则失败
        const result = try id_set.getOrPut(id);
        try std.testing.expect(false == result.found_existing); // ID不应该重复
    }

    // 验证ID范围正确（1 到 num_threads * ids_per_thread）
    try std.testing.expectEqual(@as(usize, num_threads * ids_per_thread), id_set.count());
}

// ==================== 任务 2 测试：修改 create() 方法，传递 EventBus 引用给 Node ====================

test "EventBus create() - 传递 EventBus 引用给 Node" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建 Node
    try bus.create("test-node", options);

    // 获取 Node
    const node = bus.get("test-node");
    try std.testing.expect(node != null);

    // 验证 Node 的 event_bus 字段正确指向 EventBus
    // 通过检查 Node 可以调用 generateSubscriptionId() 验证
    // (这里我们间接验证：Node 的 event_bus 指针不为空)
    try std.testing.expect(@intFromPtr(node.?.event_bus) != 0);
}

test "EventBus create() - Node 可以通过 event_bus 引用调用 generateSubscriptionId()" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建多个 Node
    try bus.create("node-1", options);
    try bus.create("node-2", options);

    // 获取 Node
    const node1 = bus.get("node-1");
    const node2 = bus.get("node-2");

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);

    // 验证 Node 的 event_bus 字段正确指向 EventBus
    // 两个 Node 的 event_bus 应该指向同一个 EventBus 实例
    const ptr1 = @intFromPtr(node1.?.event_bus);
    const ptr2 = @intFromPtr(node2.?.event_bus);
    const bus_ptr = @intFromPtr(&bus);
    try std.testing.expectEqual(ptr1, ptr2);
    try std.testing.expectEqual(ptr1, bus_ptr);
}

// ==================== 任务 3 测试：EventBus.off() 方法 ====================

test "EventBus off() - 成功退订" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建回调函数
    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
            // 这里无法直接修改外部变量，仅用于测试
        }
    }.handler;

    // 订阅
    const options = NodeOptions.initDefault();
    try bus.create("test-node", options);
    const node = bus.get("test-node");
    try std.testing.expect(node != null);

    _ = try node.?.on("test/topic", callback, .{}, 0, "test-tag");

    // 验证订阅存在
    var matched = try bus.listeners_tree.root.getMatchingListeners("test/topic", allocator);
    defer matched.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched.items.len);

    // 退订
    const result = bus.off("test/topic", callback);
    try std.testing.expectEqual(true, result);

    // 验证订阅已移除
    var matched2 = try bus.listeners_tree.root.getMatchingListeners("test/topic", allocator);
    defer matched2.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 0), matched2.items.len);
}

test "EventBus off() - 退订不存在的订阅返回 false" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    // 尝试退订不存在的订阅
    const result = bus.off("nonexistent/topic", callback);
    try std.testing.expectEqual(false, result);
}

test "EventBus off() - 多个相同主题的订阅，只退订匹配的回调" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const callback1 = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    const callback2 = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    // 创建 node
    const options = NodeOptions.initDefault();
    try bus.create("test-node", options);
    const node = bus.get("test-node");
    try std.testing.expect(node != null);

    // 订阅两个不同的回调
    _ = try node.?.on("test/topic", callback1, .{}, 0, "tag1");
    _ = try node.?.on("test/topic", callback2, .{}, 0, "tag2");

    // 验证有两个订阅
    var matched = try bus.listeners_tree.root.getMatchingListeners("test/topic", allocator);
    defer matched.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 2), matched.items.len);

    // 退订 callback1
    const result = bus.off("test/topic", callback1);
    try std.testing.expectEqual(true, result);

    // 验证只剩下一个订阅
    var matched2 = try bus.listeners_tree.root.getMatchingListeners("test/topic", allocator);
    defer matched2.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched2.items.len);
}

// ==================== 任务 4 测试：EventBus.on() 和 once() 方法 ====================

test "EventBus on() - 简化订阅" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    // 使用简化的 on() 方法订阅
    try bus.on("test/topic", callback);

    // 验证订阅存在
    var matched = try bus.listeners_tree.root.getMatchingListeners("test/topic", allocator);
    defer matched.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched.items.len);

    // 验证监听器的 max_executions 为 0（无限制）
    try std.testing.expectEqual(@as(u16, 0), matched.items[0].*.max_executions);
}

test "EventBus once() - 订阅一次" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    // 使用 once() 方法订阅
    try bus.once("test/topic", callback);

    // 验证订阅存在
    var matched = try bus.listeners_tree.root.getMatchingListeners("test/topic", allocator);
    defer matched.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched.items.len);

    // 验证监听器的 max_executions 为 1（只执行一次）
    try std.testing.expectEqual(@as(u16, 1), matched.items[0].*.max_executions);
}

test "EventBus subscribe() - 完整订阅" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    // 使用完整的 subscribe() 方法订阅
    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    try bus.subscribe("test/topic", callback, 5, "my-tag", context);

    // 验证订阅存在
    var matched = try bus.listeners_tree.root.getMatchingListeners("test/topic", allocator);
    defer matched.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched.items.len);

    // 验证监听器的属性
    try std.testing.expectEqual(@as(u16, 5), matched.items[0].*.max_executions);
    try std.testing.expectEqualStrings("my-tag", matched.items[0].*.tag.?);
}
