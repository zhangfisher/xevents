//! Phase 2 并发投递单元测试 (CONC-01, CONC-02, CONC-03)
//! 测试多线程并发消息投递和错误隔离

const std = @import("std");
const EventBus = @import("../src/eventBus.zig").EventBus;
const Node = @import("node.zig");

// 测试辅助变量
var concurrent_delivery_count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0);
var concurrent_error_count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0);

fn concurrentCallback(msg: Node.Message, args: Node.ListenerArgs) anyerror!void {
    _ = msg;
    _ = concurrent_delivery_count.fetchAdd(1, .monotonic);
    _ = args;
}

fn concurrentErrorCallback(msg: Node.Message, args: Node.ListenerArgs) anyerror!void {
    _ = msg;
    _ = concurrent_error_count.fetchAdd(1, .monotonic);
    _ = args;
    return error.TestError;
}

test "并发投递 - 多个线程同时post消息" {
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
    concurrent_delivery_count.store(0, .monotonic);

    _ = try node.?.on("test-node/data", concurrentCallback, context);

    // 创建多个线程并发 post 消息
    const num_threads: usize = 10;
    const messages_per_thread: usize = 100;
    var threads: [num_threads]std.Thread = undefined;

    var i: usize = 0;
    while (i < num_threads) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn worker(n: *Node, count: usize) !void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    n.post("data", "test", null) catch {};
                }
            }
        }.worker, .{ node.?, messages_per_thread });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证所有消息都被投递
    const expected = num_threads * messages_per_thread;
    const actual = concurrent_delivery_count.load(.monotonic);
    try std.testing.expectEqual(expected, actual);
}

test "并发投递 - 多个线程同时emit消息" {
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
    concurrent_delivery_count.store(0, .monotonic);

    _ = try node.?.on("test-node/data", concurrentCallback, context);

    // 创建多个线程并发 emit 消息
    const num_threads: usize = 5;
    const messages_per_thread: usize = 10;
    var threads: [num_threads]std.Thread = undefined;

    var i: usize = 0;
    while (i < num_threads) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn worker(n: *Node, count: usize) !void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    n.emit("data", "test", null) catch {};
                }
            }
        }.worker, .{ node.?, messages_per_thread });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证所有消息都被投递
    const expected = num_threads * messages_per_thread;
    const actual = concurrent_delivery_count.load(.monotonic);
    try std.testing.expectEqual(expected, actual);
}

test "并发投递 - 错误隔离不导致崩溃" {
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
    concurrent_delivery_count.store(0, .monotonic);
    concurrent_error_count.store(0, .monotonic);

    // 添加订阅：一半会抛出错误
    _ = try node.?.on("test-node/data", concurrentCallback, context1);
    _ = try node.?.on("test-node/data", concurrentErrorCallback, context2);

    // 创建多个线程并发 post 消息
    const num_threads: usize = 10;
    const messages_per_thread: usize = 50;
    var threads: [num_threads]std.Thread = undefined;

    var i: usize = 0;
    while (i < num_threads) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn worker(n: *Node, count: usize) !void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    n.post("data", "test", null) catch {};
                }
            }
        }.worker, .{ node.?, messages_per_thread });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证：即使有错误，所有消息都被处理
    const expected_total = num_threads * messages_per_thread * 2; // 2个订阅者
    const actual_total = concurrent_delivery_count.load(.monotonic) + concurrent_error_count.load(.monotonic);
    try std.testing.expectEqual(expected_total, actual_total);
}

test "并发投递 - send跨节点通信" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.testing.io,
    });
    defer bus.deinit();

    // 创建多个节点
    try bus.nodes.add("node-1", NodeOptions.initDefault());
    try bus.nodes.add("node-2", NodeOptions.initDefault());
    try bus.nodes.add("node-3", NodeOptions.initDefault());

    const node1 = bus.nodes.get("node-1");
    const node2 = bus.nodes.get("node-2");
    const node3 = bus.nodes.get("node-3");

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);
    try std.testing.expect(node3 != null);

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    var context3 = std.StringHashMap([]const u8).init(allocator);
    defer context3.deinit();

    // 重置计数
    concurrent_delivery_count.store(0, .monotonic);

    // node2 和 node3 订阅 send 主题
    _ = try node2.?.on("node-2/_send", concurrentCallback, context2);
    _ = try node3.?.on("node-3/_send", concurrentCallback, context3);

    // 创建多个线程从 node1 向 node2 和 node3 发送消息
    const num_threads: usize = 5;
    const sends_per_thread: usize = 20;
    var threads: [num_threads]std.Thread = undefined;

    var i: usize = 0;
    while (i < num_threads) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn worker(n: *Node, count: usize) !void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    // 交替向 node-2 和 node-3 发送
                    if (j % 2 == 0) {
                        n.send("node-2", "test", null) catch {};
                    } else {
                        n.send("node-3", "test", null) catch {};
                    }
                }
            }
        }.worker, .{ node1.?, sends_per_thread });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证消息都被投递
    const expected = num_threads * (sends_per_thread / 2); // 每个线程一半发到 node-2
    const actual = concurrent_delivery_count.load(.monotonic);
    try std.testing.expectEqual(@as(usize, 50), actual); // 5 * 10 = 50
}
