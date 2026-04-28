# Stack Research: Zig 异步消息系统

## Zig 0.16 std.Io API

### std.Io.Group
- **Purpose**: 管理异步任务组，提供任务生命周期控制和并发执行
- **Key APIs**:
  - `Io.Group.init(allocator)` - 创建任务组
  - `group.spawnTask(func, args)` - 生成新任务
  - `group.wait()` - 等待所有任务完成
  - `group.cancelAll()` - 取消所有任务
- **Usage Pattern**:
  ```zig
  var group = try std.Io.Group.init(allocator);
  defer group.deinit();

  // 并发执行订阅者回调
  for (subscriptions) |sub| {
      try group.spawnTask(sub.callback, .{message});
  }
  try group.wait(); // 等待所有订阅者完成
  ```
- **Confidence**: MEDIUM - Zig 0.16 新特性，API 可能变化

### std.Io.async
- **Purpose**: 创建异步函数调用，返回 Future
- **Key APIs**:
  - `Io.async(func, args)` - 异步调用函数
  - `future.wait()` - 等待异步结果
  - `future.poll()` - 检查是否完成
- **Usage Pattern**:
  ```zig
  const future = std.Io.async(processMessage, .{msg});
  // 立即返回，不阻塞
  // 后续可以 future.wait() 获取结果
  ```
- **Confidence**: LOW - 文档较少，需要实验验证

### std.Io.concurrent
- **Purpose**: 真正的并发执行，利用多核 CPU
- **Key APIs**:
  - `Io.concurrent.run(func, args)` - 并发执行函数
  - `Io.concurrent.map(array, func)` - 并发处理数组元素
- **Usage Pattern**:
  ```zig
  // emit() 时并发调用所有订阅者
  std.Io.concurrent.run(subscriptions, .{message});
  ```
- **Confidence**: LOW-MEDIUM - API 设计可能仍在演进

## Required Data Structures

### Channel
- **Purpose**: 表示单个消息通道，管理订阅者和消息缓冲
- **Fields**:
  - `id: ChannelID` - 唯一标识符
  - `name: []const u8` - 通道名称
  - `config: ChannelConfig` - 配置参数
  - `buffer: *MessageBuffer` - 消息缓冲区
  - `subscriptions: *SubscriptionRegistry` - 订阅者注册表
  - `state: Atomic(State)` - 通道状态（ACTIVE/CLOSING/CLOSED）
  - `mutex: std.Thread.Mutex` - 保护内部状态
- **Confidence**: HIGH - 基于标准消息队列模式

### Message
- **Purpose**: 统一的消息结构
- **Fields**:
  - `type: []const u8` - 消息主题
  - `payload: []const u8` - 消息负载
  - `meta: MetaMap` - 强类型元数据结构体
  - `ref_count: Atomic(usize)` - 引用计数（零拷贝）
- **Confidence**: HIGH - 用户已明确指定结构

### Subscription
- **Purpose**: 表示单个订阅关系
- **Fields**:
  - `id: SubscriptionID` - 唯一标识符
  - `pattern: []const u8` - 订阅模式
  - `callback: SubscriptionCallback` - 回调函数
  - `filter: ?MessageFilter` - 可选的额外过滤器
- **Confidence**: HIGH - 标准订阅模式

### ChannelManager
- **Purpose**: 全局管理所有 channel
- **Key Responsibilities**:
  - 创建、获取、销毁 channel
  - channel 名称到 ID 的映射
  - 全局错误处理回调
  - 跨 channel 消息路由
- **Fields**:
  - `channels: std.HashMap(ChannelID, *Channel)`
  - `name_map: std.HashMap([]const u8, ChannelID)`
  - `next_id: Atomic(ChannelID)`
  - `mutex: std.Thread.Mutex`
  - `on_error: ?ErrorHandler`
- **Confidence**: HIGH - 标准管理器模式

### MessageBuffer
- **Purpose**: 线程安全的环形缓冲区
- **Fields**:
  - `buffer: std.ArrayList(Message)` - 消息数组
  - `capacity: usize` - 容量
  - `head: usize` - 读指针
  - `tail: usize` - 写指针
  - `count: Atomic(usize)` - 当前消息数
  - `mutex: std.Thread.Mutex` - 或使用原子操作
- **Confidence**: MEDIUM - 无锁实现需要深入研究

### SubscriptionRegistry
- **Purpose**: 管理订阅关系，支持模式匹配
- **Fields**:
  - `subscriptions: std.ArrayList(Subscription)`
  - `pattern_index: PatternMatcher` - 模式匹配索引
  - `rwlock: std.Thread.RwLock` - 读写锁
- **Confidence**: HIGH - 标准注册表模式

### PatternMatcher
- **Purpose**: 编译和匹配主题模式
- **Fields**:
  - `exact_matches: std.HashMap([]const u8, []SubscriptionID)`
  - `wildcard_tree: WildcardTrie` - 通配符 Trie 树
- **Methods**:
  - `compile(pattern: []const u8) !CompiledPattern`
  - `match(pattern: []const u8, topic: []const u8) bool`
  - `findMatches(topic: []const u8) []const SubscriptionID`
- **Confidence**: MEDIUM - Trie 实现需要优化

## Zig 0.16 特定考虑

### 编译时特性
- **Comptime 模式验证**: 可以在编译时验证主题模式的有效性
- **泛型 Channel**: 可以为特定消息类型创建类型安全的 channel
- **零开销抽象**: 使用 `inline` 和 `comptime` 消除不必要的运行时开销

### 内存管理
- **Arena Allocator**: 适合批量消息管理
- **GeneralPurposeAllocator**: 开发调试时启用安全检查
- **Stack Allocator**: 小消息可以放在栈上避免堆分配
- **Confidence**: HIGH - Zig 分配器设计成熟

### 并发原语
- **std.Thread.Mutex**: 标准互斥锁
- **std.Thread.RwLock**: 读写锁，适合读多写少场景
- **std.atomic.Atomic**: 原子操作，用于无锁数据结构
- **Confidence**: HIGH - Zig 并发原语稳定

## What NOT to Use

- **第三方异步库**: Zig 0.16 的 std.Io 已提供异步支持，避免引入额外依赖
- **复杂的调度器**: 使用 std.Io.Group 即可，不需要自建任务调度
- **全局状态**: 避免使用全局变量，通过 ChannelManager 管理所有状态
- **C 风格的回调**: 使用 Zig 的函数指针和结构体方法，更类型安全
- **字符串拼接作为主题**: 使用预编译的模式，避免运行时解析开销

## 外部依赖

**无外部依赖** - 仅使用 Zig 0.16 标准库

## 性能优化工具

- **Zig 的 `-fno-strip`**: 保留性能分析符号
- **`-O ReleaseFast`**: 发布模式优化
- **`-femit-bin`**: 生成二进制用于性能分析
- **valgrind/cachegrind**: 缓存未命中分析
- **perf/flamegraph**: CPU 性能分析

---
*Researched: 2026-04-28*
