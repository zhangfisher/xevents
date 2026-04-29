# Phase 2: 核心功能实现 - Pattern Map

**Mapped:** 2026-04-29
**Files analyzed:** 8
**Analogs found:** 7 / 8

## File Classification

| New/Modified File | Role | Data Flow | Closest Analog | Match Quality |
|-------------------|------|-----------|----------------|---------------|
| `src/Subscription.zig` | model | CRUD | `src/types.zig` | exact |
| `src/SubscriptionTable.zig` | service | CRUD | `src/PatternMatcher.zig` | role-match |
| `src/node.zig` (修改) | controller | request-response | `src/node.zig` | self-update |
| `src/eventBus.zig` (修改) | controller | request-response | `src/eventBus.zig` | self-update |
| `tests/test_subscription.zig` | test | N/A | `tests/test_node.zig` | exact |
| `tests/test_delivery.zig` | test | event-driven | `tests/test_eventbus.zig` | role-match |
| `tests/test_concurrent_delivery.zig` | test | event-driven | `tests/test_node.zig` | role-match |
| `examples/pubsub_demo.zig` | example | event-driven | (无现有示例) | no-analog |

## Pattern Assignments

### `src/Subscription.zig` (model, CRUD)

**Analog:** `src/types.zig` (SubscriptionID, SubscriptionCallback 定义)

**Imports pattern** (lines 1-6):
```zig
const std = @import("std");

/// 订阅者唯一标识符类型
pub const SubscriptionID = u64;
```

**结构体定义模式** (lines 64-114, Message 结构体):
```zig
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

    /// 释放消息资源
    pub fn deinit(self: *Message) void {
        self.allocator.free(self.type);
        self.allocator.free(self.payload);
        self.meta.deinit(self.allocator);
        // 注意: 不调用 self.allocator.destroy(self),因为 Message 可能在栈上
    }
};
```

**应用于 Subscription：**
- 定义 Subscription 结构体，包含 id、topic_pattern、callback、context、node_name 字段
- 实现 init() 和 deinit() 方法
- 使用 std.mem.Allocator 管理内存
- 复制字符串字段确保生命周期独立

---

### `src/SubscriptionTable.zig` (service, CRUD)

**Analog:** `src/PatternMatcher.zig` (模式匹配和索引管理)

**Imports 模式** (lines 1-4):
```zig
const std = @import("std");

/// 主题段类型
const SegmentType = enum {
    EXACT,           // 精确匹配段
    WILDCARD,        // * 通配符（匹配任意一段）
    DOUBLE_WILDCARD, // ** 通配符（匹配所有后续段）
};
```

**HashMap 使用模式** (lines 72-83):
```zig
/// 模式匹配器
pub const PatternMatcher = struct {
    allocator: std.mem.Allocator,
    pattern_cache: std.StringHashMap(CompiledPattern),
    mutex: std.atomic.Mutex,

    /// 初始化模式匹配器
    pub fn init(allocator: std.mem.Allocator) !PatternMatcher {
        return PatternMatcher{
            .allocator = allocator,
            .pattern_cache = std.StringHashMap(CompiledPattern).init(allocator),
            .mutex = .unlocked,
        };
    }
```

**互斥锁保护模式** (lines 86-101):
```zig
    /// 清理资源
    pub fn deinit(self: *PatternMatcher) void {
        var iter = self.pattern_cache.iterator();
        while (iter.next()) |entry| {
            // 释放编译后的模式段中的 EXACT 类型的值
            for (entry.value_ptr.segments) |segment| {
                if (segment.type == .EXACT) {
                    self.allocator.free(segment.value);
                }
            }
            // 释放编译后的模式段数组
            self.allocator.free(entry.value_ptr.segments);
            // 释放缓存的模式字符串键
            self.allocator.free(entry.key_ptr.*);
        }
        self.pattern_cache.deinit();
    }
```

**应用于 SubscriptionTable：**
- 实现 NodeSubscriptionTable 结构体（双层 HashMap：by_id, by_topic）
- 复用 PatternMatcher 进行模式匹配
- 使用 std.atomic.Mutex 保护并发访问
- 实现 add()、remove()、getByTopic()、getById() 方法
- 正确处理内存分配和释放（deinit 时遍历 HashMap）

---

### `src/node.zig` (修改) (controller, request-response)

**Analog:** 自我更新 - 现有 `src/node.zig`

**现有结构体字段** (lines 12-24):
```zig
/// Node 结构体（Phase 1 基础版本）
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
```

**添加新字段模式：**
- 在现有结构体中添加 `subscriptions: *SubscriptionTable` 字段
- 添加 `subscription_id_counter: std.atomic.Value(u64)` 用于生成唯一订阅ID

**方法添加模式** (lines 24-57, init 方法):
```zig
    /// 初始化 Node
    pub fn init(allocator: std.mem.Allocator, id: NodeID, name: []const u8, options: NodeOptions) !Node {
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

        return Node{
            .id = id,
            .name = name_copy,
            .config = options,
            .state = std.atomic.Value(NodeState).init(.Active),
            .pending_messages = std.atomic.Value(usize).init(0),
            .allocator = allocator,
            .mutex = .unlocked,
            .buffer = buffer_ptr,
        };
    }
```

**应用于 node.zig：**
- 在 init() 方法中初始化 SubscriptionTable
- 添加 on()、off()、offAll() 方法实现订阅管理
- 添加 post()、emit()、send() 方法实现消息投递
- 使用互斥锁保护订阅表访问
- 在 deinit() 中清理订阅表资源

---

### `src/eventBus.zig` (修改) (controller, request-response)

**Analog:** 自我更新 - 现有 `src/eventBus.zig`

**现有字段** (lines 18-24):
```zig
/// EventBus 结构体（CHAN-01 需求）
pub const EventBus = struct {
    nodes: std.HashMap(NodeID, *Node),     // ID → Node 映射
    name_map: std.StringHashMap(NodeID),   // name → ID 映射（用于快速名称查找）
    next_id: std.atomic.Value(NodeID),     // 下一个可用的 Node ID
    mutex: std.atomic.Mutex,               // 保护共享状态
    allocator: std.mem.Allocator,
```

**添加全局订阅ID计数器模式** (lines 30-33):
```zig
        return EventBus{
            .nodes = std.HashMap(NodeID, *Node).init(allocator),
            .name_map = std.StringHashMap(NodeID).init(allocator),
            .next_id = std.atomic.Value(NodeID).init(1), // 从 1 开始，0 保留
            .mutex = .unlocked,
            .allocator = allocator,
        };
```

**应用于 eventBus.zig：**
- 添加 `next_subscription_id: std.atomic.Value(u64)` 字段（全局订阅ID生成器）
- 提供 `generateSubscriptionId()` 原子方法
- 修改 create() 方法，在创建 Node 时传入 EventBus 引用（用于全局订阅ID）
- 保持现有的互斥锁保护模式

---

### `tests/test_subscription.zig` (test, N/A)

**Analog:** `tests/test_node.zig` (结构体初始化和验证测试)

**测试用例结构模式** (lines 7-24):
```zig
test "Node 初始化 - 验证 ID、名称、配置正确" {
    const allocator = std.testing.allocator;

    // 创建默认配置
    const options = NodeOptions.initDefault();

    // 初始化 Node
    var node = try Node.init(allocator, 1, "test-node", options);
    defer node.deinit();

    // 验证 ID
    try std.testing.expectEqual(@as(u64, 1), node.getId());

    // 验证名称
    try std.testing.expectEqualStrings("test-node", node.getName());

    // 验证初始状态为 Active
    try std.testing.expectEqual(NodeState.Active, node.getState());
}
```

**错误处理测试模式** (lines 96-103):
```zig
test "Node 名称验证 - 拒绝空名称" {
    const allocator = std.testing.allocator;
    const options = NodeOptions.initDefault();

    // 空名称应该返回错误
    const result = Node.init(allocator, 1, "", options);
    try std.testing.expectError(error.InvalidName, result);
}
```

**应用于 test_subscription.zig：**
- 测试 Subscription 初始化和字段验证
- 测试精确匹配订阅和模式匹配订阅
- 测试订阅上下文传递
- 测试订阅ID唯一性
- 使用 defer 确保资源清理
- 使用 std.testing.expectEqual 和 expectEqualStrings 进行断言

---

### `tests/test_delivery.zig` (test, event-driven)

**Analog:** `tests/test_eventbus.zig` (并发操作测试)

**并发测试模式** (lines 120-156):
```zig
test "EventBus 并发创建 node" {
    const allocator = std.testing.allocator;
    var bus = try EventBus.init(allocator);
    defer bus.deinit();

    const num_threads: usize = 10;
    const nodes_per_thread: usize = 10;
    var threads: [num_threads]std.Thread = undefined;

    // 启动多个线程同时创建 node
    var i: usize = 0;
    while (i < num_threads) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn createNodes(b: *EventBus, count: usize, start_idx: usize) !void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    const node_name = try std.fmt.allocPrint(std.testing.allocator, "node-{d}-{d}", .{ start_idx, j });
                    defer std.testing.allocator.free(node_name);

                    const options = NodeOptions.initDefault();
                    _ = b.create(node_name, options) catch |err| {
                        // 预期不会有错误（除了可能的竞争条件）
                        std.debug.print("Error creating node: {}\n", .{err});
                    };
                }
            }
        }.createNodes, .{ &bus, nodes_per_thread, i });
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证所有 node 都创建成功
    const expected_count = num_threads * nodes_per_thread;
    const actual_count = bus.getNodeCount();
    try std.testing.expectEqual(expected_count, actual_count);
}
```

**应用于 test_delivery.zig：**
- 测试 post() 异步投递（立即返回）
- 测试 emit() 同步投递（等待所有订阅者完成）
- 测试 send() 跨节点投递
- 测试精确匹配和模式匹配路由
- 测试多个订阅者并发执行
- 测试错误隔离（一个订阅者失败不影响其他）

---

### `tests/test_concurrent_delivery.zig` (test, event-driven)

**Analog:** `tests/test_node.zig` (并发状态和计数器测试)

**原子操作测试模式** (lines 131-158):
```zig
test "Node pending_messages 计数器线程安全" {
    const allocator = std.testing.allocator;
    const options = NodeOptions.initDefault();

    var node = try Node.init(allocator, 1, "test-node", options);
    defer node.deinit();

    // 创建多个线程同时增加和减少计数
    var threads: [10]std.Thread = undefined;
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn modifyCount(n: *Node, count: usize) void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    n.incrementPendingMessages();
                    n.decrementPendingMessages();
                }
            }
        }.modifyCount, .{&node, 100});
    }

    // 等待所有线程完成
    for (threads) |t| t.join();

    // 验证最终计数归零
    try std.testing.expectEqual(@as(usize, 0), node.getPendingMessages());
}
```

**应用于 test_concurrent_delivery.zig：**
- 测试高并发场景下的消息投递（100+ 线程）
- 测试 Io.Group 按需创建和销毁
- 测试超时关闭机制
- 测试 panic 捕获和恢复
- 测试错误处理异步调用
- 验证无数据竞争和内存泄漏

---

### `examples/pubsub_demo.zig` (example, event-driven)

**Analog:** 无现有示例文件

**参考模式（来自 src/eventBus.zig 初始化和使用）** (lines 26-76):
```zig
    /// 初始化 EventBus
    pub fn init(allocator: std.mem.Allocator) !EventBus {
        return EventBus{
            .nodes = std.HashMap(NodeID, *Node).init(allocator),
            .name_map = std.StringHashMap(NodeID).init(allocator),
            .next_id = std.atomic.Value(NodeID).init(1), // 从 1 开始，0 保留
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

        // 创建 Node
        const node = try self.allocator.create(Node);
        node.* = try Node.init(self.allocator, id, name, options);

        // 添加到映射表
        try self.nodes.put(id, node);
        try self.name_map.put(name, id);

        return id;
    }
```

**应用于 pubsub_demo.zig：**
- 创建 EventBus 实例
- 创建多个 Node（传感器、处理器、显示器）
- 演示订阅注册（精确匹配和模式匹配）
- 演示 post() 异步发布
- 演示 emit() 同步发布
- 演示 send() 跨节点通信
- 演示错误处理和恢复
- 展示实际应用场景（传感器数据处理）

---

## Shared Patterns

### 互斥锁保护共享状态

**Source:** `src/eventBus.zig` (lines 49-52, 104-107)
**Apply to:** 所有包含共享状态的结构体（EventBus, Node, SubscriptionTable）

```zig
// 获取互斥锁
while (!self.mutex.tryLock()) {
    std.atomic.spinLoopHint();
}
defer self.mutex.unlock();
```

### 原子操作

**Source:** `src/node.zig` (lines 51-52, 82)
**Apply to:** 所有计数器和状态字段

```zig
// 初始化原子值
std.atomic.Value(NodeState).init(.Active)
std.atomic.Value(usize).init(0)

// 原子加载
self.state.load(.monotonic)
self.pending_messages.load(.acquire)

// 原子存储和交换
self.state.swap(.Closing, .monotonic)
self.pending_messages.fetchAdd(1, .monotonic)
```

### 错误返回和验证

**Source:** `src/eventBus.zig` (lines 38-46, 55-62)
**Apply to:** 所有公共接口方法

```zig
// 参数验证
if (name.len == 0) {
    return error.InvalidName;
}

if (name.len > 255) {
    return error.NameTooLong;
}

// 状态检查
if (self.name_map.get(name)) |_| {
    return error.DuplicateName;
}

if (self.nodes.count() >= 10_000) {
    return error.TooManyNodes;
}
```

### 内存管理模式

**Source:** `src/node.zig` (lines 36-45, 116-118)
**Apply to:** 所有涉及动态内存分配的结构体

```zig
// 分配并复制字符串
const name_copy = try allocator.dupe(u8, name);
errdefer allocator.free(name_copy);

// 创建嵌套结构体
const buffer = try allocator.create(MessageBuffer);
buffer.* = try MessageBuffer.init(allocator, options.buffer_capacity, options.buffer_full_policy);

// 清理资源
if (self.buffer) |buf| {
    buf.deinit();
    self.allocator.destroy(buf);
}
self.allocator.free(self.name);
```

### 测试资源清理模式

**Source:** `tests/test_node.zig` (lines 14-15)
**Apply to:** 所有测试用例

```zig
var node = try Node.init(allocator, 1, "test-node", options);
defer node.deinit();
```

### 并发测试模式

**Source:** `tests/test_eventbus.zig` (lines 132-150)
**Apply to:** 所有并发相关测试

```zig
// 创建线程数组
var threads: [num_threads]std.Thread = undefined;

// 启动线程
var i: usize = 0;
while (i < num_threads) : (i += 1) {
    threads[i] = try std.Thread.spawn(.{}, struct {
        fn worker(ctx: *Context) !void {
            // 工作逻辑
        }
    }.worker, .{&context});
}

// 等待完成
for (threads) |t| t.join();
```

---

## No Analog Found

| File | Role | Data Flow | Reason |
|------|------|-----------|--------|
| `examples/pubsub_demo.zig` | example | event-driven | 项目中尚无示例文件，这是第一个示例 |

**建议：** 参考 RESEARCH.md 中的示例代码结构和 CONTEXT.md 中的 API 设计，创建一个清晰展示发布订阅功能的演示程序。

---

## Metadata

**Analog search scope:** src/, tests/
**Files scanned:** 10 (src/*.zig, tests/*.zig)
**Pattern extraction date:** 2026-04-29

**Key findings:**
1. 项目使用 Zig 0.16 API
2. 强调线程安全（互斥锁 + 原子操作）
3. 严格的内存管理（分配器模式，defer 清理）
4. 完善的错误处理（返回错误，参数验证）
5. 测试驱动开发（每个模块都有对应测试）
6. 中文注释和文档
