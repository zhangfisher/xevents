# Phase 2: 核心功能实现 - Context

**Gathered:** 2026-04-29
**Status:** Ready for planning

## Phase Boundary

实现基本的发布订阅能力，支持 post/emit/send 三种发送语义。包括：订阅注册表（支持精确和模式匹配）、并发消息投递、多订阅者执行、错误隔离机制。

## Implementation Decisions

### 订阅存储策略

- **D-01**: **使用双层索引设计** - HashMap 存储 SubscriptionID→Subscription 映射（用于取消订阅），PatternMatcher Trie 存储 主题模式→SubscriptionID 集合（用于消息路由）。查询时组合两个索引。
- **D-02**: **NodeName 分层组织** - 第一层 HashMap：NodeName → 该节点的订阅表。支持按节点快速查询所有订阅。
- **D-03**: **EventBus 全局计数器生成订阅 ID** - 使用 `std.atomic.Value(u64)`，所有节点共享一个 ID 空间。`off(sub_id)` 需要查找节点。
- **D-04**: **Phase 2 同时支持精确和模式匹配** - 复用 Phase 1 的 `PatternMatcher`（支持 * 和 ** 通配符）。订阅时根据主题格式自动选择存储位置。

### 订阅回调设计

- **D-05**: **订阅回调包含订阅上下文** - 回调签名：`fn (Message, std.StringHashMap([]const u8)) anyerror`。第二个参数是订阅上下文（HashMap），用于传递额外订阅信息和后续扩展。
- **D-06**: **订阅上下文由订阅者提供** - `on(topic, callback, context)` 允许订阅者传入自定义上下文。投递时将该上下文传递给回调。

### 并发执行模型

- **D-07**: **无限制并发** - 为每个订阅者创建一个 Future，使用 `Io.group.async` 异步执行。不需要控制并发量。
- **D-08**: **Io.Group 按需创建** - 投递消息时临时创建 `Io.Group`，任务完成后销毁。如果开销大可以实现一个简单的池以复用。
- **D-09**: **超时关闭** - `close()` 等待最多 N 毫秒（可配置，默认 5000ms）后强制返回。平衡优雅关闭和快速关闭。
- **D-10**: **无执行顺序保证** - 订阅者并发执行，不考虑顺序。最快完成的最先返回。

### post/emit/send 语义

- **D-11**: **post() 直接启动异步投递任务** - 不使用 MessageBuffer，直接为每个订阅者创建异步投递任务并立即返回。
- **D-12**: **emit() 使用 Future.awaitAll()** - 为每个订阅者创建 Future，使用 `Io.Group` 的 `awaitAll()` 阻塞等待所有完成。
- **D-13**: **send() 同步查找目标节点** - 同步调用 `bus.get(name)` 查找目标节点。如果节点不存在，返回错误。
- **D-14**: **send() 仅投递不等待** - `send()` 将消息投递到目标节点的订阅者后立即返回。不等待订阅者执行完成。

### 错误隔离与恢复

- **D-15**: **使用 Panic Handler 捕获 panic** - 为每个订阅者设置 panic handler，捕获 panic 后继续执行其他订阅者。
- **D-16**: **立即报告错误** - 每个订阅者错误发生后立即调用 `ErrorHandler`。最小化报告延迟。
- **D-17**: **异步调用 onError** - 由专门的错误处理线程异步调用 `onError`。不阻塞消息投递。
- **D-18**: **无限制错误次数** - 不限制订阅者的错误次数，持续调用 `ErrorHandler`。ErrorHandler 用户自行实现熔断等策略。

### Claude's Discretion

- **Io.Group 池化策略** - 如果按需创建 `Io.Group` 的开销过大，实现一个简单对象池。预创建一组 `Io.Group`，投递时从池中获取，完成后归还。
- **超时关闭的默认值** - `close()` 的超时默认值设为 5000ms（5秒）。可通过 `NodeOptions` 配置。
- **错误处理线程模型** - 使用单个后台线程处理所有错误，避免创建过多线程。错误信息通过通道（channel）传递。

### NodeName 双层 HashMap 结构

```zig
// EventBus 中的订阅存储结构
pub const EventBus = struct {
    // 第一层：NodeName → 该节点的订阅表
    subscriptions: std.StringHashMap(*NodeSubscriptionTable),

    // ... 其他字段
};

// 每个节点的订阅表（第二层）
pub const NodeSubscriptionTable = struct {
    // ID → Subscription 映射（用于取消订阅）
    by_id: std.HashMap(SubscriptionID, Subscription),

    // 主题模式 → SubscriptionID 集合（用于消息路由）
    by_topic: std.StringHashMap(std.ArrayList(SubscriptionID)),

    // PatternMatcher（用于模式匹配订阅）
    pattern_matcher: PatternMatcher,

    // ... 其他字段
};
```

## Canonical References

**Downstream agents MUST read these before planning or implementing.**

- `.planning/ROADMAP.md` - Phase 2 需求和成功标准
- `.planning/REQUIREMENTS.md` - CHAN-04~CHAN-06, MSG-01~MSG-03, CONC-01~CONC-04, SUB-01~SUB-03
- `.planning/phases/01-foundation/01-CONTEXT.md` - Phase 1 决策（Node、EventBus、Message、PatternMatcher）
- `.planning/phases/01-foundation/01-SUMMARY.md` - Phase 1 实现总结
- `src/eventBus.zig` - EventBus 现有实现
- `src/node.zig` - Node 现有实现
- `src/Message.zig` - Message 结构体定义
- `src/PatternMatcher.zig` - PatternMatcher 实现
- `src/ErrorHandler.zig` - ErrorHandler 实现
- `src/types.zig` - 类型定义（SubscriptionID、SubscriptionCallback 等）

## Existing Code Insights

### Reusable Assets

- **EventBus** - 已实现节点管理（create/get/destroy）、name_map（StringHashMap）、互斥锁保护
- **Node** - 已实现状态机（ACTIVE/CLOSING/CLOSED）、pending_messages 计数器、close() 等待逻辑
- **PatternMatcher** - 已实现 Trie 索引、支持 * 和 ** 通配符、O(m) 查询复杂度
- **MessageBuffer** - 已实现无锁环形缓冲区、三种满策略（Block/DiscardOldest/ReturnError）
- **ErrorHandler** - 已实现异步错误回调、panic 恢复机制
- **Message** - 已实现 type、payload、meta 字段、分配器管理

### Established Patterns

- **互斥锁保护共享状态** - EventBus 和 Node 使用 `std.atomic.Mutex` 保护内部状态
- **原子操作** - 使用 `std.atomic.Value` 进行状态和计数器的原子更新
- **错误返回** - 使用 Zig 的 `error` 机制传播错误，用户代码返回 `anyerror`
- **分配器模式** - 所有动态内存分配通过 `std.mem.Allocator`，调用者负责释放

### Integration Points

- **订阅系统** - 需要集成到 Node 和 EventBus 中。Node 添加订阅管理方法，EventBus 管理全局订阅 ID。
- **消息投递** - 需要调用 Node 的 post/emit/send 方法，使用 `std.Io.concurrent` 和 `std.Io.Group`。
- **错误处理** - 需要调用现有的 ErrorHandler，传递 SubscriptionID 和 Message。
- **模式匹配** - 需要复用 PatternMatcher，支持精确和模式匹配订阅。

## Specific Ideas

### 订阅 API 设计

```zig
// Node 订阅方法
pub fn on(
    self: *Node,
    topic: []const u8,
    callback: SubscriptionCallback,
    context: std.StringHashMap([]const u8)
) !SubscriptionID;

pub fn off(self: *Node, sub_id: SubscriptionID) void;

pub fn offAll(self: *Node) void;
```

### 消息投递 API 设计

```zig
// 异步发布（立即返回）
pub fn post(self: *Node, msg_type: []const u8, payload: []const u8, retain: bool) !void;

// 同步发布（等待所有订阅者完成）
pub fn emit(self: *Node, msg_type: []const u8, payload: []const u8, retain: bool) !void;

// 跨节点发送
pub fn send(self: *Node, target_name: []const u8, payload: []const u8) !void;
```

### Io.Group 按需创建示例

```zig
// 创建临时 Group 用于并发执行
var group = try Io.Group.init(allocator);
defer group.deinit();

// 为每个订阅者创建 Future
for (subscribers.items) |sub| {
    _ = try group.async(execSubscriber, .{sub, message});
}

// 等待所有完成（emit 使用）
try group.awaitAll();
```

### 错误处理异步执行示例

```zig
// 错误信息通过通道传递
const ErrorChannel = std.Channel(ErrorInfo);

// 错误处理线程
fn errorHandlerThread(channel: *ErrorChannel, handler: *ErrorHandler) !void {
    while (channel.receive()) |err_info| {
        handler.onError(err_info.error, err_info.sub_id, err_info.msg);
    } else {
        // 通道关闭
    }
}
```

## Deferred Ideas

None - discussion stayed within Phase 2 scope.

---

*Phase: 02-core-functionality*
*Context captured: 2026-04-29*
