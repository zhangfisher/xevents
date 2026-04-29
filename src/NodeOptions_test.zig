//! NodeOptions 单元测试
const std = @import("std");
const NodeOptionsModule = @import("NodeOptions.zig");
const NodeOptions = NodeOptionsModule.NodeOptions;
const BufferFullPolicy = NodeOptionsModule.BufferFullPolicy;

test "默认配置验证" {
    const config = NodeOptions.initDefault();

    // 验证默认值
    try std.testing.expectEqual(true, config.buffer_enabled);
    try std.testing.expectEqual(@as(usize, 1024), config.buffer_capacity);
    try std.testing.expectEqual(BufferFullPolicy.Block, config.buffer_full_policy);

    // 验证辅助函数
    try std.testing.expectEqual(true, config.isBufferingEnabled());
    try std.testing.expectEqual(@as(usize, 1024), config.getCapacity());
    try std.testing.expectEqual(BufferFullPolicy.Block, config.getPolicy());
}

test "自定义容量配置" {
    const config = try NodeOptions.initWithCapacity(2048);

    // 验证自定义容量
    try std.testing.expectEqual(@as(usize, 2048), config.buffer_capacity);

    // 验证其他字段为默认值
    try std.testing.expectEqual(true, config.buffer_enabled);
    try std.testing.expectEqual(BufferFullPolicy.Block, config.buffer_full_policy);
}

test "缓冲启用标志" {
    // 创建禁用缓冲的配置
    var config = NodeOptions.initDefault();
    config.buffer_enabled = false;

    // 验证 isBufferingEnabled 返回 false
    try std.testing.expectEqual(false, config.isBufferingEnabled());
}

test "满策略配置" {
    // 测试 Block 策略
    const config_block = NodeOptions.initDefault();
    try std.testing.expectEqual(BufferFullPolicy.Block, config_block.getPolicy());

    // 测试 DiscardOldest 策略
    var config_discard = NodeOptions.initDefault();
    config_discard.buffer_full_policy = .DiscardOldest;
    try std.testing.expectEqual(BufferFullPolicy.DiscardOldest, config_discard.getPolicy());

    // 测试 ReturnError 策略
    var config_error = NodeOptions.initDefault();
    config_error.buffer_full_policy = .ReturnError;
    try std.testing.expectEqual(BufferFullPolicy.ReturnError, config_error.getPolicy());
}

test "构建器模式" {
    // 使用 Builder 创建配置
    var builder = NodeOptions.Builder.init();
    _ = try builder.setCapacity(512);
    _ = builder.setPolicy(.DiscardOldest);
    const config = try builder.build();

    // 验证构建的配置
    try std.testing.expectEqual(@as(usize, 512), config.buffer_capacity);
    try std.testing.expectEqual(BufferFullPolicy.DiscardOldest, config.buffer_full_policy);

    // 验证流畅 API 可以链式调用（对于不返回错误的方法）
    var builder2 = NodeOptions.Builder.init();
    _ = builder2.setBufferEnabled(false);
    const config2 = try builder2.build();

    try std.testing.expectEqual(false, config2.buffer_enabled);
}

test "配置验证 - 有效配置" {
    // 默认配置应该有效
    const config1 = NodeOptions.initDefault();
    try config1.validate();

    // 自定义容量配置应该有效
    const config2 = try NodeOptions.initWithCapacity(100);
    try config2.validate();
}

test "配置验证错误 - 容量为零" {
    // capacity = 0 应该返回 error.InvalidCapacity
    const result = NodeOptions.initWithCapacity(0);
    try std.testing.expectError(error.InvalidCapacity, result);
}

test "配置验证错误 - 容量过大" {
    // capacity = 2_000_000 超过最大限制，应该返回 error.CapacityTooLarge
    const result = NodeOptions.initWithCapacity(2_000_000);
    try std.testing.expectError(error.CapacityTooLarge, result);
}

test "配置验证 - 禁用缓冲时容量为零应该有效" {
    // 禁用缓冲时，capacity = 0 应该被接受
    var builder = NodeOptions.Builder.init();
    _ = builder.setBufferEnabled(false);
    _ = try builder.setCapacity(0);
    const config = try builder.build();

    try std.testing.expectEqual(false, config.buffer_enabled);
    try std.testing.expectEqual(@as(usize, 0), config.buffer_capacity);
}

test "边界情况 - 最小有效容量" {
    // capacity = 1 是最小有效容量
    const config = try NodeOptions.initWithCapacity(1);
    try std.testing.expectEqual(@as(usize, 1), config.buffer_capacity);
    try config.validate();
}

test "边界情况 - 最大有效容量" {
    // capacity = 1_000_000 是最大有效容量
    const config = try NodeOptions.initWithCapacity(1_000_000);
    try std.testing.expectEqual(@as(usize, 1_000_000), config.buffer_capacity);
    try config.validate();
}

test "构建器模式设置无效容量" {
    // Builder.setCapacity 应该拒绝无效容量
    var builder = NodeOptions.Builder.init();
    const result = builder.setCapacity(0);
    try std.testing.expectError(error.InvalidCapacity, result);
}

test "构建器模式设置过大容量" {
    // Builder.setCapacity 应该拒绝过大的容量
    var builder = NodeOptions.Builder.init();
    const result = builder.setCapacity(2_000_000);
    try std.testing.expectError(error.CapacityTooLarge, result);
}
