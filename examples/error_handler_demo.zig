//! 监听器错误处理机制演示
const std = @import("std");

// 使用xeventbus模块
const xeventbus = @import("xeventbus");

const EventBus = xeventbus.EventBus;
const types = xeventbus.types;
const ListenerItem = xeventbus.ListenerItem;

pub fn main() !void {
    const io = std.Io.Threaded.global_single_threaded.io();
    const allocator = std.heap.page_allocator;

    std.debug.print("=== 监听器错误处理机制演示 ===\n\n", .{});

    // 场景1: 无错误处理器 - 错误被静默忽略
    std.debug.print("场景1: 无错误处理器\n", .{});
    {
        var bus = try EventBus.init(.{
            .allocator = allocator,
            .io = io,
        });
        defer bus.deinit();

        // 订阅一个会失败的监听器
        const failing_listener = struct {
            fn handler(msg: types.Message, args: types.ListenerArgs) anyerror!void {
                _ = msg;
                _ = args;
                std.debug.print("  → 监听器执行中...\n", .{});
                return error.ProcessingFailed;
            }
        }.handler;

        _ = try bus.on("demo/fail", failing_listener);

        std.debug.print("  发布消息到 'demo/fail'...\n", .{});
        _ = try bus.post("demo/fail", "test data", null);
        std.debug.print("  ✅ 引擎稳定运行，错误被静默忽略\n\n", .{});
    }

    // 场景2: 有错误处理器 - 自定义错误处理
    std.debug.print("场景2: 有错误处理器\n", .{});
    {
        // 使用函数静态变量进行错误统计（Zig中使用线程局部存储）
        const ErrorContext = struct {
            var error_count: usize = 0;
            var last_listener_id: types.SubscriptionID = 0;

            fn errorHandler(
                err: anyerror,
                listener: *const ListenerItem,
                msg: types.Message,
                args: types.ListenerArgs
            ) void {
                _ = msg;
                _ = args;

                error_count += 1;
                last_listener_id = listener.id;

                std.debug.print("  ⚠️  监听器[{d}]错误: {}\n", .{listener.id, err});
            }
        };

        var bus = try EventBus.init(.{
            .allocator = allocator,
            .io = io,
            .onError = ErrorContext.errorHandler,
        });
        defer bus.deinit();

        // 订阅一个会失败的监听器
        const failing_listener = struct {
            fn handler(msg: types.Message, args: types.ListenerArgs) anyerror!void {
                _ = msg;
                _ = args;
                std.debug.print("  → 监听器执行中...\n", .{});
                return error.ProcessingFailed;
            }
        }.handler;

        _ = try bus.on("demo/fail", failing_listener);

        std.debug.print("  发布消息到 'demo/fail'...\n", .{});
        const count = try bus.post("demo/fail", "test data", null);
        std.debug.print("  ✅ 发送到 {} 个监听器\n", .{count});
        std.debug.print("  📊 错误次数: {}\n", .{ErrorContext.error_count});
        std.debug.print("  🏷️  最后错误的监听器ID: {}\n\n", .{ErrorContext.last_listener_id});
    }

    // 场景3: 错误隔离 - 一个监听器失败不影响其他监听器
    std.debug.print("场景3: 错误隔离\n", .{});
    {
        // 使用独立的错误上下文
        const ErrorContext3 = struct {
            var error_count: usize = 0;

            fn errorHandler(err: anyerror, listener: *const ListenerItem, msg: types.Message, args: types.ListenerArgs) void {
                _ = msg;
                _ = args;

                error_count += 1;
                std.debug.print("  ⚠️  监听器[{d}]失败: {}，但其他监听器继续执行\n", .{listener.id, err});
            }
        };

        var bus = try EventBus.init(.{
            .allocator = allocator,
            .io = io,
            .onError = ErrorContext3.errorHandler,
        });
        defer bus.deinit();

        // 订阅三个监听器（中间的会失败）
        const listener1 = struct {
            fn handler(msg: types.Message, args: types.ListenerArgs) anyerror!void {
                _ = msg;
                _ = args;
                std.debug.print("  → 监听器1: 成功处理\n", .{});
            }
        }.handler;

        const listener2 = struct {
            fn handler(msg: types.Message, args: types.ListenerArgs) anyerror!void {
                _ = msg;
                _ = args;
                std.debug.print("  → 监听器2: 执行失败\n", .{});
                return error.ProcessingFailed;
            }
        }.handler;

        const listener3 = struct {
            fn handler(msg: types.Message, args: types.ListenerArgs) anyerror!void {
                _ = msg;
                _ = args;
                std.debug.print("  → 监听器3: 成功处理\n", .{});
            }
        }.handler;

        _ = try bus.on("demo/mixed", listener1);
        _ = try bus.on("demo/mixed", listener2);
        _ = try bus.on("demo/mixed", listener3);

        std.debug.print("  发布消息到 'demo/mixed'...\n", .{});
        const count = try bus.post("demo/mixed", "test data", null);
        std.debug.print("  ✅ 发送到 {} 个监听器\n", .{count});
        std.debug.print("  📊 错误次数: {} (应该只有1次)\n", .{ErrorContext3.error_count});
        std.debug.print("  ✅ 错误隔离成功：一个监听器失败不影响其他监听器\n\n", .{});
    }

    std.debug.print("=== 演示完成 ===\n", .{});
    std.debug.print("\n关键特性:\n", .{});
    std.debug.print("1. 稳定性: 事件总线引擎不会因监听器错误而崩溃\n", .{});
    std.debug.print("2. 灵活性: 可选择是否处理错误和如何处理\n", .{});
    std.debug.print("3. 隔离性: 单个监听器错误不影响其他监听器\n", .{});
    std.debug.print("4. 可观测性: 提供完整的错误上下文信息\n", .{});
}

fn sleepMs(ms: usize) void {
    var i: usize = 0;
    const target = ms * 100000;
    while (i < target) : (i += 1) {
        std.atomic.spinLoopHint();
    }
}