//! 监听器错误处理机制测试
const std = @import("std");

// 导入xeventbus模块
const xeventbus = @import("xeventbus");
const types = xeventbus.types;
const ListenerItem = xeventbus.ListenerItem;
const EventBus = xeventbus.EventBus;

// 测试回调
fn testCallback(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
}

// 会失败的回调
fn failingCallback(msg: types.Message, args: types.ListenerArgs) anyerror!void {
    _ = msg;
    _ = args;
    return error.TestError;
}

test "无错误处理器时静默忽略错误" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
    });
    defer bus.deinit();

    // 订阅一个会失败的监听器
    _ = bus.on("test/topic", failingCallback) catch unreachable;

    // 发布消息，不提供错误处理器
    const count = try bus.post("test/topic", "test", null);

    // 验证：监听器数量为1（即使监听器失败，post仍然成功）
    try std.testing.expectEqual(@as(usize, 1), count);

    // 如果到达这里说明错误被正确忽略，引擎稳定运行
    try std.testing.expect(true);
}

test "有错误处理器时回调被调用" {
    const allocator = std.testing.allocator;

    // 创建错误处理器
    const TestContext = struct {
        var call_count: usize = 0;
        var captured_listener_id: types.SubscriptionID = 0;

        fn errorHandler(
            err: anyerror,
            listener: *const ListenerItem,
            msg: types.Message,
            args: types.ListenerArgs
        ) void {
            _ = msg;
            _ = args;

            // 验证参数
            call_count += 1;
            captured_listener_id = listener.id;
            // 确认接收到错误参数（但不使用其值）
            if (err == error.TestError) {
                // 可以在此添加特定的错误处理逻辑
            }
        }
    };

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
        .onError = TestContext.errorHandler,
    });
    defer bus.deinit();

    // 订阅一个会失败的监听器
    _ = bus.on("test/topic", failingCallback) catch unreachable;

    // 发布消息
    const count = try bus.post("test/topic", "test", null);

    // 验证：监听器数量为1
    try std.testing.expectEqual(@as(usize, 1), count);

    // 验证：错误处理回调被调用
    try std.testing.expectEqual(@as(usize, 1), TestContext.call_count);
    try std.testing.expect(@as(types.SubscriptionID, 0) != TestContext.captured_listener_id);
}

test "错误不影响其他监听器执行" {
    const allocator = std.testing.allocator;

    // 成功的回调
    const success_callback = struct {
        fn handler(msg: types.Message, args: types.ListenerArgs) anyerror!void {
            _ = msg;
            _ = args;
        }
    }.handler;

    // 会失败的回调
    const error_callback = struct {
        fn handler(msg: types.Message, args: types.ListenerArgs) anyerror!void {
            _ = msg;
            _ = args;
            return error.TestError;
        }
    }.handler;

    // 创建错误处理器
    const TestContext = struct {
        var error_count: usize = 0;

        fn errorHandler(err: anyerror, listener: *const ListenerItem, msg: types.Message, args: types.ListenerArgs) void {
            _ = listener;
            _ = msg;
            _ = args;
            error_count += 1;
            // 确认接收到错误参数（但不使用其值）
            if (err == error.TestError) {
                // 可以在此添加特定的错误处理逻辑
            }
        }
    };

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
        .onError = TestContext.errorHandler,
    });
    defer bus.deinit();

    // 订阅多个监听器（一个会失败，两个会成功）
    _ = bus.on("test/topic", success_callback) catch unreachable;
    _ = bus.on("test/topic", success_callback) catch unreachable;
    _ = bus.on("test/topic", error_callback) catch unreachable;

    // 发布消息
    const count = try bus.post("test/topic", "test", null);

    // 验证：所有监听器都被调用
    try std.testing.expectEqual(@as(usize, 3), count);

    // 验证：错误处理器只被调用一次
    try std.testing.expectEqual(@as(usize, 1), TestContext.error_count);
}