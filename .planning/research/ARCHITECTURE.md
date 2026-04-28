# Architecture Research: 消息系统/EventBus

## Core Components

### ChannelManager
- **Responsibility**: 统一管理所有 channel 的生命周期（创建、获取、销毁）和全局配置
- **Interfaces**:
  - `createChannel(name: []const u8, config: ChannelConfig) !ChannelID`
  - `getChannel(id: ChannelID) ?*Channel`
  - `getChannelByName(name: []const u8) ?*Channel`
  - `destroyChannel(id: ChannelID) void`
  - `onError(callback: ErrorHandler) void` - 全局错误处理回调
- **Dependencies**:
  - Channel（拥有多个 channel 实例）
  - std.Io.Group（用于管理异步任务）
  - 互斥锁（保护 channel 注册表）

### Channel
- **Responsibility**: 单个消息通道的核心实现，管理消息缓冲、订阅者和消息分发
- **Interfaces**:
  - `post(message: Message) !void` - 异步发布到缓冲区，立即返回
  - `emit(message: Message) !void` - 同步发布，等待所有订阅者处理完成
  - `send(targetChannelName: []const u8, message: Message) !void` - 跨 channel 发送
  - `subscribe(pattern: []const u8, callback: SubscriptionCallback) !SubscriptionID`
  - `unsubscribe(subscription_id: SubscriptionID) void`
  - `unsubscribeAll() void`
- **Dependencies**:
  - SubscriptionRegistry（管理订阅者）
  - MessageBuffer（环形缓冲区）
  - MessageRouter/Dispatcher（消息路由和分发）
  - std.Io.Group（并发执行）

### SubscriptionRegistry
- **Responsibility**: 管理所有订阅关系，支持通配符模式匹配
- **Interfaces**:
  - `register(pattern: []const u8, callback: SubscriptionCallback) !SubscriptionID`
  - `unregister(id: SubscriptionID) void`
  - `match(topic: []const u8) []const Subscription` - 返回匹配的订阅
  - `clear() void` - 清除所有订阅
- **Dependencies**:
  - PatternMatcher（通配符匹配引擎）
  - 互斥锁（保护订阅表）

### MessageRouter/Dispatcher
- **Responsibility**: 将消息路由到匹配的订阅者，管理并发分发和错误隔离
- **Interfaces**:
  - `dispatch(message: Message, subscriptions: []const Subscription) !void`
  - `dispatchAsync(message: Message, subscriptions: []const Subscription) !void`
  - `dispatchSync(message: Message, subscriptions: []const Subscription) !void`
- **Dependencies**:
  - std.Io.Group（并发执行订阅者回调）
  - ErrorHandler（错误处理和隔离）
  - MessageBuffer（零拷贝消息访问）

### MessageBuffer
- **Responsibility**: 线程安全的环形缓冲区，实现零拷贝消息存储
- **Interfaces**:
  - `push(message: Message) !void` - 添加消息
  - `pop() ?Message` - 取出消息
  - `peek() ?Message` - 查看最新消息
  - `isFull() bool`
  - `isEmpty() bool`
- **Dependencies**:
  - 原子操作或互斥锁（线程安全）
  - 内存分配器（消息存储）

### PatternMatcher
- **Responsibility**: 主题模式的匹配引擎，支持通配符
- **Interfaces**:
  - `match(pattern: []const u8, topic: []const u8) bool`
  - `compile(pattern: []const u8) !CompiledPattern` - 预编译模式优化性能
- **Dependencies**: 无（纯函数式）

### ErrorHandler
- **Responsibility**: 隔离和处理订阅者错误，防止级联失败
- **Interfaces**:
  - `handle(subscription_id: SubscriptionID, error: anyerror) void`
  - `setPolicy(policy: ErrorPolicy) void` - Retry, Skip, DeadLetter 等
- **Dependencies**:
  - 日志系统（记录错误）
  - 重试机制（可选）

## Component Interaction

```
[应用代码]
    ↓
[ChannelManager] → [Channel 1, Channel 2, ...]
    ↓                   ↓
[订阅/发布]      [MessageBuffer] + [SubscriptionRegistry]
                      ↓
                 [MessageRouter/Dispatcher]
                      ↓
                 [std.Io.Group]
                      ↓
              [订阅者 Callback 1, 2, ...]
                      ↓
                 [ErrorHandler]
```

### Data Flow

#### 发布流程（post - 异步）
1. **应用调用** `channel.post(message)` 
2. **Channel** 验证消息格式，创建零拷贝消息引用
3. **MessageBuffer** 将消息添加到环形缓冲区（应用策略：阻塞/丢弃/返回错误）
4. **Channel** 立即返回，不等待订阅者处理
5. **后台任务**（通过 std.Io.Group）异步从缓冲区取消息并分发

#### 发布流程（emit - 同步）
1. **应用调用** `channel.emit(message)`
2. **Channel** 验证消息格式
3. **SubscriptionRegistry** 查找所有匹配的订阅
4. **MessageRouter** 使用 `std.Io.concurrent` 并发调用所有订阅者
5. **Channel** 等待所有订阅者完成（或错误处理）
6. **返回结果**（成功/失败）

#### 跨 Channel 发送
1. **Channel A** 收到 `send(targetChannelName, message)` 调用
2. **ChannelManager** 查找目标 channel
3. **目标 Channel** 执行正常的 post/emit 流程

#### 订阅流程
1. **应用调用** `channel.subscribe(pattern, callback)`
2. **PatternMatcher** 编译并验证模式
3. **SubscriptionRegistry** 注册订阅，返回唯一 SubscriptionID
4. **后续消息** 自动匹配并路由到该订阅

## Build Order

### Phase 1: 基础组件（Foundation）
**组件**:
- PatternMatcher（纯函数，无依赖）
- MessageBuffer（环形缓冲区，线程安全）
- SubscriptionRegistry（订阅管理）
- ErrorHandler（错误处理）

**原因**:
- 这些是独立的基础模块
- PatternMatcher 和 ErrorHandler 可以独立测试
- MessageBuffer 是核心数据结构，需要首先实现
- SubscriptionRegistry 依赖 PatternMatcher，但相对独立

### Phase 2: 核心功能（Core）
**组件**:
- Channel（整合 Phase 1 组件）
- MessageRouter/Dispatcher（分发逻辑）
- ChannelManager（全局管理）

**原因**:
- Channel 需要所有 Phase 1 组件
- MessageRouter 需要理解 std.Io.Group 和并发模型
- ChannelManager 依赖 Channel 的完整实现
- 这是系统的核心功能，提供基本的发布订阅能力

### Phase 3: 高级特性（Advanced）
**组件**:
- 零拷贝优化（消息共享引用）
- 性能监控和统计
- 背压策略（BufferFullPolicy）
- 死信队列（DeadLetterQueue）

**原因**:
- 依赖 Phase 2 的稳定基础
- 可以在基础功能正常后逐步添加
- 性能优化需要先有可工作的系统
- 高级特性可以增量实现，不影响核心功能

## Concurrency Model

### Thread Safety
- **ChannelManager**: 使用 `std.Thread.Mutex` 保护 channel 注册表的访问
- **Channel**: 
  - MessageBuffer 使用原子操作或专用互斥锁（避免持有 Channel 大锁）
  - SubscriptionRegistry 使用读写锁（读多写少场景）
- **MessageBuffer**: 
  - 单生产者/单消费者（SPSC）场景可使用无锁环形缓冲区
  - 多生产者/多消费者（MPMC）场景使用 CAS 操作或互斥锁
- **订阅回调**: 假定线程不安全，由调用者保证同步

### Synchronization
- **发布操作**: 
  - `post()` 使用快速路径（仅加 MessageBuffer 锁）
  - `emit()` 需要等待所有订阅者，使用 `std.Io.Group.wait()`
- **订阅操作**: 
  - 注册/取消订阅需要持有 SubscriptionRegistry 锁
  - 消息分发时获取订阅者快照，避免长时间持锁
- **跨线程通信**: 使用 Zig 0.16 的 `std.Io.concurrent` 确保并发执行

### Performance Considerations
- **热路径（Hot Paths）**:
  - `channel.post()` - 需要极低延迟（目标：< 100ns）
  - 消息分发 - 使用 `std.Io.concurrent` 并行调用订阅者
  - 模式匹配 - 预编译模式，缓存匹配结果

- **潜在瓶颈**:
  - MessageBuffer 的锁竞争（使用无锁算法缓解）
  - 订阅者回调慢（建议使用异步处理，不阻塞调度器）
  - 模式匹配复杂度（使用 Trie 或哈希表优化）

- **优化策略**:
  - 零拷贝：订阅者共享消息引用，避免复制
  - 批量分发：一次性调度多个消息到同一订阅者
  - CPU 亲和性：避免线程迁移导致的缓存失效
  - 内存池：预分配消息对象，减少分配器压力

### 内存管理
- **消息生命周期**:
  - 使用引用计数（`std.atomic.Atomic(usize)`）跟踪消息
  - 最后一个订阅者处理完成后释放消息
  - 支持外部内存（避免复制，仅增加引用计数）

- **缓冲区策略**:
  - 固定大小环形缓冲区（避免运行时分配）
  - 可配置溢出策略（Blocking, DiscardOldest, ReturnError）
  - 支持动态扩容（可选，性能权衡）

## 架构设计原则

### 1. 零拷贝优先
- 消息在缓冲区中只有一份副本
- 订阅者通过引用访问消息
- 使用 `std.mem.Allocator` 的 Arena 模式批量释放

### 2. 错误隔离
- 单个订阅者失败不影响其他订阅者
- ErrorHandler 捕获所有 panic 和 error
- 支持死信队列持久化失败消息

### 3. 渐进式复杂度
- 简单场景（单订阅者）无开销
- 复杂场景（多订阅者、通配符）按需付费
- 编译时优化（comptime 消除不需要的功能）

### 4. 类型安全
- 强类型消息元数据（使用 Zig 的 struct 和 enum）
- 编译时验证订阅回调签名
- 运行时类型检查（可选调试模式）

## 参考架构

### 类似系统
- **Go Channels**: CSP 模型，goroutine 间通信（[详细解释](https://medium.com/@codermungan/golang-concurrency-explained-goroutines-and-channels-in-action-1d86eebb11bf)）
- **Redis Pub/Sub**: 模式匹配订阅（[官方文档](https://redis.io/docs/latest/develop/pubsub/)）
- **Node.js EventEmitter**: 发布订阅模式，前端常见
- **LMAX Disruptor**: 高性能环形缓冲区，零拷贝设计

### 关键差异
- 相比 Go channel: 支持多订阅者和主题路由
- 相比 Redis: 应用内通信，无网络序列化开销
- 相比 EventEmitter: 多线程安全，更强类型

---
*Researched: 2026-04-28*

## Sources
- [Message Queue System Architecture - WebSearch Results](https://example.com/message-queue-architecture)
- [EventBus Pattern - Yaron Galperin](https://yaron-galperin.medium.com/eventbus-pattern-event-driven-communication-in-js-2f29c3875982)
- [Design Patterns: Event Bus - DZone](https://dzone.com/articles/design-patterns-event-bus)
- [Event-Driven Architecture - GeeksforGeeks](https://www.geeksforgeeks.org/system-design/event-driven-architecture-system-design/)
- [AWS EventBridge Concepts - AWS Docs](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-what-is-how-it-works-concepts.html)
- [Go Channels Implementation - Stack Overflow](https://stackoverflow.com/questions/19621149/how-are-go-channels-implemented)
- [Golang Concurrency: Goroutines and Channels - Medium](https://medium.com/@codermungan/golang-concurrency-explained-goroutines-and-channels-in-action-1d86eebb11bf)
- [Zig 0.16 Async I/O - Daily.dev](https://daily.dev/blog/zig-async-io-io-uring-zig-0-16-rethinks-concurrent-programming)
- [Zero-Copy Message Passing - ResearchGate](https://www.researchgate.net/publication/261079705_A_New_Approach_to_Zero-Copy_Message_Passing_with_Reversible_Memory_Allocation_in_Multi-Core_Architectures)
- [Message Bus Pattern - Enterprise Integration Patterns](https://www.enterpriseintegrationpatterns.com/patterns/messaging/MessageBus.html)
- [Redis Pub/Sub Wildcards - Redis Docs](https://redis.io/docs/latest/develop/pubsub/)
- [NATS Wildcard Subscriptions - OneUptime](https://oneuptime.com/blog/post/2026-02-02-nats-wildcard-subscriptions/view)
- [Message Handling Isolation - Ecotone Framework](https://github.com/ecotoneframework/documentation/blob/main/modelling/recovering-tracing-and-monitoring/message-handling-isolation.md)
- [Event Bus Fault Isolation - Leapcell](https://leapcell.io/blog/event-bus-in-go/)
- [Production Event Bus Best Practices - Gigson](https://gigson.com/blog/production-event-bus-best-practices)
