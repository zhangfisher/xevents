//! MessageBuffer 测试运行器
const std = @import("std");

// 重新导出所有测试
comptime {
    _ = @import("test_message_buffer.zig");
}
