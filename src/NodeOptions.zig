//! Node 配置结构体
const std = @import("std");
const MessageBuffer = @import("MessageBuffer.zig");

/// 缓冲区满策略（从 MessageBuffer 导出）
pub const BufferFullPolicy = MessageBuffer.BufferFullPolicy;

// 为了方便使用，也在 NodeOptions 命名空间下导出
const node_options_buffer_full_policy = BufferFullPolicy;

/// Node 配置错误
pub const OptionsError = error{
    InvalidCapacity,
    CapacityTooLarge,
};

/// Node 配置结构体
pub const NodeOptions = struct {
    // 缓冲区配置
    buffer_enabled: bool = true,                   // 是否启用缓冲（CFG-02）
    buffer_capacity: usize = 1024,                 // 缓冲区大小（CFG-03）
    buffer_full_policy: BufferFullPolicy = .Block, // 满策略（CFG-04）

    /// 验证配置的有效性
    pub fn validate(self: NodeOptions) !void {
        // 如果启用缓冲，容量必须大于 0
        if (self.buffer_enabled and self.buffer_capacity == 0) {
            return error.InvalidCapacity;
        }
        // 容量不能超过最大限制（威胁缓解 T-04-01）
        if (self.buffer_capacity > 1_000_000) {
            return error.CapacityTooLarge;
        }
        // 禁用缓冲时，任何容量都是有效的（包括 0）
    }

    /// 默认配置工厂（CFG-01 需求）
    pub fn initDefault() NodeOptions {
        return .{
            .buffer_enabled = true,
            .buffer_capacity = 1024,
            .buffer_full_policy = .Block,
        };
    }

    /// 自定义容量工厂（CFG-03 需求）
    pub fn initWithCapacity(capacity: usize) !NodeOptions {
        // 验证容量（威胁缓解 T-04-04）
        if (capacity == 0) {
            return error.InvalidCapacity;
        }
        if (capacity > 1_000_000) {
            return error.CapacityTooLarge;
        }

        return .{
            .buffer_enabled = true,
            .buffer_capacity = capacity,
            .buffer_full_policy = .Block,
        };
    }

    /// 辅助函数：返回是否启用缓冲
    pub fn isBufferingEnabled(self: NodeOptions) bool {
        return self.buffer_enabled;
    }

    /// 辅助函数：返回缓冲区容量
    pub fn getCapacity(self: NodeOptions) usize {
        return self.buffer_capacity;
    }

    /// 辅助函数：返回满策略
    pub fn getPolicy(self: NodeOptions) BufferFullPolicy {
        return self.buffer_full_policy;
    }

    /// 构建器模式
    pub const Builder = struct {
        config: NodeOptions,

        /// 初始化构建器
        pub fn init() Builder {
            return .{
                .config = NodeOptions{},
            };
        }

        /// 设置是否启用缓冲
        pub fn setBufferEnabled(self: *Builder, enabled: bool) *Builder {
            self.config.buffer_enabled = enabled;
            return self;
        }

        /// 设置缓冲区容量（威胁缓解 T-04-04）
        pub fn setCapacity(self: *Builder, capacity: usize) !*Builder {
            // 只在启用缓冲时验证容量
            if (self.config.buffer_enabled and capacity == 0) {
                return error.InvalidCapacity;
            }
            if (capacity > 1_000_000) {
                return error.CapacityTooLarge;
            }
            self.config.buffer_capacity = capacity;
            return self;
        }

        /// 设置满策略
        pub fn setPolicy(self: *Builder, policy: BufferFullPolicy) *Builder {
            self.config.buffer_full_policy = policy;
            return self;
        }

        /// 构建配置
        pub fn build(self: *Builder) !NodeOptions {
            try self.config.validate();
            return self.config;
        }
    };
};
