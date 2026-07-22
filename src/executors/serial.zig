//! 串行执行器 - 逐个执行监听器回调
//!
//! 这是EventBus使用的默认执行器，当没有指定自定义执行器时。
//! 它提供确定性的执行顺序和简单的错误处理。
//!
//! 使用方式:
//!   // 使用默认执行器（无需配置）
//!   var bus = try EventBus.init(.{ .allocator = alloc, .io = io });
//!
//!   // 显式指定串行执行器
//!   var bus = try EventBus.init(.{
//!       .allocator = alloc,
//!       .io = io,
//!       .executor = defaultExecutor(),
//!   });

const std = @import("std");

// 为了实现执行器函数，我们需要导入实际类型
const EventBus = @import("../eventBus.zig").EventBus;
const ListenerItem = @import("../Listener.zig").ListenerItem;
const types = @import("../types.zig");

/// 串行执行器函数
/// 在调用线程中逐个执行监听器，支持可选的错误处理
pub fn serial(
    eventbus: *EventBus,
    listeners: std.ArrayList(*ListenerItem),
    msg: types.Message,
    args: types.ListenerArgs,
    onError: ?types.ErrorHandler
) void {
    _ = eventbus; // 当前未使用，但保留参数以保持接口一致性，为未来扩展预留

    for (listeners.items) |listener_ptr| {
        // 检查是否已达到最大执行次数
        if (listener_ptr.isExhausted()) {
            continue;
        }

        // 调用监听器回调
        listener_ptr.callback(msg, args) catch |err| {
            // 如果提供了错误处理回调，调用它
            if (onError) |handler| {
                handler(err, listener_ptr, msg, args);
            }
            // 默认处理：静默忽略（什么都不做）
        };

        // 增加执行次数（通过指针直接修改）
        listener_ptr.incrementExecution();
    }
}

/// 默认执行器工厂函数
/// 返回串行执行器，可作为EventBusOptions的executor参数
pub fn defaultExecutor() @import("../eventBus.zig").Executor {
    return serial;
}