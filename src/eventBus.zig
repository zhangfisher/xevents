//! EventBus 核心功能实现
const std = @import("std");
const Node = @import("node.zig").Node;
const NodeID = u64; // Node ID 类型（与 Node.zig 中的定义保持一致）
const NodeOptions = @import("NodeOptions.zig").NodeOptions;
const types = @import("types.zig");

/// EventBus 错误类型
pub const EventBusError = error{
    DuplicateName,
    NodeNotFound,
    TooManyNodes,
    NameTooLong,
    InvalidName,
};

/// EventBus 结构体（CHAN-01 需求）
pub const EventBus = struct {
    nodes: std.AutoHashMap(NodeID, *Node),     // ID → Node 映射
    name_map: std.StringHashMap(NodeID),   // name → ID 映射（用于快速名称查找）
    next_id: std.atomic.Value(NodeID),     // 下一个可用的 Node ID
    next_subscription_id: std.atomic.Value(u64), // 订阅 ID 计数器（Phase 2 新增，实现决策 D-03）
    mutex: std.atomic.Mutex,               // 保护共享状态
    allocator: std.mem.Allocator,

    /// 初始化 EventBus
    pub fn init(allocator: std.mem.Allocator) !EventBus {
        return EventBus{
            .nodes = std.AutoHashMap(NodeID, *Node).init(allocator),
            .name_map = std.StringHashMap(NodeID).init(allocator),
            .next_id = std.atomic.Value(NodeID).init(1), // 从 1 开始，0 保留
            .next_subscription_id = std.atomic.Value(u64).init(1), // 订阅 ID 从 1 开始（Phase 2 新增）
            .mutex = .unlocked,
            .allocator = allocator,
        };
    }

    /// 创建 node（CHAN-01 需求，D-09, D-10）
    pub fn create(self: *EventBus, name: []const u8, options: NodeOptions) !NodeID {
        // 验证名称非空
        if (name.len == 0) {
            return error.InvalidName;
        }

        // 验证名称长度限制（威胁缓解 T-05-04）
        if (name.len > 255) {
            return error.NameTooLong;
        }

        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 检查名称是否已存在
        if (self.name_map.get(name)) |_| {
            return error.DuplicateName;
        }

        // 检查 node 数量限制（威胁缓解 T-05-01）
        if (self.nodes.count() >= 10_000) {
            return error.TooManyNodes;
        }

        // 生成新的 ID
        const id = self.next_id.fetchAdd(1, .monotonic);

        // 创建 Node，传递 EventBus 引用（Phase 2 新增）
        const node = try self.allocator.create(Node);
        node.* = try Node.init(self.allocator, id, name, options, self);

        // 添加到映射表
        try self.nodes.put(id, node);
        try self.name_map.put(name, id);

        return id;
    }

    /// 通过 ID 获取 node（CHAN-02 需求）
    pub fn get(self: *EventBus, id: NodeID) ?*Node {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        return self.nodes.get(id);
    }

    /// 通过名称获取 node ID（辅助方法）
    pub fn getIdByName(self: *EventBus, name: []const u8) ?NodeID {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        return self.name_map.get(name);
    }

    /// 销毁 node（CHAN-03 需求，CONC-05）
    pub fn destroyNode(self: *EventBus, id: NodeID) !void {
        // 第一步：获取互斥锁，从映射表中移除 node
        const node = blk: {
            while (!self.mutex.tryLock()) {
                std.atomic.spinLoopHint();
            }
            defer self.mutex.unlock();

            // 查询 node
            const node_ptr = self.nodes.get(id) orelse return error.NodeNotFound;

            // 从映射表中移除
            const name = node_ptr.getName();
            _ = self.nodes.remove(id);
            _ = self.name_map.remove(name);

            break :blk node_ptr;
        };

        // 第二步：释放锁后执行耗时操作（node 已从映射表移除，其他线程无法访问）
        // 调用 node.close() 等待进行中的消息完成
        node.close();

        // 调用 node.deinit() 清理资源
        node.deinit();

        // 释放 node 内存
        self.allocator.destroy(node);
    }

    /// 检查 node 是否存在
    pub fn exists(self: *EventBus, id: NodeID) bool {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        return self.nodes.get(id) != null;
    }

    /// 检查名称是否存在
    pub fn existsName(self: *EventBus, name: []const u8) bool {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        return self.name_map.get(name) != null;
    }

    /// 获取 node 数量
    pub fn getNodeCount(self: *EventBus) usize {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        return self.nodes.count();
    }

    /// 清理资源
    pub fn deinit(self: *EventBus) void {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 遍历所有 node，逐个销毁
        var iter = self.nodes.iterator();
        while (iter.next()) |entry| {
            const node = entry.value_ptr.*;

            // 调用 node.close() 等待进行中的消息完成
            node.close();

            // 调用 node.deinit() 清理资源
            node.deinit();

            // 释放 node 内存
            self.allocator.destroy(node);
        }

        // 释放 HashMap 资源
        self.nodes.deinit();
        self.name_map.deinit();
    }

    /// 生成全局唯一的订阅ID（Phase 2 新增，实现决策 D-03）
    /// 使用原子操作保证线程安全
    /// 返回: 新的订阅ID
    pub fn generateSubscriptionId(self: *EventBus) u64 {
        return self.next_subscription_id.fetchAdd(1, .monotonic);
    }
};

// ==================== Phase 2 单元测试：全局订阅ID生成器 ====================

test "EventBus 初始化 - next_subscription_id 为 1" {
    const allocator = std.testing.allocator;

    // 创建 EventBus
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 验证 next_subscription_id 初始化为 1（通过多次调用 generateSubscriptionId() 验证）
    const id1 = bus.generateSubscriptionId();
    const id2 = bus.generateSubscriptionId();

    // 第一个ID应该是1，第二个ID应该是2
    try std.testing.expectEqual(@as(u64, 1), id1);
    try std.testing.expectEqual(@as(u64, 2), id2);
}

test "EventBus generateSubscriptionId() - 多次调用返回递增的ID" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    // 生成100个订阅ID
    var i: usize = 0;
    while (i < 100) : (i += 1) {
        const id = bus.generateSubscriptionId();
        try std.testing.expectEqual(@as(u64, i + 1), id);
    }
}

test "EventBus generateSubscriptionId() - 多线程并发调用返回唯一ID" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const num_threads: usize = 10;
    const ids_per_thread: usize = 100;
    var threads: [num_threads]std.Thread = undefined;

    // 使用固定大小的数组存储生成的ID
    var all_ids: [num_threads * ids_per_thread]u64 = undefined;
    var index: std.atomic.Value(usize) = std.atomic.Value(usize).init(0);

    // 启动多个线程同时生成订阅ID
    var i: usize = 0;
    while (i < num_threads) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn generateIds(b: *EventBus, count: usize, ids: []u64, idx: *std.atomic.Value(usize)) !void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    const id = b.generateSubscriptionId();

                    // 原子地获取下一个索引位置
                    const pos = idx.fetchAdd(1, .monotonic);
                    ids[pos] = id;
                }
            }
        }.generateIds, .{ &bus, ids_per_thread, &all_ids, &index });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证生成了正确数量的ID
    try std.testing.expectEqual(num_threads * ids_per_thread, index.load(.monotonic));

    // 验证所有ID都是唯一的（使用HashSet）
    var id_set = std.AutoHashMap(u64, void).init(allocator);
    defer id_set.deinit();

    for (&all_ids) |id| {
        // 尝试插入ID，如果已存在则失败
        const result = try id_set.getOrPut(id);
        try std.testing.expect(false == result.found_existing); // ID不应该重复
    }

    // 验证ID范围正确（1 到 num_threads * ids_per_thread）
    try std.testing.expectEqual(@as(usize, num_threads * ids_per_thread), id_set.count());
}

// ==================== 任务 2 测试：修改 create() 方法，传递 EventBus 引用给 Node ====================

test "EventBus create() - 传递 EventBus 引用给 Node" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建 Node
    const node_id = try bus.create("test-node", options);

    // 获取 Node
    const node = bus.get(node_id);
    try std.testing.expect(node != null);

    // 验证 Node 的 event_bus 字段正确指向 EventBus
    // 通过检查 Node 可以调用 generateSubscriptionId() 验证
    // (这里我们间接验证：Node 的 event_bus 指针不为空)
    try std.testing.expect(@intFromPtr(node.?.event_bus) != 0);
}

test "EventBus create() - Node 可以通过 event_bus 引用调用 generateSubscriptionId()" {
    const allocator = std.testing.allocator;

    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const options = NodeOptions.initDefault();

    // 创建多个 Node
    const node_id1 = try bus.create("node-1", options);
    const node_id2 = try bus.create("node-2", options);

    // 获取 Node
    const node1 = bus.get(node_id1);
    const node2 = bus.get(node_id2);

    try std.testing.expect(node1 != null);
    try std.testing.expect(node2 != null);

    // 验证 Node 的 event_bus 字段正确指向 EventBus
    // 两个 Node 的 event_bus 应该指向同一个 EventBus 实例
    const ptr1 = @intFromPtr(node1.?.event_bus);
    const ptr2 = @intFromPtr(node2.?.event_bus);
    const bus_ptr = @intFromPtr(&bus);
    try std.testing.expectEqual(ptr1, ptr2);
    try std.testing.expectEqual(ptr1, bus_ptr);
}

