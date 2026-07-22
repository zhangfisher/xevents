//! Subscriber 功能演示
//! 展示如何使用 Subscriber 令牌来取消订阅

const std = @import("std");
const xevents = @import("xeventbus");

// 演示用的全局计数器
var demo1_count: usize = 0;
var demo2_count: usize = 0;
var demo3_count: usize = 0;
var demo4_count1: usize = 0;
var demo4_count2: usize = 0;

pub fn main(init: std.process.Init) !void {
    // This is appropriate for anything that lives as long as the process.
    const allocator = init.arena.allocator();

    // 创建 EventBus
    var bus = try xevents.EventBus.init(.{
        .allocator = allocator,
        .io = init.io,
    });
    defer bus.deinit();

    std.debug.print("\n=== Subscriber 功能演示 ===\n\n", .{});

    // 演示1：基本使用
    std.debug.print("演示1：基本订阅和取消\n", .{});
    try demo1(&bus);

    // 演示2：once() 的使用
    std.debug.print("\n演示2：once() 订阅一次\n", .{});
    try demo2(&bus);

    // 演示3：onMany() 的使用
    std.debug.print("\n演示3：onMany() 订阅指定次数\n", .{});
    try demo3(&bus);

    // 演示4：多个订阅
    std.debug.print("\n演示4：同一主题的多个订阅\n", .{});
    try demo4(&bus);
}

// 演示1：基本订阅和取消
fn demo1(bus: *xevents.EventBus) !void {
    demo1_count = 0;

    // 订阅主题
    var subscriber = try bus.on("demo/basic", struct {
        fn handler(msg: xevents.Message, args: xevents.ListenerArgs) anyerror!void {
            _ = msg;
            _ = args;
            demo1_count += 1;
            std.debug.print("  → 回调被调用 (第 {} 次)\n", .{demo1_count});
        }
    }.handler);

    std.debug.print("1. 发布消息（订阅生效中）\n", .{});
    _ = try bus.post("demo/basic", "Hello", null);

    std.debug.print("2. 调用 subscriber.off() 取消订阅\n", .{});
    _ = subscriber.off();

    std.debug.print("3. 发布消息（订阅已取消）\n", .{});
    _ = try bus.post("demo/basic", "World", null);

    std.debug.print("   总调用次数：{} (应为 1)\n", .{demo1_count});
}

// 演示2：once() 的使用
fn demo2(bus: *xevents.EventBus) !void {
    demo2_count = 0;

    var subscriber = try bus.once("demo/once", struct {
        fn handler(msg: xevents.Message, args: xevents.ListenerArgs) anyerror!void {
            _ = msg;
            _ = args;
            demo2_count += 1;
            std.debug.print("  → once() 回调被调用\n", .{});
        }
    }.handler);

    std.debug.print("1. 第一次发布消息\n", .{});
    _ = try bus.post("demo/once", "First", null);

    std.debug.print("2. 第二次发布消息（once() 已自动取消）\n", .{});
    _ = try bus.post("demo/once", "Second", null);

    std.debug.print("   总调用次数：{} (应为 1)\n", .{demo2_count});

    _ = subscriber.off(); // 即使调用 off() 也不会出错
}

// 演示3：onMany() 的使用
fn demo3(bus: *xevents.EventBus) !void {
    demo3_count = 0;

    _ = try bus.onMany("demo/many", struct {
        fn handler(msg: xevents.Message, args: xevents.ListenerArgs) anyerror!void {
            _ = msg;
            _ = args;
            demo3_count += 1;
            std.debug.print("  → onMany(3) 回调被调用 (第 {} 次)\n", .{demo3_count});
        }
    }.handler, 3);

    std.debug.print("1. 发布消息 1\n", .{});
    _ = try bus.post("demo/many", "Msg1", null);

    std.debug.print("2. 发布消息 2\n", .{});
    _ = try bus.post("demo/many", "Msg2", null);

    std.debug.print("3. 发布消息 3\n", .{});
    _ = try bus.post("demo/many", "Msg3", null);

    std.debug.print("4. 发布消息 4（已自动取消）\n", .{});
    _ = try bus.post("demo/many", "Msg4", null);

    std.debug.print("   总调用次数：{} (应为 3)\n", .{demo3_count});
}

// 演示4：多个订阅
fn demo4(bus: *xevents.EventBus) !void {
    demo4_count1 = 0;
    demo4_count2 = 0;

    var subscriber1 = try bus.on("demo/multi", struct {
        fn handler(msg: xevents.Message, args: xevents.ListenerArgs) anyerror!void {
            _ = msg;
            _ = args;
            demo4_count1 += 1;
            std.debug.print("  → 订阅者1 被调用\n", .{});
        }
    }.handler);

    _ = try bus.on("demo/multi", struct {
        fn handler(msg: xevents.Message, args: xevents.ListenerArgs) anyerror!void {
            _ = msg;
            _ = args;
            demo4_count2 += 1;
            std.debug.print("  → 订阅者2 被调用\n", .{});
        }
    }.handler);

    std.debug.print("1. 发布消息（两个订阅者都会收到）\n", .{});
    _ = try bus.post("demo/multi", "Test", null);

    std.debug.print("2. 取消第一个订阅者\n", .{});
    _ = subscriber1.off();

    std.debug.print("3. 再次发布消息（只有订阅者2收到）\n", .{});
    _ = try bus.post("demo/multi", "Test2", null);

    std.debug.print("   订阅者1调用次数：{}，订阅者2调用次数：{}\n", .{demo4_count1, demo4_count2});
}
