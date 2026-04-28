# Requirements: xchannel

**Defined:** 2026-04-28
**Core Value:** 提供高性能、类型安全的多线程异步通信机制，支持零拷贝消息传递和灵活的主题订阅过滤。

## v1 Requirements

### Channel Operations

- [ ] **CHAN-01**: ChannelManager 可以创建具有唯一 ID 和名称的 channel
- [ ] **CHAN-02**: ChannelManager 可以通过 ID 或名称获取已存在的 channel
- [ ] **CHAN-03**: ChannelManager 可以手动销毁指定的 channel
- [ ] **CHAN-04**: Channel 可以通过 channel.post(type, payload) 异步发布消息到缓冲区并立即返回
- [ ] **CHAN-05**: Channel 可以通过 channel.emit(type, payload) 同步发布消息并等待所有订阅者接收完成
- [ ] **CHAN-06**: Channel 可以通过 channel.send(<channelName>, payload) 向其他 channel 异步发送消息
- [ ] **CHAN-07**: Channel 支持可配置的缓冲区大小和缓冲区满策略（阻塞/丢弃旧消息/返回错误）

### Subscription Management

- [ ] **SUB-01**: Channel 可以通过 channel.on("<channelName>/<type>", callback) 订阅指定 channel 的主题
- [ ] **SUB-02**: Channel 可以通过 channel.off(subscription_id) 取消指定订阅
- [ ] **SUB-03**: Channel 可以通过 channel.offAll() 取消所有订阅
- [ ] **SUB-04**: 订阅支持主题模式匹配，使用 / 作为分隔符
- [ ] **SUB-05**: 模式匹配支持 * 通配符匹配任意一段（如 `user/*` 匹配 `user/login`）
- [ ] **SUB-06**: 模式匹配支持 ** 通配符在末尾匹配后续所有（如 `log/**` 匹配 `log/error/db`）

### Message Structure

- [ ] **MSG-01**: 消息包含 type 字段（string 类型）表示消息主题
- [ ] **MSG-02**: 消息包含 payload 字段（[]u8 类型）表示消息负载
- [ ] **MSG-03**: 消息包含 meta 字段（强类型结构体）表示额外元数据
- [ ] **MSG-04**: 消息传递采用零拷贝设计，订阅者共享消息引用

### Concurrency & Error Handling

- [ ] **CONC-01**: Channel 支持多线程环境，基于 std.Io.concurrent 实现
- [ ] **CONC-02**: Channel 使用 std.Io.Group 并发执行订阅者回调
- [ ] **CONC-03**: 单个订阅者的错误通过 ChannelManager.onError 回调处理，不影响其他订阅者
- [ ] **CONC-04**: Channel 使用状态机（ACTIVE/CLOSING/CLOSED）管理生命周期
- [ ] **CONC-05**: Channel 销毁时等待进行中的消息投递完成

### Configuration

- [ ] **CFG-01**: Channel 支持 channel.options 配置结构体
- [ ] **CFG-02**: Channel 可以配置是否启用缓冲
- [ ] **CFG-03**: Channel 可以配置缓冲区大小
- [ ] **CFG-04**: Channel 可以配置缓冲区满时的策略

### Testing & Documentation

- [ ] **TEST-01**: 所有核心功能都有单元测试覆盖
- [ ] **TEST-02**: 并发场景使用 ThreadSanitizer 验证
- [ ] **DOC-01**: 提供完整的使用示例代码
- [ ] **DOC-02**: API 文档说明每个函数的行为和参数

## v2 Requirements

### Performance Monitoring

- **PERF-01**: 消息吞吐量统计
- **PERF-02**: 消息延迟监控
- **PERF-03**: 缓冲区使用率监控

### Advanced Features

- **ADV-01**: 死信队列（Dead Letter Queue）用于持久化失败消息
- **ADV-02**: 类型安全的泛型 API
- **ADV-03**: 背压控制防止慢订阅者拖垮系统

## Out of Scope

| Feature | Reason |
|---------|--------|
| 优先级队列 | 用户明确表示不需要 FIFO 顺序即可满足需求 |
| 消息持久化/重放 | v1 聚焦于运行时消息传递 |
| 网络序列化 | v1 聚焦于应用内通信场景 |
| 自定义分配器支持 | 使用通用分配器简化 API 设计 |
| 分布式协调 | 跨进程协调不是 v1 目标 |

## Traceability

| Requirement | Phase | Status |
|-------------|-------|--------|
| CHAN-01 | Phase 1 | Pending |
| CHAN-02 | Phase 1 | Pending |
| CHAN-03 | Phase 1 | Pending |
| CHAN-07 | Phase 1 | Pending |
| CONC-05 | Phase 1 | Pending |
| CFG-01 | Phase 1 | Pending |
| CFG-02 | Phase 1 | Pending |
| CFG-03 | Phase 1 | Pending |
| CFG-04 | Phase 1 | Pending |
| CHAN-04 | Phase 2 | Pending |
| CHAN-05 | Phase 2 | Pending |
| CHAN-06 | Phase 2 | Pending |
| MSG-01 | Phase 2 | Pending |
| MSG-02 | Phase 2 | Pending |
| MSG-03 | Phase 2 | Pending |
| CONC-01 | Phase 2 | Pending |
| CONC-02 | Phase 2 | Pending |
| CONC-03 | Phase 2 | Pending |
| CONC-04 | Phase 2 | Pending |
| SUB-01 | Phase 2 | Pending |
| SUB-02 | Phase 2 | Pending |
| SUB-03 | Phase 2 | Pending |
| SUB-04 | Phase 3 | Pending |
| SUB-05 | Phase 3 | Pending |
| SUB-06 | Phase 3 | Pending |
| MSG-04 | Phase 4 | Pending |
| TEST-01 | Phase 5 | Pending |
| TEST-02 | Phase 5 | Pending |
| DOC-01 | Phase 5 | Pending |
| DOC-02 | Phase 5 | Pending |

**Coverage:**
- v1 requirements: 26 total
- Mapped to phases: 26
- Unmapped: 0 ✓

**Phase Distribution:**
- Phase 1: 9 requirements (基础组件和配置)
- Phase 2: 12 requirements (核心功能和基础订阅)
- Phase 3: 3 requirements (高级模式匹配)
- Phase 4: 1 requirement (零拷贝优化)
- Phase 5: 4 requirements (测试和文档)

---
*Requirements defined: 2026-04-28*
*Last updated: 2026-04-28 after roadmap creation*
