//! Subscriber 功能测试
const std = @import("std");
const EventBus = @import("../src/eventBus.zig").EventBus;
const types = @import("../src/types.zig");

// 测试回调
fn testCallback(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
}

fn callback1(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
}

fn callback2(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
}

test "subscribe() 返回 Subscriber" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
    });
    defer bus.deinit();

    const subscriber = try bus.subscribe("sensor/temp", testCallback, 0, "", .{});

    // 验证返回的令牌包含有效的订阅ID
    try std.testing.expect(subscriber.id > 0);
}

test "Subscriber.off() 取消订阅" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
    });
    defer bus.deinit();

    const subscriber = try bus.on("sensor/temp", testCallback);

    // 验证订阅存在
    const listeners_before = try bus.getListeners("sensor/temp");
    defer listeners_before.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), listeners_before.items.len);

    // 调用取消订阅
    const result = subscriber.off();
    try std.testing.expectEqual(true, result);

    // 验证订阅已移除
    const listeners_after = try bus.getListeners("sensor/temp");
    defer listeners_after.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 0), listeners_after.items.len);
}

test "on()、once()、onMany() 都返回 Subscriber" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
    });
    defer bus.deinit();

    const subscriber1 = try bus.on("topic1", testCallback);
    const subscriber2 = try bus.once("topic2", testCallback);
    const subscriber3 = try bus.onMany("topic3", testCallback, 5);

    // 验证所有令牌都有有效的订阅ID
    try std.testing.expect(subscriber1.id > 0);
    try std.testing.expect(subscriber2.id > 0);
    try std.testing.expect(subscriber3.id > 0);

    // 验证ID互不相同
    try std.testing.expect(subscriber1.id != subscriber2.id);
    try std.testing.expect(subscriber2.id != subscriber3.id);
}

test "多次订阅同一主题，取消订阅只移除对应的监听器" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
    });
    defer bus.deinit();

    const subscriber1 = try bus.on("sensor/temp", callback1);
    const subscriber2 = try bus.on("sensor/temp", callback2);

    // 验证有两个监听器
    const listeners = try bus.getListeners("sensor/temp");
    defer listeners.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 2), listeners.items.len);

    // 取消第一个订阅
    _ = subscriber1.off();

    // 验证只剩一个监听器
    const listeners_after = try bus.getListeners("sensor/temp");
    defer listeners_after.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), listeners_after.items.len);

    // 验证剩余的是第二个监听器（通过订阅ID）
    try std.testing.expectEqual(subscriber2.id, listeners_after.items[0].id);
}

test "Subscriber.off() 对不存在的订阅返回 false" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
    });
    defer bus.deinit();

    const subscriber = try bus.on("test/topic", testCallback);

    // 第一次取消应该成功
    const result1 = subscriber.off();
    try std.testing.expectEqual(true, result1);

    // 第二次取消应该失败（订阅已不存在）
    const result2 = subscriber.off();
    try std.testing.expectEqual(false, result2);
}
