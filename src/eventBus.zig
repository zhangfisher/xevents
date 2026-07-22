//! EventBus 核心功能实现
const std = @import("std");
const Node = @import("node.zig").Node;
const NodeOptions = @import("NodeOptions.zig").NodeOptions;
const types = @import("types.zig");
const ListenersTree = @import("ListenersTree.zig").ListenersTree;
const ListenerItem = @import("Listener.zig").ListenerItem;
const NodeManager = @import("NodeManager.zig").NodeManager;
const Subscriber = @import("Subscriber.zig").Subscriber;

// 添加执行器模块导入
const executors = @import("executors/mod.zig");

/// 执行器函数类型 (EXEC-01)
/// 定义监听器执行策略的接口
/// 执行器允许自定义监听器的执行方式：
/// - Serial: 在调用线程中逐个执行（默认）
/// - Parallel: 多个监听器并发执行（未来实现）
/// - Async: 将执行推迟到事件循环/异步框架（未来实现）
///
/// 参数:
///   - eventbus: EventBus实例指针，提供上下文访问
///   - listeners: 要执行的监听器列表
///   - msg: 传递给监听器的消息
///   - args: 执行上下文（I/O、分配器）
///   - onError: 错误处理回调（可选）
pub const Executor = *const fn (
    eventbus: *EventBus,
    listeners: std.ArrayList(*ListenerItem),
    msg: types.Message,
    args: types.ListenerArgs,
    onError: ?types.ErrorHandler
) void;

/// EventBus 错误类型
pub const EventBusError = error{
    DuplicateName,
    NodeNotFound,
    TooManyNodes,
    NameTooLong,
    InvalidName,
};

/// EventBus 初始化选项
pub const EventBusOptions = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    /// 执行器函数（可选，默认使用串行执行器）
    executor: ?Executor = null,
    /// 错误处理回调（可选）
    /// 当监听器执行出错时调用，传递错误上下文信息
    onError: ?types.ErrorHandler = null,
    // 未来可以添加配置项，例如：
    // - max_nodes: usize, // 最大节点数
    // - enable_metrics: bool, // 是否启用指标收集
    // - default_max_listeners: usize, // 每个主题的默认最大监听器数
};

/// EventBus.post 操作选项
pub const EventBusPostOptions = struct {
    /// 是否保留消息（功能暂不实现，预留接口）
    retain: ?bool = null,

    /// 创建默认选项（不保留消息）
    pub fn initDefault() EventBusPostOptions {
        return .{
            .retain = null, // 默认不保留
        };
    }

    /// 创建保留消息选项
    pub fn initRetain(retain: bool) EventBusPostOptions {
        return .{
            .retain = retain,
        };
    }
};

/// EventBus 结构体（CHAN-01 需求）
pub const EventBus = struct {
    /// 保存初始化选项（包含 allocator、io、executor 等配置）
    options: EventBusOptions,

    nodes: *NodeManager, // 节点管理器
    mutex: std.atomic.Mutex, // 保护共享状态

    // 全局监听器树（替代 NodeSubscriptionTable）
    listeners: *ListenersTree,

    /// 初始化 EventBus
    pub fn init(options: EventBusOptions) !EventBus {
        const allocator = options.allocator;
        const io = options.io;

        // 创建全局监听器树
        const tree = try allocator.create(ListenersTree);
        tree.* = try ListenersTree.init(allocator);

        // 设置执行器（使用自定义执行器或默认串行执行器）
        const executor = options.executor orelse executors.defaultExecutor();

        // 创建完整的 options 副本，确保 executor 字段有值
        const final_options = EventBusOptions{
            .allocator = allocator,
            .io = io,
            .executor = executor,
            .onError = options.onError,
        };

        // 创建临时EventBus实例用于传递给NodeManager
        var temp_eventbus = EventBus{
            .options = final_options,
            .nodes = undefined,
            .mutex = .unlocked,
            .listeners = tree,
        };

        // 创建NodeManager，传递EventBus指针
        const manager = try allocator.create(NodeManager);
        manager.* = try NodeManager.init(allocator, @ptrCast(&temp_eventbus));

        // 更新EventBus实例
        temp_eventbus.nodes = manager;

        return temp_eventbus;
    }

    /// 通过名称获取 node（CHAN-02 需求）
    pub fn get(self: *EventBus, name: []const u8) ?*Node {
        return self.nodes.get(name);
    }

    /// 检查 node 是否存在
    pub fn exists(self: *EventBus, name: []const u8) bool {
        return self.nodes.exists(name);
    }

    /// 清理资源
    pub fn deinit(self: *EventBus) void {
        // 步骤1: 获取互斥锁
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 步骤2: 清理NodeManager
        self.nodes.deinit();
        self.options.allocator.destroy(self.nodes);

        // 步骤3: 清理全局监听器树
        self.listeners.deinit();
        self.options.allocator.destroy(self.listeners);
    }

    // ==================== 发布订阅机制核心方法 ====================

    /// 获取匹配指定主题的监听器列表
    pub fn getListeners(self: *EventBus, topic: []const u8) !std.ArrayList(*ListenerItem) {
        return self.listeners.root.getMatchingListeners(topic, self.options.allocator);
    }

    /// 异步发布消息到主题（一对多，立即返回）
    /// topic: 消息主题
    /// payload: 消息负载
    /// options: 发布选项（可选，null 使用默认值）
    /// 返回: 实际接收到消息的监听器数量
    pub fn post(self: *EventBus, topic: []const u8, payload: []const u8, options: ?EventBusPostOptions) !usize {
        // 处理 options
        const opts = options orelse EventBusPostOptions.initDefault();
        const retain = opts.retain orelse false;
        _ = retain; // 暂不使用

        // 步骤1: 构造完整消息类型
        const full_type = try std.fmt.allocPrint(self.options.allocator, "{s}", .{topic});
        defer self.options.allocator.free(full_type);

        // 步骤2: 创建消息元数据
        var meta = types.MetaMap.init(self.options.allocator);
        defer meta.deinit(self.options.allocator);

        // 步骤3: 创建消息对象
        var msg = try types.Message.init(self.options.allocator, full_type, payload, meta);
        defer msg.deinit();

        // 步骤4: 从监听器树中获取匹配的监听器
        var listeners = try self.getListeners(full_type);
        defer listeners.deinit(self.options.allocator);

        // 步骤5: 使用执行器执行所有监听器，传递EventBus的错误处理器
        const args = types.ListenerArgs.init(self.options.io, self.options.allocator);
        const executor = self.options.executor orelse executors.defaultExecutor();
        executor(self, listeners, msg, args, self.options.onError);

        // 返回监听器数量
        return listeners.items.len;
    }

    /// 同步发布消息到主题（一对多，等待完成）
    /// topic: 消息主题
    /// payload: 消息负载
    /// options: 发布选项（可选，null 使用默认值）
    /// 返回: 实际接收到消息的监听器数量
    pub fn emit(self: *EventBus, topic: []const u8, payload: []const u8, options: ?EventBusPostOptions) !usize {
        // 当前实现与 post 相同（都是同步执行）
        return self.post(topic, payload, options);
    }

    /// 向其他节点发送消息（点对点，立即返回）
    /// target: 目标节点名称
    /// payload: 消息负载
    /// options: 发布选项（可选，null 使用默认值）
    /// 返回: 实际接收到消息的监听器数量
    pub fn send(self: *EventBus, target: []const u8, payload: []const u8, options: ?EventBusPostOptions) !usize {
        // 处理 options
        const opts = options orelse EventBusPostOptions.initDefault();
        const retain = opts.retain orelse false;
        _ = retain; // 暂不使用

        // 步骤1: 构造目标主题 "<target_name>/_send"
        const msg_type = try std.fmt.allocPrint(self.options.allocator, "{s}/_send", .{target});
        defer self.options.allocator.free(msg_type);

        // 步骤2: 创建消息元数据
        var meta = types.MetaMap.init(self.options.allocator);
        defer meta.deinit(self.options.allocator);

        // 步骤3: 创建消息对象
        var msg = try types.Message.init(self.options.allocator, msg_type, payload, meta);
        defer msg.deinit();

        // 步骤4: 从监听器树中获取匹配的监听器
        var listeners = try self.getListeners(msg_type);
        defer listeners.deinit(self.options.allocator);

        // 步骤5: 使用执行器执行所有监听器，传递EventBus的错误处理器
        const args = types.ListenerArgs.init(self.options.io, self.options.allocator);
        const executor = self.options.executor orelse executors.defaultExecutor();
        executor(self, listeners, msg, args, self.options.onError);

        // 返回监听器数量
        return listeners.items.len;
    }

    // ==================== 订阅管理方法 ====================

    /// 订阅主题（在监听器树中注册）- 完整版本
    /// topic: 主题模式（支持精确匹配和 *、** 通配符）
    /// callback: 订阅回调函数
    /// max_executions: 最大执行次数（0 表示无限制）
    /// tag: 标签（可选标识）
    /// context: 订阅上下文（暂时未使用）
    /// 返回: Subscriber，调用其 off() 方法可取消订阅
    pub fn subscribe(
        self: *EventBus,
        topic: []const u8,
        callback: types.Listener,
        max_executions: u16,
        tag: []const u8,
        meta: std.StringHashMap([]const u8),
    ) !Subscriber {
        _ = meta; // 暂时不使用 context

        // 步骤1: 生成唯一的订阅ID
        const subscription_id = self.listeners.generateId();

        // 步骤2: 创建监听器（使用内存分配器分配，以便后续释放）
        const listener_ptr = try self.options.allocator.create(ListenerItem);
        errdefer self.options.allocator.destroy(listener_ptr);

        listener_ptr.* = try ListenerItem.init(
            self.options.allocator,
            callback,
            max_executions,
            if (tag.len > 0) tag else null,
            0,
            subscription_id, // 传入 subscription_id
        );
        errdefer listener_ptr.deinit();

        // 步骤3: 使用 getListenersByPath 获取目标列表（created=true，自动创建节点）
        const listeners_opt = try self.listeners.root.getListenersByPath(
            self.options.allocator,
            topic,
            true, // created=true，自动创建缺失的节点
        );

        // getListenersByPath 在 created=true 时保证返回非 null
        const listeners = listeners_opt.?;

        // 步骤4: 将监听器添加到目标列表
        try listeners.append(self.options.allocator, listener_ptr);

        // 步骤5: 返回订阅者令牌（包含 listeners 引用）
        return Subscriber{
            .listeners = listeners,
            .id = subscription_id,
            .allocator = self.options.allocator,
        };
    }

    /// 订阅主题 - 简化版本（无限制执行次数，无标签）
    /// topic: 主题模式
    /// callback: 订阅回调函数
    /// 返回: Subscriber，调用其 off() 方法可取消订阅
    pub fn on(
        self: *EventBus,
        topic: []const u8,
        callback: types.Listener,
    ) !Subscriber {
        const meta = std.StringHashMap([]const u8).init(self.options.allocator);
        return self.subscribe(topic, callback, 0, "", meta);
    }

    /// 订阅一次（执行一次后自动取消）
    /// topic: 主题模式
    /// callback: 订阅回调函数
    /// 返回: Subscriber，调用其 off() 方法可取消订阅
    pub fn once(
        self: *EventBus,
        topic: []const u8,
        callback: types.Listener,
    ) !Subscriber {
        const meta = std.StringHashMap([]const u8).init(self.options.allocator);
        return self.subscribe(topic, callback, 1, "", meta);
    }

    /// 订阅指定次数（执行指定次数后自动取消）
    /// topic: 主题模式
    /// callback: 订阅回调函数
    /// count: 最大执行次数（1表示执行一次，等效于once；0表示无限制，等效于on）
    /// 返回: Subscriber，调用其 off() 方法可取消订阅
    pub fn onMany(
        self: *EventBus,
        topic: []const u8,
        callback: types.Listener,
        count: u16,
    ) !Subscriber {
        const meta = std.StringHashMap([]const u8).init(self.options.allocator);
        return self.subscribe(topic, callback, count, "", meta);
    }

    /// 取消订阅（通过主题和回调函数）
    /// 使用 getListenersByPath 直接定位到目标节点，无需遍历整个树
    /// 成功返回 true，否则返回 false
    pub fn off(self: *EventBus, topic: []const u8, callback: types.Listener) bool {
        // 步骤1: 使用 getListenersByPath 获取目标监听器列表
        const listeners_opt = self.listeners.root.getListenersByPath(
            self.options.allocator,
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
                self.options.allocator.destroy(listener_ptr);

                return true; // 成功退订
            }
        }

        // 未找到匹配的回调
        return false;
    }

    /// 取消所有订阅
    pub fn offAll(self: *EventBus) void {
        self.listeners.root.clear();
    }
};
