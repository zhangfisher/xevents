//! MessageBuffer 单元测试
const std = @import("std");
const Message = @import("../src/Message.zig").Message;
const MessageBuffer = @import("../src/MessageBuffer.zig").MessageBuffer;
const BufferFullPolicy = @import("../src/MessageBuffer.zig").BufferFullPolicy;

test "基础 push pop 功能" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 5, .ReturnError);
    defer buffer.deinit();

    // 创建测试消息
    var msg1 = try Message.init(allocator, "test/type1", "payload1", .{});
    defer msg1.deinit(allocator);

    var msg2 = try Message.init(allocator, "test/type2", "payload2", .{});
    defer msg2.deinit(allocator);

    // push 消息
    try buffer.push(msg1);

    // pop 消息并验证
    const popped = buffer.pop();
    try std.testing.expect(popped != null);
    try std.testing.expectEqualStrings("test/type1", popped.?.type);
    try std.testing.expectEqualStrings("payload1", popped.?.payload);
}

test "环形缓冲区覆盖" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 5, .DiscardOldest);
    defer buffer.deinit();

    // push 7 条消息到容量为 5 的缓冲区
    var i: usize = 0;
    while (i < 7) : (i += 1) {
        var msg = try Message.init(allocator, "test", "payload", .{});
        defer msg.deinit(allocator);
        try buffer.push(msg);
    }

    // 验证缓冲区最多只包含 5 条消息
    try std.testing.expectEqual(@as(usize, 5), buffer.count);

    // pop 并验证剩余消息
    var j: usize = 0;
    while (j < 5) : (j += 1) {
        const msg = buffer.pop();
        try std.testing.expect(msg != null);
    }

    // 验证缓冲区已空
    try std.testing.expect(buffer.isEmpty());
}

test "Block 满策略" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 2, .Block);
    defer buffer.deinit();

    // 填满缓冲区
    var msg1 = try Message.init(allocator, "test", "payload1", .{});
    defer msg1.deinit(allocator);
    try buffer.push(msg1);

    var msg2 = try Message.init(allocator, "test", "payload2", .{});
    defer msg2.deinit(allocator);
    try buffer.push(msg2);

    // 验证缓冲区已满
    try std.testing.expect(buffer.isFull());

    // 在另一个线程中 pop 消息
    const thread = try std.Thread.spawn(.{}, struct {
        fn popThread(b: *MessageBuffer) void {
            std.time.sleep(100 * std.time.ns_per_ms); // 等待 100ms
            _ = b.pop();
        }
    }.popThread, .{&buffer});

    // 主线程 push 应该最终成功（不阻塞）
    var msg3 = try Message.init(allocator, "test", "payload3", .{});
    defer msg3.deinit(allocator);
    try buffer.push(msg3);

    thread.join();
}

test "DiscardOldest 满策略" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 3, .DiscardOldest);
    defer buffer.deinit();

    // 填满缓冲区
    var i: usize = 0;
    while (i < 3) : (i += 1) {
        var msg = try Message.init(allocator, "test", "payload", .{});
        defer msg.deinit(allocator);
        try buffer.push(msg);
    }

    try std.testing.expect(buffer.isFull());

    // push 新消息，应该丢弃最旧的
    var msg_new = try Message.init(allocator, "test", "new", .{});
    defer msg_new.deinit(allocator);
    try buffer.push(msg_new);

    // 验证 count 不超过 capacity
    try std.testing.expect(buffer.count <= buffer.capacity);

    // 验证缓冲区仍然满
    try std.testing.expect(buffer.isFull());
}

test "ReturnError 满策略" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 2, .ReturnError);
    defer buffer.deinit();

    // 填满缓冲区
    var msg1 = try Message.init(allocator, "test", "payload1", .{});
    defer msg1.deinit(allocator);
    try buffer.push(msg1);

    var msg2 = try Message.init(allocator, "test", "payload2", .{});
    defer msg2.deinit(allocator);
    try buffer.push(msg2);

    try std.testing.expect(buffer.isFull());

    // push 新消息应该返回错误
    var msg3 = try Message.init(allocator, "test", "payload3", .{});
    defer msg3.deinit(allocator);
    const result = buffer.push(msg3);
    try std.testing.expectError(error.BufferFull, result);

    // pop 后再次 push 应该成功
    _ = buffer.pop();
    try buffer.push(msg3);
}

test "并发 push pop" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 1000, .ReturnError);
    defer buffer.deinit();

    const num_producers: usize = 10;
    const num_consumers: usize = 5;
    const messages_per_producer: usize = 100;

    var producer_threads: [num_producers]std.Thread = undefined;
    var consumer_threads: [num_consumers]std.Thread = undefined;

    // 启动生产者线程
    var i: usize = 0;
    while (i < num_producers) : (i += 1) {
        producer_threads[i] = try std.Thread.spawn(.{}, struct {
            fn producer(b: *MessageBuffer, id: usize, count: usize) !void {
                _ = id;
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    var msg = try Message.init(std.testing.allocator, "test", "payload", .{});
                    defer msg.deinit(std.testing.allocator);
                    b.push(msg) catch {};
                }
            }
        }.producer, .{ &buffer, i, messages_per_producer });
    }

    // 启动消费者线程
    var k: usize = 0;
    while (k < num_consumers) : (k += 1) {
        consumer_threads[k] = try std.Thread.spawn(.{}, struct {
            fn consumer(b: *MessageBuffer, count: usize) void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    if (b.pop()) |msg| {
                        msg.deinit(std.testing.allocator);
                    }
                }
            }
        }.consumer, .{ &buffer, messages_per_producer * 2 });
    }

    // 等待所有线程完成
    for (producer_threads) |t| t.join();
    for (consumer_threads) |t| t.join();

    // 验证最终 count 正确
    const expected = num_producers * messages_per_producer - num_consumers * (messages_per_producer * 2);
    const actual = buffer.count;
    std.debug.print("Expected count: {}, Actual count: {}\n", .{ expected, actual });
    try std.testing.expect(expected == actual);
}

test "动态扩容" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 10, .ReturnError);
    defer buffer.deinit();

    // 设置动态扩容
    buffer.dynamic_expand = true;
    buffer.expand_factor = 2;

    try std.testing.expectEqual(@as(usize, 10), buffer.capacity);

    // push 15 条消息，应该触发扩容
    var i: usize = 0;
    while (i < 15) : (i += 1) {
        var msg = try Message.init(allocator, "test", "payload", .{});
        defer msg.deinit(allocator);
        try buffer.push(msg);
    }

    // 验证容量已扩展
    try std.testing.expectEqual(@as(usize, 20), buffer.capacity);

    // 验证所有消息都被正确存储
    try std.testing.expectEqual(@as(usize, 15), buffer.count);
}

test "CAS 回退到互斥锁" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 100, .ReturnError);
    defer buffer.deinit();

    // 创建 10 个线程同时 push 到空缓冲区
    var threads: [10]std.Thread = undefined;
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn pusher(b: *MessageBuffer) !void {
                var j: usize = 0;
                while (j < 10) : (j += 1) {
                    var msg = try Message.init(std.testing.allocator, "test", "payload", .{});
                    defer msg.deinit(std.testing.allocator);
                    b.push(msg) catch {};
                }
            }
        }.pusher, .{&buffer});
    }

    for (threads) |t| t.join();

    // 验证最终结果正确
    try std.testing.expectEqual(@as(usize, 100), buffer.count);
}

test "内存清理" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 5, .DiscardOldest);

    // push 包含堆分配资源的消息
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        const msg = try Message.init(allocator, "test", "payload", .{});
        // 不 deinit，让缓冲区管理生命周期
        try buffer.push(msg);
    }

    // 调用 deinit，应该清理所有消息资源
    buffer.deinit();

    // 如果没有内存泄漏，测试通过
    try std.testing.expect(true);
}

test "边界情况 - 容量为 1 的缓冲区" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 1, .ReturnError);
    defer buffer.deinit();

    var msg = try Message.init(allocator, "test", "payload", .{});
    defer msg.deinit(allocator);
    try buffer.push(msg);

    try std.testing.expect(buffer.isFull());

    const popped = buffer.pop();
    try std.testing.expect(popped != null);
    popped.?.deinit(allocator);

    try std.testing.expect(buffer.isEmpty());
}

test "边界情况 - 空缓冲区 pop" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 5, .ReturnError);
    defer buffer.deinit();

    const popped = buffer.pop();
    try std.testing.expect(popped == null);
}

test "边界情况 - push 后立即 pop" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 5, .ReturnError);
    defer buffer.deinit();

    var msg = try Message.init(allocator, "test", "payload", .{});
    defer msg.deinit(allocator);
    try buffer.push(msg);

    try std.testing.expectEqual(@as(usize, 1), buffer.count);

    const popped = buffer.pop();
    try std.testing.expect(popped != null);
    popped.?.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), buffer.count);
    try std.testing.expect(buffer.isEmpty());
}
