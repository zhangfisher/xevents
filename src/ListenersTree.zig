//! 监听器树结构（替代 NodeSubscriptionTable）
//! 采用树状结构存储所有订阅的监听器，支持通配符匹配

const std = @import("std");
const types = @import("types.zig");
const ListenerItem = @import("Listener.zig").ListenerItem;

/// 监听器树节点结构
pub const ListenerTreeNode = struct {
    /// 当前节点的监听器列表（精确匹配）- 存储指针
    listeners: std.ArrayList(*ListenerItem),
    /// 子节点映射（主题段 → ListenerTreeNode，包括 * 和 **）
    children: std.StringHashMap(*ListenerTreeNode),
    /// 内存分配器
    allocator: std.mem.Allocator,
    /// 互斥锁
    mutex: std.atomic.Mutex,

    /// 初始化树节点
    pub fn init(allocator: std.mem.Allocator) !ListenerTreeNode {
        const listeners = try std.ArrayList(*ListenerItem).initCapacity(allocator, 0);
        const children = std.StringHashMap(*ListenerTreeNode).init(allocator);

        return ListenerTreeNode{
            .listeners = listeners,
            .children = children,
            .allocator = allocator,
            .mutex = .unlocked,
        };
    }

    /// 释放节点及所有子节点
    pub fn deinit(self: *ListenerTreeNode) void {
        // 步骤1: 释放监听器列表（只释放列表本身，不释放 ListenerItem，因为所有权在 EventBus）
        self.listeners.deinit(self.allocator);

        // 步骤2: 递归释放所有子节点
        var iter = self.children.iterator();
        while (iter.next()) |entry| {
            entry.value_ptr.*.deinit();
            self.allocator.destroy(entry.value_ptr.*);
        }
        self.children.deinit();
    }

    /// 添加监听器到指定路径
    pub fn addListener(self: *ListenerTreeNode, path_parts: [][]const u8, listener_ptr: *ListenerItem) !void {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        return self.addListenerInternal(path_parts, listener_ptr);
    }

    /// 内部方法：递归添加监听器指针
    fn addListenerInternal(self: *ListenerTreeNode, parts: [][]const u8, listener_ptr: *ListenerItem) !void {
        // 步骤1: 如果没有剩余段，添加到当前节点的监听器列表
        if (parts.len == 0) {
            try self.listeners.append(self.allocator, listener_ptr);
            return;
        }

        const current_part = parts[0];
        const remaining = parts[1..];

        // 步骤2: 查找或创建子节点（* 和 ** 作为普通键处理）
        const child = try self.getOrCreateChild(current_part);

        // 步骤3: 递归添加到子节点
        try child.addListenerInternal(remaining, listener_ptr);
    }

    /// 辅助方法：获取或创建子节点
    fn getOrCreateChild(self: *ListenerTreeNode, part: []const u8) !*ListenerTreeNode {
        return if (self.children.getPtr(part)) |existing|
            existing.*
        else blk: {
            // 创建新节点
            const new_node = try self.allocator.create(ListenerTreeNode);
            new_node.* = try ListenerTreeNode.init(self.allocator);
            try self.children.put(part, new_node);
            break :blk new_node;
        };
    }

    /// 获取匹配指定主题的所有监听器（返回指针列表）
    pub fn getMatchingListeners(
        self: *ListenerTreeNode,
        topic: []const u8,
        allocator: std.mem.Allocator,
    ) !std.ArrayList(*ListenerItem) {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 步骤1: 分割主题为段
        var part_list = std.ArrayList([]const u8){
            .items = &.{},
            .capacity = 0,
        };
        errdefer {
            // 只在出错时释放已添加的字符串
            for (part_list.items) |seg| {
                allocator.free(seg);
            }
        }

        var iter = std.mem.splitAny(u8, topic, "/");
        while (iter.next()) |seg| {
            const copy = try allocator.dupe(u8, seg);
            errdefer allocator.free(copy);
            try part_list.append(allocator, copy);
        }

        // 步骤2: 收集匹配的监听器指针
        var result = try std.ArrayList(*ListenerItem).initCapacity(allocator, 0);

        try collectListenersRecursive(self, part_list.items, 0, &result, allocator);

        // 步骤3: 释放临时段列表
        for (part_list.items) |seg| {
            allocator.free(seg);
        }
        // 注意：part_list 是用空初始化器创建的，不需要调用 deinit

        return result;
    }

    /// 清空所有监听器
    pub fn clear(self: *ListenerTreeNode) void {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 步骤1: 清空监听器列表（只清空列表，不释放 ListenerItem）
        self.listeners.clearRetainingCapacity();

        // 步骤2: 递归清空并销毁所有子节点
        var iter = self.children.iterator();
        while (iter.next()) |entry| {
            entry.value_ptr.*.deinit();
            self.allocator.destroy(entry.value_ptr.*);
        }
        self.children.clearRetainingCapacity();
    }

    /// 遍历树的所有节点（深度优先）
    /// callback 参数：path（路径字符串），listeners（监听器列表指针）
    /// callback 返回 false 时中断遍历
    pub fn forEach(
        self: *ListenerTreeNode,
        allocator: std.mem.Allocator,
        callback: fn ([]const u8, *std.ArrayList(*ListenerItem)) bool,
    ) !void {
        var path_buffer = std.ArrayList(u8).init(allocator);
        defer path_buffer.deinit();

        try self.forEachInternal(&path_buffer, callback);
    }

    /// 内部方法：递归遍历
    fn forEachInternal(
        self: *ListenerTreeNode,
        path_buffer: *std.ArrayList(u8),
        callback: fn ([]const u8, *std.ArrayList(*ListenerItem)) bool,
    ) !void {
        // 获取当前路径字符串
        const path_str = path_buffer.items;

        // 调用回调函数，如果返回 false 则中断
        if (!callback(path_str, &self.listeners)) {
            return;
        }

        // 深度优先遍历所有子节点
        var iter = self.children.iterator();
        while (iter.next()) |entry| {
            const key = entry.key_ptr.*;
            const child_node = entry.value_ptr.*;

            // 保存当前路径长度
            const original_len = path_buffer.items.len;

            // 添加分隔符和当前键
            if (path_buffer.items.len > 0) {
                try path_buffer.append('/');
            }
            try path_buffer.appendSlice(key);

            // 递归遍历子节点
            try child_node.forEachInternal(path_buffer, callback);

            // 恢复路径长度（回溯）
            path_buffer.shrinkRetainingCapacity(original_len);
        }
    }

    /// 根据消息类型获取监听器列表指针
    /// topic: 消息类型字符串（如 "sensor/temp"）
    /// created: 如果为 true，当路径不存在时自动创建节点；如果为 false，路径不存在时返回 null
    /// 返回: 监听器列表指针，如果路径不存在且 created=false 则返回 null
    pub fn getListenersByPath(
        self: *ListenerTreeNode,
        allocator: std.mem.Allocator,
        topic: []const u8,
        created: bool,
    ) !?*std.ArrayList(*ListenerItem) {
        // 分割主题为段
        var parts = std.ArrayList([]const u8){ .items = &.{}, .capacity = 0 };
        defer {
            for (parts.items) |seg| {
                allocator.free(seg);
            }
        }

        var iter = std.mem.splitAny(u8, topic, "/");
        while (iter.next()) |seg| {
            const copy = try allocator.dupe(u8, seg);
            try parts.append(allocator, copy);
        }

        return self.getListenersByParts(parts.items, created);
    }

    /// 内部方法：根据路径段数组获取监听器列表指针
    fn getListenersByParts(
        self: *ListenerTreeNode,
        parts: [][]const u8,
        created: bool,
    ) !?*std.ArrayList(*ListenerItem) {
        var current_node = self;

        // 遍历所有路径段
        for (parts) |part| {
            // 查找子节点
            if (current_node.children.getPtr(part)) |child_ptr| {
                current_node = child_ptr.*;
            } else if (created) {
                // 如果 created=true，创建新节点
                const new_node = try current_node.allocator.create(ListenerTreeNode);
                new_node.* = try ListenerTreeNode.init(current_node.allocator);

                // 复制键以确保生命周期
                const key_copy = try current_node.allocator.dupe(u8, part);
                try current_node.children.put(key_copy, new_node);
                current_node = new_node;
            } else {
                // 如果 created=false 且节点不存在，返回 null
                return null;
            }
        }

        // 返回当前节点的监听器列表
        return &current_node.listeners;
    }
};

/// 辅助函数：递归收集匹配的监听器指针（支持通配符匹配）
fn collectListenersRecursive(
    node: *ListenerTreeNode,
    parts: [][]const u8,
    depth: usize,
    result: *std.ArrayList(*ListenerItem),
    allocator: std.mem.Allocator,
) !void {
    // 步骤1: 收集当前节点的监听器指针
    for (node.listeners.items) |listener_ptr| {
        try result.append(allocator, listener_ptr);
    }

    // 步骤2: 如果还有剩余段，继续遍历子节点
    if (depth < parts.len) {
        const current = parts[depth];

        // 2.1 精确匹配子节点
        if (node.children.get(current)) |child_node| {
            try collectListenersRecursive(child_node, parts, depth + 1, result, allocator);
        }

        // 2.2 单层通配符 *：遍历所有子节点（跳过 **）
        if (node.children.get("*")) |wildcard_single_node| {
            try collectListenersRecursive(wildcard_single_node, parts, depth + 1, result, allocator);
        }

        // 2.3 多层通配符 **：从当前深度开始匹配所有剩余部分
        if (node.children.get("**")) |wildcard_multi_node| {
            // 收集 ** 节点下的所有监听器
            for (wildcard_multi_node.listeners.items) |listener_ptr| {
                try result.append(allocator, listener_ptr);
            }
            // 递归收集 ** 节点的所有子节点
            try collectAllListenersFromNode(wildcard_multi_node, result, allocator);
        }
    }
}

/// 辅助函数：收集节点及其所有子节点中的监听器
fn collectAllListenersFromNode(
    node: *ListenerTreeNode,
    result: *std.ArrayList(*ListenerItem),
    allocator: std.mem.Allocator,
) !void {
    // 收集当前节点的监听器
    for (node.listeners.items) |listener_ptr| {
        try result.append(allocator, listener_ptr);
    }

    // 递归收集所有子节点
    var iter = node.children.iterator();
    while (iter.next()) |entry| {
        try collectAllListenersFromNode(entry.value_ptr.*, result, allocator);
    }
}

/// ListenersTree 根结构
pub const ListenersTree = struct {
    root: ListenerTreeNode,
    allocator: std.mem.Allocator,
    next_id: std.atomic.Value(u64), // 用于生成唯一订阅 ID

    /// 初始化监听器树
    pub fn init(allocator: std.mem.Allocator) !ListenersTree {
        return ListenersTree{
            .root = try ListenerTreeNode.init(allocator),
            .allocator = allocator,
            .next_id = std.atomic.Value(u64).init(1),
        };
    }

    /// 释放资源
    pub fn deinit(self: *ListenersTree) void {
        self.root.deinit();
    }

    /// 生成唯一订阅 ID
    pub fn generateId(self: *ListenersTree) u64 {
        return self.next_id.fetchAdd(1, .monotonic);
    }
};

// ==================== 单元测试 ====================

fn testCallback(msg: types.Message) anyerror!void {
    _ = msg;
}

test "ListenersTree 初始化" {
    const allocator = std.testing.allocator;

    var tree = try ListenersTree.init(allocator);
    defer tree.deinit();

    try std.testing.expectEqual(@as(u64, 1), tree.generateId());
    try std.testing.expectEqual(@as(u64, 2), tree.generateId());
}

test "TreeNode 添加和获取监听器 - 精确匹配" {
    const allocator = std.testing.allocator;

    var tree = try ListenersTree.init(allocator);
    defer tree.deinit();

    // 添加监听器到路径 a/b/c
    const listener = try ListenerItem.init(allocator, testCallback, 0, "tag1", 0);
    const parts = [_][]const u8{ "a", "b", "c" };
    try tree.root.addListener(&parts, listener);

    // 获取匹配的监听器
    var matched = try tree.root.getMatchingListeners("a/b/c", allocator);
    defer matched.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 1), matched.items.len);
    try std.testing.expectEqualStrings("tag1", matched.items[0].*.tag.?);
}

test "TreeNode 多层通配符匹配" {
    const allocator = std.testing.allocator;

    var tree = try ListenersTree.init(allocator);
    defer tree.deinit();

    // 添加监听器到 a/**
    const listener = try ListenerItem.init(allocator, testCallback, 0, "wildcard", 0);
    const parts = [_][]const u8{ "a", "**" };
    try tree.root.addListener(&parts, listener);

    // 测试匹配 a/b/c
    var matched = try tree.root.getMatchingListeners("a/b/c", allocator);
    defer matched.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 1), matched.items.len);
    try std.testing.expectEqualStrings("wildcard", matched.items[0].*.tag.?);

    // 测试匹配 a/x/y/z
    var matched2 = try tree.root.getMatchingListeners("a/x/y/z", allocator);
    defer matched2.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 1), matched2.items.len);
}

test "TreeNode 单层通配符匹配" {
    const allocator = std.testing.allocator;

    var tree = try ListenersTree.init(allocator);
    defer tree.deinit();

    // 添加监听器到 a/b/c
    const listener1 = try ListenerItem.init(allocator, testCallback, 0, "exact", 0);
    const seg1 = [_][]const u8{ "a", "b", "c" };
    try tree.root.addListener(&seg1, listener1);

    // 添加监听器到 a/x/c
    const listener2 = try ListenerItem.init(allocator, testCallback, 0, "wild", 0);
    const seg2 = [_][]const u8{ "a", "x", "c" };
    try tree.root.addListener(&seg2, listener2);

    // 使用 a/*/c 匹配（应该匹配两个）
    var matched = try tree.root.getMatchingListeners("a/*/c", allocator);
    defer matched.deinit(allocator);

    // 应该匹配到两个监听器（b 和 x）
    try std.testing.expectEqual(@as(usize, 2), matched.items.len);
}

test "TreeNode 订阅时使用单层通配符 *" {
    const allocator = std.testing.allocator;

    var tree = try ListenersTree.init(allocator);
    defer tree.deinit();

    // 订阅 sensor/* （单层通配符）
    const listener1 = try ListenerItem.init(allocator, testCallback, 0, "sensor-wildcard", 0);
    const seg1 = [_][]const u8{ "sensor", "*" };
    try tree.root.addListener(&seg1, listener1);

    // 发布 sensor/temp 应该匹配
    var matched1 = try tree.root.getMatchingListeners("sensor/temp", allocator);
    defer matched1.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched1.items.len);
    try std.testing.expectEqualStrings("sensor-wildcard", matched1.items[0].*.tag.?);

    // 发布 sensor/humidity 也应该匹配
    var matched2 = try tree.root.getMatchingListeners("sensor/humidity", allocator);
    defer matched2.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched2.items.len);

    // 发布 other/temp 不应该匹配
    var matched3 = try tree.root.getMatchingListeners("other/temp", allocator);
    defer matched3.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 0), matched3.items.len);
}

test "TreeNode 订阅时使用多层通配符 **" {
    const allocator = std.testing.allocator;

    var tree = try ListenersTree.init(allocator);
    defer tree.deinit();

    // 订阅 sensor/** （多层通配符）
    const listener1 = try ListenerItem.init(allocator, testCallback, 0, "sensor-multi", 0);
    const seg1 = [_][]const u8{ "sensor", "**" };
    try tree.root.addListener(&seg1, listener1);

    // 发布 sensor/temp 应该匹配
    var matched1 = try tree.root.getMatchingListeners("sensor/temp", allocator);
    defer matched1.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched1.items.len);

    // 发布 sensor/room1/temp 也应该匹配
    var matched2 = try tree.root.getMatchingListeners("sensor/room1/temp", allocator);
    defer matched2.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched2.items.len);

    // 发布 sensor/room1/floor1/temp 也应该匹配
    var matched3 = try tree.root.getMatchingListeners("sensor/room1/floor1/temp", allocator);
    defer matched3.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), matched3.items.len);
}

test "TreeNode 清空所有监听器" {
    const allocator = std.testing.allocator;

    var tree = try ListenersTree.init(allocator);
    defer tree.deinit();

    // 添加多个监听器
    const listener1 = try ListenerItem.init(allocator, testCallback, 0, "tag1", 0);
    const seg1 = [_][]const u8{ "a", "b" };
    try tree.root.addListener(&seg1, listener1);

    const listener2 = try ListenerItem.init(allocator, testCallback, 0, "tag2", 0);
    const seg2 = [_][]const u8{ "a", "c" };
    try tree.root.addListener(&seg2, listener2);

    // 清空
    tree.root.clear();

    // 验证已清空
    var matched = try tree.root.getMatchingListeners("a/b", allocator);
    defer matched.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), matched.items.len);
}

test "TreeNode getListenersByPath - 获取存在的监听器列表" {
    const allocator = std.testing.allocator;

    var tree = try ListenersTree.init(allocator);
    defer tree.deinit();

    // 添加监听器到 a/b/c
    const listener1 = try ListenerItem.init(allocator, testCallback, 0, "tag1", 0);
    var seg1 = [_][]const u8{ "a", "b", "c" };
    try tree.root.addListener(seg1[0..], &listener1);

    // 使用 getListenersByPath 获取（created=false）
    const listeners_opt = try tree.root.getListenersByPath(allocator, "a/b/c", false);
    try std.testing.expect(listeners_opt != null);

    const listeners = listeners_opt.?;
    try std.testing.expectEqual(@as(usize, 1), listeners.items.len);
    try std.testing.expectEqualStrings("tag1", listeners.items[0].*.tag.?);
}

test "TreeNode getListenersByPath - 路径不存在返回 null" {
    const allocator = std.testing.allocator;

    var tree = try ListenersTree.init(allocator);
    defer tree.deinit();

    // 添加监听器到 a/b
    const listener1 = try ListenerItem.init(allocator, testCallback, 0, "tag1", 0);
    var seg1 = [_][]const u8{ "a", "b" };
    try tree.root.addListener(seg1[0..], &listener1);

    // 尝试获取不存在的路径（created=false）
    const listeners_opt = try tree.root.getListenersByPath(allocator, "x/y/z", false);
    try std.testing.expect(listeners_opt == null);
}

test "TreeNode getListenersByPath - created=true 自动创建节点" {
    const allocator = std.testing.allocator;

    var tree = try ListenersTree.init(allocator);
    defer tree.deinit();

    // 使用 getListenersByPath 获取不存在的路径（created=true）
    const listeners_opt = try tree.root.getListenersByPath(allocator, "new/path/here", true);
    try std.testing.expect(listeners_opt != null);

    const listeners = listeners_opt.?;
    // 应该是空的监听器列表
    try std.testing.expectEqual(@as(usize, 0), listeners.items.len);

    // 验证节点已创建，可以添加监听器
    const listener1 = try ListenerItem.init(allocator, testCallback, 0, "tag1", 0);
    try listeners.append(allocator, &listener1);

    // 再次获取应该能找到
    const listeners_opt2 = try tree.root.getListenersByPath(allocator, "new/path/here", false);
    try std.testing.expect(listeners_opt2 != null);
    try std.testing.expectEqual(@as(usize, 1), listeners_opt2.?.items.len);
}
