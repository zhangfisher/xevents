//! Node 基础结构体实现
const std = @import("std");
const types = @import("types.zig");
const NodeState = types.NodeState;
const NodeOptions = @import("NodeOptions.zig").NodeOptions;
const MessageBuffer = @import("MessageBuffer.zig").MessageBuffer;
const Subscriber = @import("Subscriber.zig").Subscriber;

// Phase 2 新增导入
const Subscription = @import("Subscription.zig").Subscription;
const NodeSubscriptionTable = @import("SubscriptionTable.zig").NodeSubscriptionTable;
const EventBus = @import("eventBus.zig").EventBus; // Phase 2 新增：用于调用全局订阅ID生成器
const EventBusPostOptions = @import("eventBus.zig").EventBusPostOptions; // 消息发布选项

/// Node 结构体（重构版本 - 委托给 EventBus）
pub const Node = struct {
    name: []const u8, // Node 名称
    config: NodeOptions, // 配置
    state: std.atomic.Value(NodeState), // 状态机（CONC-04, CONC-05）
    pending_messages: std.atomic.Value(usize), // 进行中的消息数
    allocator: std.mem.Allocator,
    mutex: std.atomic.Mutex, // 保护内部状态

    // EventBus 引用（用于委托调用）
    /// 使用 *anyopaque 避免循环依赖，在实际使用时转换为 *EventBus
    event_bus: *anyopaque,

    /// 初始化 Node
    pub fn init(allocator: std.mem.Allocator, name: []const u8, options: NodeOptions, event_bus: *anyopaque) !Node {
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

        return Node{
            .name = name_copy,
            .config = options,
            .state = std.atomic.Value(NodeState).init(.Active),
            .pending_messages = std.atomic.Value(usize).init(0),
            .allocator = allocator,
            .mutex = .unlocked,
            .event_bus = event_bus,
        };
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

        // 不再等待 buffer 清空（由 EventBus 统一管理）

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

        // 不再清理本地订阅表和缓冲区（由 EventBus 统一管理）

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

    // ==================== 订阅管理方法（委托给 EventBus） ====================

    /// 订阅主题（SUB-01 需求，实现决策 D-05, D-06）
    /// topic: 主题模式（支持精确匹配和 *、** 通配符）
    /// callback: 订阅回调函数
    /// context: 订阅上下文（HashMap，会被传递给回调）
    /// 返回: Subscriber，调用其 off() 方法可取消订阅
    pub fn on(self: *Node, topic: []const u8, callback: types.Listener, context: std.StringHashMap([]const u8)) !Subscriber {
        // 检查节点状态
        if (self.state.load(.monotonic) == .Closed) {
            return error.NodeClosed;
        }

        const bus: *EventBus = @ptrCast(@alignCast(self.event_bus));
        // 调用 EventBus.subscribe，传递默认值：无限制执行次数、空标签
        return bus.subscribe(topic, callback, 0, "", context);
    }

    /// 取消订阅（SUB-02 需求）
    /// sub_id: 订阅ID
    /// 返回: 如果订阅存在并已取消返回 true，否则返回 false
    pub fn off(self: *Node, sub_id: types.SubscriptionID) bool {
        const bus: *EventBus = @ptrCast(@alignCast(self.event_bus));
        return bus.off(sub_id);
    }

    /// 取消所有订阅（SUB-03 需求）
    pub fn offAll(self: *Node) void {
        const bus: *EventBus = @ptrCast(@alignCast(self.event_bus));
        bus.offAll();
    }

    // ==================== 消息投递方法（委托给 EventBus） ====================

    /// 异步发布消息（CHAN-04 需求，实现决策 D-11）
    /// 立即返回，不等待订阅者执行完成
    /// msg_type: 消息类型（主题）
    /// payload: 消息负载
    /// options: 发布选项（可选，null 使用默认值）
    /// 返回: 实际接收到消息的监听器数量
    pub fn post(self: *Node, msg_type: []const u8, payload: []const u8, options: ?EventBusPostOptions) !usize {
        if (self.state.load(.monotonic) != .Active) {
            return error.NodeNotActive;
        }

        const bus: *EventBus = @ptrCast(@alignCast(self.event_bus));
        // 构造完整主题：<node_name>/<msg_type>
        const full_topic = try std.fmt.allocPrint(
            self.allocator,
            "{s}/{s}",
            .{ self.name, msg_type },
        );
        defer self.allocator.free(full_topic);

        return bus.post(full_topic, payload, options);
    }

    /// 同步发布消息（CHAN-05 需求，实现决策 D-12）
    /// 等待所有订阅者执行完成
    /// msg_type: 消息类型（主题）
    /// payload: 消息负载
    /// options: 发布选项（可选，null 使用默认值）
    /// 返回: 实际接收到消息的监听器数量
    pub fn emit(self: *Node, msg_type: []const u8, payload: []const u8, options: ?EventBusPostOptions) !usize {
        if (self.state.load(.monotonic) != .Active) {
            return error.NodeNotActive;
        }

        const bus: *EventBus = @ptrCast(@alignCast(self.event_bus));
        const full_topic = try std.fmt.allocPrint(
            self.allocator,
            "{s}/{s}",
            .{ self.name, msg_type },
        );
        defer self.allocator.free(full_topic);

        return bus.emit(full_topic, payload, options);
    }

    /// 向其他节点发送消息（CHAN-06 需求，实现决策 D-13, D-14）
    /// target_name: 目标节点名称
    /// payload: 消息负载
    /// options: 发布选项（可选，null 使用默认值）
    /// 返回: 实际接收到消息的监听器数量
    pub fn send(self: *Node, target_name: []const u8, payload: []const u8, options: ?EventBusPostOptions) !usize {
        if (self.state.load(.monotonic) != .Active) {
            return error.NodeNotActive;
        }

        const bus: *EventBus = @ptrCast(@alignCast(self.event_bus));
        return bus.send(target_name, payload, options);
    }
};
