//! EventBus 全局订阅ID生成器单元测试
const std = @import("std");
const EventBus = @import("../src/eventBus.zig").EventBus;
const NodeOptions = @import("../src/NodeOptions.zig").NodeOptions;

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

    // 用于存储生成的ID（使用ArrayList）
    var all_ids = std.ArrayList(u64).init(allocator);
    defer all_ids.deinit();

    // 互斥锁保护 all_ids
    var ids_mutex = std.atomic.Mutex{};

    // 启动多个线程同时生成订阅ID
    var i: usize = 0;
    while (i < num_threads) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn generateIds(b: *EventBus, count: usize, ids_list: *std.ArrayList(u64), m: *std.atomic.Mutex) !void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    const id = b.generateSubscriptionId();

                    // 获取互斥锁，添加ID到列表
                    while (!m.tryLock()) {
                        std.atomic.spinLoopHint();
                    }
                    defer m.unlock();

                    try ids_list.append(id);
                }
            }
        }.generateIds, .{ &bus, ids_per_thread, &all_ids, &ids_mutex });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证生成了正确数量的ID
    try std.testing.expectEqual(num_threads * ids_per_thread, all_ids.items.len);

    // 验证所有ID都是唯一的（使用HashSet）
    var id_set = std.AutoHashMap(u64, void).init(allocator);
    defer id_set.deinit();

    for (all_ids.items) |id| {
        // 尝试插入ID，如果已存在则失败
        const result = try id_set.getOrPut(id);
        try std.testing.expect(false == result.found_existing); // ID不应该重复
    }

    // 验证ID范围正确（1 到 num_threads * ids_per_thread）
    try std.testing.expectEqual(@as(usize, num_threads * ids_per_thread), id_set.count());
}
