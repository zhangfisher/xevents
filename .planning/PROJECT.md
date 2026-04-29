# xevents

## What This Is

使用 Zig 0.16 的最新异步 API（std.Io.Group、std.Io.async、std.Io.concurrent）开发的多线程消息总线库。提供类似 Go channel 的通信机制，支持发布订阅模式和 node 间异步通信，适用于应用内事件系统、分布式通信和实时数据处理场景。

## Core Value 

提供高性能、类型安全的多线程异步通信机制，支持零拷贝消息传递和灵活的主题订阅过滤。

## Requirements

### Validated

（尚无已验证需求 - 需要发货验证）

### Active

- [ ] EventBus 统一管理所有 node（创建、获取、销毁）
- [ ] 每个 node 具有唯一 ID 和名称
- [ ] node 配置参数（缓冲区大小、缓冲策略等）
- [ ] 统一消息结构 {type: string, payload: []u8, meta: 强类型结构体}
- [ ] node.post(type, payload,retain) - 异步发布到缓冲区，立即返回
- [ ] node.emit(type, payload,retain) - 同步发布，等待所有订阅者接收完成
- [ ] node.send(<nodeName>, payload) - 异步发送到其他 node
- [ ] node.on("<nodeName>/<type>", callback) - 订阅指定 node 的主题
- [ ] node.on("<type>", callback) - 订阅当前 node 的主题
- [ ] node.off() - 取消指定订阅
- [ ] node.offAll() - 取消所有订阅
- [ ] 主题模式匹配：使用 / 作为分隔符，* 匹配任意一段，** 在末尾匹配后续所有
- [ ] 零拷贝消息传递（订阅者共享引用）
- [ ] EventBus.onError 回调处理订阅者错误
- [ ] 缓冲区满策略可配置（阻塞、丢弃旧消息、返回错误）
- [ ] 多线程支持（基于 std.Io.concurrent）
- [ ] 手动销毁 node
- [ ] 简化的 API 命名风格
- [ ] 提供完整的使用示例和文档

### Out of Scope

- 优先级队列 — FIFO 顺序即可满足需求
- 消息持久化/重放 — 仅关注运行时消息传递
- 网络序列化 — v1 聚焦于应用内通信
- 自定义分配器支持 — 使用通用分配器简化 API

## Context

**技术背景**：
- Zig 0.16 引入了新的异步 I/O 框架（std.Io），包括 Group（任务管理）、async（异步操作）和 concurrent（并发执行）
- 需要充分利用这些新 API 实现高效的并发消息传递

**设计灵感**：
- Go node 的 CSP（通信顺序进程）模型
- Node.js EventEmitter 的发布订阅模式
- 零拷贝设计减少内存分配和复制开销

**使用场景**：
1. 应用内事件系统 - 模块间解耦通信
2. 分布式系统通信 - 服务间消息传递基础
3. 实时数据处理 - 高频数据流处理
4. 通用异步任务协调 - 结构化并发

## Constraints

- **技术栈**：仅使用 Zig 0.16 标准库 — 保持依赖最小化
- **线程模型**：多线程 — 支持跨线程通信
- **内存管理**：通用分配器 — 简化 API 设计
- **平台**：Windows 和 Linux — 确保跨平台兼容性

## Key Decisions

| Decision | Rationale | Outcome |
|----------|-----------|---------|
| 零拷贝消息传递 | 性能优化，减少内存分配和复制 | — Pending |
| 错误隔离策略 | 单个订阅者错误不应影响系统其他部分 | — Pending |
| 主题模式匹配 | / 分隔符，* 和 ** 通配符提供灵活过滤 | — Pending |
| 手动销毁 node | 明确的生命周期管理，避免意外释放 | — Pending |
| 强类型 meta 结构体 | 符合 Zig 类型安全哲学，编译时检查 | — Pending |
| 缓冲区策略可配置 | 不同场景需要不同的权衡 | — Pending |

## Evolution

This document evolves at phase transitions and milestone boundaries.

**After each phase transition** (via `/gsd-transition`):
1. Requirements invalidated? → Move to Out of Scope with reason
2. Requirements validated? → Move to Validated with phase reference
3. New requirements emerged? → Add to Active
4. Decisions to log? → Add to Key Decisions
5. "What This Is" still accurate? → Update if drifted

**After each milestone** (via `/gsd-complete-milestone`):
1. Full review of all sections
2. Core Value check — still the right priority?
3. Audit Out of Scope — reasons still valid?
4. Update Context with current state

---
*Last updated: 2026-04-28 after initialization*
