//! By convention, root.zig is the root source file when making a package.
const std = @import("std");
const Io = std.Io;

// 导出 PatternMatcher 模块
pub const PatternMatcher = @import("PatternMatcher.zig");

// 导出 NodeOptions 模块
pub const NodeOptions = @import("NodeOptions.zig").NodeOptions;

// 导出 EventBus 模块
pub const EventBus = @import("eventBus.zig").EventBus;
pub const EventBusOptions = @import("eventBus.zig").EventBusOptions;
pub const EventBusPostOptions = @import("eventBus.zig").EventBusPostOptions;

// 导出 Node 模块
pub const Node = @import("node.zig").Node;

// 导出 types 模块（包含 Message、SubscriptionID 等类型）
pub const types = @import("types.zig");

// 直接导出 Message 类型以便外部使用
pub const Message = @import("types.zig").Message;

// 直接导出 ListenerArgs 类型以便外部使用
pub const ListenerArgs = @import("types.zig").ListenerArgs;

// 导出 Executor 类型以便外部使用
pub const Executor = @import("eventBus.zig").Executor;

// 导出 ErrorHandler 类型以便外部使用
pub const ErrorHandler = @import("types.zig").ErrorHandler;

// 导出默认执行器
pub const defaultExecutor = @import("executors/mod.zig").defaultExecutor;

// 导出 Subscriber 模块
pub const Subscriber = @import("Subscriber.zig").Subscriber;

// 导出 ListenerItem 模块
pub const ListenerItem = @import("Listener.zig").ListenerItem;

// 导出 ListenersTree 模块
pub const ListenersTree = @import("ListenersTree.zig").ListenersTree;
pub const ListenerTreeNode = @import("ListenersTree.zig").ListenerTreeNode;

/// This is a documentation comment to explain the `printAnotherMessage` function below.
///
/// Accepting an `Io.Writer` instance is a handy way to write reusable code.
pub fn printAnotherMessage(writer: *Io.Writer) Io.Writer.Error!void {
    try writer.print("Run `zig build test` to run the tests.\n", .{});
}

pub fn add(a: i32, b: i32) i32 {
    return a + b;
}

test "basic add functionality" {
    try std.testing.expect(add(3, 7) == 10);
}
