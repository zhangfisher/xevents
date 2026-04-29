//! 错误处理模块
//! 提供错误处理策略和异步回调机制

const std = @import("std");
const types = @import("types.zig");

/// 错误处理策略
pub const ErrorPolicy = enum {
    /// 忽略错误,继续通知其他订阅者
    Ignore,
    /// 停止 emit,返回错误
    Stop,
    /// 调用 onError 回调
    Callback,
};

/// 错误处理程序
pub const ErrorHandler = struct {
    policy: ErrorPolicy,
    on_error: ?types.ErrorCallback = null,
    allocator: std.mem.Allocator,
    stop_flag: bool = false,
    stop_mutex: std.atomic.Mutex,

    /// 初始化错误处理程序
    pub fn init(allocator: std.mem.Allocator, policy: ErrorPolicy) !ErrorHandler {
        return ErrorHandler{
            .policy = policy,
            .allocator = allocator,
            .on_error = null,
            .stop_flag = false,
            .stop_mutex = .unlocked,
        };
    }

    /// 设置错误回调
    pub fn setErrorCallback(self: *ErrorHandler, callback: types.ErrorCallback) void {
        self.on_error = callback;
    }

    /// 设置错误处理策略
    pub fn setPolicy(self: *ErrorHandler, policy: ErrorPolicy) void {
        self.policy = policy;
    }

    /// 处理错误 (实现决策 D-13, D-15)
    pub fn handle(self: *ErrorHandler, err: anyerror, subscription_id: types.SubscriptionID, msg: types.Message) void {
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
                        cb: types.ErrorCallback,
                        e: anyerror,
                        sid: types.SubscriptionID,
                        m: types.Message,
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

    /// 检查是否应该停止操作
    pub fn shouldStop(self: *ErrorHandler) bool {
        while (!self.stop_mutex.tryLock()) {
            std.Thread.yield() catch {};
        }
        defer self.stop_mutex.unlock();
        return self.stop_flag;
    }

    /// 清理资源
    pub fn deinit(self: *ErrorHandler) void {
        _ = self;
        // 不需要清理线程池
    }
};
