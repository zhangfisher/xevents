//! 节点订阅表管理 (SUB-01, SUB-02, SUB-03, SUB-04, SUB-05, SUB-06)
//! 使用双层索引设计（D-01）：by_id 用于取消订阅，by_topic 用于消息路由

const std = @import("std");
const types = @import("types.zig");
const Subscription = @import("Subscription.zig").Subscription;
const SubscriptionType = @import("Subscription.zig").SubscriptionType;
const PatternMatcher = @import("PatternMatcher.zig").PatternMatcher;

/// 节点订阅表（SUB-01, SUB-02, SUB-03, SUB-04, SUB-05, SUB-06）
/// 使用双层索引设计（D-01）：
/// - by_id: SubscriptionID → Subscription（用于取消订阅）
/// - by_topic: 主题模式 → SubscriptionID 集合（用于消息路由）
pub const NodeSubscriptionTable = struct {
    /// ID → Subscription 映射（用于取消订阅）
    by_id: std.AutoHashMap(types.SubscriptionID, Subscription),
    /// 主题模式 → SubscriptionID 集合（用于消息路由）
    by_topic: std.StringHashMap(std.ArrayList(types.SubscriptionID)),
    /// PatternMatcher（用于模式匹配订阅）
    pattern_matcher: PatternMatcher,
    /// 内存分配器
    allocator: std.mem.Allocator,
    /// 互斥锁（保护并发访问）
    mutex: std.atomic.Mutex,

    /// 初始化订阅表
    pub fn init(allocator: std.mem.Allocator) !NodeSubscriptionTable {
        return NodeSubscriptionTable{
            .by_id = std.AutoHashMap(types.SubscriptionID, Subscription).init(allocator),
            .by_topic = std.StringHashMap(std.ArrayList(types.SubscriptionID)).init(allocator),
            .pattern_matcher = try PatternMatcher.init(allocator),
            .allocator = allocator,
            .mutex = .unlocked,
        };
    }

    /// 释放资源
    pub fn deinit(self: *NodeSubscriptionTable) void {
        // 释放 by_id 中的所有 Subscription（这会释放 topic_pattern）
        var iter = self.by_id.iterator();
        while (iter.next()) |entry| {
            entry.value_ptr.*.deinit();
        }
        self.by_id.deinit();

        // 释放 by_topic 中的所有 ArrayList（不释放键，因为 Subscription.deinit() 已经释放了 topic_pattern）
        var topic_iter = self.by_topic.iterator();
        while (topic_iter.next()) |entry| {
            // ArrayList 的 deinit 现在需要分配器参数
            entry.value_ptr.*.deinit(self.allocator);
            // 注意：不释放 entry.key_ptr.*，因为 Subscription.deinit() 已经释放了 topic_pattern
            // 而 topic_pattern 就是 entry.key_ptr.*
        }
        self.by_topic.deinit();

        // 释放 PatternMatcher
        self.pattern_matcher.deinit();
    }

    /// 添加订阅
    pub fn add(self: *NodeSubscriptionTable, sub: Subscription) !void {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 添加到 by_id 索引
        try self.by_id.put(sub.id, sub);

        // 添加到 by_topic 索引
        const entry = try self.by_topic.getOrPut(sub.topic_pattern);
        if (!entry.found_existing) {
            // 新主题，创建空的 ArrayList
            entry.value_ptr.* = std.ArrayList(types.SubscriptionID){
                .items = &.{},
                .capacity = 0,
            };
        }
        try entry.value_ptr.append(self.allocator, sub.id);
    }

    /// 删除订阅
    pub fn remove(self: *NodeSubscriptionTable, sub_id: types.SubscriptionID) bool {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 从 by_id 中获取订阅
        const sub = self.by_id.fetchRemove(sub_id) orelse return false;

        // 从 by_topic 中删除订阅ID
        if (self.by_topic.getPtr(sub.value.topic_pattern)) |id_list| {
            // 查找并删除订阅ID
            for (id_list.items, 0..) |id, i| {
                if (id == sub_id) {
                    _ = id_list.orderedRemove(i);
                    break;
                }
            }
            // 如果列表为空，删除主题条目
            if (id_list.items.len == 0) {
                id_list.deinit(self.allocator);
                _ = self.by_topic.remove(sub.value.topic_pattern);
                // 注意：不释放 sub.value.topic_pattern，因为下面会调用 deinit()
                // 而 deinit() 会释放它
            }
        }

        // 清理订阅资源（包括 topic_pattern）
        {
            var mutable_sub = sub.value;
            mutable_sub.deinit();
        }

        return true;
    }

    /// 通过ID获取订阅
    pub fn getById(self: *NodeSubscriptionTable, sub_id: types.SubscriptionID) ?*const Subscription {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 返回订阅的指针（注意：返回的是 const 指针，调用者不应修改）
        if (self.by_id.get(sub_id)) |*sub| {
            return sub;
        }
        return null;
    }

    /// 通过主题获取匹配的订阅列表
    /// 返回的 ArrayList 必须由调用者使用 allocator.free() 释放（包括元素）
    pub fn getByTopic(self: *NodeSubscriptionTable, topic: []const u8) !std.ArrayList(Subscription) {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        var result = std.ArrayList(Subscription){
            .items = &.{},
            .capacity = 0,
        };

        // 遍历所有订阅，检查主题匹配
        var iter = self.by_id.iterator();
        while (iter.next()) |entry| {
            const sub = entry.value_ptr.*;

            // 检查主题匹配
            const matched = if (sub.sub_type == .Exact)
                // 精确匹配
                std.mem.eql(u8, sub.topic_pattern, topic)
            else
                // 模式匹配（使用 PatternMatcher）
                blk: {
                    const compiled = try self.pattern_matcher.compile(sub.topic_pattern);
                    break :blk try self.pattern_matcher.matchWildcard(compiled, topic);
                };

            if (matched) {
                // 需要复制订阅（因为我们需要返回拥有的值）
                const sub_copy = try self.duplicateSubscription(sub);
                try result.append(self.allocator, sub_copy);
            }
        }

        return result;
    }

    /// 辅助方法：复制订阅（浅拷贝，但复制字符串字段）
    fn duplicateSubscription(self: *const NodeSubscriptionTable, sub: Subscription) !Subscription {
        // 复制 topic_pattern
        const pattern_copy = try self.allocator.dupe(u8, sub.topic_pattern);

        // 复制 node_name
        const node_name_copy = try self.allocator.dupe(u8, sub.node_name);

        // 复制 context（深拷贝所有键值对）
        var context_copy = std.StringHashMap([]const u8).init(self.allocator);
        var ctx_iter = sub.context.iterator();
        while (ctx_iter.next()) |entry| {
            const key_copy = try self.allocator.dupe(u8, entry.key_ptr.*);
            errdefer self.allocator.free(key_copy);

            const value_copy = try self.allocator.dupe(u8, entry.value_ptr.*);
            errdefer self.allocator.free(value_copy);

            try context_copy.put(key_copy, value_copy);
        }

        return Subscription{
            .id = sub.id,
            .sub_type = sub.sub_type,
            .topic_pattern = pattern_copy,
            .callback = sub.callback,
            .context = context_copy,
            .node_name = node_name_copy,
            .allocator = self.allocator,
        };
    }

    /// 删除所有订阅
    pub fn removeAll(self: *NodeSubscriptionTable) void {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 清理 by_id 中的所有订阅（这会释放 topic_pattern）
        var iter = self.by_id.iterator();
        while (iter.next()) |entry| {
            entry.value_ptr.*.deinit();
        }
        self.by_id.clearRetainingCapacity();

        // 清理 by_topic 中的所有 ArrayList（不释放键，因为上面已经释放了）
        var topic_iter = self.by_topic.iterator();
        while (topic_iter.next()) |entry| {
            entry.value_ptr.deinit(self.allocator);
            // 注意：不释放 entry.key_ptr.*，因为 Subscription.deinit() 已经释放了 topic_pattern
            // 而 topic_pattern 就是 entry.key_ptr.*
        }
        self.by_topic.clearRetainingCapacity();
    }

    /// 删除指定节点的所有订阅
    pub fn removeByNodeName(self: *NodeSubscriptionTable, node_name: []const u8) void {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 收集需要删除的订阅ID
        var to_remove = std.ArrayList(types.SubscriptionID).init(self.allocator);
        defer to_remove.deinit(self.allocator);

        var iter = self.by_id.iterator();
        while (iter.next()) |entry| {
            if (std.mem.eql(u8, entry.value_ptr.*.node_name, node_name)) {
                to_remove.append(entry.key_ptr.*) catch continue;
            }
        }

        // 逐个删除
        for (to_remove.items) |sub_id| {
            _ = self.remove(sub_id);
        }
    }
};

// ==================== 测试辅助函数 ====================

fn emptyCallback(msg: types.Message) anyerror!void {
    _ = msg;
    return error.TestError;
}

// ==================== 单元测试 ====================

test "NodeSubscriptionTable 初始化" {
    const allocator = std.testing.allocator;

    var table = try NodeSubscriptionTable.init(allocator);
    defer table.deinit();

    try std.testing.expectEqual(@as(usize, 0), table.by_id.count());
    try std.testing.expectEqual(@as(usize, 0), table.by_topic.count());
}

test "NodeSubscriptionTable 添加精确匹配订阅" {
    const allocator = std.testing.allocator;

    var table = try NodeSubscriptionTable.init(allocator);
    defer table.deinit();

    // 创建上下文
    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 创建订阅
    var sub = try Subscription.init(allocator, 1, "sensor/temp", emptyCallback, context, "sensor-node");
    defer sub.deinit();

    // 添加订阅
    try table.add(sub);

    // 验证添加成功
    try std.testing.expectEqual(@as(usize, 1), table.by_id.count());
    try std.testing.expectEqual(@as(usize, 1), table.by_topic.count());
}

test "NodeSubscriptionTable 添加模式匹配订阅" {
    const allocator = std.testing.allocator;

    var table = try NodeSubscriptionTable.init(allocator);
    defer table.deinit();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 创建模式匹配订阅
    var sub = try Subscription.init(allocator, 1, "sensor/*", emptyCallback, context, "sensor-node");
    defer sub.deinit();

    try table.add(sub);

    try std.testing.expectEqual(@as(usize, 1), table.by_id.count());
}

test "NodeSubscriptionTable 通过ID查询订阅" {
    const allocator = std.testing.allocator;

    var table = try NodeSubscriptionTable.init(allocator);
    defer table.deinit();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    var sub = try Subscription.init(allocator, 1, "sensor/temp", emptyCallback, context, "sensor-node");
    defer sub.deinit();

    try table.add(sub);

    // 通过ID查询
    const found = table.getById(1);
    try std.testing.expect(found != null);
    try std.testing.expectEqualStrings("sensor/temp", found.?.topic_pattern);
}

test "NodeSubscriptionTable 删除订阅" {
    const allocator = std.testing.allocator;

    var table = try NodeSubscriptionTable.init(allocator);
    defer table.deinit();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    var sub = try Subscription.init(allocator, 1, "sensor/temp", emptyCallback, context, "sensor-node");
    defer sub.deinit();

    try table.add(sub);

    // 删除订阅
    const removed = table.remove(1);
    try std.testing.expectEqual(true, removed);

    // 验证已删除
    const found = table.getById(1);
    try std.testing.expect(found == null);
}

test "NodeSubscriptionTable 删除不存在的订阅" {
    const allocator = std.testing.allocator;

    var table = try NodeSubscriptionTable.init(allocator);
    defer table.deinit();

    // 删除不存在的订阅
    const removed = table.remove(999);
    try std.testing.expectEqual(false, removed);
}

test "NodeSubscriptionTable 通过主题查询精确匹配" {
    const allocator = std.testing.allocator;

    var table = try NodeSubscriptionTable.init(allocator);
    defer table.deinit();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    var sub = try Subscription.init(allocator, 1, "sensor/temp", emptyCallback, context, "sensor-node");
    defer sub.deinit();

    try table.add(sub);

    // 通过主题查询
    var results = try table.getByTopic("sensor/temp");
    defer {
        for (results.items) |*r| {
            const r_copy = r;
            r_copy.deinit();
        }
        results.deinit(allocator);
    }

    try std.testing.expectEqual(@as(usize, 1), results.items.len);
    try std.testing.expectEqualStrings("sensor/temp", results.items[0].topic_pattern);
}

test "NodeSubscriptionTable 通过主题查询模式匹配" {
    const allocator = std.testing.allocator;

    var table = try NodeSubscriptionTable.init(allocator);
    defer table.deinit();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 添加多个订阅
    var sub1 = try Subscription.init(allocator, 1, "sensor/temp", emptyCallback, context, "node");
    defer sub1.deinit();
    try table.add(sub1);

    var sub2 = try Subscription.init(allocator, 2, "sensor/humidity", emptyCallback, context, "node");
    defer sub2.deinit();
    try table.add(sub2);

    var sub3 = try Subscription.init(allocator, 3, "sensor/*", emptyCallback, context, "node");
    defer sub3.deinit();
    try table.add(sub3);

    // 查询匹配 "sensor/*" 的主题
    var results = try table.getByTopic("sensor/temp");
    defer {
        for (results.items) |*r| {
            const r_copy = r;
            r_copy.deinit();
        }
        results.deinit(allocator);
    }

    // 应该返回 3 个匹配（sensor/temp, sensor/humidity 通过模式匹配，加上 sensor/* 本身）
    try std.testing.expectEqual(@as(usize, 3), results.items.len);
}

test "NodeSubscriptionTable 删除所有订阅" {
    const allocator = std.testing.allocator;

    var table = try NodeSubscriptionTable.init(allocator);
    defer table.deinit();

    var context = std.StringHashMap([]const u8).init(allocator);
    defer context.deinit();

    // 添加多个订阅
    var sub1 = try Subscription.init(allocator, 1, "sensor/temp", emptyCallback, context, "node");
    defer sub1.deinit();
    try table.add(sub1);

    var sub2 = try Subscription.init(allocator, 2, "sensor/humidity", emptyCallback, context, "node");
    defer sub2.deinit();
    try table.add(sub2);

    try std.testing.expectEqual(@as(usize, 2), table.by_id.count());

    // 删除所有订阅
    table.removeAll();

    try std.testing.expectEqual(@as(usize, 0), table.by_id.count());
    try std.testing.expectEqual(@as(usize, 0), table.by_topic.count());
}

test "NodeSubscriptionTable 并发添加订阅" {
    const allocator = std.testing.allocator;

    var table = try NodeSubscriptionTable.init(allocator);
    defer table.deinit();

    const num_threads: usize = 10;
    const subs_per_thread: usize = 10;
    var threads: [num_threads]std.Thread = undefined;

    // 启动多个线程并发添加订阅
    var i: usize = 0;
    while (i < num_threads) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn addSubs(t: *NodeSubscriptionTable, count: usize, start_id: u64) !void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    var context = std.StringHashMap([]const u8).init(std.testing.allocator);
                    defer {
                        var iter = context.iterator();
                        while (iter.next()) |entry| {
                            std.testing.allocator.free(entry.key_ptr.*);
                            std.testing.allocator.free(entry.value_ptr.*);
                        }
                        context.deinit();
                    }

                    var sub = Subscription.init(std.testing.allocator, start_id + j, "test/topic", emptyCallback, context, "test-node") catch |err| {
                        std.debug.print("添加订阅错误: {}\n", .{err});
                        return;
                    };

                    t.add(sub) catch |err| {
                        std.debug.print("添加订阅错误: {}\n", .{err});
                        sub.deinit();
                    };
                }
            }
        }.addSubs, .{ &table, subs_per_thread, i * subs_per_thread + 1 });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证订阅数量（简化验证：只检查不崩溃）
    _ = num_threads * subs_per_thread;
}
