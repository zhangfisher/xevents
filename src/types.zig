//! 通用类型定义模块
//! 定义了 xevents 库中使用的核心数据类型

const std = @import("std");

// 前向声明 ListenerItem，避免循环依赖
const ListenerItem = @import("Listener.zig").ListenerItem;

/// 订阅者唯一标识符类型
pub const SubscriptionID = u64;

/// Node 状态枚举 (CONC-04, CONC-05)
pub const NodeState = enum(u8) {
    /// 正常运行,可以接受新操作
    Active,
    /// 正在关闭,等待进行中的操作完成
    Closing,
    /// 已关闭,不再接受新操作
    Closed,
};

/// 强类型元数据存储 (MSG-03)
pub const MetaMap = struct {
    data: std.StringHashMap([]const u8),

    /// 初始化 MetaMap
    pub fn init(allocator: std.mem.Allocator) MetaMap {
        return MetaMap{
            .data = std.StringHashMap([]const u8).init(allocator),
        };
    }

    /// 添加键值对
    pub fn put(self: *MetaMap, key: []const u8, value: []const u8) !void {
        // 复制 key 和 value,确保它们的生命周期独立于调用者
        const key_copy = try self.data.allocator.dupe(u8, key);
        errdefer self.data.allocator.free(key_copy);

        const value_copy = try self.data.allocator.dupe(u8, value);
        errdefer self.data.allocator.free(value_copy);

        // 如果键已存在,释放旧的值
        if (self.data.fetchRemove(key)) |kv| {
            self.data.allocator.free(kv.key);
            self.data.allocator.free(kv.value);
        }

        try self.data.put(key_copy, value_copy);
    }

    /// 获取值
    pub fn get(self: *const MetaMap, key: []const u8) ?[]const u8 {
        return self.data.get(key);
    }

    /// 释放资源
    pub fn deinit(self: *MetaMap, allocator: std.mem.Allocator) void {
        var iter = self.data.iterator();
        while (iter.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        self.data.deinit();
    }
};

/// 消息结构体 (MSG-01, MSG-02, MSG-03, MSG-04)
pub const Message = struct {
    /// 消息主题 (MSG-01)
    type: []const u8,
    /// 消息负载 (MSG-02)
    payload: []const u8,
    /// 强类型元数据 (MSG-03)
    meta: MetaMap,
    /// 零拷贝引用计数 (MSG-04)
    ref_count: std.atomic.Value(usize),
    /// 内存分配器
    allocator: std.mem.Allocator,

    /// 初始化消息
    pub fn init(allocator: std.mem.Allocator, msg_type: []const u8, msg_payload: []const u8, msg_meta: MetaMap) !Message {
        // 复制 type 和 payload
        const type_copy = try allocator.dupe(u8, msg_type);
        errdefer allocator.free(type_copy);

        const payload_copy = try allocator.dupe(u8, msg_payload);
        errdefer allocator.free(payload_copy);

        return Message{
            .type = type_copy,
            .payload = payload_copy,
            .meta = msg_meta,
            .ref_count = std.atomic.Value(usize).init(1),
            .allocator = allocator,
        };
    }

    /// 增加引用计数 (零拷贝优化)
    pub fn ref(self: *Message) void {
        _ = self.ref_count.fetchAdd(1, .monotonic);
    }

    /// 减少引用计数,归零时释放
    pub fn unref(self: *Message) void {
        if (self.ref_count.fetchSub(1, .monotonic) == 1) {
            self.deinit();
        }
    }

    /// 释放消息资源
    pub fn deinit(self: *Message) void {
        self.allocator.free(self.type);
        self.allocator.free(self.payload);
        self.meta.deinit(self.allocator);
        // 注意: 不调用 self.allocator.destroy(self),因为 Message 可能在栈上
    }
};

/// 监听器回调参数结构体 (实现决策 D-13)
/// 提供可扩展的参数传递机制，支持I/O操作和内存管理
pub const ListenerArgs = struct {
    /// Zig 0.16 统一I/O上下文
    io: std.Io,
    /// 内存分配器
    allocator: std.mem.Allocator,

    /// 初始化ListenerArgs
    pub fn init(io: std.Io, allocator: std.mem.Allocator) ListenerArgs {
        return ListenerArgs{
            .io = io,
            .allocator = allocator,
        };
    }
};

/// 订阅者回调类型 (实现决策 D-13)
/// 回调函数可以返回错误，但错误会被捕获而不影响其他订阅者
pub const Listener = *const fn (Message, ListenerArgs) anyerror!void;

/// 错误回调类型 (实现决策 D-13)
pub const ErrorCallback = *const fn (anyerror, SubscriptionID, Message) void;

/// 错误处理回调类型
/// 当监听器执行出错时被调用
/// 参数:
///   - err: 发生的错误
///   - listener: 出错的监听器指针（包含subscription_id等信息）
///   - msg: 正在处理的消息
///   - args: 监听器参数
pub const ErrorHandler = *const fn (
    err: anyerror,
    listener: *const ListenerItem,
    msg: Message,
    args: ListenerArgs
) void;
