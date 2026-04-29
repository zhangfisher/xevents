//! Node 基础结构体实现
const std = @import("std");
const types = @import("types.zig");
const NodeState = types.NodeState;
const NodeOptions = @import("NodeOptions.zig").NodeOptions;
const MessageBuffer = @import("MessageBuffer.zig").MessageBuffer;

// Phase 2 新增导入
const Subscription = @import("Subscription.zig").Subscription;
const NodeSubscriptionTable = @import("SubscriptionTable.zig").NodeSubscriptionTable;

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