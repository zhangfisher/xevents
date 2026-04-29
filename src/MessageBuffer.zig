//! 线程安全的环形消息缓冲区
const std = @import("std");
const Message = @import("Message.zig").Message;

/// 缓冲区满策略
pub const BufferFullPolicy = enum {
    Block,           // 阻塞直到有空间
    DiscardOldest,   // 丢弃最旧的消息
    ReturnError,     // 返回 error.BufferFull
};

/// 消息缓冲区错误
pub const BufferError = error{
    BufferFull,
    CapacityTooLarge,
    MaxCapacityExceeded,
};

/// 线程安全的环形消息缓冲区
pub const MessageBuffer = struct {
    buffer: std.ArrayList(?Message),
    capacity: usize,
    head: std.atomic.Value(usize),  // 读指针
    tail: std.atomic.Value(usize),  // 写指针
    count: std.atomic.Value(usize), // 当前消息数
    policy: BufferFullPolicy,
    mutex: std.atomic.Mutex,         // CAS 失败时回退
    allocator: std.mem.Allocator,
    dynamic_expand: bool = false,
    expand_factor: usize = 2,
    max_capacity: usize = 10_000_000,

    /// 初始化缓冲区
    pub fn init(allocator: std.mem.Allocator, capacity: usize, policy: BufferFullPolicy) !MessageBuffer {
        // 验证容量限制（威胁缓解 T-02-01）
        if (capacity == 0) return error.CapacityTooLarge;
        if (capacity > 1_000_000) return error.CapacityTooLarge;

        var buffer = try std.ArrayList(?Message).initCapacity(allocator, capacity);
        // 填充 null 值
        try buffer.appendNTimes(allocator, null, capacity);

        return .{
            .buffer = buffer,
            .capacity = capacity,
            .head = std.atomic.Value(usize).init(0),
            .tail = std.atomic.Value(usize).init(0),
            .count = std.atomic.Value(usize).init(0),
            .policy = policy,
            .mutex = .unlocked,
            .allocator = allocator,
        };
    }

    /// 无锁 push 操作
    pub fn push(self: *MessageBuffer, msg: Message) !void {
        // 尝试使用 CAS 操作（快速路径）
        var retry_count: usize = 0;
        while (retry_count < 3) {
            const current_tail = self.tail.load(.monotonic);
            const current_count = self.count.load(.acquire);

            // 检查是否需要扩容
            if (self.dynamic_expand and current_count >= self.capacity * 8 / 10) {
                try self.resize(self.capacity * self.expand_factor);
                // 扩容后重试
                continue;
            }

            // 检查缓冲区是否满
            if (current_count >= self.capacity) {
                switch (self.policy) {
                    .Block => {
                        // TODO: 实现条件变量等待
                        // 暂时使用忙等待
                        var i: usize = 0;
                        while (i < 1000) : (i += 1) {
                            std.atomic.spinLoopHint();
                        }
                        continue;
                    },
                    .DiscardOldest => {
                        // 使用互斥锁保护（慢路径）
                        while (!self.mutex.tryLock()) {
                            std.atomic.spinLoopHint();
                        }
                        defer self.mutex.unlock();

                        const head_idx = self.head.load(.monotonic);
                        // 清理旧消息资源（PITFALLS.md 警告）
                        if (self.buffer.items[head_idx % self.capacity]) |old_msg| {
                            var mutable_old_msg = old_msg;
                            mutable_old_msg.deinit(self.allocator);
                        }

                        // 写入新消息
                        const tail_idx = self.tail.load(.monotonic);
                        self.buffer.items[tail_idx % self.capacity] = msg;
                        _ = self.tail.fetchAdd(1, .monotonic);
                        _ = self.head.fetchAdd(1, .monotonic); // head 也前进
                        return;
                    },
                    .ReturnError => {
                        return error.BufferFull;
                    },
                }
            }

            // 尝试 CAS 操作
            if (self.tail.cmpxchgStrong(current_tail, current_tail + 1, .monotonic, .monotonic) == null) {
                // CAS 成功，写入消息
                self.buffer.items[current_tail % self.capacity] = msg;
                _ = self.count.fetchAdd(1, .release);
                return;
            }

            // CAS 失败，重试
            retry_count += 1;
        }

        // CAS 重试失败，回退到互斥锁（慢路径）
        while (!self.mutex.tryLock()) {
            // 自旋等待
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        const current_count = self.count.load(.acquire);
        if (current_count >= self.capacity) {
            switch (self.policy) {
                .Block => {
                    // 忙等待
                    while (self.count.load(.acquire) >= self.capacity) {
                        var i: usize = 0;
                        while (i < 1000) : (i += 1) {
                            std.atomic.spinLoopHint();
                        }
                    }
                },
                .DiscardOldest => {
                    const head_idx = self.head.load(.monotonic);
                    if (self.buffer.items[head_idx % self.capacity]) |old_msg| {
                        var mutable_old_msg = old_msg;
                        mutable_old_msg.deinit(self.allocator);
                    }
                    _ = self.head.fetchAdd(1, .monotonic);
                },
                .ReturnError => {
                    return error.BufferFull;
                },
            }
        }

        const tail_idx = self.tail.load(.monotonic);
        self.buffer.items[tail_idx % self.capacity] = msg;
        _ = self.tail.fetchAdd(1, .monotonic);
        _ = self.count.fetchAdd(1, .release);
    }

    /// 无锁 pop 操作
    pub fn pop(self: *MessageBuffer) ?Message {
        // 尝试使用 CAS 操作（快速路径）
        var retry_count: usize = 0;
        while (retry_count < 3) {
            const current_head = self.head.load(.monotonic);
            const current_count = self.count.load(.acquire);

            if (current_count == 0) {
                return null;
            }

            // 尝试 CAS 操作
            if (self.head.cmpxchgStrong(current_head, current_head + 1, .monotonic, .monotonic) == null) {
                // CAS 成功，读取消息
                const msg_ptr = &self.buffer.items[current_head % self.capacity];
                const msg = msg_ptr.* orelse return null;
                msg_ptr.* = null; // 清空位置
                _ = self.count.fetchSub(1, .release);
                return msg;
            }

            // CAS 失败，重试
            retry_count += 1;
        }

        // CAS 重试失败，回退到互斥锁（慢路径）
        while (!self.mutex.tryLock()) {
            // 自旋等待
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        if (self.count.load(.acquire) == 0) {
            return null;
        }

        const head_idx = self.head.load(.monotonic);
        const msg_ptr = &self.buffer.items[head_idx % self.capacity];
        const msg = msg_ptr.* orelse return null;
        msg_ptr.* = null; // 清空位置
        _ = self.head.fetchAdd(1, .monotonic);
        _ = self.count.fetchSub(1, .release);
        return msg;
    }

    /// 检查缓冲区是否满
    pub fn isFull(self: *const MessageBuffer) bool {
        return self.count.load(.acquire) >= self.capacity;
    }

    /// 检查缓冲区是否空
    pub fn isEmpty(self: *const MessageBuffer) bool {
        return self.count.load(.acquire) == 0;
    }

    /// 查看最新消息但不移除
    pub fn peek(self: *const MessageBuffer) ?Message {
        if (self.count.load(.acquire) == 0) {
            return null;
        }
        const head_idx = self.head.load(.monotonic);
        return self.buffer.items[head_idx % self.capacity];
    }

    /// 动态扩容
    pub fn resize(self: *MessageBuffer, new_capacity: usize) !void {
        // 验证最大容量限制（威胁缓解 T-02-04）
        if (new_capacity > self.max_capacity) {
            return error.MaxCapacityExceeded;
        }

        while (!self.mutex.tryLock()) {
            // 自旋等待
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();

        // 创建新的更大的缓冲区
        var new_buffer = try std.ArrayList(?Message).initCapacity(self.allocator, new_capacity);

        // 复制现有消息
        const current_count = self.count.load(.acquire);
        var i: usize = 0;
        while (i < current_count) : (i += 1) {
            const idx = (self.head.load(.monotonic) + i) % self.capacity;
            try new_buffer.append(self.allocator, self.buffer.items[idx]);
        }

        // 填充剩余空间为 null
        try new_buffer.appendNTimes(self.allocator, null, new_capacity - current_count);

        // 释放旧缓冲区的消息
        var j: usize = 0;
        while (j < current_count) : (j += 1) {
            const idx = (self.head.load(.monotonic) + j) % self.capacity;
            if (self.buffer.items[idx]) |msg| {
                var mutable_msg = msg;
                mutable_msg.deinit(self.allocator);
            }
        }

        // 释放旧缓冲区
        self.buffer.deinit(self.allocator);

        // 更新状态
        self.buffer = new_buffer;
        self.capacity = new_capacity;
        self.head.store(0, .monotonic);
        self.tail.store(current_count, .monotonic);
    }

    /// 清理资源
    pub fn deinit(self: *MessageBuffer) void {
        // 释放所有堆分配的消息资源（PITFALLS.md 警告）
        const current_count = self.count.load(.acquire);
        var i: usize = 0;
        while (i < current_count) : (i += 1) {
            const idx = (self.head.load(.monotonic) + i) % self.capacity;
            if (self.buffer.items[idx]) |msg| {
                var mutable_msg = msg;
                mutable_msg.deinit(self.allocator);
            }
        }

        self.buffer.deinit(self.allocator);
    }
};

// ========== 测试用例 ==========

test "基础 push pop 功能" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 5, .ReturnError);
    defer buffer.deinit();

    // 创建测试消息并 push（push 获取所有权）
    const msg1 = try Message.init(allocator, "test/type1", "payload1", .{});
    try buffer.push(msg1);
    // 注意：push 后不再清理 msg1，因为缓冲区已获取所有权

    // pop 消息并验证
    const popped = buffer.pop();
    try std.testing.expect(popped != null);
    try std.testing.expectEqualStrings("test/type1", popped.?.type);
    try std.testing.expectEqualStrings("payload1", popped.?.payload);
    {
        var mutable_msg = popped.?;
        mutable_msg.deinit(allocator);
    }
}

test "环形缓冲区覆盖" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 5, .DiscardOldest);
    defer buffer.deinit();

    // push 7 条消息到容量为 5 的缓冲区
    // 注意：前 2 条消息会被丢弃，MessageBuffer 会自动清理它们
    var i: usize = 0;
    while (i < 7) : (i += 1) {
        const msg = try Message.init(allocator, "test", "payload", .{});
        try buffer.push(msg);
        // 注意：不在这里清理 msg，因为缓冲区已获取所有权
        // 如果消息被丢弃，缓冲区会负责清理
    }

    // 验证缓冲区最多只包含 5 条消息
    try std.testing.expectEqual(@as(usize, 5), buffer.count.load(.acquire));

    // pop 并验证剩余消息
    var j: usize = 0;
    while (j < 5) : (j += 1) {
        const msg = buffer.pop();
        try std.testing.expect(msg != null);
        {
            var mutable_msg = msg.?;
            mutable_msg.deinit(allocator);
        }
    }

    // 验证缓冲区已空
    try std.testing.expect(buffer.isEmpty());
}

test "DiscardOldest 满策略" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 3, .DiscardOldest);
    defer buffer.deinit();

    // 填满缓冲区
    var i: usize = 0;
    while (i < 3) : (i += 1) {
        const msg = try Message.init(allocator, "test", "payload", .{});
        var mutable_msg = msg; defer mutable_msg.deinit(allocator);
        try buffer.push(msg);
    }

    try std.testing.expect(buffer.isFull());

    // push 新消息，应该丢弃最旧的
    // 注意：被丢弃的消息会由缓冲区自动清理
    const msg_new = try Message.init(allocator, "test", "new", .{});
    try buffer.push(msg_new);

    // 验证 count 不超过 capacity
    try std.testing.expect(buffer.count.load(.acquire) <= buffer.capacity);

    // 验证缓冲区仍然满
    try std.testing.expect(buffer.isFull());
}

test "ReturnError 满策略" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 2, .ReturnError);
    defer buffer.deinit();

    // 填满缓冲区
    const msg1 = try Message.init(allocator, "test", "payload1", .{});
    var mutable_msg1 = msg1; defer mutable_msg1.deinit(allocator);
    try buffer.push(msg1);

    const msg2 = try Message.init(allocator, "test", "payload2", .{});
    {
        var mutable_msg2 = msg2;
        defer mutable_msg2.deinit(allocator);
        try buffer.push(mutable_msg2);
    }

    try std.testing.expect(buffer.isFull());

    // push 新消息应该返回错误
    const msg3 = try Message.init(allocator, "test", "payload3", .{});
    {
        var mutable_msg3 = msg3;
        defer mutable_msg3.deinit(allocator);
        const result = buffer.push(mutable_msg3);
        try std.testing.expectError(error.BufferFull, result);

        // pop 后再次 push 应该成功
        _ = buffer.pop();
        try buffer.push(mutable_msg3);
    }
    }

test "并发 push pop" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 1000, .ReturnError);
    defer buffer.deinit();

    const num_producers: usize = 10;
    const num_consumers: usize = 5;
    const messages_per_producer: usize = 100;

    var producer_threads: [10]std.Thread = undefined;
    var consumer_threads: [5]std.Thread = undefined;

    // 启动生产者线程
    var i: usize = 0;
    while (i < num_producers) : (i += 1) {
        producer_threads[i] = try std.Thread.spawn(.{}, struct {
            fn producer(b: *MessageBuffer, id: usize, count: usize) !void {
                _ = id;
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    const msg = try Message.init(std.testing.allocator, "test", "payload", .{});
                    defer {
                        var mutable_msg = msg;
                        mutable_msg.deinit(std.testing.allocator);
                    }
                    b.push(msg) catch {};
                }
            }
        }.producer, .{ &buffer, i, messages_per_producer });
    }

    // 启动消费者线程
    var k: usize = 0;
    while (k < num_consumers) : (k += 1) {
        consumer_threads[k] = try std.Thread.spawn(.{}, struct {
            fn consumer(b: *MessageBuffer, count: usize) void {
                var j: usize = 0;
                while (j < count) : (j += 1) {
                    if (b.pop()) |msg| {
                        var mutable_msg = msg;
                        mutable_msg.deinit(std.testing.allocator);
                    }
                }
            }
        }.consumer, .{ &buffer, messages_per_producer * 2 });
    }

    // 等待所有线程完成
    for (producer_threads) |t| t.join();
    for (consumer_threads) |t| t.join();

    // 验证最终 count 正确
    const expected = num_producers * messages_per_producer - num_consumers * (messages_per_producer * 2);
    const actual = buffer.count.load(.acquire);
    std.debug.print("Expected count: {}, Actual count: {}\n", .{ expected, actual });
    try std.testing.expect(expected == actual);
}

test "动态扩容" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 10, .ReturnError);
    defer buffer.deinit();

    // 设置动态扩容
    buffer.dynamic_expand = true;
    buffer.expand_factor = 2;

    try std.testing.expectEqual(@as(usize, 10), buffer.capacity);

    // push 15 条消息，应该触发扩容
    var i: usize = 0;
    while (i < 15) : (i += 1) {
        const msg = try Message.init(allocator, "test", "payload", .{});
        var mutable_msg = msg; defer mutable_msg.deinit(allocator);
        try buffer.push(msg);
    }

    // 验证容量已扩展
    try std.testing.expectEqual(@as(usize, 20), buffer.capacity);

    // 验证所有消息都被正确存储
    try std.testing.expectEqual(@as(usize, 15), buffer.count.load(.acquire));
}

test "CAS 回退到互斥锁" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 100, .ReturnError);
    defer buffer.deinit();

    // 创建 10 个线程同时 push 到空缓冲区
    var threads: [10]std.Thread = undefined;
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        threads[i] = try std.Thread.spawn(.{}, struct {
            fn pusher(b: *MessageBuffer) !void {
                var j: usize = 0;
                while (j < 10) : (j += 1) {
                    const msg = try Message.init(std.testing.allocator, "test", "payload", .{});
                    defer {
                        var mutable_msg = msg;
                        mutable_msg.deinit(std.testing.allocator);
                    }
                    b.push(msg) catch {};
                }
            }
        }.pusher, .{&buffer});
    }

    for (threads) |t| t.join();

    // 验证最终结果正确
    try std.testing.expectEqual(@as(usize, 100), buffer.count.load(.acquire));
}

test "内存清理" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 5, .DiscardOldest);

    // push 包含堆分配资源的消息
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        const msg = try Message.init(allocator, "test", "payload", .{});
        // 不 deinit，让缓冲区管理生命周期
        try buffer.push(msg);
    }

    // 调用 deinit，应该清理所有消息资源
    buffer.deinit();

    // 如果没有内存泄漏，测试通过
    try std.testing.expect(true);
}

test "边界情况 - 容量为 1 的缓冲区" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 1, .ReturnError);
    defer buffer.deinit();

    const msg = try Message.init(allocator, "test", "payload", .{});
    {
        var mutable_msg = msg;
        defer mutable_msg.deinit(allocator);
        try buffer.push(mutable_msg);
    }

    try std.testing.expect(buffer.isFull());

    const popped = buffer.pop();
    try std.testing.expect(popped != null);
    {
        var mutable_popped = popped.?;
        mutable_popped.deinit(allocator);
    }

    try std.testing.expect(buffer.isEmpty());
}

test "边界情况 - 空缓冲区 pop" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 5, .ReturnError);
    defer buffer.deinit();

    const popped = buffer.pop();
    try std.testing.expect(popped == null);
}

test "边界情况 - push 后立即 pop" {
    const allocator = std.testing.allocator;
    var buffer = try MessageBuffer.init(allocator, 5, .ReturnError);
    defer buffer.deinit();

    const msg = try Message.init(allocator, "test", "payload", .{});
    {
        var mutable_msg = msg;
        defer mutable_msg.deinit(allocator);
        try buffer.push(mutable_msg);
    }

    try std.testing.expectEqual(@as(usize, 1), buffer.count.load(.acquire));

    const popped = buffer.pop();
    try std.testing.expect(popped != null);
    {
        var mutable_popped = popped.?;
        mutable_popped.deinit(allocator);
    }

    try std.testing.expectEqual(@as(usize, 0), buffer.count.load(.acquire));
    try std.testing.expect(buffer.isEmpty());
}
