//! Subscriber 功能简单演示
const std = @import("std");
const xevents = @import("xeventbus");

pub fn main(init: std.process.Init) !void {
    // This is appropriate for anything that lives as long as the process.
    const allocator = init.arena.allocator();

    var bus = try xevents.EventBus.init(.{
        .allocator = allocator,
        .io = init.io,
    });
    defer bus.deinit();

    std.debug.print("\n=== Subscriber 功能演示 ===\n\n", .{});

    // 演示1：基本订阅和取消
    std.debug.print("演示1：基本订阅和取消\n", .{});
    const subscriber = try bus.on("demo/topic", struct {
        fn handler(msg: xevents.Message, args: xevents.ListenerArgs) anyerror!void {
            _ = args;
            std.debug.print("  → 收到消息: {s}\n", .{msg.payload});
        }
    }.handler);

    std.debug.print("1. 发布消息（订阅生效中）\n", .{});
    _ = try bus.post("demo/topic", "Hello World!", null);

    std.debug.print("2. 调用 subscriber.off() 取消订阅\n", .{});
    _ = subscriber.off();

    std.debug.print("3. 发布消息（订阅已取消）\n", .{});
    _ = try bus.post("demo/topic", "This won't be received", null);

    std.debug.print("\n演示完成！\n", .{});
}
