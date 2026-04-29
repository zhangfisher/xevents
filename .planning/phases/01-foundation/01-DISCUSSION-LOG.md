# Phase 1 Discussion Log

**Phase:** 1 - 基础组件构建
**Date:** 2026-04-28
**Initial Duration:** ~15 分钟
**Update Duration:** ~30 分钟

---

## Initial Discussion (2026-04-28)

### Areas Discussed

### 1. PatternMatcher 实现

**Q1: PatternMatcher 如何实现主题模式匹配？**
- 选项：简单线性匹配 / Trie 索引优化 / 混合策略
- **选择**: Trie 索引优化
- **理由**: O(m) 复杂度，适合大量订阅者场景

**Q2: Trie 节点如何存储订阅者？**
- 选项：仅精确匹配 / 精确+通配符 / 哈希表优化
- **选择**: 精确+通配符
- **理由**: 查询时合并结果，灵活性更高

**Q3: 如何处理 ** 通配符（匹配所有后续段）？**
- 选项：子树递归 / 特殊节点 / 预展开
- **选择**: 子树递归
- **理由**: ** 在末尾时，匹配当前节点及其所有子树，简单高效

**Q4: 是否需要缓存编译后的模式？**
- 选项：需要缓存 / 不需要缓存
- **选择**: 需要缓存
- **理由**: 避免重复解析，性能更好

---

### 2. MessageBuffer 并发

**Q1: MessageBuffer 使用什么并发策略？**
- 选项：互斥锁 / 无锁 CAS / 混合策略
- **选择**: 无锁 CAS
- **理由**: 复杂但性能更好，适合高频场景

**Q2: 环形缓冲区如何管理内存？**
- 选项：固定大小 / 动态扩容 / 固定+错误
- **选择**: 动态扩容
- **理由**: 灵活，但需要处理内存重分配

**Q3: CAS 操作失败时如何处理？**
- 选项：无限重试 / 有限重试+回退 / 立即返回
- **选择**: 有限重试+回退
- **理由**: 平衡性能和可靠性，重试 N 次后回退到互斥锁

**Q4: 是否支持批量消息操作？**
- 选项：需要支持 / 不需要
- **选择**: 不需要
- **理由**: 简化实现，v1 聚焦核心功能

---

### 4. 错误处理接口设计

**Q1: onError 回调的签名如何设计？**
- 选项：带上下文 / 仅错误 / 结构化上下文
- **选择**: 带上下文
- **签名**: `fn (error: anyerror, subscription_id: SubscriptionID, message: Message) void`
- **理由**: 提供足够的调试信息（错误、订阅者 ID、消息）

**Q2: 回调中的 error 参数类型？**
- 选项：强类型错误 / anyerror / 错误联合
- **选择**: anyerror
- **理由**: 灵活，接受所有错误类型

**Q3: onError 回调如何调用？**
- 选项：异步调用 / 同步调用 / 可配置
- **选择**: 异步调用
- **理由**: 不阻塞消息分发，保证系统响应性

**Q4: onError 回调内部发生 panic 时如何处理？**
- 选项：捕获 panic / 不捕获 / 可配置
- **选择**: 不捕获
- **理由**: 让错误可见，panic 直接传播

---

**Initial Summary:**
- Total Questions Asked: 16
- Total Areas Discussed: 4
- Key Decisions: PatternMatcher (Trie), MessageBuffer (无锁 CAS), ErrorHandler (异步)

---

## Update Discussion (2026-04-28)

### 5. EventBusOptions 全局配置设计

**Q1: EventBusOptions 应该包含哪些配置项？**
- 选项：max_nodes 限制 / io_group 共享 / default_buffer_size / 最小配置
- **User Input**: 为 NodeOptions 提供默认全局的配置值
- **决策 (D-17)**: EventBusOptions 作为全局配置中心，包含 allocator、error_handler、buffer_config

---

### 6. NodeOptions 配置结构

**Q2: NodeOptions 应该如何设计？**
- 选项：三字段设计 / 扩容配置 / 并发调优
- **User Response**: 扩容配置

**架构变更提案**: 由于消息采用共享机制，节点不再需要配置缓冲区，只需要全局的 EventBusOptions 配置

**Q2.1: 缓冲区配置应该如何在不同 Node 间共享？**
- 选项：完全全局配置 / 默认+覆盖模式 / 保持当前设计
- **User Response**: 完全全局配置
- **决策 (D-18)**: BufferOptions 完全全局配置，所有 Node 共享

---

### 7. NodeOptions 最终设计

**Q3: NodeOptions 应该如何设计？**
- 选项：移除 NodeOptions / 简化 NodeOptions / 保留结构
- **User Response**: 保留 NodeOptions 结构，增加可选的 meta 字段
- **Note**: 当具有 meta 字段时，在进行发送时将其复制到消息体的 meta 中
- **决策 (D-19)**: NodeOptions 简化为 enabled + meta
- **决策 (D-20)**: Node 的 meta 字段作为默认元数据，发送消息时自动复制

---

### 8. MessageMeta 结构设计

**Q4: MessageMeta 应该包含哪些字段？**
- 选项：timestamp / source / priority / tags
- **User Response**: source, timestamp, priority
- **决策 (D-21)**: MessageMeta 包含 source、timestamp、priority

---

### 9. SubscriptionRegistry 设计

**Q5: SubscriptionRegistry 在 Phase 1 的实现范围？**
- 选项：分层实现 / 基础实现 / 延后实现
- **User Response**: 基础实现
- **Scope**: Phase 1 完整实现 Registry + 简单订阅 API（精确匹配），模式匹配在 Phase 3

**Q6: SubscriptionRegistry 的数据结构应该如何设计？**
- 选项：单 HashMap / 双 HashMap / 多订阅者支持
- **User Response**: 单 HashMap

**Clarification Q**: 单 HashMap 设计意味着每个 pattern 只有一个订阅者，这是预期行为吗？
- **User Response**: 否，多订阅者
- **决策 (D-22)**: 多订阅者支持，使用 HashMap<pattern, ArrayList(Subscription)>

---

### 10. Subscription 结构字段

**Q7: Subscription 结构应该包含哪些字段？**
- 选项：id / pattern / callback / node
- **User Response**: pattern, id, callback, node
- **决策 (D-23)**: Subscription 包含完整字段

---

### 11. match() 方法设计

**Q8: match(topic) 方法应该如何设计？**
- 选项：返回 Subscription 列表 / 返回 callback 列表 / 直接调用回调
- **User Response**: 返回 Subscription 列表
- **决策 (D-24)**: match() 返回 []const Subscription

---

### 12. Retain 消息机制

**User Proposal**: 订阅 API，emit、post 增加第三个参数 retain，当 retain=true 时，会保存发布的消息，并在有新订阅者时将消息发送给订阅者。提供一个 clearRetainMessages(type?) 用于清除保留的消息

**Q12.1: 每个消息类型应该保留多少条消息？**
- 选项：每个类型一条 / 每个类型多条 / 全局列表
- **User Response**: 每个类型一条
- **决策 (D-25.1)**: 每个 message.type 只保留最新的一条 retain=true 消息

**Q12.2: 新订阅者应该在什么时候接收保留的消息？**
- 选项：订阅时同步发送 / 订阅后异步发送 / 不自动发送
- **User Response**: 在订阅者使用 on(type, callback) 后发送给订阅者
- **决策 (D-26)**: 新订阅者在 on(type, callback) 后立即接收保留的消息

**Q12.3: Retain 消息应该存储在哪里？**
- 选项：Node 级别存储 / 全局级别存储 / 混合模式
- **User Response**: 全局级别存储
- **决策 (D-25.2)**: EventBus 全局管理所有 retain 消息

**Q12.4: clearRetainMessages 应该如何设计？**
- 选项：精确清除 / 可选参数 / 多个 API
- **User Response**: 可选参数
- **决策 (D-27)**: clearRetainMessages(node_name, ?type) — type 可选

---

### 13. onAny 跨节点订阅

**User Proposal**: Node 新增加一个 onAny(nodeName, callback) 用于订阅指定其他节点的所有消息，nodeName 也可以是 Node 本身

**Q13.1: onAny 应该如何实现？**
- 选项：通配符语法糖 / 独立实现
- **User Response**: 独立实现
- **决策 (D-28)**: onAny 独立实现，有独立的存储和匹配逻辑

---

### 14. 统计信息收集

**User Proposal**: EventBus 和 Node 均增加一个 stats 的结构用于收集和保存一些统计数据，包括发送了多少消息，接收了多少消息，发送的消息体负载的总字节数，接收的消息体负载的总字节数

**决策 (D-29)**: AnySubscription 包含 target_node、callback、subscriber
**决策 (D-30)**: EventBus 和 Node 都包含 Stats 结构

---

## Complete Decisions Summary

| Decision ID | Area | Decision |
|-------------|------|----------|
| D-01 | PatternMatcher | Trie 索引优化，O(m) 复杂度 |
| D-02 | PatternMatcher | Trie 节点同时存储精确匹配和通配符订阅者 |
| D-03 | PatternMatcher | ** 通配符使用子树递归处理 |
| D-04 | PatternMatcher | 缓存编译后的 CompiledPattern |
| D-05 | MessageBuffer | 无锁 CAS 操作实现线程安全 |
| D-06 | MessageBuffer | 动态扩容策略 |
| D-07 | MessageBuffer | CAS 失败时有限重试+回退到互斥锁 |
| D-08 | MessageBuffer | 不支持批量消息操作 |
| D-13 | ErrorHandler | onError 回调签名：fn(error, subscription_id, message) void |
| D-14 | ErrorHandler | 使用 anyerror 类型 |
| D-15 | ErrorHandler | onError 异步调用 |
| D-16 | ErrorHandler | onError 内部 panic 不捕获 |
| D-17 | EventBusOptions | 全局配置中心，包含 buffer_config |
| D-18 | BufferOptions | 完全全局配置，所有 Node 共享 |
| D-19 | NodeOptions | 简化为 enabled + meta |
| D-20 | Node meta | 自动复制到发送消息的 meta 字段 |
| D-21 | MessageMeta | 包含 source、timestamp、priority |
| D-22 | SubscriptionRegistry | 多订阅者 HashMap 设计 |
| D-23 | Subscription | 包含 id、pattern、callback、node |
| D-24 | match() | 返回 Subscription 列表 |
| D-25.1 | Retain 存储 | 每个类型一条 |
| D-25.2 | Retain 位置 | 全局级别存储 |
| D-26 | Retain 发送 | 订阅后自动发送 |
| D-27 | Clear API | 可选 type 参数 |
| D-28 | onAny API | 独立实现 |
| D-29 | AnySubscription | 包含 target_node、callback、subscriber |
| D-30 | Stats | 统计信息结构 |

---

## Update Summary

**Total New Questions Asked:** 14
**New Areas Discussed:** 10
**New Decisions Added:** 14

**Key Additions:**
- EventBusOptions 全局配置架构
- NodeOptions 简化设计（enabled + meta）
- MessageMeta 结构（source、timestamp、priority）
- SubscriptionRegistry 完整设计（多订阅者支持）
- Retain 消息机制（全局存储、每个类型一条）
- onAny 跨节点订阅 API
- Stats 统计信息结构

---

## Second Update Discussion (2026-04-28)

### 15. Node API 参数设计

**User Proposal**: 更新 Node.post, Node.emit 的参数为 (type, payload, retain)，Node.send 参数为 (nodeName, message)，send 发送时 message.type = "data"

**Q15.1: 是否需要同时支持完整 Message 参数的 API？**
- 选项：仅简化 API / 双 API 支持 / 内部构造
- **User Response**: 内部构造
- **决策 (D-34)**: post/emit 使用简化参数，内部构造 Message

---

### 16. Meta 合并策略

**User Clarification**: 如果 Node 发送时的 meta 是由全局 EventBusOptions 中的 meta 和 Node 本身的 meta 合并的，meta.timestamp 是在 post/emit/send 时生成的

**Q16.1: Meta 合并应该如何处理字段？**
- 选项：字段级覆盖 / 完全替换 / 智能合并
- **User Response**: 字段级覆盖
- **决策 (D-33)**: Meta 使用字段级覆盖合并策略

**Q16.2: 如何在 Zig 中实现字段级覆盖？**
- 选项：Optional 字段 / 合并函数 / 全有或全无
- **User Response**: Optional 字段
- **决策 (D-32)**: MessageMeta 使用 Optional 字段实现合并

---

### 17. EventBusOptions Meta 设计

**Implication**: EventBusOptions 需要包含 meta 字段提供全局默认值

**决策 (D-31)**: EventBusOptions 包含 meta 字段

---

### 18. Timestamp 生成时机

**User Clarification**: meta.timestamp 是在 post/emit/send 时生成的

**决策 (D-36)**: timestamp 在 API 调用时动态生成

---

### 19. send() 类型设置

**User Proposal**: send() 发送时 message.type 自动设置为 "data"

**决策 (D-35)**: send(nodeName, message) 内部设置 message.type = "data"

---

## Updated Complete Decisions Summary

**Previous Decisions:** D-01 ~ D-30 (unchanged)

**New Decisions Added:**

| Decision ID | Area | Decision |
|-------------|------|----------|
| D-31 | EventBusOptions | 包含 meta 字段，提供全局默认元数据 |
| D-32 | MessageMeta | 使用 Optional 字段（source, priority）实现合并 |
| D-33 | Meta 合并 | 字段级覆盖策略（null 值继承全局） |
| D-34 | Node API | post/emit 使用 (type, payload, retain) 参数 |
| D-35 | send() | 自动设置 message.type = "data" |
| D-36 | timestamp | 在 post/emit/send 调用时动态生成 |

---

## Second Update Summary

**Total New Questions Asked:** 5
**New Areas Discussed:** 5
**New Decisions Added:** 6

**Key Architecture Changes:**
- **Meta 合并层级**: EventBusOptions.meta → NodeOptions.meta → Message.meta
- **Optional Meta 字段**: source 和 priority 使用 Optional 实现字段级合并
- **简化 Node API**: post/emit 不再需要构造完整 Message 结构
- **send() 特殊处理**: 自动设置 message.type = "data"

---

## Third Update Discussion (2026-04-28)

### 20. Node API 双接口设计

**User Proposal**: Node.send/emit/post 增加 sendMessage(message), postMessage(message), emitMessage(message)，允许输入完整的 message

**Q20.1: 完整 Message API 的行为应该如何定义？**
- 选项：内部调用关系 / Meta 处理差异 / Retain 参数处理
- **User Response**: 内部调用关系, Retain 参数处理
- **决策 (D-37)**: 增加 postMessage/emitMessage/sendMessage API，接受完整 Message
- **决策 (D-40)**: 简化 API 内部调用完整 API

---

### 21. Message 结构设计

**Q21.1: postMessage/emitMessage 应该如何处理 message.meta？**
- 选项：完全跳过合并 / 仅合并 timestamp / 仍然合并
- **User Response**: 仍然合并
- **决策 (D-39)**: Meta 三层合并：message.meta > node.meta > bus.meta

**Q21.2: Message 结构应该如何定义？**
- 选项：四字段结构 / timestamp 在 meta / 扩展结构
- **User Response**: timestamp 在 meta
- **决策 (D-38)**: Message 包含 type、payload、meta（timestamp 在 meta 中）

---

## Updated Complete Decisions Summary

**Previous Decisions:** D-01 ~ D-36 (部分被更新)

**Updated Decisions:**
- **D-36**: timestamp 在 API 调用时动态生成（位置在 meta 中）

**New Decisions Added:**

| Decision ID | Area | Decision |
|-------------|------|----------|
| D-37 | Node API | 增加 postMessage/emitMessage/sendMessage API |
| D-38 | Message 结构 | timestamp 在 meta 中 |
| D-39 | Meta 合并 | 三层合并：message > node > bus |
| D-40 | API 实现 | 简化 API 内部调用完整 API |

---

## Third Update Summary

**Total New Questions Asked:** 2
**New Areas Discussed:** 2
**New Decisions Added:** 4
**Updated Decisions:** 1

**Key Architecture Changes:**
- **双 API 支持**: 简化 API（80% 场景）+ 完整 API（20% 场景）
- **三层 Meta 合并**: message.meta > node.meta > bus.meta
- **Message 结构**: timestamp 作为 meta 的一部分
- **代码复用**: 简化 API 内部调用完整 API

**API 完整列表**:
```zig
// 简化 API
post(type, payload, retain)
emit(type, payload, retain)
send(nodeName, message)

// 完整 API
postMessage(message, retain)
emitMessage(message, retain)
sendMessage(nodeName, message)
```

---

## Fourth Update Discussion (2026-04-28)

### 22. Node API 统一目标节点

**User Proposal**: postMessage, sendMessage, emitMessage 的第一个参数更新为目标节点的 name

**Q22.1: postMessage/emitMessage 的语义应该如何定义？**
- 选项：统一目标节点 / 保留当前节点 / 可选目标节点
- **User Response**: 统一目标节点
- **决策 (D-41)**: 完整 API 统一目标节点参数

**Q22.2: 如何发送消息到当前节点自己的订阅者？**
- 选项：指定自己的名称 / null 表示当前 / 简化 API 保持原样
- **User Response**: 指定自己的名称
- **决策**: 发送到当前节点需要使用节点自己的名称

---

## Updated Complete Decisions Summary

**Previous Decisions:** D-01 ~ D-40 (部分被更新)

**New Decisions Added:**

| Decision ID | Area | Decision |
|-------------|------|----------|
| D-41 | Node API | 完整 API 统一目标节点参数 |

**Updated API Signatures:**
```zig
// 简化 API（发送到当前节点）
post(type, payload, retain)
emit(type, payload, retain)
send(nodeName, message)

// 完整 API（统一目标节点参数）
postMessage(targetNode, message, retain)
emitMessage(targetNode, message, retain)
sendMessage(targetNode, message)
```

---

## Fourth Update Summary

**Total New Questions Asked:** 2
**New Areas Discussed:** 2
**New Decisions Added:** 1

**Key Architecture Changes:**
- **统一目标节点**: 所有完整 API 都需要目标节点参数
- **发送到当前节点**: 需要指定节点自己的名称
- **API 更加一致**: 简化了 API 的理解和学习

**使用示例**:
```zig
// 发送到当前节点
sensor.post("temp", data, false)
sensor.postMessage("sensor-001", msg, false)  // 指定自己的名称

// 发送到其他节点
sensor.postMessage("processor", msg, false)
sensor.sendMessage("processor", msg)
```

---

## Fifth Update Discussion (2026-04-28)

### 23. 统一主题路由机制

**User Proposal**: send,sendMessage 方法的第一个参数支持 "<节点名称>"。
postMessage,emitMessage 不需要指定 target，默认就是当前节点名称

**Q23.1: postMessage/emitMessage 的语义应该如何定义？**
- 选项：默认当前节点 / 可选 target /  保持当前设计
- **User Response**: 全部支持
- **决策 (D-42)**: 统一主题路由：message.type 格式为 "<节点名称>/<主题>"

---

### 24. 分隔符和主题构造

**User Clarification**: 节点触发消息时生成 message.type 的结构总是 "<节点名称>/<主题>/..."，send("a", payload) 就相当于发送了一个 message.type="a/data" 的事件消息，每一个节点均可以通过 Node.onData(callback) 来接收这些消息

**Q24.1: onData(callback) 应该如何工作？**
- 选项：接收来自其他节点的 data / 包括自己的 data / 全局 data 监听
- **User Response**: 只接收 "当前节点name/data" 的消息
- **决策 (D-44)**: postMessage/emitMessage 发送到当前节点（不需要 target 参数）
- **决策 (D-45)**: send("node", payload) 等效于发送 message.type="<node>/data"
- **决策 (D-46)**: onData 便捷方法：订阅 "<当前节点>/data" 消息
- 

---

## Updated Complete Decisions Summary

**Previous Decisions:** D-01 ~ D-41 (部分被更新和替代)

**Updated Decisions:**
- **D-41**: 被 D-42~D-46 替代（统一主题路由机制）

**New Decisions Added:**

| Decision ID | Area | Decision |
|-------------|------|----------|
| D-42 | 主题路由 | message.type 格式为 "<节点名称>/<主题>" | 
| D-44 | postMessage | 发送到当前节点，不需要 target 参数 |
| D-45 | send 简化 | send("node", payload) → message.type="<node>/data" |
| D-46 | onData | onData(callback) 订阅 "<当前节点>/data" 消息 |

---

## Fifth Update Summary

**Total New Questions Asked:** 2
**New Areas Discussed:** 2
**New Decisions Added:** 5
**Updated Decisions:** 1

**Key Architecture Changes:**
- **统一主题路由**: 所有消息的 type 都是 "<节点名称>/<主题>" 格式
- **onData 便捷方法**: 订阅当前节点的 data 类型消息
- **send 简化**: send("node", payload) 自动设置为 "node/data"

**API 最终版本**:
```zig
// 简化 API
post(type, payload, retain)       // 当前节点
emit(type, payload, retain)       // 当前节点
send(target, payload)             // 支持 "node" 

// 完整 API
postMessage(message, retain)      // 当前节点
emitMessage(message, retain)      // 当前节点
sendMessage(target, message)      // 支持 "node" 

// 便捷订阅
onData(callback)                  // 订阅 "<当前节点>/data"
```

**主题构造示例**:
```zig
sensor.post("temp", data, false)
// → message.type = "sensor-001/temp"

sensor.send("processor", payload)
// → message.type = "processor/data"

sensor.send("proc", payload)
// → message.type = "proc/data"

processor.onData(callback)
// 接收所有 "processor/data" 消息
```

---

## Deferred Ideas

无 — 讨论保持在阶段范围内

---

*Discussion logged: 2026-04-28*
*Updated: 2026-04-28*
*Second Update: 2026-04-28*
*Third Update: 2026-04-28*
*Fourth Update: 2026-04-28*
*Fifth Update: 2026-04-28*
