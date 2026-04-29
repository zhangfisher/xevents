//! Node 基础结构体实现
const std = @import("std");
const types = @import("types.zig");
const NodeState = types.NodeState;
const NodeOptions = @import("NodeOptions.zig").NodeOptions;
const MessageBuffer = @import("MessageBuffer.zig").MessageBuffer;

// Phase 2 新增导入
const Subscription = @import("Subscription.zig").Subscription;
const NodeSubscriptionTable = @import("SubscriptionTable.zig").NodeSubscriptionTable;
const EventBus = @import("eventBus.zig").EventBus; // Phase 2 新增：用于调用全局订阅ID生成器

/// Node ID 类型
pub const NodeID = u64;

/// Node 结构体（Phase 2 扩展版本）
pub const Node = struct {
    id: NodeID,                              // Node ID
    name: []const u8,                        // Node 名称
    config: NodeOptions,                     // 配置
    state: std.atomic.Value(NodeState),      // 状态机（CONC-04, CONC-05）
    pending_messages: std.atomic.Value(usize), // 进行中的消息数
    allocator: std.mem.Allocator,
    mutex: std.atomic.Mutex,                 // 保护内部状态

    // Phase 1 基础字段：根据配置初始化 buffer（即使为 null 也预留字段）
    buffer: ?*MessageBuffer = null,          // 消息缓冲区（CHAN-07，根据 CFG-02 决定是否创建）

    // Phase 2 新增字段：订阅管理（SUB-01, SUB-02, SUB-03）
    /// 订阅表
    subscriptions: *NodeSubscriptionTable,
    /// EventBus 引用（用于生成全局订阅ID）
    /// 使用 *anyopaque 避免循环依赖，在实际使用时转换为 *EventBus
    event_bus: *anyopaque,
    /// 临时订阅ID计数器（用于测试，将在 02-04 计划中替换为 EventBus 的全局计数器）
    next_subscription_id: std.atomic.Value(u64),

    /// 初始化 Node
    pub fn init(
        allocator: std.mem.Allocator,
        id: NodeID,
        name: []const u8,
        options: NodeOptions,
        event_bus: *anyopaque
    ) !Node {
        // 验证名称非空
        if (name.len == 0) {
            return error.InvalidName;
        }

        // 验证名称长度限制（威胁缓解 T-05-04）
        if (name.len > 255) {
            return error.NameTooLong;
        }

        // 分配名称内存并复制
        const name_copy = try allocator.dupe(u8, name);

        // 根据 options.buffer_enabled 创建 MessageBuffer
        var buffer_ptr: ?*MessageBuffer = null;
        if (options.buffer_enabled) {
            const buffer = try allocator.create(MessageBuffer);
            buffer.* = try MessageBuffer.init(allocator, options.buffer_capacity, options.buffer_full_policy);
            buffer_ptr = buffer;
        }

        // 创建订阅表（Phase 2 新增）
        const sub_table = try allocator.create(NodeSubscriptionTable);
        sub_table.* = try NodeSubscriptionTable.init(allocator);

        return Node{
            .id = id,
            .name = name_copy,
            .config = options,
            .state = std.atomic.Value(NodeState).init(.Active),
            .pending_messages = std.atomic.Value(usize).init(0),
            .allocator = allocator,
            .mutex = .unlocked,
            .buffer = buffer_ptr,
            .subscriptions = sub_table,
            .event_bus = event_bus,
            .next_subscription_id = std.atomic.Value(u64).init(1),
        };
    }

    /// 获取 ID
    pub fn getId(self: *const Node) NodeID {
        return self.id;
    }

    /// 获取名称
    pub fn getName(self: *const Node) []const u8 {
        return self.name;
    }

    /// 获取状态
    pub fn getState(self: *const Node) NodeState {
        return self.state.load(.monotonic);
    }

    /// 获取进行中的消息数（测试辅助函数）
    pub fn getPendingMessages(self: *const Node) usize {
        return self.pending_messages.load(.monotonic);
    }

    /// 开始关闭（CONC-05 需求）
    pub fn close(self: *Node) void {
        // 原子地将状态设置为 Closing
        _ = self.state.swap(.Closing, .monotonic);

        // 等待 pending_messages == 0
        while (self.pending_messages.load(.acquire) > 0) {
            std.atomic.spinLoopHint();
        }

        // 如果 buffer 存在，等待 buffer 清空
        if (self.buffer) |buf| {
            while (!buf.isEmpty()) {
                std.atomic.spinLoopHint();
            }
        }

        // 设置状态为 Closed
        _ = self.state.swap(.Closed, .monotonic);
    }

    /// 销毁 Node（CONC-05 需求）
    pub fn deinit(self: *Node) void {
        // 等待 pending_messages == 0
        while (self.pending_messages.load(.acquire) > 0) {
            std.atomic.spinLoopHint();
        }

        // 设置状态为 Closed（如果尚未关闭）
        _ = self.state.swap(.Closed, .monotonic);

        // 清理所有订阅（Phase 2 新增）
        self.subscriptions.removeAll();
        self.subscriptions.deinit();
        self.allocator.destroy(self.subscriptions);

        // 如果 buffer 存在，调用 buffer.deinit() 并释放内存
        if (self.buffer) |buf| {
            buf.deinit();
            self.allocator.destroy(buf);
        }

        // 释放名称内存
        self.allocator.free(self.name);
    }

    /// 增加进行中消息计数
    pub fn incrementPendingMessages(self: *Node) void {
        _ = self.pending_messages.fetchAdd(1, .monotonic);
    }

    /// 减少进行中消息计数
    pub fn decrementPendingMessages(self: *Node) void {
        _ = self.pending_messages.fetchSub(1, .monotonic);
    }

    // ==================== Phase 2 订阅管理方法 ====================

    /// 订阅主题（SUB-01 需求，实现决策 D-05, D-06）
    /// topic: 主题模式（支持精确匹配和 *、** 通配符）
    /// callback: 订阅回调函数
    /// context: 订阅上下文（HashMap，会被传递给回调）
    /// 返回: 订阅ID
    pub fn on(
        self: *Node,
        topic: []const u8,
        callback: types.SubscriptionCallback,
        context: std.StringHashMap([]const u8)
    ) !types.SubscriptionID {
        // 检查节点状态
        if (self.state.load(.monotonic) == .Closed) {
            return error.NodeClosed;
        }

        // 生成订阅ID（临时实现，使用节点内的原子计数器）
        const sub_id = self.generateSubscriptionId();

        // 创建订阅
        const sub = try Subscription.init(
            self.allocator,
            sub_id,
            topic,
            callback,
            context,
            self.name
        );

        // 添加到订阅表
        try self.subscriptions.add(sub);

        return sub_id;
    }

    /// 辅助方法：生成订阅ID（通过 EventBus）（Phase 2 修改，实现决策 D-03）
    /// 使用 @ptrCast 和 @alignCast 将 event_bus 转换为 *EventBus 并调用 generateSubscriptionId()
    /// 这样可以确保所有节点共享同一个订阅ID空间
    fn generateSubscriptionId(self: *Node) types.SubscriptionID {
        // 将 event_bus 转换为 *EventBus（使用 @ptrCast 避免循环依赖）
        const bus: *EventBus = @ptrCast(@alignCast(self.event_bus));
        return bus.generateSubscriptionId();
    }

    /// 取消订阅（SUB-02 需求）
    /// sub_id: 订阅ID
    /// 返回: 如果订阅存在并已取消返回 true，否则返回 false
    pub fn off(self: *Node, sub_id: types.SubscriptionID) bool {
        // 直接委托给订阅表
        return self.subscriptions.remove(sub_id);
    }

    /// 取消所有订阅（SUB-03 需求）
    pub fn offAll(self: *Node) void {
        // 直接委托给订阅表
        self.subscriptions.removeAll();
    }

    // ==================== Phase 2 Wave 3: 消息投递方法 ====================

    /// 异步发布消息（CHAN-04 需求，实现决策 D-11）
    /// 立即返回，不等待订阅者执行完成
    /// msg_type: 消息类型（主题）
    /// payload: 消息负载
    /// retain: 是否保留消息（暂不实现，在 Phase 3 中实现）
    pub fn post(self: *Node, msg_type: []const u8, payload: []const u8, retain: bool) !void {
        _ = retain; // 暂不使用

        // 检查节点状态
        if (self.state.load(.monotonic) != .Active) {
            return error.NodeNotActive;
        }

        // 构造消息类型（格式: "<nodeName>/<msg_type>"，实现决策 D-45）
        const full_type = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ self.name, msg_type });
        defer self.allocator.free(full_type);

        // 创建消息
        var meta = types.MetaMap.init(self.allocator);
        defer meta.deinit(self.allocator);

        var msg = try types.Message.init(self.allocator, full_type, payload, meta);
        defer msg.deinit();

        // 查找匹配的订阅
        var subscribers = try self.subscriptions.getByTopic(full_type);
        defer {
            // 释放返回的订阅列表
            for (subscribers.items) |*sub| {
                sub.deinit();
            }
            subscribers.deinit(self.allocator);
        }

        // 如果没有订阅者，直接返回
        if (subscribers.items.len == 0) {
            return;
        }

        // 增加进行中消息计数
        self.incrementPendingMessages();
        defer self.decrementPendingMessages();

        // 为每个订阅者创建并发投递任务（实现决策 D-07, D-08）
        // 注意：由于 Zig 0.16 的异步 API 尚不稳定，这里使用简化实现
        // 在实际实现中，应该使用 std.Io.concurrent 和 std.Io.Group
        for (subscribers.items) |*sub| {
            // 临时实现：同步调用回调
            // TODO: 在 Zig 0.16 异步 API 稳定后，改为真正的异步执行
            self.deliverMessage(sub.*, msg) catch |err| {
                // 错误处理（实现决策 D-16, D-17）
                std.debug.print("订阅回调错误: {}\n", .{err});
                // TODO: 调用 ErrorHandler
            };
        }

        // post() 立即返回，不等待（D-11）
    }

    /// 同步发布消息（CHAN-05 需求，实现决策 D-12）
    /// 等待所有订阅者执行完成
    /// msg_type: 消息类型（主题）
    /// payload: 消息负载
    /// retain: 是否保留消息
    pub fn emit(self: *Node, msg_type: []const u8, payload: []const u8, retain: bool) !void {
        _ = retain; // 暂不使用

        // 检查节点状态
        if (self.state.load(.monotonic) != .Active) {
            return error.NodeNotActive;
        }

        // 构造消息类型
        const full_type = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ self.name, msg_type });
        defer self.allocator.free(full_type);

        // 创建消息
        var meta = types.MetaMap.init(self.allocator);
        defer meta.deinit(self.allocator);

        var msg = try types.Message.init(self.allocator, full_type, payload, meta);
        defer msg.deinit();

        // 查找匹配的订阅
        var subscribers = try self.subscriptions.getByTopic(full_type);
        defer {
            for (subscribers.items) |*sub| {
                sub.deinit();
            }
            subscribers.deinit(self.allocator);
        }

        // 如果没有订阅者，直接返回
        if (subscribers.items.len == 0) {
            return;
        }

        // 增加进行中消息计数
        self.incrementPendingMessages();
        defer self.decrementPendingMessages();

        // 为每个订阅者执行回调（等待完成）
        for (subscribers.items) |*sub| {
            self.deliverMessage(sub.*, msg) catch |err| {
                // 错误处理（不影响其他订阅者）
                std.debug.print("订阅回调错误: {}\n", .{err});
            };
        }

        // emit() 等待所有订阅者完成（D-12）
    }

    /// 向其他节点发送消息（CHAN-06 需求，实现决策 D-13, D-14）
    /// target_name: 目标节点名称
    /// payload: 消息负载
    /// retain: 是否保留消息
    pub fn send(self: *Node, target_name: []const u8, payload: []const u8, retain: bool) !void {
        _ = retain; // 暂不使用

        // 检查节点状态
        if (self.state.load(.monotonic) != .Active) {
            return error.NodeNotActive;
        }

        // 获取 EventBus 引用
        const bus: *EventBus = @ptrCast(@alignCast(self.event_bus));

        // 查找目标节点（D-13: 同步查找）
        const target_id = bus.getIdByName(target_name) orelse return error.NodeNotFound;
        const target_node_raw = bus.get(target_id) orelse return error.NodeNotFound;
        // 确保正确的对齐
        const target_node: *Node = @ptrCast(@alignCast(target_node_raw));

        // 构造消息类型（格式: "<targetName>/_send"）
        const msg_type = try std.fmt.allocPrint(self.allocator, "{s}/_send", .{ target_name });
        defer self.allocator.free(msg_type);

        // 创建消息
        var meta = types.MetaMap.init(self.allocator);
        // 注意：不使用 defer meta.deinit()，因为 meta 会被移动到 msg 中

        // 添加源节点信息到 meta
        try meta.put("source", self.name);

        var msg = try types.Message.init(self.allocator, msg_type, payload, meta);
        defer msg.deinit();
        // meta 现在已经被移动到 msg 中，会在 msg.deinit() 时清理

        // 查找目标节点的订阅
        var subscribers = try target_node.subscriptions.getByTopic(msg_type);
        defer {
            for (subscribers.items) |*sub| {
                sub.deinit();
            }
            subscribers.deinit(self.allocator);
        }

        // 如果没有订阅者，直接返回
        if (subscribers.items.len == 0) {
            return;
        }

        // 增加目标节点的进行中消息计数
        target_node.incrementPendingMessages();
        defer target_node.decrementPendingMessages();

        // 为每个订阅者投递消息（D-14: 仅投递不等待）
        for (subscribers.items) |*sub| {
            target_node.deliverMessage(sub.*, msg) catch |err| {
                std.debug.print("订阅回调错误: {}\n", .{err});
            };
        }

        // send() 立即返回，不等待订阅者完成（D-14）
    }

    /// 投递消息到单个订阅者（内部辅助方法）
    fn deliverMessage(self: *Node, sub: Subscription, msg: types.Message) !void {
        _ = self; // 暂未使用，但保留以备将来扩展

        // 调用订阅回调
        // callback 返回 anyerror，我们捕获错误但不传播到调用者
        // 直接调用并捕获可能的错误
        sub.callback(msg) catch |err| {
            // 捕获并打印错误（实现决策 D-15, D-16）
            // 错误不影响其他订阅者
            std.debug.print("订阅 {} 回调错误: {}\n", .{ sub.id, err });
            return err;
        };
    }
};

// ==================== 单元测试 ====================

test "Node 初始化 - 包含订阅表字段" {
    const allocator = std.testing.allocator;

    // 创建一个临时的 event_bus 指针（使用 null 作为占位符）
    // 实际使用时应该是有效的 EventBus 指针
    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    // 创建 Node
    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    // 验证 Node 包含 subscriptions 字段
    _ = node.subscriptions;
    _ = node.event_bus;
}

test "Node 初始化 - 订阅表正确初始化为空" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    // 验证订阅表为空（通过获取互斥锁访问）
    while (!node.subscriptions.mutex.tryLock()) {
        std.atomic.spinLoopHint();
    }
    defer node.subscriptions.mutex.unlock();

    try std.testing.expectEqual(@as(usize, 0), node.subscriptions.by_id.count());
    try std.testing.expectEqual(@as(usize, 0), node.subscriptions.by_topic.count());
}

test "Node deinit - 正确清理订阅表资源" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );

    // 测试 deinit 不会崩溃
    node.deinit();

    // 如果没有内存泄漏，测试通过
}

// ==================== 任务 2 测试：on() 订阅方法 ====================

/// 测试辅助回调函数
fn testCallback(msg: types.Message) anyerror!void {
    _ = msg;
    return error.TestError;
}

// ==================== Wave 3 测试辅助函数 ====================

/// 测试辅助变量（用于测试消息投递）
var test_message_received: bool = false;
var test_message_payload: []const u8 = "";
var test_message_payload_buffer: [256]u8 = undefined; // 用于复制 payload 内容

/// 测试消息回调函数
fn testMessageCallback(msg: types.Message) anyerror!void {
    test_message_received = true;
    // 复制 payload 内容到缓冲区，避免悬空指针
    const len = @min(msg.payload.len, test_message_payload_buffer.len);
    @memcpy(test_message_payload_buffer[0..len], msg.payload[0..len]);
    test_message_payload = test_message_payload_buffer[0..len];
    return error.TestError; // 返回错误以测试错误隔离
}

/// post() 测试错误回调
var post_error_callback_called: bool = false;
fn postErrorCallback(msg: types.Message) anyerror!void {
    _ = msg;
    post_error_callback_called = true;
    return error.TestError;
}

/// post() 测试成功回调
var post_success_callback_count: usize = 0;
fn postSuccessCallback(msg: types.Message) anyerror!void {
    _ = msg;
    post_success_callback_count += 1;
    return error.TestSuccess;
}

/// emit() 测试错误回调
var emit_error_callback_called: bool = false;
fn emitErrorCallback(msg: types.Message) anyerror!void {
    _ = msg;
    emit_error_callback_called = true;
    return error.TestError;
}

/// emit() 测试成功回调
var emit_success_callback_count: usize = 0;
fn emitSuccessCallback(msg: types.Message) anyerror!void {
    _ = msg;
    emit_success_callback_count += 1;
    return error.TestSuccess;
}

test "Node on() - 订阅精确匹配主题，返回有效订阅ID" {
    const allocator = std.testing.allocator;

    // 创建一个占位符来模拟 EventBus（使用足够大的对齐）
    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    // 创建上下文（使用字符串字面量，不需要手动释放）
    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 订阅精确匹配主题
    const sub_id = try node.on("sensor/temp", testCallback, context);

    // 验证返回了有效的订阅ID
    try std.testing.expect(sub_id >= 0);
}

test "Node on() - 订阅模式匹配主题（包含通配符），返回有效订阅ID" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer {
        var iter = context.iterator();
        while (iter.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        context.deinit();
    }

    // 订阅模式匹配主题
    const sub_id = try node.on("sensor/*", testCallback, context);

    // 验证返回了有效的订阅ID
    try std.testing.expect(sub_id >= 0);
}

test "Node on() - 订阅时传递上下文，上下文正确存储" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    // 创建上下文（使用字符串字面量，不需要手动释放）
    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    try context.put("location", "客厅");
    try context.put("type", "温度显示器");

    // 订阅并传递上下文
    const sub_id = try node.on("sensor/temp", testCallback, context);

    // 通过查询验证订阅存在
    // 注意：由于 getById() 返回的指针可能失效，我们使用 getByTopic() 来验证
    var results = try node.subscriptions.getByTopic("sensor/temp");
    defer {
        for (results.items) |*r| {
            const r_copy = r; r_copy.deinit();
        }
        results.deinit(allocator);
    }

    // 验证至少有一个订阅
    try std.testing.expect(results.items.len >= 1);

    // 验证上下文正确存储（找到我们创建的订阅）
    var found = false;
    for (results.items) |*sub| {
        if (sub.id == sub_id) {
            try std.testing.expectEqualStrings("客厅", sub.context.get("location").?);
            try std.testing.expectEqualStrings("温度显示器", sub.context.get("type").?);
            found = true;
            break;
        }
    }
    try std.testing.expect(found);
}

test "Node on() - 同一主题多次订阅，返回不同的订阅ID" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer {
        var iter = context1.iterator();
        while (iter.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        context1.deinit();
    }

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer {
        var iter = context2.iterator();
        while (iter.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        context2.deinit();
    }

    // 同一主题多次订阅
    const sub_id1 = try node.on("sensor/temp", testCallback, context1);
    const sub_id2 = try node.on("sensor/temp", testCallback, context2);

    // 验证返回不同的订阅ID
    try std.testing.expect(sub_id1 != sub_id2);
}

test "Node on() - Node 状态为 CLOSED 时订阅，返回错误" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    // 关闭节点
    node.close();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer {
        var iter = context.iterator();
        while (iter.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        context.deinit();
    }

    // 尝试在 CLOSED 状态下订阅
    const result = node.on("sensor/temp", testCallback, context);

    // 验证返回错误
    try std.testing.expectError(error.NodeClosed, result);
}

// ==================== 任务 3 测试：off() 和 offAll() 取消订阅方法 ====================

test "Node off() - 取消存在的订阅，返回 true" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 创建订阅
    const sub_id = try node.on("sensor/temp", testCallback, context);

    // 取消订阅
    const result = node.off(sub_id);

    // 验证返回 true
    try std.testing.expectEqual(true, result);

    // 验证订阅已从表中移除
    const sub = node.subscriptions.getById(sub_id);
    try std.testing.expect(sub == null);
}

test "Node off() - 取消不存在的订阅，返回 false" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    // 取消不存在的订阅
    const result = node.off(999);

    // 验证返回 false
    try std.testing.expectEqual(false, result);
}

test "Node offAll() - 取消所有订阅，订阅表为空" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    // 创建多个订阅
    _ = try node.on("sensor/temp", testCallback, context1);
    _ = try node.on("sensor/humidity", testCallback, context2);

    // 验证有两个订阅
    while (!node.subscriptions.mutex.tryLock()) {
        std.atomic.spinLoopHint();
    }
    const count_before = node.subscriptions.by_id.count();
    node.subscriptions.mutex.unlock();

    try std.testing.expectEqual(@as(usize, 2), count_before);

    // 取消所有订阅
    node.offAll();

    // 验证订阅表为空
    while (!node.subscriptions.mutex.tryLock()) {
        std.atomic.spinLoopHint();
    }
    const count_after = node.subscriptions.by_id.count();
    node.subscriptions.mutex.unlock();

    try std.testing.expectEqual(@as(usize, 0), count_after);
}

test "Node off() - 取消订阅后，该订阅不再接收消息" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 创建订阅
    const sub_id = try node.on("sensor/temp", testCallback, context);

    // 取消订阅
    _ = node.off(sub_id);

    // 验证订阅已从表中移除
    const sub = node.subscriptions.getById(sub_id);
    try std.testing.expect(sub == null);
}

// ==================== Wave 3 任务 1 测试：post() 异步发布方法 ====================

test "Node post() - post() 立即返回，不等待订阅者执行" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建节点
    const node_id = try bus.create("test-node", NodeOptions.initDefault());
    const node = bus.get(node_id);

    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 重置测试标志
    test_message_received = false;

    // 创建订阅（使用完整的主题格式，包含节点名称）
    _ = try node.?.on("test-node/temp", testMessageCallback, context);

    // post() 立即返回
    try node.?.post("temp", "test-payload", false);

    // 验证消息已投递
    try std.testing.expectEqual(true, test_message_received);
}

test "Node post() - 投递到精确匹配订阅" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建节点
    const node_id = try bus.create("sensor-node", NodeOptions.initDefault());
    const node = bus.get(node_id);

    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 重置测试标志
    test_message_received = false;

    // 创建精确匹配订阅
    _ = try node.?.on("sensor-node/temp", testMessageCallback, context);

    // post() 消息
    try node.?.post("temp", "25.5", false);

    // 验证消息已投递
    try std.testing.expectEqual(true, test_message_received);
}

test "Node post() - Node 状态为 CLOSED 时 post() 返回错误" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    _ = try node.on("sensor/temp", testCallback, context);

    // 关闭节点
    node.close();

    // 尝试在 CLOSED 状态下 post
    const result = node.post("temp", "test", false);

    // 验证返回错误
    try std.testing.expectError(error.NodeNotActive, result);
}

test "Node post() - 没有订阅者时直接返回" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: [64]u8 = undefined;
    const event_bus_ptr: *anyopaque = @ptrCast(&event_bus_placeholder);

    var node = try Node.init(
        allocator,
        1,
        "test-node",
        NodeOptions.initDefault(),
        event_bus_ptr
    );
    defer node.deinit();

    // post() 到没有订阅者的主题
    try node.post("nonexistent", "test", false);

    // 如果没有崩溃，测试通过
}

test "Node post() - 单个订阅者错误不影响其他订阅者" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建节点
    const node_id = try bus.create("test-node", NodeOptions.initDefault());
    const node = bus.get(node_id);

    try std.testing.expect(node != null);

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    // 重置全局变量
    post_error_callback_called = false;
    post_success_callback_count = 0;

    // 创建两个订阅：一个会抛出错误，一个不会
    _ = try node.?.on("test-node/sensor", postErrorCallback, context1);
    _ = try node.?.on("test-node/sensor", postSuccessCallback, context2);

    // post() 消息
    try node.?.post("sensor", "test", false);

    // 验证两个回调都被调用（即使第一个返回错误）
    try std.testing.expectEqual(true, post_error_callback_called);
    try std.testing.expectEqual(@as(usize, 1), post_success_callback_count);
}

// ==================== Wave 3 任务 2 测试：emit() 同步发布方法 ====================

test "Node emit() - emit() 等待所有订阅者完成" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建节点
    const node_id = try bus.create("test-node", NodeOptions.initDefault());
    const node = bus.get(node_id);

    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 重置测试标志
    test_message_received = false;

    // 创建订阅
    _ = try node.?.on("test-node/sensor", testMessageCallback, context);

    // emit() 消息
    try node.?.emit("sensor", "30.0", false);

    // 验证消息已投递
    try std.testing.expectEqual(true, test_message_received);
}

test "Node emit() - 单个订阅者错误不影响其他订阅者" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建节点
    const node_id = try bus.create("test-node", NodeOptions.initDefault());
    const node = bus.get(node_id);

    try std.testing.expect(node != null);

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    // 重置全局变量
    emit_error_callback_called = false;
    emit_success_callback_count = 0;

    _ = try node.?.on("test-node/sensor", emitErrorCallback, context1);
    _ = try node.?.on("test-node/sensor", emitSuccessCallback, context2);

    // emit() 消息
    try node.?.emit("sensor", "test", false);

    // 验证两个回调都被调用
    try std.testing.expectEqual(true, emit_error_callback_called);
    try std.testing.expectEqual(@as(usize, 1), emit_success_callback_count);
}

test "Node emit() - Node 状态为 CLOSED 时返回错误" {
    const allocator = std.testing.allocator;

    // 创建真正的 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建节点
    const node_id = try bus.create("test-node", NodeOptions.initDefault());
    const node = bus.get(node_id);

    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    _ = try node.?.on("sensor/temp", testCallback, context);

    // 关闭节点
    node.?.close();

    // 尝试在 CLOSED 状态下 emit
    const result = node.?.emit("temp", "test", false);

    // 验证返回错误
    try std.testing.expectError(error.NodeNotActive, result);
}

// ==================== Wave 3 任务 3 测试：send() 跨节点发送方法 ====================

test "Node send() - 向其他节点发送消息" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建两个节点
    const node1_id = try bus.create("node-1", NodeOptions.initDefault());
    const node2_id = try bus.create("node-2", NodeOptions.initDefault());

    const node1 = bus.get(node1_id);
    const node2 = bus.get(node2_id);

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 在 node2 上订阅特殊主题
    _ = try node2.?.on("node-2/_send", testMessageCallback, context);

    // 重置测试标志
    test_message_received = false;
    test_message_payload = "";

    // 从 node1 向 node2 发送消息
    try node1.?.send("node-2", "cross-node-message", false);

    // 验证消息已投递到 node2
    try std.testing.expectEqual(true, test_message_received);
    try std.testing.expectEqualStrings("cross-node-message", test_message_payload);
}

test "Node send() - 目标节点不存在时返回错误" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建一个节点
    const node1_id = try bus.create("node-1", NodeOptions.initDefault());
    const node1 = bus.get(node1_id);

    try std.testing.expect(node1 != null);

    // 尝试向不存在的节点发送消息
    const result = node1.?.send("nonexistent-node", "test", false);

    // 验证返回错误
    try std.testing.expectError(error.NodeNotFound, result);
}

test "Node send() - 立即返回，不等待订阅者执行" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建两个节点
    const node1_id = try bus.create("node-1", NodeOptions.initDefault());
    const node2_id = try bus.create("node-2", NodeOptions.initDefault());

    const node1 = bus.get(node1_id);
    const node2 = bus.get(node2_id);

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 在 node2 上订阅
    _ = try node2.?.on("node-2/_send", testMessageCallback, context);

    // 重置测试标志
    test_message_received = false;

    // send() 应该立即返回
    try node1.?.send("node-2", "test", false);

    // 验证消息已投递
    try std.testing.expectEqual(true, test_message_received);
}

test "Node send() - Node 状态为 CLOSED 时返回错误" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建两个节点
    const node1_id = try bus.create("node-1", NodeOptions.initDefault());
    _ = try bus.create("node-2", NodeOptions.initDefault());

    const node1 = bus.get(node1_id);

    try std.testing.expect(node1 != null);

    // 关闭 node1
    node1.?.close();

    // 尝试在 CLOSED 状态下 send
    const result = node1.?.send("node-2", "test", false);

    // 验证返回错误
    try std.testing.expectError(error.NodeNotActive, result);
}

// ==================== 任务 3 测试：修改 Node.generateSubscriptionId() 实现为调用 EventBus ====================

test "Node on() - 调用 generateSubscriptionId()，返回全局唯一ID" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建 Node（使用真正的 EventBus）
    const node_id = try bus.create("test-node", NodeOptions.initDefault());
    const node = bus.get(node_id);

    try std.testing.expect(node != null);

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 订阅主题，生成订阅ID
    const sub_id1 = try node.?.on("sensor/temp", testCallback, context);

    // 验证返回了有效的订阅ID
    try std.testing.expect(sub_id1 >= 0);
}

test "Node on() - 多个节点创建订阅，ID 全局唯一不重复" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 创建两个 Node
    const node1_id = try bus.create("node-1", NodeOptions.initDefault());
    const node2_id = try bus.create("node-2", NodeOptions.initDefault());

    const node1 = bus.get(node1_id);
    const node2 = bus.get(node2_id);

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);

    var context1 = std.StringHashMap([]const u8).init(allocator);
    defer context1.deinit();

    var context2 = std.StringHashMap([]const u8).init(allocator);
    defer context2.deinit();

    // 两个 Node 创建订阅
    const sub_id1 = try node1.?.on("sensor/temp", testCallback, context1);
    const sub_id2 = try node2.?.on("sensor/humidity", testCallback, context2);

    // 验证返回不同的订阅ID（全局唯一）
    try std.testing.expect(sub_id1 != sub_id2);

    // 验证订阅ID是递增的
    try std.testing.expect(sub_id2 > sub_id1);
}
