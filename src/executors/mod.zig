//! 执行器模块 - 提供不同的监听器执行策略
//!
//! 这个模块组织了各种执行器实现，允许自定义监听器的执行方式：
//! - Serial: 串行执行（默认）
//! - Parallel: 并行执行（未来实现）
//! - Async: 异步执行（未来实现）

const std = @import("std");

/// 串行执行器 - 逐个执行监听器
pub const serial = @import("serial.zig").serial;

/// 默认执行器工厂函数
/// 返回EventBus.Executor类型的串行执行器
pub const defaultExecutor = @import("serial.zig").defaultExecutor;

// 未来实现：
// pub const parallel = @import("parallel.zig").parallel;
// pub const async = @import("async.zig").asyncExecutor;