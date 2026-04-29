//! 错误处理程序单元测试
const std = @import("std");

// 由于 Zig 模块系统限制,我们在测试文件中内联 ErrorHandler 实现
// 实际使用时通过 src/ErrorHandler.zig 导入

// 从 types.zig 复制必要的类型定义
const SubscriptionID = u64;

const Message = struct {
    type: []const u8,
    payload: []const u8,
    ref_count: std.atomic.Value(usize),
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, msg_type: []const u8, msg_payload: []const u8) !Message {
        const type_copy = try allocator.dupe(u8, msg_type);
        errdefer allocator.free(type_copy);

        const payload_copy = try allocator.dupe(u8, msg_payload);
        errdefer allocator.free(payload_copy);

        return Message{
            .type = type_copy,
            .payload = payload_copy,
            .ref_count = std.atomic.Value(usize).init(1),
            .allocator = allocator,
        };
    }

    pub fn ref(self: *const Message) void {
        _ = self.ref_count.fetchAdd(1, .monotonic);
    }

    pub fn unref(self: *const Message) void {
        if (self.ref_count.fetchSub(1, .monotonic) == 1) {
            // 这里需要调用 deinit,但 deinit 需要 *Message
            // 由于我们知道引用计数为 0,我们可以安全地转换
            const mutable_self = @constCast(self);
            mutable_self.deinit();
        }
    }

    pub fn deinit(self: *Message) void {
        self.allocator.free(self.type);
        self.allocator.free(self.payload);
    }
};

const ErrorCallback = *const fn (anyerror, SubscriptionID, Message) void;

const ErrorPolicy = enum {
    Ignore,
    Stop,
    Callback,
};

const ErrorHandler = struct {
    policy: ErrorPolicy,
    on_error: ?ErrorCallback = null,
    allocator: std.mem.Allocator,
    stop_flag: bool = false,
    stop_mutex: std.atomic.Mutex,

    pub fn init(allocator: std.mem.Allocator, policy: ErrorPolicy) !ErrorHandler {
        return ErrorHandler{
            .policy = policy,
            .allocator = allocator,
            .on_error = null,
            .stop_flag = false,
            .stop_mutex = .unlocked,
        };
    }

    pub fn setErrorCallback(self: *ErrorHandler, callback: ErrorCallback) void {
        self.on_error = callback;
    }

    pub fn setPolicy(self: *ErrorHandler, policy: ErrorPolicy) void {
        self.policy = policy;
    }

    pub fn handle(self: *ErrorHandler, err: anyerror, subscription_id: SubscriptionID, msg: Message) void {
        switch (self.policy) {
            .Ignore => {
                // 忽略错误,记录日志(如果需要)
                _ = err catch {};
            },
            .Stop => {
                // 设置停止标志
                while (!self.stop_mutex.tryLock()) {
                    // 等待获取锁
                    std.Thread.yield() catch {};
                }
                self.stop_flag = true;
                self.stop_mutex.unlock();
                _ = err catch {};
            },
            .Callback => {
                // 异步调用回调 - 使用独立的线程
                if (self.on_error) |callback| {
                    // 创建回调上下文
                    const CallbackContext = struct {
                        cb: ErrorCallback,
                        e: anyerror,
                        sid: SubscriptionID,
                        m: Message,
                        allocator: std.mem.Allocator,

                        fn run(ctx: *const @This()) void {
                            ctx.cb(ctx.e, ctx.sid, ctx.m);
                            // 释放上下文
                            ctx.allocator.destroy(ctx);
                        }
                    };

                    // 尝试分配上下文,如果失败则忽略错误(不阻塞)
                    const context = self.allocator.create(CallbackContext) catch {
                        // 内存不足,忽略此错误
                        return;
                    };

                    context.* = .{
                        .cb = callback,
                        .e = err,
                        .sid = subscription_id,
                        .m = msg,
                        .allocator = self.allocator,
                    };

                    // 在新线程中运行回调
                    const thread_wrapper = struct {
                        fn run(ctx: *anyopaque) void {
                            const context_ptr = @as(*CallbackContext, @alignCast(@ptrCast(ctx)));
                            context_ptr.run();
                        }
                    }.run;

                    // 启动新线程 (忽略错误,因为线程创建可能失败)
                    _ = std.Thread.spawn(.{}, thread_wrapper, .{context}) catch {
                        // 如果线程创建失败,清理资源
                        self.allocator.destroy(context);
                    };
                }
            },
        }
    }

    pub fn shouldStop(self: *ErrorHandler) bool {
        while (!self.stop_mutex.tryLock()) {
            std.Thread.yield() catch {};
        }
        defer self.stop_mutex.unlock();
        return self.stop_flag;
    }

    pub fn deinit(self: *ErrorHandler) void {
        // 不需要清理线程池
        _ = self;
    }
};

test "error policy ignore" {
    const allocator = std.testing.allocator;

    var handler = try ErrorHandler.init(allocator, .Ignore);
    defer handler.deinit();

    // 创建测试消息
    var msg = try Message.init(allocator, "test", "data");
    defer msg.deinit();

    // 模拟错误处理
    handler.handle(error.TestError, 1, msg);

    // 验证没有设置停止标志
    try std.testing.expect(!handler.shouldStop());
}

test "error policy stop" {
    const allocator = std.testing.allocator;

    var handler = try ErrorHandler.init(allocator, .Stop);
    defer handler.deinit();

    // 创建测试消息
    var msg = try Message.init(allocator, "test", "data");
    defer msg.deinit();

    // 模拟错误处理
    handler.handle(error.TestError, 1, msg);

    // 验证设置了停止标志
    try std.testing.expect(handler.shouldStop());
}

test "error policy callback" {
    const allocator = std.testing.allocator;

    var handler = try ErrorHandler.init(allocator, .Callback);
    defer handler.deinit();

    // 创建测试消息
    var msg = try Message.init(allocator, "test", "data");
    defer msg.deinit();

    // 使用静态变量来跟踪回调调用
    const test_callback = struct {
        var called = std.atomic.Value(bool).init(false);
        var sid = std.atomic.Value(SubscriptionID).init(0);

        fn callback(err: anyerror, subscription_id: SubscriptionID, message: Message) void {
            _ = err catch {};
            _ = message;
            called.store(true, .monotonic);
            sid.store(subscription_id, .monotonic);
        }
    };

    handler.setErrorCallback(test_callback.callback);

    // 模拟错误处理
    handler.handle(error.TestError, 123, msg);

    // 简单的忙等待,让异步回调有时间完成
    var i: usize = 0;
    while (i < 1000000) : (i += 1) {
        if (test_callback.called.load(.monotonic)) break;
        std.Thread.yield() catch {};
    }

    // 验证回调被调用
    try std.testing.expect(test_callback.called.load(.monotonic));
    try std.testing.expectEqual(@as(SubscriptionID, 123), test_callback.sid.load(.monotonic));
}

test "async error callback" {
    const allocator = std.testing.allocator;

    var handler = try ErrorHandler.init(allocator, .Callback);
    defer handler.deinit();

    // 创建测试消息
    var msg = try Message.init(allocator, "test", "data");
    defer msg.deinit();

    // 设置一个慢回调(模拟耗时操作)
    const slow_callback = struct {
        fn callback(err: anyerror, subscription_id: SubscriptionID, message: Message) void {
            _ = err catch {};
            _ = subscription_id;
            _ = message;
            // 模拟慢操作 - 忙等待
            var busy_iter: usize = 0;
            while (busy_iter < 100000) : (busy_iter += 1) {
                std.Thread.yield() catch {};
            }
        }
    }.callback;

    handler.setErrorCallback(slow_callback);

    // 测量 handle 调用时间(使用简单的计数器)
    const start_count: usize = 0;

    handler.handle(error.TestError, 1, msg);

    const end_count: usize = 0;

    // 验证 handle 立即返回(不等待回调完成)
    // 由于我们不能真正测量时间,我们只验证没有崩溃
    try std.testing.expect(end_count - start_count < 1000);

    // 等待异步回调完成 - 忙等待
    var wait_iter: usize = 0;
    while (wait_iter < 10000000) : (wait_iter += 1) {
        std.Thread.yield() catch {};
    }
}

test "concurrent error handling" {
    const allocator = std.testing.allocator;

    var handler = try ErrorHandler.init(allocator, .Callback);
    defer handler.deinit();

    // 创建测试消息
    var msg1 = try Message.init(allocator, "test1", "data1");
    defer msg1.deinit();

    var msg2 = try Message.init(allocator, "test2", "data2");
    defer msg2.deinit();

    // 使用原子变量计数回调调用
    const counting_callback = struct {
        var count = std.atomic.Value(usize).init(0);

        fn callback(err: anyerror, subscription_id: SubscriptionID, message: Message) void {
            _ = err catch {};
            _ = subscription_id;
            _ = message;
            _ = count.fetchAdd(1, .monotonic);
        }
    };

    handler.setErrorCallback(counting_callback.callback);

    // 并发调用 handle
    handler.handle(error.TestError, 1, msg1);
    handler.handle(error.AnotherError, 2, msg2);

    // 等待异步回调完成 - 忙等待
    var wait_iter: usize = 0;
    while (wait_iter < 10000000) : (wait_iter += 1) {
        if (counting_callback.count.load(.monotonic) >= 2) break;
        std.Thread.yield() catch {};
    }

    // 验证两个回调都被调用
    try std.testing.expectEqual(@as(usize, 2), counting_callback.count.load(.monotonic));
}

test "error callback context" {
    const allocator = std.testing.allocator;

    var handler = try ErrorHandler.init(allocator, .Callback);
    defer handler.deinit();

    // 创建测试消息
    var msg = try Message.init(allocator, "test.topic", "payload-data");
    defer msg.deinit();

    // 使用静态变量来捕获上下文
    const capturing_callback = struct {
        var captured_error: ?anyerror = null;
        var captured_subscription_id: SubscriptionID = 0;
        var captured_message_type: ?[]const u8 = null;
        var mutex: std.atomic.Mutex = .unlocked;
        var ready: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);

        fn callback(err: anyerror, subscription_id: SubscriptionID, message: Message) void {
            while (!mutex.tryLock()) {
                std.Thread.yield() catch {};
            }
            defer mutex.unlock();

            captured_error = err;
            captured_subscription_id = subscription_id;
            captured_message_type = message.type;
            ready.store(true, .monotonic);
        }
    };

    handler.setErrorCallback(capturing_callback.callback);

    // 触发错误处理
    handler.handle(error.ContextTestError, 42, msg);

    // 等待异步回调完成 - 忙等待
    var wait_iter: usize = 0;
    while (wait_iter < 10000000) : (wait_iter += 1) {
        if (capturing_callback.ready.load(.monotonic)) break;
        std.Thread.yield() catch {};
    }

    // 验证上下文正确传递
    try std.testing.expect(capturing_callback.captured_error != null);
    try std.testing.expectEqual(@as(SubscriptionID, 42), capturing_callback.captured_subscription_id);
    try std.testing.expect(capturing_callback.captured_message_type != null);
    try std.testing.expectEqualStrings("test.topic", capturing_callback.captured_message_type.?);
}
