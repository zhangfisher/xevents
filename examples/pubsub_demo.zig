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

// ==================== 场景 1: 传感器数据采集 ====================

/// 传感器节点：定期发布温度数据
fn sensorScenario() !void {
    std.debug.print("\n=== 场景 1: 传感器数据采集 ===\n", .{});

    const allocator = std.heap.page_allocator;

    // 创建 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建默认配置
    const options = NodeOptions.initDefault();

    // 创建传感器节点
    const sensor_id = try bus.create("sensor", options);
    const sensor = bus.get(sensor_id).?;

    // 创建显示器节点
    const display_id = try bus.create("display", options);
    const display = bus.get(display_id).?;

    // 显示器订阅传感器数据（精确匹配）
    var display_context = std.StringHashMap([]const u8).init(allocator);
    defer display_context.deinit();

    try display_context.put("location", "客厅");
    try display_context.put("type", "温度显示器");

    const display_sub = try display.on("sensor/temp", struct {
        fn callback(msg: types.Message) !void {
            printMessage(msg, "显示器");
            std.debug.print("  位置: 客厅\n", .{});
        }
    }.callback, display_context);

    // 创建日志节点
    const logger_id = try bus.create("logger", options);
    const logger = bus.get(logger_id).?;

    // 日志订阅所有传感器数据（模式匹配）
    var logger_context = std.StringHashMap([]const u8).init(allocator);
    defer logger_context.deinit();

    try logger_context.put("level", "INFO");
    try logger_context.put("file", "sensor.log");

    _ = try logger.on("sensor/*", struct {
        fn callback(msg: types.Message) !void {
            printMessage(msg, "日志系统");
            std.debug.print("  级别: INFO\n", .{});
        }
    }.callback, logger_context);

    // 传感器发布温度数据
    std.debug.print("\n传感器发布温度数据...\n", .{});
    try sensor.post("temp", "25.5°C", false);

    // 等待消息投递（当前实现是同步的）
    sleepMs(100);

    // 取消显示器订阅
    std.debug.print("\n取消显示器订阅...\n", .{});
    _ = display.off(display_sub);

    // 再次发布数据（只有日志记录）
    std.debug.print("\n传感器再次发布数据...\n", .{});
    try sensor.post("temp", "26.0°C", false);

    sleepMs(100);
}

// ==================== 场景 2: 多订阅者并发执行 ====================

/// 多个处理器并发处理消息
fn multiSubscriberScenario() !void {
    std.debug.print("\n=== 场景 2: 多订阅者并发执行 ===\n", .{});

    const allocator = std.heap.page_allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建生产者节点
    const producer_id = try bus.create("producer", options);
    const producer = bus.get(producer_id).?;

    // 创建多个处理器节点
    const NodeID = u64;
    var processor_ids: [5]NodeID = undefined;
    var i: usize = 0;
    while (i < 5) : (i += 1) {
        const name = try std.fmt.allocPrint(allocator, "processor-{}", .{i});
        defer allocator.free(name);

        const id = try bus.create(name, options);
        processor_ids[i] = id;

        const processor = bus.get(id).?;

        var context = std.StringHashMap([]const u8).init(allocator);
        defer context.deinit();

        try context.put("processor_id", name);

        _ = try processor.on("data", struct {
            fn callback(msg: types.Message) !void {
                printMessage(msg, "处理器");
                // 模拟处理延迟
                sleepMs(10);
            }
        }.callback, context);
    }

    // 发布多条消息
    std.debug.print("\n生产者发布 10 条消息...\n", .{});
    var j: usize = 0;
    while (j < 10) : (j += 1) {
        const payload = try std.fmt.allocPrint(allocator, "消息-{}", .{j});
        defer allocator.free(payload);

        try producer.post("data", payload, false);
    }

    // 等待所有消息处理完成
    sleepMs(500);
    std.debug.print("\n所有消息处理完成\n", .{});
}

// ==================== 场景 3: 跨节点通信 ====================

/// 使用 send() 进行跨节点通信
fn crossNodeScenario() !void {
    std.debug.print("\n=== 场景 3: 跨节点通信 ===\n", .{});

    const allocator = std.heap.page_allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建客户端节点
    const client_id = try bus.create("client", options);
    const client = bus.get(client_id).?;

    // 创建服务端节点
    const server_id = try bus.create("server", options);
    const server = bus.get(server_id).?;

    // 服务端订阅请求
    var server_context = std.StringHashMap([]const u8).init(allocator);
    defer server_context.deinit();

    try server_context.put("service", "echo");

    _ = try server.on("server/_send", struct {
        fn callback(msg: types.Message) !void {
            printMessage(msg, "服务端");
            std.debug.print("  处理: Echo 服务\n", .{});
        }
    }.callback, server_context);

    // 客户端向服务端发送请求
    std.debug.print("\n客户端向服务端发送请求...\n", .{});
    try client.send("server", "Hello, Server!", false);

    sleepMs(100);
}

// ==================== 场景 4: 错误隔离演示 ====================

/// 演示单个订阅者错误不影响其他订阅者
fn errorIsolationScenario() !void {
    std.debug.print("\n=== 场景 4: 错误隔离演示 ===\n", .{});

    const allocator = std.heap.page_allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    const producer_id = try bus.create("producer", options);
    const producer = bus.get(producer_id).?;

    const consumer_id = try bus.create("consumer", options);
    const consumer = bus.get(consumer_id).?;

    // 订阅者 1: 正常处理
    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    _ = try consumer.on("data", struct {
        fn callback(msg: types.Message) !void {
            std.debug.print("[订阅者 1] 正常处理: {s}\n", .{msg.payload});
        }
    }.callback, context1);

    // 订阅者 2: 模拟失败
    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    _ = try consumer.on("data", struct {
        fn callback(msg: types.Message) !void {
            std.debug.print("[订阅者 2] 处理失败: {s}\n", .{msg.payload});
            return error.ProcessingFailed;
        }
    }.callback, context2);

    // 订阅者 3: 正常处理
    var context3 = std.StringHashMap([]const u8).init(allocator);
    defer context3.deinit();

    _ = try consumer.on("data", struct {
        fn callback(msg: types.Message) !void {
            std.debug.print("[订阅者 3] 正常处理: {s}\n", .{msg.payload});
        }
    }.callback, context3);

    std.debug.print("\n发布消息（订阅者 2 会失败）...\n", .{});
    try producer.post("data", "测试消息", false);

    sleepMs(100);
    std.debug.print("\n尽管订阅者 2 失败，订阅者 1 和 3 仍正常执行\n", .{});
}

// ==================== 主函数 ====================

pub fn main() !void {
    std.debug.print("╔════════════════════════════════════════╗\n", .{});
    std.debug.print("║   xevents 发布订阅功能演示示例          ║\n", .{});
    std.debug.print("╚════════════════════════════════════════╝\n", .{});

    // 运行所有场景
    try sensorScenario();
    try multiSubscriberScenario();
    try crossNodeScenario();
    try errorIsolationScenario();

    std.debug.print("\n╔════════════════════════════════════════╗\n", .{});
    std.debug.print("║   所有演示场景执行完成                  ║\n", .{});
    std.debug.print("╚════════════════════════════════════════╝\n", .{});
}
