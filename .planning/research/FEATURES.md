# Features Research: 消息系统/EventBus

## Table Stakes (Must Have)

用户期望这些功能。没有它们，库是不完整的。

### Channel Operations
- **创建和销毁 Channel**: ChannelManager.createChannel(), destroy()
  - Complexity: Low
  - Dependencies: ChannelManager, Channel
  - Examples: Go channel make(), Rust channel::new()

- **发布消息**:
  - **post()**: 异步发布，立即返回
  - **emit()**: 同步发布，等待所有订阅者
  - **send()**: 跨 channel 发送
  - Complexity: Medium
  - Dependencies: MessageBuffer, SubscriptionRegistry
  - Examples: Go channel send(), Redis PUBLISH

- **Channel 配置**:
  - 缓冲区大小配置
  - 缓冲区满策略（阻塞/丢弃旧消息/返回错误）
  - 是否缓冲（无缓冲 channel 阻塞直到有订阅者）
  - Complexity: Low
  - Dependencies: ChannelConfig 结构体

### Subscription Management
- **订阅主题**:
  - `on("channelName/type", callback)`
  - 返回 SubscriptionID 用于取消订阅
  - Complexity: Medium
  - Dependencies: PatternMatcher, SubscriptionRegistry
  - Examples: Redis SUBSCRIBE, Node.js EventEmitter.on()

- **取消订阅**:
  - `off(subscription_id)` - 取消指定订阅
  - `offAll()` - 取消所有订阅
  - Complexity: Low
  - Dependencies: SubscriptionRegistry
  - Examples: Redis UNSUBSCRIBE, EventEmitter.off()

- **模式匹配订阅**:
  - 支持通配符 `*` 和 `**`
  - `/` 作为主题分隔符
  - `user/*` 匹配 `user/login`, `user/logout`
  - `log/**` 匹配 `log/error/db`, `log/error/network`
  - Complexity: High
  - Dependencies: PatternMatcher, Trie 索引
  - Examples: Redis Pub/Sub wildcards, NATS subscriptions

### Message Handling
- **统一消息结构**:
  - `type: []const u8` - 消息主题
  - `payload: []const u8` - 消息负载
  - `meta: 强类型结构体` - 元数据
  - Complexity: Low
  - Dependencies: Message 结构体

- **零拷贝传递**:
  - 订阅者共享消息引用
  - 使用引用计数管理生命周期
  - Complexity: High
  - Dependencies: 原子引用计数, 内存管理
  - Examples: LMAX Disruptor, ZeroMQ

- **错误隔离**:
  - 订阅者错误不影响其他订阅者
  - ChannelManager.onError 回调处理错误
  - Complexity: Medium
  - Dependencies: ErrorHandler
  - Examples: Event bus fault isolation patterns

### Thread Safety
- **多线程支持**:
  - 线程安全的发布和订阅
  - 使用 std.Io.concurrent 并发执行
  - Complexity: High
  - Dependencies: std.Thread.Mutex, std.Io.concurrent
  - Examples: Go channel（多 goroutine 安全）, Rust channel（多线程安全）

## Differentiators (Nice to Have)

这些特性提供竞争优势，但 v1 不需要。

- **性能监控和统计**:
  - Value: 帮助用户诊断性能问题
  - Complexity: Medium
  - Examples: 消息吞吐量、延迟、缓冲区使用率

- **死信队列（Dead Letter Queue）**:
  - Value: 持久化失败消息用于后续分析
  - Complexity: High
  - Examples: RabbitMQ DLQ, AWS SQS DLQ

- **消息优先级**:
  - Value: 关键消息优先处理
  - Complexity: High
  - Status: **v1 不实现** - 用户明确表示不需要

- **消息持久化**:
  - Value: 重启后恢复消息
  - Complexity: Very High
  - Status: **Out of Scope** - v1 聚焦运行时通信

- **类型安全的泛型 API**:
  - Value: 编译时类型检查
  - Complexity: Medium
  - Examples: `channel.on(UserData, "user/update", callback)`

- **背压控制**:
  - Value: 防止慢订阅者拖垮系统
  - Complexity: Medium
  - Examples: Reactive Streams backpressure

## Anti-Features (Do Not Build)

这些特性明确超出范围。

- **网络序列化**: v1 聚焦于应用内通信，网络传输留给后续版本
- **分布式协调**: 跨进程协调需要额外的复杂度，不是 v1 目标
- **消息压缩**: 增加延迟，应用层可以按需实现
- **消息加密**: 在应用内通信场景下不必要
- **优先级队列**: 用户明确表示不需要

## Feature Dependencies

```
PatternMatcher → SubscriptionRegistry
MessageBuffer → Channel
SubscriptionRegistry → Channel
ErrorHandler → Channel
Channel → ChannelManager
```

**构建顺序**:
1. Phase 1: PatternMatcher, MessageBuffer, ErrorHandler（独立模块）
2. Phase 2: SubscriptionRegistry（依赖 PatternMatcher）
3. Phase 3: Channel（依赖 MessageBuffer, SubscriptionRegistry, ErrorHandler）
4. Phase 4: ChannelManager（依赖 Channel）

## 关键实现决策

### 消息传递语义
- **post()**: 异步，立即返回（可能失败如果缓冲区满且策略是 ReturnError）
- **emit()**: 同步，等待所有订阅者（或超时）
- **send()**: 跨 channel，语义同 post()

### 缓冲区策略
- **Blocking**: 等待直到有空间（使用条件变量）
- **DiscardOldest**: 丢弃最旧的消息
- **ReturnError**: 立即返回错误

### 错误处理策略
- **默认**: 记录错误但继续通知其他订阅者
- **可选**: 一个订阅者错误则停止 emit
- **可配置**: 通过 ChannelConfig 设置

## 性能考虑

### 高频场景优化
- **零拷贝**: 减少内存分配和复制
- **批量分发**: 一次调度多个消息到同一订阅者
- **模式匹配索引**: Trie 树加速通配符匹配

### 低延迟场景优化
- **无锁队列**: 单生产者/单消费者场景
- **栈分配**: 小消息直接在栈上
- **内联函数**: 消除函数调用开销

## 参考实现对比

| 特性 | Go channel | Redis Pub/Sub | Node.js EventEmitter | xchannel (目标) |
|------|-----------|---------------|---------------------|-----------------|
| 多订阅者 | ❌ | ✅ | ✅ | ✅ |
| 模式匹配 | ❌ | ✅ | ✅ | ✅ |
| 类型安全 | ✅ | ❌ | ❌ | ✅ |
| 零拷贝 | 部分 | ❌ | ❌ | ✅ |
| 跨 channel | ❌ | ❌ | ❌ | ✅ |
| 缓冲策略 | 固定 | 无 | 无 | 可配置 |
| 多线程 | ✅ | N/A | ❌ | ✅ |

---
*Researched: 2026-04-28*
