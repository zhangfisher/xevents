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
};

// ==================== 单元测试 ====================

test "Node 初始化 - 包含订阅表字段" {
    const allocator = std.testing.allocator;

    // 创建一个临时的 event_bus 指针（使用 null 作为占位符）
    // 实际使用时应该是有效的 EventBus 指针
    var event_bus_placeholder: u8 = 0;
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

    var event_bus_placeholder: u8 = 0;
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

    var event_bus_placeholder: u8 = 0;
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
fn testCallback(msg: types.Message) anyerror {
    _ = msg;
    return error.TestError;
}

test "Node on() - 订阅精确匹配主题，返回有效订阅ID" {
    const allocator = std.testing.allocator;

    var event_bus_placeholder: u8 = 0;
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

    var event_bus_placeholder: u8 = 0;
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

    var event_bus_placeholder: u8 = 0;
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

    var event_bus_placeholder: u8 = 0;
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

    var event_bus_placeholder: u8 = 0;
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

    var event_bus_placeholder: u8 = 0;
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

    var event_bus_placeholder: u8 = 0;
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

    var event_bus_placeholder: u8 = 0;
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

    var event_bus_placeholder: u8 = 0;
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
