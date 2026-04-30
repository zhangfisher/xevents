//! EventBus 核心功能实现
const std = @import("std");
const Node = @import("node.zig").Node;
const NodeOptions = @import("NodeOptions.zig").NodeOptions;
const types = @import("types.zig");
const ListenersTree = @import("ListenersTree.zig").ListenersTree;
const ListenerItem = @import("Listener.zig").ListenerItem;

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
    nodes: std.StringHashMap(*Node), // name → Node 映射
    mutex: std.atomic.Mutex, // 保护共享状态
    allocator: std.mem.Allocator,

    // 全局监听器树（替代 NodeSubscriptionTable）
    listeners_tree: *ListenersTree,

    /// 初始化 EventBus
    pub fn init(allocator: std.mem.Allocator) !EventBus {
        // 创建全局监听器树
        const tree = try allocator.create(ListenersTree);
        tree.* = try ListenersTree.init(allocator);

        return EventBus{
            .nodes = std.StringHashMap(*Node).init(allocator),
            .mutex = .unlocked,
            .allocator = allocator,
            .listeners_tree = tree,
        };
    }

    /// 创建 node（CHAN-01 需求，D-09, D-10）
    pub fn create(self: *EventBus, name: []const u8, options: NodeOptions) !void {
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
        if (self.nodes.get(name)) |_| {
            return error.DuplicateName;
        }

        // 检查 node 数量限制（威胁缓解 T-05-01）
        if (self.nodes.count() >= 10_000) {
            return error.TooManyNodes;
        }

        // 创建 Node，传递 EventBus 引用（Phase 2 新增）
        const node = try self.allocator.create(Node);
        node.* = try Node.init(self.allocator, name, options, self);

        // 添加到映射表
        try self.nodes.put(name, node);
    }

    /// 通过名称获取 node（CHAN-02 需求）
    pub fn get(self: *EventBus, name: []const u8) ?*Node {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        return self.nodes.get(name);
    }

    /// 销毁 node（CHAN-03 需求，CONC-05）
    pub fn destroyNode(self: *EventBus, name: []const u8) !void {
        // 第一步：获取互斥锁，从映射表中移除 node
        const node = blk: {
            while (!self.mutex.tryLock()) {
                std.atomic.spinLoopHint();
            }
            defer self.mutex.unlock();

            // 查询 node
            const node_ptr = self.nodes.get(name) orelse return error.NodeNotFound;

            // 从映射表中移除
            _ = self.nodes.remove(name);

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
    pub fn exists(self: *EventBus, name: []const u8) bool {
        // 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        return self.nodes.get(name) != null;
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
        // 步骤1: 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 步骤2: 遍历所有 node，逐个销毁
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

        // 步骤3: 释放 HashMap 资源
        self.nodes.deinit();

        // 步骤4: 清理全局监听器树
        self.listeners_tree.deinit();
        self.allocator.destroy(self.listeners_tree);
    }

    // ==================== 发布订阅机制核心方法 ====================

    /// 获取匹配指定主题的监听器列表
    pub fn getListeners(self: *EventBus, topic: []const u8) !std.ArrayList(*ListenerItem) {
        return self.listeners_tree.root.getMatchingListeners(topic, self.allocator);
    }

    /// 异步发布消息到主题（一对多，立即返回）
    pub fn post(self: *EventBus, topic: []const u8, payload: []const u8, retain: bool) !void {
        _ = retain; // 暂不使用

        // 步骤1: 构造完整消息类型
        const full_type = try std.fmt.allocPrint(self.allocator, "{s}", .{topic});
        defer self.allocator.free(full_type);

        // 步骤2: 创建消息元数据
        var meta = types.MetaMap.init(self.allocator);
        defer meta.deinit(self.allocator);

        // 步骤3: 创建消息对象
        var msg = try types.Message.init(self.allocator, full_type, payload, meta);
        defer msg.deinit();

        // 步骤4: 从监听器树中获取匹配的监听器
        var listeners = try self.getListeners(full_type);
        defer listeners.deinit(self.allocator);

        // 步骤5: 如果没有监听器，直接返回
        if (listeners.items.len == 0) {
            return;
        }

        // 步骤6: 遍历所有监听器，逐个执行回调
        for (listeners.items) |listener_ptr| {
            // 检查是否已达到最大执行次数
            if (listener_ptr.isExhausted()) {
                continue;
            }

            // 调用监听器回调
            listener_ptr.callback(msg) catch |err| {
                std.debug.print("监听器回调错误: {}\n", .{err});
            };

            // 增加执行次数（通过指针直接修改）
            listener_ptr.incrementExecution();
        }
    }

    /// 同步发布消息到主题（一对多，等待完成）
    pub fn emit(self: *EventBus, topic: []const u8, payload: []const u8, retain: bool) !void {
        // 当前实现与 post 相同（都是同步执行）
        return self.post(topic, payload, retain);
    }

    /// 向其他节点发送消息（点对点，立即返回）
    pub fn send(self: *EventBus, target: []const u8, payload: []const u8, retain: bool) !void {
        _ = retain; // 暂不使用

        // 步骤1: 构造目标主题 "<target_name>/_send"
        const msg_type = try std.fmt.allocPrint(self.allocator, "{s}/_send", .{target});
        defer self.allocator.free(msg_type);

        // 步骤2: 创建消息元数据
        var meta = types.MetaMap.init(self.allocator);
        defer meta.deinit(self.allocator);

        // 步骤3: 创建消息对象
        var msg = try types.Message.init(self.allocator, msg_type, payload, meta);
        defer msg.deinit();

        // 步骤4: 从监听器树中获取匹配的监听器
        var listeners = try self.getListeners(msg_type);
        defer listeners.deinit(self.allocator);

        // 步骤5: 如果没有监听器，直接返回
        if (listeners.items.len == 0) {
            return;
        }

        // 步骤6: 遍历所有监听器，逐个执行回调
        for (listeners.items) |listener_ptr| {
            if (listener_ptr.isExhausted()) continue;

            listener_ptr.callback(msg) catch |err| {
                std.debug.print("监听器回调错误: {}\n", .{err});
            };

            listener_ptr.incrementExecution();
        }
    }

    // ==================== 订阅管理方法 ====================

    /// 订阅主题（在监听器树中注册）- 完整版本
    /// topic: 主题模式（支持精确匹配和 *、** 通配符）
    /// callback: 订阅回调函数
    /// max_executions: 最大执行次数（0 表示无限制）
    /// tag: 标签（可选标识）
    /// context: 订阅上下文（暂时未使用）
    pub fn subscribe(
        self: *EventBus,
        topic: []const u8,
        callback: types.Listener,
        max_executions: u16,
        tag: []const u8,
        meta: std.StringHashMap([]const u8),
    ) !void {
        _ = meta; // 暂时不使用 context

        // 步骤1: 创建监听器（使用内存分配器分配，以便后续释放）
        const listener_ptr = try self.allocator.create(ListenerItem);
        errdefer self.allocator.destroy(listener_ptr);

        listener_ptr.* = try ListenerItem.init(self.allocator, callback, max_executions, if (tag.len > 0) tag else null, 0);
        errdefer listener_ptr.deinit();

        // 步骤2: 使用 getListenersByPath 获取目标列表（created=true，自动创建节点）
        const listeners_opt = try self.listeners_tree.root.getListenersByPath(
            self.allocator,
            topic,
            true, // created=true，自动创建缺失的节点
        );

        // getListenersByPath 在 created=true 时保证返回非 null
        const listeners = listeners_opt.?;

        // 步骤3: 将监听器添加到目标列表
        try listeners.append(self.allocator, listener_ptr);
    }

    /// 订阅主题 - 简化版本（无限制执行次数，无标签）
    /// topic: 主题模式
    /// callback: 订阅回调函数
    pub fn on(
        self: *EventBus,
        topic: []const u8,
        callback: types.Listener,
    ) !void {
        return self.subscribe(topic, callback, 0, "", .{});
    }

    /// 订阅一次（执行一次后自动取消）
    /// topic: 主题模式
    /// callback: 订阅回调函数
    pub fn once(
        self: *EventBus,
        topic: []const u8,
        callback: types.Listener,
    ) !void {
        return self.subscribe(topic, callback, 1, "", .{});
    }

    /// 取消订阅（通过主题和回调函数）
    /// 使用 getListenersByPath 直接定位到目标节点，无需遍历整个树
    /// 成功返回 true，否则返回 false
    pub fn off(self: *EventBus, topic: []const u8, callback: types.Listener) bool {
        // 步骤1: 使用 getListenersByPath 获取目标监听器列表
        const listeners_opt = self.listeners_tree.root.getListenersByPath(
            self.allocator,
            topic,
            false, // created=false，不自动创建节点
        ) catch return false;

        // 如果路径不存在，返回 false
        const listeners = listeners_opt orelse return false;

        // 步骤2: 在监听器列表中查找匹配的回调
        var i: usize = 0;
        while (i < listeners.items.len) : (i += 1) {
            const listener_ptr = listeners.items[i];

            // 比较回调函数指针
            if (@intFromPtr(listener_ptr.callback) == @intFromPtr(callback)) {
                // 找到匹配，从列表中移除
                _ = listeners.orderedRemove(i);

                // 释放 ListenerItem
                listener_ptr.deinit();
                self.allocator.destroy(listener_ptr);

                return true; // 成功退订
            }
        }

        // 未找到匹配的回调
        return false;
    }

    /// 取消所有订阅
    pub fn offAll(self: *EventBus) void {
        self.listeners_tree.root.clear();
    }
};
