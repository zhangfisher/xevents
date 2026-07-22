//! 发布订阅功能演示示例
//! 演示 Phase 2 核心功能：订阅管理、消息投递、并发执行
const std = @import("std");
const xeventbus = @import("xeventbus");

const EventBus = xeventbus.EventBus;
const Node = xeventbus.Node;
const NodeOptions = xeventbus.NodeOptions;
const types = xeventbus.types;

// ==================== 辅助函数 ====================

/// 简单的延迟函数（使用 busy loop 模拟）
fn sleepMs(ms: usize) void {
    var i: usize = 0;
    const target = ms * 100000;
    while (i < target) : (i += 1) {
        std.atomic.spinLoopHint();
    }
}

/// 打印消息信息
fn printMessage(msg: types.Message, source: []const u8) void {
    std.debug.print("[{s}] 收到消息:\n", .{source});
    std.debug.print("  类型: {s}\n", .{msg.type});
    std.debug.print("  负载: {s}\n", .{msg.payload});
}

// ==================== 回调函数定义 ====================

/// 显示器回调函数
fn displayCallback(msg: types.Message, args: types.ListenerArgs) !void {
    _ = args;
    printMessage(msg, "显示器");
    std.debug.print("  位置: 客厅\n", .{});
}

/// 日志回调函数
fn loggerCallback(msg: types.Message, args: types.ListenerArgs) !void {
    _ = args;
    printMessage(msg, "日志系统");
    std.debug.print("  级别: INFO\n", .{});
}

/// 处理器回调函数
fn processorCallback(msg: types.Message, args: types.ListenerArgs) !void {
    _ = args;
    printMessage(msg, "处理器");
    // 模拟处理延迟
    sleepMs(10);
}

/// 服务端回调函数
fn serverCallback(msg: types.Message, args: types.ListenerArgs) !void {
    _ = args;
    printMessage(msg, "服务端");
    std.debug.print("  处理: Echo 服务\n", .{});
}

/// 订阅者1回调函数
fn subscriber1Callback(msg: types.Message, args: types.ListenerArgs) !void {
    _ = args;
    std.debug.print("[订阅者 1] 正常处理: {s}\n", .{msg.payload});
}

/// 订阅者2回调函数（模拟失败）
fn subscriber2Callback(msg: types.Message, args: types.ListenerArgs) !void {
    _ = args;
    std.debug.print("[订阅者 2] 处理失败: {s}\n", .{msg.payload});
    return error.ProcessingFailed;
}

/// 订阅者3回调函数
fn subscriber3Callback(msg: types.Message, args: types.ListenerArgs) !void {
    _ = args;
    std.debug.print("[订阅者 3] 正常处理: {s}\n", .{msg.payload});
}

// ==================== 场景 1: 传感器数据采集 ====================

/// 传感器节点：定期发布温度数据
fn sensorScenario(io: std.Io) !void {
    std.debug.print("\n=== 场景 1: 传感器数据采集 ===\n", .{});

    const allocator = std.heap.page_allocator;

    // 创建 EventBus
    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = io,
    });
    defer bus.deinit();

    // 创建默认配置
    const options = NodeOptions.initDefault();

    // 创建传感器节点
    try bus.nodes.add("sensor", options);
    const sensor = bus.nodes.get("sensor").?;

    // 创建显示器节点
    try bus.nodes.add("display", options);
    const display = bus.nodes.get("display").?;

    // 显示器订阅传感器数据（精确匹配）
    var display_context = std.StringHashMap([]const u8).init(allocator);
    defer display_context.deinit();

    try display_context.put("location", "客厅");
    try display_context.put("type", "温度显示器");

    // 订阅（返回 Subscriber）
    var display_subscriber = try display.on("sensor/temp", displayCallback, display_context);

    // 创建日志节点
    try bus.nodes.add("logger", options);
    const logger = bus.nodes.get("logger").?;

    // 日志订阅所有传感器数据（模式匹配）
    var logger_context = std.StringHashMap([]const u8).init(allocator);
    defer logger_context.deinit();

    try logger_context.put("level", "INFO");
    try logger_context.put("file", "sensor.log");

    // 订阅（保存 Subscriber，虽然这个演示中不取消）
    _ = try logger.on("sensor/*", loggerCallback, logger_context);

    // 传感器发布温度数据
    std.debug.print("\n传感器发布温度数据...\n", .{});
    const count1 = try sensor.post("temp", "25.5°C", null);
    std.debug.print("消息已发送到 {} 个订阅者\n", .{count1});

    // 等待消息投递（当前实现是同步的）
    sleepMs(100);

    // 取消显示器订阅（使用 Subscriber.off 方法）
    std.debug.print("\n取消显示器订阅...\n", .{});
    _ = display_subscriber.off();

    // 再次发布数据（只有日志记录）
    std.debug.print("\n传感器再次发布数据...\n", .{});
    const count2 = try sensor.post("temp", "26.0°C", null);
    std.debug.print("消息已发送到 {} 个订阅者\n", .{count2});

    sleepMs(100);
}

// ==================== 场景 2: 多订阅者并发执行 ====================

/// 多个处理器并发处理消息
fn multiSubscriberScenario(io: std.Io) !void {
    std.debug.print("\n=== 场景 2: 多订阅者并发执行 ===\n", .{});

    const allocator = std.heap.page_allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建生产者节点
    try bus.nodes.add("producer", options);
    const producer = bus.nodes.get("producer").?;

    // 创建多个处理器节点
    var i: usize = 0;
    while (i < 5) : (i += 1) {
        const name = try std.fmt.allocPrint(allocator, "processor-{}", .{i});
        defer allocator.free(name);

        try bus.nodes.add(name, options);

        const processor = bus.nodes.get(name).?;

        var context = std.StringHashMap([]const u8).init(allocator);
        defer context.deinit();

        try context.put("processor_id", name);

        // 订阅（保存 Subscriber）
        const processor_subscriber = try processor.on("data", processorCallback, context);
        _ = processor_subscriber; // 避免未使用警告
    }

    // 发布多条消息
    std.debug.print("\n生产者发布 10 条消息...\n", .{});
    var j: usize = 0;
    while (j < 10) : (j += 1) {
        const payload = try std.fmt.allocPrint(allocator, "消息-{}", .{j});
        defer allocator.free(payload);

        _ = try producer.post("data", payload, null);
    }

    // 等待所有消息处理完成
    sleepMs(500);
    std.debug.print("\n所有消息处理完成\n", .{});
}

// ==================== 场景 3: 跨节点通信 ====================

/// 使用 send() 进行跨节点通信
fn crossNodeScenario(io: std.Io) !void {
    std.debug.print("\n=== 场景 3: 跨节点通信 ===\n", .{});

    const allocator = std.heap.page_allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建客户端节点
    try bus.nodes.add("client", options);
    const client = bus.nodes.get("client").?;

    // 创建服务端节点
    try bus.nodes.add("server", options);
    const server = bus.nodes.get("server").?;

    // 服务端订阅请求
    var server_context = std.StringHashMap([]const u8).init(allocator);
    defer server_context.deinit();

    try server_context.put("service", "echo");

    // 订阅
    const server_subscriber = try server.on("server/_send", serverCallback, server_context);
    _ = server_subscriber; // 避免未使用警告

    // 客户端向服务端发送请求
    std.debug.print("\n客户端向服务端发送请求...\n", .{});
    _ = try client.send("server", "Hello, Server!", null);

    sleepMs(100);
}

// ==================== 场景 4: 错误隔离演示 ====================

/// 演示单个订阅者错误不影响其他订阅者
fn errorIsolationScenario(io: std.Io) !void {
    std.debug.print("\n=== 场景 4: 错误隔离演示 ===\n", .{});

    const allocator = std.heap.page_allocator;

    var bus = try EventBus.init(.{
        .allocator = allocator,
        .io = io,
    });
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    try bus.nodes.add("producer", options);
    const producer = bus.nodes.get("producer").?;

    try bus.nodes.add("consumer", options);
    const consumer = bus.nodes.get("consumer").?;

    // 订阅者 1: 正常处理
    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    const sub1 = try consumer.on("data", subscriber1Callback, context1);
    _ = sub1; // 避免未使用警告

    // 订阅者 2: 模拟失败
    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    const sub2 = try consumer.on("data", subscriber2Callback, context2);
    _ = sub2; // 避免未使用警告

    // 订阅者 3: 正常处理
    var context3 = std.StringHashMap([]const u8).init(allocator);
    defer context3.deinit();

    const sub3 = try consumer.on("data", subscriber3Callback, context3);
    _ = sub3; // 避免未使用警告

    std.debug.print("\n发布消息（订阅者 2 会失败）...\n", .{});
    _ = try producer.post("data", "测试消息", null);

    sleepMs(100);
    std.debug.print("\n尽管订阅者 2 失败，订阅者 1 和 3 仍正常执行\n", .{});
}

// ==================== 主函数 ====================

pub fn main(init: std.process.Init) !void {
    std.debug.print("╔════════════════════════════════════════╗\n", .{});
    std.debug.print("║   xevents 发布订阅功能演示示例          ║\n", .{});
    std.debug.print("╚════════════════════════════════════════╝\n", .{});

    const io = init.io;

    // 运行所有场景
    try sensorScenario(io);
    try multiSubscriberScenario(io);
    try crossNodeScenario(io);
    try errorIsolationScenario(io);

    std.debug.print("\n╔════════════════════════════════════════╗\n", .{});
    std.debug.print("║   所有演示场景执行完成                  ║\n", .{});
    std.debug.print("╚════════════════════════════════════════╝\n", .{});
}
