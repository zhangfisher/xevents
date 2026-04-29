# Phase 1: 基础组件构建 - Context (UPDATED)

**Gathered:** 2026-04-28
**Updated:** 2026-04-29
**Status:** Ready for planning

## Phase Boundary

构建独立、可测试的基础模块，为后续核心功能提供稳固基础。包括：PatternMatcher（主题模式匹配引擎）、MessageBuffer（线程安全的环形缓冲区）、ErrorHandler（错误隔离）、EventBus（全局管理器）和 NodeOptions（配置系统）。

## Implementation Decisions

### Node 和 EventBus 设计重构（2026-04-29 更新）

- **D-50**: **Node 不使用 id 字段，通过 name 唯一标识节点**
- **D-51**: **config 参数更名为 options**
- **D-52**: **Node 初始化只需要提供 name 和 options，简化 API**
- **D-53**: **移除 getId() 方法（不需要 id）**
- **D-54**: **移除 getName() 方法（直接访问 name 字段）**
- **D-55**: **Message.meta 是 HashMap([]const u8, []const u8)，不是固定的 MessageMeta 结构体**
- **D-56**: **EventBus 只管理 name→Node 的 HashMap**
- **D-57**: **不需要 NodeId 类型定义**
- **D-58**: **移除 getIdByName() 方法（直接使用 name）**
- **D-59**: **get() 方法使用节点名称作为参数**
- **D-60**: **exists() 方法使用节点名称作为参数**
- **D-61**: **移除 existsName() 方法（使用 exists() 替代）**

### Node 结构体定义（简化版）

```zig
pub const Node = struct {
    name: []const u8,
    options: NodeOptions,
    // ... 其他字段
    
    pub fn init(name: []const u8, options: NodeOptions) !Node {
        return Node{
            .name = name,
            .options = options,
            // ...
        };
    }
};
```

### NodeOptions 节点配置

```zig
pub const NodeOptions = struct {
    enabled: bool = true,
    buffer_size: usize = 1024,
    buffer_policy: BufferFullPolicy = .blocking,
};
```

### Message 结构体定义

```zig
pub const Message = struct {
    type: []const u8,       // 格式："节点名称/主题/..."
    payload: []const u8,
    meta: std.StringHashMap([]const u8),  // 灵活的元数据存储
    
    pub fn init(allocator: std.mem.Allocator, type: []const u8, payload: []const u8) !Message {
        return Message{
            .type = type,
            .payload = payload,
            .meta = std.StringHashMap([]const u8).init(allocator),
        };
    }
};
```

### EventBus 结构体定义（简化版）

```zig
pub const EventBus = struct {
    allocator: std.mem.Allocator,
    nodes: std.StringHashMap(*Node),  // name → Node 映射
    mutex: std.atomic.Mutex,
    
    pub fn init(allocator: std.mem.Allocator) !EventBus {
        return EventBus{
            .allocator = allocator,
            .nodes = std.StringHashMap(*Node).init(allocator),
            .mutex = .unlocked,
        };
    }
    
    // 创建节点
    pub fn create(self: *EventBus, name: []const u8, options: NodeOptions) !*Node {
        // ...
    }
    
    // 获取节点（通过 name）
    pub fn get(self: *EventBus, name: []const u8) ?*Node {
        // ...
    }
    
    // 检查节点是否存在
    pub fn exists(self: *EventBus, name: []const u8) bool {
        // ...
    }
    
    // 销毁节点（通过 name）
    pub fn destroy(self: *EventBus, name: []const u8) void {
        // ...
    }
};
```

### API 使用示例（更新后）

```zig
// 创建 EventBus
var bus = try EventBus.init(allocator);
defer bus.deinit();

// 创建节点（只需要 name 和 options）
const sensor = try bus.create("sensor-001", .{});
const processor = try bus.create("processor", .{
    .buffer_size = 2048,
    .buffer_policy = .discard_oldest,
});

// 获取节点（直接使用 name）
if (bus.get("sensor-001")) |node| {
    // 使用节点
}

// 检查节点是否存在
if (bus.exists("sensor-001")) {
    // 节点存在
}

// 销毁节点（使用 name）
bus.destroy("sensor-001");
```

### 保留的先前决策（未受影响）

### PatternMatcher 实现
- **D-01**: 使用 Trie 索引优化实现，支持 O(m) 复杂度查询
- **D-02**: Trie 节点同时存储精确匹配和通配符订阅者
- **D-03**: ** 通配符使用子树递归处理
- **D-04**: 缓存编译后的 CompiledPattern

### MessageBuffer 并发策略
- **D-05**: 使用无锁 CAS 操作实现线程安全
- **D-06**: 动态扩容策略
- **D-07**: CAS 失败时回退到互斥锁
- **D-08**: 仅支持单个消息的 push/pop

### 错误处理接口设计
- **D-13**: onError 回调签名为 `fn (error: anyerror, node_name: []const u8, message: Message) void`
- **D-14**: 使用 anyerror 类型
- **D-15**: onError 异步调用
- **D-16**: onError 内部的 panic 直接传播

---

*Phase: 01-foundation*
*Context updated: 2026-04-29*
