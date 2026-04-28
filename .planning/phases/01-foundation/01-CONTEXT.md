# Phase 1: 基础组件构建 - Context

**Gathered:** 2026-04-28
**Status:** Ready for planning

## Phase Boundary

构建独立、可测试的基础模块，为后续核心功能提供稳固基础。包括：PatternMatcher（主题模式匹配引擎）、MessageBuffer（线程安全的环形缓冲区）、ErrorHandler（错误隔离）、ChannelConfig（配置结构体）和 ChannelManager 基础功能（创建/获取/销毁 channel）。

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

### Channel ID 设计
- **D-09**: Channel ID 使用 usize 自增整数类型
- **D-10**: ChannelManager 使用原子计数器中心化分配 ID
- **D-11**: Channel 销毁后 ID 永不复用
- **D-12**: Channel 名称到 ID 的映射使用有序数组，O(log n) 查找性能

### 错误处理接口设计
- **D-13**: onError 回调签名为 `fn (error: anyerror, subscription_id: SubscriptionID, message: Message) void`
- **D-14**: 使用 anyerror 类型接受所有错误（灵活但失去类型信息）
- **D-15**: onError 回调异步调用，不阻塞消息分发线程
- **D-16**: onError 回调内部的 panic 不捕获，直接传播

### Claude's Discretion
- PatternMatcher Trie 节点的具体内存布局
- MessageBuffer 动态扩容的触发阈值和扩容倍数
- Channel ID 的起始值（0 或 1）
- ChannelConfig 结构体的具体字段组织
- ErrorHandler 异步调用的线程池大小

## Specific Ideas

无特定参考 — 遵循 Zig 0.16 标准库的最佳实践

## Canonical References

**Downstream agents MUST read these before planning or implementing.**

### Phase Definition
- `.planning/ROADMAP.md` §Phase 1 - 阶段目标、需求和成功标准
- `.planning/REQUIREMENTS.md` §Channel Operations, §Configuration - CHAN-01~03, CHAN-07, CFG-01~04 需求定义
- `.planning/REQUIREMENTS.md` §Concurrency & Error Handling - CONC-05 状态机需求

### Architecture Design
- `.planning/research/ARCHITECTURE.md` §Phase 1: 基础组件 - 组件列表和构建顺序
- `.planning/research/ARCHITECTURE.md` §Core Components - PatternMatcher, MessageBuffer, ErrorHandler 详细设计
- `.planning/research/ARCHITECTURE.md` §Concurrency Model - 线程安全策略和同步原语

### Technical Stack
- `.planning/research/STACK.md` §Required Data Structures - PatternMatcher, MessageBuffer 字段定义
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
- MessageBuffer 被 Channel 使用
- ErrorHandler 被 Channel 和 MessageRouter 使用

## Deferred Ideas

无 — 讨论保持在阶段范围内

---
*Phase: 01-foundation*
*Context gathered: 2026-04-28*
