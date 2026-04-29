# Roadmap: xevents

**项目**: 使用 Zig 0.16 异步 API 的多线程消息总线库
**创建日期**: 2026-04-28
**粒度**: Standard
**覆盖范围**: 26/26 v1 需求 (100%)

---

## Phases

- [x] **Phase 1: 基础组件构建** - 构建独立、可测试的基础模块（PatternMatcher、MessageBuffer、ErrorHandler、配置系统）
- [x] **Phase 2: 核心功能实现** - 实现基本的发布订阅能力（Node、MessageRouter、EventBus）
- [ ] **Phase 3: 高级订阅管理** - 实现订阅注册表和主题模式匹配
- [ ] **Phase 4: 零拷贝优化** - 实现引用计数和零拷贝消息传递
- [ ] **Phase 5: 测试与文档** - 完善测试覆盖和文档

---

## Phase Details

### Phase 1: 基础组件构建

**目标**: 构建独立、可测试的基础模块，为后续核心功能提供稳固基础

**依赖**: 无（首个阶段）

**需求**:
- CHAN-01, CHAN-02, CHAN-03 (EventBus 基础功能)
- CHAN-07 (缓冲区配置)
- CONC-05 (Node 状态机)
- CFG-01, CFG-02, CFG-03, CFG-04 (配置系统)

**成功标准**（用户可观察的行为）:
1. 开发者可以创建 EventBus 实例并创建具有唯一 ID 和名称的 node
2. 开发者可以配置 node 的缓冲区大小和满策略（阻塞/丢弃/返回错误）
3. 开发者可以通过名称获取已创建的 node
4. 开发者可以手动销毁指定的 node，系统会安全清理资源
5. PatternMatcher 单元测试通过，支持基础的模式匹配功能

**计划**: 5 个计划

**计划列表**:
- [x] [01-01-PLAN.md](./phases/01-foundation/01-01-PLAN.md) — 实现 PatternMatcher 主题模式匹配引擎（支持 * 和 ** 通配符）
- [x] [01-02-PLAN.md](./phases/01-foundation/01-02-PLAN.md) — 实现 MessageBuffer 线程安全的环形缓冲区（支持动态扩容和满策略）
- [x] [01-03-PLAN.md](./phases/01-foundation/01-03-PLAN.md) — 实现 ErrorHandler 错误隔离机制（支持异步错误回调）
- [x] [01-04-PLAN.md](./phases/01-foundation/01-04-PLAN.md) — 实现 NodeOptions 配置结构体（支持缓冲区配置）
- [x] [01-05-PLAN.md](./phases/01-foundation/01-05-PLAN.md) — 实现 EventBus 基础功能（创建/获取/销毁 node）

---

### Phase 2: 核心功能实现

**目标**: 实现基本的发布订阅能力，支持 post/emit/send 三种发送语义

**依赖**: Phase 1（基础组件）

**需求**:
- CHAN-04 (异步发布 post)
- CHAN-05 (同步发布 emit)
- CHAN-06 (跨 node 发送 send)
- MSG-01, MSG-02, MSG-03 (消息结构定义)
- CONC-01 (多线程支持)
- CONC-02 (并发执行回调)
- CONC-03 (错误隔离)
- CONC-04 (生命周期状态机)
- SUB-01 (基础订阅 on)
- SUB-02 (取消订阅 off)
- SUB-03 (取消所有订阅 offAll)

**成功标准**（用户可观察的行为）:
1. 开发者可以使用 node.post(type, payload,retain) 异步发布消息并立即返回
2. 开发者可以使用 node.emit(type, payload,retain) 同步发布消息并等待所有订阅者完成
3. 开发者可以使用 node.send(<nodeName>, payload) 向其他 node 发送消息
4. 消息包含 type、payload 和 meta 三个字段，符合定义的结构
5. 多个订阅者可以并发接收消息，单个订阅者错误不影响其他订阅者
6. Node 可以正确处理生命周期状态（ACTIVE/CLOSING/CLOSED）

**计划**: 7 个计划

**计划列表**:
- [ ] [02-01-PLAN.md](./phases/02-core-functionality/02-01-PLAN.md) — 实现 Subscription 数据结构（订阅ID、主题模式、回调、上下文）
- [ ] [02-02-PLAN.md](./phases/02-core-functionality/02-02-PLAN.md) — 实现 SubscriptionTable 订阅表（双层索引：by_id、by_topic）
- [ ] [02-03-PLAN.md](./phases/02-core-functionality/02-03-PLAN.md) — 实现 Node 订阅 API（on/off/offAll 方法）
- [ ] [02-04-PLAN.md](./phases/02-core-functionality/02-04-PLAN.md) — 实现 EventBus 全局订阅ID生成器
- [ ] [02-05-PLAN.md](./phases/02-core-functionality/02-05-PLAN.md) — 实现消息投递功能（post/emit/send 三种语义）
- [ ] [02-06-PLAN.md](./phases/02-core-functionality/02-06-PLAN.md) — 创建单元测试（订阅、投递、并发）
- [ ] [02-07-PLAN.md](./phases/02-core-functionality/02-07-PLAN.md) — 创建发布订阅演示示例程序

---

### Phase 3: 高级订阅管理

**目标**: 实现完整的订阅注册表和主题模式匹配功能

**依赖**: Phase 2（核心功能）

**需求**:
- SUB-04 (主题模式匹配基础 - / 分隔符)
- SUB-05 (* 通配符匹配任意一段)
- SUB-06 (** 通配符匹配后续所有)

**成功标准**（用户可观察的行为）:
1. 开发者可以使用 / 作为分隔符订阅多级主题（如 "user/login"）
2. 开发者可以使用 * 通配符匹配任意一段（如 "user/*" 匹配 "user/login" 和 "user/logout"）
3. 开发者可以使用 ** 通配符在末尾匹配所有后续段（如 "log/**" 匹配 "log/error/db" 和 "log/info/app"）
4. 模式匹配性能满足要求（复杂模式匹配 < 10μs）
5. 订阅注册表可以高效地管理大量订阅关系

**计划**: 5 个计划

**计划列表**:
- [ ] [03-01-PLAN.md](./phases/03-advanced-subscriptions/03-01-PLAN.md) — 优化 PatternMatcher 的 Trie 索引实现，扩展支持复杂嵌套通配符
- [ ] [03-02-PLAN.md](./phases/03-advanced-subscriptions/03-02-PLAN.md) — 优化 SubscriptionTable 查询性能，使用混合索引设计（O(n) → O(m)）
- [ ] [03-03-PLAN.md](./phases/03-advanced-subscriptions/03-03-PLAN.md) — 创建全面测试套件（单元测试、并发测试、性能基准测试）
- [ ] [03-04-PLAN.md](./phases/03-advanced-subscriptions/03-04-PLAN.md) — 创建示例程序（模式匹配演示、大规模性能演示）
- [ ] [03-05-PLAN.md](./phases/03-advanced-subscriptions/03-05-PLAN.md) — Phase 3 最终验证和总结，为进入 Phase 4 做准备

---

### Phase 4: 零拷贝优化

**目标**: 实现零拷贝消息传递，提升性能

**依赖**: Phase 2（核心功能）

**需求**:
- MSG-04 (零拷贝消息传递)

**成功标准**（用户可观察的行为）:
1. 消息在系统中只有一份副本，订阅者共享引用
2. 引用计数正确跟踪消息生命周期，最后使用者完成后释放
3. post() 延迟 < 100ns（零拷贝优化后）
4. 内存占用显著降低（相比拷贝方式）
5. 多订阅者场景性能提升明显（线性扩展）

**计划**: TBD

---

### Phase 5: 测试与文档

**目标**: 完善测试覆盖和文档，确保库的生产可用性

**依赖**: Phase 2, Phase 3, Phase 4（所有功能阶段）

**需求**:
- TEST-01 (单元测试覆盖)
- TEST-02 (ThreadSanitizer 验证)
- DOC-01 (使用示例)
- DOC-02 (API 文档)

**成功标准**（用户可观察的行为）:
1. 所有核心功能都有对应的单元测试，测试覆盖率达到 80%+
2. 使用 ThreadSanitizer 运行测试套件，无数据竞争警告
3. 提供完整的使用示例代码，展示主要功能（创建 node、发布订阅、模式匹配）
4. API 文档说明每个公开函数的行为、参数和返回值
5. 文档包含最佳实践和常见陷阱说明

**计划**: TBD

---

## Progress

| Phase | 计划完成 | 状态 | 完成时间 |
|-------|---------|------|---------|
| 1. 基础组件构建 | 5/5 | ✅ 已完成 | 2026-04-29 |
| 2. 核心功能实现 | 7/7 | ✅ 已完成 | 2026-04-29 |
| 3. 高级订阅管理 | 0/5 | 未开始 | - |
| 4. 零拷贝优化 | 0/5 | 未开始 | - |
| 5. 测试与文档 | 0/5 | 未开始 | - |

---

## 需求覆盖验证

### Phase 1 覆盖 (9 个需求)
- CHAN-01 ✓
- CHAN-02 ✓
- CHAN-03 ✓
- CHAN-07 ✓
- CONC-05 ✓
- CFG-01 ✓
- CFG-02 ✓
- CFG-03 ✓
- CFG-04 ✓

### Phase 2 覆盖 (11 个需求)
- CHAN-04 ✓
- CHAN-05 ✓
- CHAN-06 ✓
- MSG-01 ✓
- MSG-02 ✓
- MSG-03 ✓
- CONC-01 ✓
- CONC-02 ✓
- CONC-03 ✓
- CONC-04 ✓
- SUB-01 ✓
- SUB-02 ✓
- SUB-03 ✓

### Phase 3 覆盖 (3 个需求)
- SUB-04 ✓
- SUB-05 ✓
- SUB-06 ✓

### Phase 4 覆盖 (1 个需求)
- MSG-04 ✓

### Phase 5 覆盖 (4 个需求)
- TEST-01 ✓
- TEST-02 ✓
- DOC-01 ✓
- DOC-02 ✓

**总计**: 26/26 需求已映射 (100% 覆盖)

---

## 阶段依赖图

```
Phase 1: 基础组件构建
    ↓
Phase 2: 核心功能实现
    ↓
Phase 3: 高级订阅管理 ←┐
    ↓                   │
Phase 4: 零拷贝优化 ←────┘
    ↓
Phase 5: 测试与文档
```

**注意**: Phase 3 和 Phase 4 可以并行开发，因为它们依赖于 Phase 2 但彼此独立

---

## 关键里程碑

1. **Milestone 1**: 基础组件可用（Phase 1 完成）
   - PatternMatcher、MessageBuffer、ErrorHandler 可独立测试
   - EventBus 可以管理 node 生命周期

2. **Milestone 2**: 核心功能可用（Phase 2 完成）
   - 完整的发布订阅功能
   - 多线程安全和错误隔离

3. **Milestone 3**: 高级特性完成（Phase 3 + Phase 4 完成）
   - 灵活的主题模式匹配
   - 零拷贝性能优化

4. **Milestone 4**: 生产就绪（Phase 5 完成）
   - 完整测试覆盖
   - 文档完善

---

*路线图创建日期: 2026-04-28*
*最后更新: 2026-04-29 (Phase 3 规划完成)*
