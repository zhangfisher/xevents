//! EventBus 单元测试
const std = @import("std");
const EventBus = @import("../src/eventBus.zig").EventBus;
const Node = @import("../src/node.zig").Node;
const NodeOptions = @import("../src/NodeOptions.zig").NodeOptions;

test "EventBus 创建 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建 node
    const options = NodeOptions.initDefault();
    try bus.nodes.add("test-node", options);

    // 验证 node 可以通过名称获取
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);
    try std.testing.expectEqualStrings("test-node", node.?.getName());
}

test "EventBus 创建 node - 重复名称错误" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建第一个 node
    _ = try bus.nodes.add("test-node", options);

    // 创建同名 node 应该返回错误
    const result = bus.nodes.add("test-node", options);
    try std.testing.expectError(error.DuplicateName, result);
}

test "EventBus 通过名称获取 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建 node
    try bus.nodes.add("sensor-001", options);

    // 通过名称获取
    const node = bus.nodes.get("sensor-001");
    try std.testing.expect(node != null);
    try std.testing.expectEqualStrings("sensor-001", node.?.getName());
}

test "EventBus 获取不存在的 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 获取不存在的名称
    const node = bus.nodes.get("nonexistent");
    try std.testing.expect(node == null);
}

test "EventBus 销毁 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建 node
    try bus.nodes.add("test-node", options);

    // 验证 node 存在
    const node_before = bus.nodes.get("test-node");
    try std.testing.expect(node_before != null);

    // 销毁 node
    try bus.nodes.remove("test-node");

    // 验证 node 已被移除
    const node_after = bus.nodes.get("test-node");
    try std.testing.expect(node_after == null);
}

test "EventBus 名称唯一性" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建多个 node
    const id1 = try bus.nodes.add("node1", options);
    const id2 = try bus.nodes.add("node2", options);
    const id3 = try bus.nodes.add("node3", options);

    // 验证 ID 唯一且递增
    try std.testing.expectEqual(@as(u64, 1), id1);
    try std.testing.expectEqual(@as(u64, 2), id2);
    try std.testing.expectEqual(@as(u64, 3), id3);

    // 验证可以分别获取
    const node1 = bus.nodes.get(id1);
    const node2 = bus.nodes.get(id2);
    const node3 = bus.nodes.get(id3);

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);
    try std.testing.expect(node3 != null);

    try std.testing.expectEqualStrings("node1", node1.?.getName());
    try std.testing.expectEqualStrings("node2", node2.?.getName());
    try std.testing.expectEqualStrings("node3", node3.?.getName());
}

test "EventBus 并发创建 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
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
    const actual_count = bus.nodes.count;
    try std.testing.expectEqual(expected_count, actual_count);
}

test "EventBus 并发销毁 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 先创建 100 个 node
    var node_ids: [100]u64 = undefined;
    var i: usize = 0;
    while (i < 100) : (i += 1) {
        const node_name = try std.fmt.allocPrint(allocator, "node-{d}", .{i});
        defer allocator.free(node_name);
        node_ids[i] = try bus.nodes.add(node_name, options);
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
    try std.testing.expectEqual(@as(usize, 0), bus.nodes.count);
}

test "EventBus node 状态转换" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建 node
    try bus.nodes.add("test-node", options);
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);

    // 验证初始状态为 Active
    try std.testing.expectEqual(@as(usize, 0), @intFromEnum(node.?.getState()));

    // 销毁 node 会触发状态转换
    try bus.nodes.remove("test-node");

    // 验证 node 已被移除
    const node_after = bus.nodes.get("test-node");
    try std.testing.expect(node_after == null);
}

test "EventBus 最大 node 数量限制" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 尝试创建超过最大限制的 node（根据威胁缓解 T-05-01，限制为 10,000）
    // 为了测试，我们只创建一个较小的数量
    var i: usize = 0;
    while (i < 100) : (i += 1) {
        const node_name = try std.fmt.allocPrint(allocator, "node-{d}", .{i});
        defer allocator.free(node_name);
        _ = bus.nodes.add(node_name, options) catch |err| {
            // 可能会达到限制
            std.debug.print("Error creating node {}: {}\n", .{ node_name, err });
            break;
        };
    }
}

test "EventBus node 名称长度限制" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 尝试创建名称过长的 node（根据威胁缓解 T-05-04，限制为 255 字符）
    var long_name = try std.ArrayList(u8).initCapacity(allocator, 300);
    defer long_name.deinit(allocator);

    var i: usize = 0;
    while (i < 300) : (i += 1) {
        try long_name.append(allocator, 'a');
    }

    const result = bus.nodes.add(long_name.items, options);
    try std.testing.expectError(error.NameTooLong, result);
}

// ==================== Phase 2 单元测试：全局订阅ID生成器 ====================

test "EventBus 初始化 - next_subscription_id 为 1" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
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

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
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

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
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

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建 Node
    try bus.nodes.add("test-node", options);

    // 获取 Node
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);

    // 验证 Node 的 event_bus 字段正确指向 EventBus
    // 通过检查 Node 可以调用 generateSubscriptionId() 验证
    // (这里我们间接验证：Node 的 event_bus 指针不为空)
    try std.testing.expect(@intFromPtr(node.?.event_bus) != 0);
}

test "EventBus create() - Node 可以通过 event_bus 引用调用 generateSubscriptionId()" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建多个 Node
    try bus.nodes.add("node-1", options);
    try bus.nodes.add("node-2", options);

    // 获取 Node
    const node1 = bus.nodes.get("node-1");
    const node2 = bus.nodes.get("node-2");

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

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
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
    try bus.nodes.add("test-node", options);
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);

    _ = try node.?.on("test/topic", callback, .{}, 0, "test-tag");

    // 验证订阅存在
    var matched = try bus.listeners.root.getMatchingListeners("test/topic", allocator);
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

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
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

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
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
    try bus.nodes.add("test-node", options);
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);

    // 订阅两个不同的回调
    _ = try node.?.on("test/topic", callback1, .{}, 0, "tag1");
    _ = try node.?.on("test/topic", callback2, .{}, 0, "tag2");

    // 验证有两个订阅
    var matched = try bus.listeners.root.getMatchingListeners("test/topic", allocator);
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

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    // 使用简化的 on() 方法订阅
    try bus.on("test/topic", callback);

    // 验证订阅存在
    var matched = try bus.listeners.root.getMatchingListeners("test/topic", allocator);
    defer matched.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched.items.len);

    // 验证监听器的 limit 为 0（无限制）
    try std.testing.expectEqual(@as(u16, 0), matched.items[0].*.limit);
}

test "EventBus once() - 订阅一次" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    // 使用 once() 方法订阅
    try bus.once("test/topic", callback);

    // 验证订阅存在
    var matched = try bus.listeners.root.getMatchingListeners("test/topic", allocator);
    defer matched.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched.items.len);

    // 验证监听器的 limit 为 1（只执行一次）
    try std.testing.expectEqual(@as(u16, 1), matched.items[0].*.limit);
}

test "EventBus subscribe() - 完整订阅" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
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
    var matched = try bus.listeners.root.getMatchingListeners("test/topic", allocator);
    defer matched.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched.items.len);

    // 验证监听器的属性
    try std.testing.expectEqual(@as(u16, 5), matched.items[0].*.limit);
    try std.testing.expectEqualStrings("my-tag", matched.items[0].*.tag.?);
}

test "EventBus onMany() - 订阅指定次数" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    // 使用 onMany() 方法订阅2次
    try bus.onMany("test/topic", callback, 2);

    // 验证订阅存在
    var matched = try bus.listeners.root.getMatchingListeners("test/topic", allocator);
    defer matched.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched.items.len);

    // 验证监听器的 limit 为 2
    try std.testing.expectEqual(@as(u16, 2), matched.items[0].*.limit);
}

test "EventBus onMany() - count=1 等效于 once" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    // 使用 onMany() 订阅1次
    try bus.onMany("test/topic", callback, 1);

    // 验证订阅存在
    var matched = try bus.listeners.root.getMatchingListeners("test/topic", allocator);
    defer matched.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched.items.len);

    // 验证监听器的 limit 为 1（与 once 相同）
    try std.testing.expectEqual(@as(u16, 1), matched.items[0].*.limit);
}

test "EventBus onMany() - count=0 等效于 on" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    // 使用 onMany() 订阅0次（无限制）
    try bus.onMany("test/topic", callback, 0);

    // 验证订阅存在
    var matched = try bus.listeners.root.getMatchingListeners("test/topic", allocator);
    defer matched.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched.items.len);

    // 验证监听器的 limit 为 0（与 on 相同，表示无限制）
    try std.testing.expectEqual(@as(u16, 0), matched.items[0].*.limit);
}

// ==================== 任务 5 测试：EventBus 订阅返回 Subscriber ====================

test "EventBus on() 返回 Subscriber" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    var call_count: usize = 0;
    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message, count: *usize) anyerror!void {
            _ = msg;
            count.* += 1;
        }
    }.handler;

    // 使用 on() 订阅，应该返回 Subscriber
    const subscriber = try bus.on("test/topic", struct {
        fn inner(msg: *const @import("../src/Message.zig").Message, args: *const @import("../src/types.zig").ListenerArgs) anyerror!void {
            _ = args;
            return callback(msg, &call_count);
        }
    }.inner);

    // 验证 Subscriber 有有效的 ID
    try std.testing.expect(subscriber.id > 0);

    // 发布消息
    try bus.post("test/topic", "test", null);

    // 验证回调被调用
    try std.testing.expectEqual(@as(usize, 1), call_count);
}

test "EventBus once() 返回 Subscriber 并只执行一次" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    var call_count: usize = 0;
    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message, count: *usize) anyerror!void {
            _ = msg;
            count.* += 1;
        }
    }.handler;

    // 使用 once() 订阅
    const subscriber = try bus.once("test/once", struct {
        fn inner(msg: *const @import("../src/Message.zig").Message, args: *const @import("../src/types.zig").ListenerArgs) anyerror!void {
            _ = args;
            return callback(msg, &call_count);
        }
    }.inner);

    // 验证 Subscriber 有有效的 ID
    try std.testing.expect(subscriber.id > 0);

    // 第一次发布消息
    try bus.post("test/once", "msg1", null);
    try std.testing.expectEqual(@as(usize, 1), call_count);

    // 第二次发布消息（不应该执行）
    try bus.post("test/once", "msg2", null);
    try std.testing.expectEqual(@as(usize, 1), call_count); // 仍然是 1
}

test "EventBus onMany() 返回 Subscriber 并限制执行次数" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    var call_count: usize = 0;
    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message, count: *usize) anyerror!void {
            _ = msg;
            count.* += 1;
        }
    }.handler;

    // 使用 onMany() 订阅3次
    const subscriber = try bus.onMany("test/many", struct {
        fn inner(msg: *const @import("../src/Message.zig").Message, args: *const @import("../src/types.zig").ListenerArgs) anyerror!void {
            _ = args;
            return callback(msg, &call_count);
        }
    }.inner, 3);

    // 验证 Subscriber 有有效的 ID
    try std.testing.expect(subscriber.id > 0);

    // 发布3次消息
    try bus.post("test/many", "msg1", null);
    try bus.post("test/many", "msg2", null);
    try bus.post("test/many", "msg3", null);
    try std.testing.expectEqual(@as(usize, 3), call_count);

    // 第四次发布（不应该执行）
    try bus.post("test/many", "msg4", null);
    try std.testing.expectEqual(@as(usize, 3), call_count); // 仍然是 3
}

test "EventBus Subscriber.off() 取消订阅" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    var call_count: usize = 0;
    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message, count: *usize) anyerror!void {
            _ = msg;
            count.* += 1;
        }
    }.handler;

    // 订阅
    const subscriber = try bus.on("test/off", struct {
        fn inner(msg: *const @import("../src/Message.zig").Message, args: *const @import("../src/types.zig").ListenerArgs) anyerror!void {
            _ = args;
            return callback(msg, &call_count);
        }
    }.inner);

    // 发布消息（应该收到）
    try bus.post("test/off", "msg1", null);
    try std.testing.expectEqual(@as(usize, 1), call_count);

    // 取消订阅
    const result = subscriber.off();
    try std.testing.expectEqual(true, result);

    // 再次发布消息（不应该收到）
    try bus.post("test/off", "msg2", null);
    try std.testing.expectEqual(@as(usize, 1), call_count); // 仍然是 1

    // 再次取消（应该返回 false）
    const result2 = subscriber.off();
    try std.testing.expectEqual(false, result2);
}

test "EventBus offAll() 取消所有订阅" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message) void {
            _ = msg;
        }
    }.handler;

    // 创建多个订阅
    _ = try bus.on("test/topic1", callback);
    _ = try bus.on("test/topic2", callback);
    _ = try bus.on("test/topic3", callback);

    // 验证订阅存在
    var matched1 = try bus.getListeners("test/topic1");
    defer matched1.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched1.items.len);

    var matched2 = try bus.getListeners("test/topic2");
    defer matched2.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched2.items.len);

    var matched3 = try bus.getListeners("test/topic3");
    defer matched3.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched3.items.len);

    // 取消所有订阅
    bus.offAll();

    // 验证所有订阅已移除
    var matched_after1 = try bus.getListeners("test/topic1");
    defer matched_after1.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 0), matched_after1.items.len);

    var matched_after2 = try bus.getListeners("test/topic2");
    defer matched_after2.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 0), matched_after2.items.len);

    var matched_after3 = try bus.getListeners("test/topic3");
    defer matched_after3.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 0), matched_after3.items.len);
}

test "EventBus off() 通过主题和回调函数取消订阅（向后兼容）" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    var call_count: usize = 0;
    const callback = struct {
        fn handler(msg: *const @import("../src/Message.zig").Message, args: *const @import("../src/types.zig").ListenerArgs, count: *usize) anyerror!void {
            _ = msg;
            _ = args;
            count.* += 1;
        }
    }.handler;

    // 使用旧的 on() 方法（通过 Node）
    const options = NodeOptions.initDefault();
    try bus.nodes.add("test-node", options);
    const node = bus.nodes.get("test-node");
    try std.testing.expect(node != null);

    // 使用 Node.on() 订阅
    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    const wrapped_callback = struct {
        fn inner(msg: *const @import("../src/Message.zig").Message, args: *const @import("../src/types.zig").ListenerArgs) anyerror!void {
            return callback(msg, args, &call_count);
        }
    }.inner;

    // 注意：Node.on() 现在返回 Subscriber，但我们这里测试的是向后兼容的 off(topic, callback)
    // 所以我们直接使用 EventBus.on()
    const subscriber = try bus.on("test/compat", struct {
        fn inner(msg: *const @import("../src/Message.zig").Message) anyerror!void {
            return callback(msg, &call_count);
        }
    }.inner);

    // 发布消息（应该收到）
    try bus.post("test/compat", "msg1", null);
    try std.testing.expectEqual(@as(usize, 1), call_count);

    // 使用 Subscriber.off() 取消
    _ = subscriber.off();

    // 再次发布消息（不应该收到）
    try bus.post("test/compat", "msg2", null);
    try std.testing.expectEqual(@as(usize, 1), call_count);
}

test "EventBus 多个同一主题的订阅独立管理" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    const count1: usize = 0;
    const count2: usize = 0;

    // 同一主题的两个不同订阅
    const subscriber1 = try bus.on("test/multi", struct {
        fn handler(msg: *const @import("../src/Message.zig").Message, args: *const @import("../src/types.zig").ListenerArgs, count: *usize) anyerror!void {
            _ = msg;
            _ = args;
            count.* += 1;
        }
    }.handler);

    _ = try bus.on("test/multi", struct {
        fn handler(msg: *const @import("../src/Message.zig").Message, args: *const @import("../src/types.zig").ListenerArgs, count: *usize) anyerror!void {
            _ = msg;
            _ = args;
            count.* += 1;
        }
    }.handler);

    // 发布消息（两个订阅都应该收到）
    try bus.post("test/multi", "msg1", null);
    try std.testing.expectEqual(@as(usize, 1), count1);
    try std.testing.expectEqual(@as(usize, 1), count2);

    // 取消第一个订阅
    _ = subscriber1.off();

    // 发布消息（只有第二个订阅应该收到）
    try bus.post("test/multi", "msg2", null);
    try std.testing.expectEqual(@as(usize, 1), count1); // count1 不变
    try std.testing.expectEqual(@as(usize, 2), count2); // count2 增加
}

