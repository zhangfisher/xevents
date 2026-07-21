//! NodeManager - 节点管理器
//! 负责管理EventBus中的所有节点，提供节点的创建、销毁、查询功能
const std = @import("std");
const Node = @import("node.zig").Node;
const NodeOptions = @import("NodeOptions.zig").NodeOptions;

/// NodeManager 错误类型
pub const NodeManagerError = error{
    DuplicateName,
    NodeNotFound,
    TooManyNodes,
    NameTooLong,
    InvalidName,
};

/// NodeManager 结构体
pub const NodeManager = struct {
    nodes: std.StringHashMap(*Node), // name → Node 映射
    mutex: std.atomic.Mutex, // 保护共享状态
    allocator: std.mem.Allocator,
    event_bus: *anyopaque, // 指向EventBus的指针（避免循环依赖）

    /// 初始化 NodeManager
    pub fn init(allocator: std.mem.Allocator, event_bus: *anyopaque) !NodeManager {
        return NodeManager{
            .nodes = std.StringHashMap(*Node).init(allocator),
            .mutex = .unlocked,
            .allocator = allocator,
            .event_bus = event_bus,
        };
    }

    /// 创建节点（原EventBus.create）
    pub fn add(self: *NodeManager, name: []const u8, options: NodeOptions) !void {
        // 验证名称非空
        if (name.len == 0) {
            return error.InvalidName;
        }

        // 验证名称长度限制
        if (name.len > 255) {
            return error.NameTooLong;
        }

        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 检查名称是否已存在
        if (self.nodes.get(name)) |_| {
            return error.DuplicateName;
        }

        // 检查节点数量限制
        if (self.nodes.count() >= 10_000) {
            return error.TooManyNodes;
        }

        // 创建Node，传递EventBus引用
        const node = try self.allocator.create(Node);
        node.* = try Node.init(self.allocator, name, options, self.event_bus);

        // 添加到映射表
        try self.nodes.put(name, node);
    }

    /// 销毁节点（原EventBus.destroyNode）
    pub fn remove(self: *NodeManager, name: []const u8) !void {
        // 第一步：获取互斥锁，从映射表中移除node
        const node = blk: {
            while (!self.mutex.tryLock()) {
                std.atomic.spinLoopHint();
            }
            defer self.mutex.unlock();

            const node_ptr = self.nodes.get(name) orelse return error.NodeNotFound;
            _ = self.nodes.remove(name);

            break :blk node_ptr;
        };

        // 第二步：释放锁后执行耗时操作
        node.close();
        node.deinit();
        self.allocator.destroy(node);
    }

    /// 通过名称获取节点（原EventBus.get）
    pub fn get(self: *NodeManager, name: []const u8) ?*Node {
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        return self.nodes.get(name);
    }

    /// 检查节点是否存在（原EventBus.exists）
    pub fn exists(self: *NodeManager, name: []const u8) bool {
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        return self.nodes.get(name) != null;
    }

    /// 获取节点数量（原EventBus.getNodeCount）
    pub fn count(self: *NodeManager) usize {
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        return self.nodes.count();
    }

    /// 返回节点迭代器
    /// 注意：迭代器返回后不会自动加锁，调用者需要根据使用场景确保线程安全
    pub fn iterator(self: *NodeManager) std.StringHashMap(*Node).Iterator {
        return self.nodes.iterator();
    }

    /// 对每个节点执行回调函数
    /// callback: 接收节点名称和节点指针的函数
    pub fn forEach(self: *NodeManager, callback: fn ([]const u8, *Node) void) void {
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        var iter = self.nodes.iterator();
        while (iter.next()) |entry| {
            callback(entry.key_ptr.*, entry.value_ptr.*);
        }
    }

    /// 清理资源
    pub fn deinit(self: *NodeManager) void {
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 遍历所有node，逐个销毁
        var iter = self.nodes.iterator();
        while (iter.next()) |entry| {
            const node = entry.value_ptr.*;
            node.close();
            node.deinit();
            self.allocator.destroy(node);
        }

        // 释放HashMap资源
        self.nodes.deinit();
    }
};
