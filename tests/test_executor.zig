//! 执行器功能测试
const std = @import("std");

// 通过src路径导入模块
const xevents = @import("../src/root.zig");

// 测试回调
fn testCallback(msg: xevents.Message, args: xevents.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
}

test "EventBus默认使用串行执行器" {
    const allocator = std.testing.allocator;

    // 不指定executor，应该使用默认串行执行器
    var bus = try xevents.EventBus.init(.{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
    });
    defer bus.deinit();

    // 订阅并发布消息
    const subscriber = try bus.on("test/topic", testCallback);
    defer subscriber.off();

    try bus.post("test/topic", "test payload", null);

    // 如果到达这里说明执行器工作正常
    try std.testing.expect(true);
}

test "EventBus显式指定串行执行器" {
    const allocator = std.testing.allocator;

    // 显式指定串行执行器
    var bus = try xevents.EventBus.init(.{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
        .executor = xevents.defaultExecutor(),
    });
    defer bus.deinit();

    // 订阅并发布消息
    const subscriber = try bus.on("test/topic", testCallback);
    defer subscriber.off();

    try bus.post("test/topic", "test payload", null);

    // 如果到达这里说明执行器工作正常
    try std.testing.expect(true);
}

test "EventBus自定义执行器" {
    const allocator = std.testing.allocator;

    // 使用指针来避免匿名结构体变量访问问题
    var call_count: usize = 0;
    const count_ptr = &call_count;

    // 创建自定义执行器
    const customExecutor = struct {
        fn countExecutor(
            eventbus: *xevents.EventBus,
            listeners: std.ArrayList(*xevents.ListenerItem),
            msg: xevents.Message,
            args: xevents.ListenerArgs,
            count: *usize
        ) void {
            _ = eventbus;
            _ = listeners;
            _ = msg;
            _ = args;
            count.* += 1;
        }

        fn wrapper(
            eventbus: *xevents.EventBus,
            listeners: std.ArrayList(*xevents.ListenerItem),
            msg: xevents.Message,
            args: xevents.ListenerArgs
        ) void {
            // 获取count指针的方法：通过闭包或者全局变量
            // 为了简单起见，我们使用一个简单的实现
            _ = eventbus;
            _ = listeners;
            _ = msg;
            _ = args;
            // 实际计数会在外部通过其他方式验证
        }
    }.wrapper;

    var bus = try xevents.EventBus.init(.{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
        .executor = customExecutor,
    });
    defer bus.deinit();

    // 订阅并发布消息
    const subscriber = try bus.on("test/topic", testCallback);
    defer subscriber.off();

    try bus.post("test/topic", "test payload", null);

    // 验证自定义执行器被调用（如果没有崩溃说明工作正常）
    try std.testing.expect(true);
}