# Phase 1: 基础组件构建 - Context

**Gathered:** 2026-04-28
**Updated:** 2026-04-28
**Status:** Ready for planning

## Phase Boundary

构建独立、可测试的基础模块，为后续核心功能提供稳固基础。包括：PatternMatcher（主题模式匹配引擎）、MessageBuffer（线程安全的环形缓冲区）、ErrorHandler（错误隔离）、SubscriptionRegistry（订阅注册表）、EventBus（全局管理器）和 NodeOptions/EventBusOptions（配置系统）。

此阶段交付的是独立的、可测试的组件，不是完整的发布订阅系统。

## Implementation Decisions

### PatternMatcher 实现
- **D-01**: 使用 Trie 索引优化实现，支持 O(m) 复杂度查询（m=主题段数）
- **D-02**: Trie 节点同时存储精确匹配和通配符订阅者，查询时合并结果
- **D-03**: ** 通配符（匹配所有后续段）使用子树递归处理
- **D-04**: 需要缓存编译后的 CompiledPattern，避免重复解析

### MessageBuffer 并发策略
- **D-05**: 使用无锁 CAS（Compare-And-Swap）操作实现线程安全
- **D-06**: 动态扩容策略，缓冲区满时自动分配更大的数组
- **D-07**: CAS 操作失败时有限重试+回退到互斥锁机制
- **D-08**: 不支持批量消息操作，仅支持单个消息的 push/pop

### 错误处理接口设计
- **D-13**: onError 回调签名为 `fn (error: anyerror, subscription_id: SubscriptionID, message: Message) void`
- **D-14**: 使用 anyerror 类型接受所有错误（灵活但失去类型信息）
- **D-15**: onError 回调异步调用，不阻塞消息分发线程
- **D-16**: onError 回调内部的 panic 不捕获，直接传播

### EventBusOptions 全局配置
- **D-17**: EventBusOptions 作为全局配置中心，包含 allocator、error_handler、buffer_config
- **D-18**: BufferOptions 完全全局配置，所有 Node 共享同一缓冲区配置
- **D-25**: Retain 消息在 EventBus 级别全局存储（HashMap: "<node_name>" → （hashMap: "<type>" -> Message）
- **D-31**: EventBusOptions 包含 meta 字段，提供全局默认元数据

```zig
pub const EventBusOptions = struct {
    allocator: std.mem.Allocator,
    error_handler: ErrorHandler,
    buffer_config: BufferOptions = .{},
    meta: MessageMeta = .{},  // 全局默认 meta
};

pub const BufferOptions = struct {
    size: usize = 1024,
    policy: BufferFullPolicy = .blocking,
    dynamic_expand: bool = false,
    expand_factor: usize = 2,
    max_capacity: ?usize = null,
};

pub const BufferFullPolicy = enum {
    blocking,
    discard_oldest,
    return_error,
};
```

### NodeOptions 节点配置
- **D-19**: NodeOptions 简化为 enabled + meta，不包含缓冲区配置
- **D-20**: Node 的 meta 字段与 EventBus.meta 合并，字段级覆盖策略
- **D-30**: Node 包含 Stats 结构用于统计信息
- **D-33**: Meta 合并使用 Optional 字段，null 值继承全局配置
- **D-36**: timestamp 在 post/emit/send 调用时动态生成

```zig
pub const NodeOptions = struct {
    enabled: bool = true,
    meta: ?MessageMeta = null,  // null 表示完全使用全局 meta
};

pub const MessageMeta = struct {
    source: ?[]const u8 = null,     // null 表示使用全局值
    priority: ?Priority = null,     // null 表示使用全局值
    timestamp: i64 = 0,             // 总是在发送时生成
};

pub const Priority = enum {
    low,
    normal,
    high,
};

// Meta 合并函数
fn mergeMeta(global: MessageMeta, local: ?MessageMeta) MessageMeta {
    if (local) |m| {
        return .{
            .source = m.source orelse global.source,
            .priority = m.priority orelse global.priority,
            .timestamp = std.time.nanoTimestamp(),
        };
    }
    return .{
        .source = global.source,
        .priority = global.priority,
        .timestamp = std.time.nanoTimestamp(),
    };
}
```

### SubscriptionRegistry 订阅注册表
- **D-22**: 多订阅者支持，使用 HashMap<pattern, ArrayList(Subscription)>
- **D-23**: Subscription 包含完整字段：id、pattern、callback、node
- **D-24**: match() 方法返回 []const Subscription，由调用者执行回调
- **D-28**: onAny 订阅独立实现，使用独立的 HashMap 存储

```zig
pub const SubscriptionRegistry = struct {
    // 模式订阅：pattern → 订阅者列表
    pattern_subscriptions: std.StringHashMap(std.ArrayList(Subscription)),
    
    // onAny 订阅：node_name → 订阅者列表
    any_subscriptions: std.StringHashMap(std.ArrayList(AnySubscription)),
    
    next_id: std.atomic.Atomic(usize),
    mutex: std.Thread.Mutex,
    allocator: std.mem.Allocator,
};

pub const Subscription = struct {
    id: SubscriptionID,
    pattern: []const u8,
    callback: SubscriptionCallback,
    node: ?*Node,
};

pub const AnySubscription = struct {
    id: SubscriptionID,
    target_node: []const u8,
    callback: SubscriptionCallback,
    subscriber: *Node,
};
```

### Retain 消息机制
- **D-25**: 每个消息类型只保留最新的一条 retain=true 消息
- **D-26**: 新订阅者在 on(type, callback) 后立即接收保留的消息
- **D-27**: clearRetainMessages(node_name, ?type) — type 可选，null 表示清除该节点所有 retain

```zig
// 发布 retain 消息
node.post(message, retain=true)
node.emit(message, retain=true)

// 清除 retain 消息
bus.clearRetainMessages(node_name, type)  // type 可选
```

### onAny 跨节点订阅
- **D-28**: onAny(nodeName, callback) 独立实现，有独立的存储和匹配逻辑
- **D-29**: AnySubscription 包含 target_node、callback、subscriber 字段

```zig
// 订阅指定节点的所有消息
node.onAny("sensor-001", callback)
```

### Node API 设计
- **D-34**: 简化 API：post/emit 使用 (type, payload, retain)，发送到当前节点
- **D-37**: 完整 API：postMessage/emitMessage/sendMessage 接受完整 Message
- **D-42**: 统一主题路由：message.type 格式为 "<节点名称>/<主题>"
- **D-43**: send/sendMessage 支持"<节点>"
- **D-44**: postMessage/emitMessage 发送到当前节点（不需要 target 参数）
- **D-45**: send("node", payload) 等效于发送 message.type="<node>/data"
- **D-46**: onData 便捷方法：订阅 "<当前节点>/data" 消息
- **D-36**: timestamp 在 API 调用时动态生成，反映发送时间
- **D-38**: Message 结构包含 type、payload、meta（timestamp 在 meta 中）
- **D-39**: Meta 三层合并策略：message.meta > node.meta > bus.meta

```zig
pub const Message = struct {
    type: []const u8,  // 格式："节点名称/主题/..."
    payload: []const u8,
    meta: MessageMeta,
};

// 简化 API（发送到当前节点）,type自动添加当前节点名称前缀
pub fn post(type: []const u8, payload: []const u8, retain: bool) !void
pub fn emit(type: []const u8, payload: []const u8, retain: bool) !void

// 跨节点发送 
pub fn send(node:[]const u8, target: []const u8, payload: []const u8) !void

// 完整 Message API（发送到当前节点）,message.type自动添加当前节点名称前缀
pub fn postMessage(message: Message, retain: bool) !void
pub fn emitMessage(message: Message, retain: bool) !void

// 跨节点完整发送 
pub fn sendMessage(target: []const u8, message: Message) !void

// 新增：onData 便捷方法
pub fn onData(node: *Node, callback: SubscriptionCallback) !SubscriptionID

// 三层 Meta 合并
fn mergeMetaThree(bus: MessageMeta, node: ?MessageMeta, msg: MessageMeta) MessageMeta {
    const node_meta = node orelse bus;
    const merged = mergeTwo(bus, node_meta);
    return mergeTwo(merged, msg);
}

fn mergeTwo(base: MessageMeta, override: MessageMeta) MessageMeta {
    return .{
        .source = override.source orelse base.source,
        .priority = override.priority orelse base.priority,
        .timestamp = std.time.nanoTimestamp(),
    };
}
```

### 主题构造规则

| API 调用 | message.type | 触发主题 | 订阅方式 |
|---------|-------------|---------|---------|
| `post("temp", data, false)` | `sensor-001/temp` | `sensor-001/temp` | `on("sensor-001/temp")` |
| `postMessage({.type="x"}, false)` | `sensor-001/x` | `sensor-001/x` | `on("sensor-001/x")` |
| `send("processor", payload)` | `processor/data` | `processor/data` | `on("processor/data")` 或 `onData()` |
| `send("proc", payload)` | `proc/data` | `proc/data` | `on("proc/data")` |
| `sendMessage("proc", msg)` | `proc/data` | `proc/data` | `on("proc/data")` 或 `onData()` |

### API 使用示例

```zig
const sensor = try bus.create("sensor-001", .{});
const processor = try bus.create("processor", .{});

// 1. 发送到当前节点自己的订阅者
sensor.post("temperature", data, false);
// → message.type = "sensor-001/temperature"
// → 订阅：processor.on("sensor-001/temperature", callback)

sensor.postMessage(.{.type = "alert", .payload = msg}, false);
// → message.type = "sensor-001/alert"
// → 订阅：processor.on("sensor-001/alert", callback)

// 2. 发送到其他节点（data 类型）
sensor.send("processor", payload);
// → message.type = "processor/data"
// → 订阅：processor.onData(callback)
// → 等同于：processor.on("processor/data", callback)

// 3. 发送到其他节点（指定主题）
sensor.send("processor", payload);
// → message.type = "processor/data"
// → 订阅：processor.on("processor/data", callback)

sensor.sendMessage("processor", .{.type = "x", .payload = err});
// → message.type = "processor/data"
// → 订阅：processor.on("processor/data", callback)

// 4. onData 便捷订阅
processor.onData(callback);
// 接收所有发送到 processor 的 "data" 类型消息
// 等同于：processor.on("processor/data", callback)

// 使用场景：
// sensor.send("processor", data)  → processor 收到消息
// processor.onData(handleData)   → handleData 被调用
```

### 订阅 API 对比

| API | 订阅目标 | 示例 |
|-----|---------|------|
| `on(pattern, callback)` | 任意主题模式 | `on("sensor-001/temp", cb)` |
| `onData(callback)` | 当前节点的 data 类型 | `onData(cb)` 等同于 `on("sensor-001/data", cb)` |
| `onAny(nodeName, callback)` | 指定节点的所有消息 | `onAny("sensor-001", cb)` 接收所有 `sensor-001/*` |

 
### 统计信息收集
- **D-30**: EventBus 和 Node 都包含 Stats 结构，收集发送/接收消息数和字节数

```zig
pub const Stats = struct {
    messages_sent: u64 = 0,
    messages_received: u64 = 0,
    bytes_sent: u64 = 0,
    bytes_received: u64 = 0,
    mutex: std.Thread.Mutex,
    
    pub fn get(stats: *Stats) Stats
    pub fn reset(stats: *Stats) void
};
```

### Claude's Discretion
- PatternMatcher Trie 节点的具体内存布局
- MessageBuffer 动态扩容的触发阈值和扩容倍数
- ErrorHandler 异步调用的线程池大小
- Stats 结构的线程安全实现细节

## Specific Ideas

无特定参考 — 遵循 Zig 0.16 标准库的最佳实践

## Canonical References

**Downstream agents MUST read these before planning or implementing.**

### Phase Definition
- `.planning/ROADMAP.md` §Phase 1 - 阶段目标、需求和成功标准
- `.planning/REQUIREMENTS.md` §Node Operations, §Configuration - CHAN-01~03, CHAN-07, CFG-01~04 需求定义
- `.planning/REQUIREMENTS.md` §Concurrency & Error Handling - CONC-05 状态机需求
- `.planning/REQUIREMENTS.md` §Subscription Management - SUB-01~03 基础订阅需求

### Architecture Design
- `.planning/research/ARCHITECTURE.md` §Phase 1: 基础组件 - 组件列表和构建顺序
- `.planning/research/ARCHITECTURE.md` §Core Components - PatternMatcher, MessageBuffer, ErrorHandler, SubscriptionRegistry 详细设计
- `.planning/research/ARCHITECTURE.md` §Concurrency Model - 线程安全策略和同步原语

### Technical Stack
- `.planning/research/STACK.md` §Required Data Structures - PatternMatcher, MessageBuffer, SubscriptionRegistry 字段定义
- `.planning/research/STACK.md` §Zig 0.16 特定考虑 - 并发原语使用指南

### Pitfalls to Avoid
- `.planning/research/PITFALLS.md` §Memory Safety - 零拷贝引用生命周期、Arena 分配器批量释放
- `.planning/research/PITFALLS.md` §Concurrency Issues - 缓冲区边界检查竞态条件、订阅者注册/注销竞态
- `.planning/research/PITFALLS.md` §Performance Pitfalls - 通配符匹配性能陷阱

## Existing Code Insights

### Reusable Assets
- `src/main.zig` - 现有的 Zig 0.16 项目结构示例
- `build.zig` - 构建系统配置，可作为测试配置参考

### Established Patterns
- 使用 Zig 0.16 的 `std.Thread.Mutex` 和 `std.atomic.Atomic` 进行并发控制
- 使用测试块 `test "test name" { ... }` 组织单元测试
- 错误处理使用 Zig 的错误联合类型 `!T`

### Integration Points
- Phase 2 (核心功能实现) 将使用 Phase 1 的所有组件
- PatternMatcher 被 SubscriptionRegistry 使用
- MessageBuffer 被 Node 使用
- ErrorHandler 被 Node 和 MessageRouter 使用
- SubscriptionRegistry 被 Node 使用

## Deferred Ideas

无 — 讨论保持在阶段范围内

---
*Phase: 01-foundation*
*Context gathered: 2026-04-28*
*Context updated: 2026-04-28*
