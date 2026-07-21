//! 订阅者令牌
//! 提供简洁的 API 用于取消订阅

const std = @import("std");
const types = @import("types.zig");
const ListenerItem = @import("Listener.zig").ListenerItem;

/// 订阅者令牌
/// 存储取消订阅所需的所有上下文
pub const Subscriber = struct {
    /// 监听器列表引用（指向存储该订阅的 ArrayList）
    listeners: *std.ArrayList(*ListenerItem),
    /// 订阅ID
    id: types.SubscriptionID,
    /// 内存分配器（用于释放 ListenerItem）
    allocator: std.mem.Allocator,

    /// 取消订阅
    /// 返回: 如果订阅存在并已取消返回 true，否则返回 false
    pub fn off(self: *Subscriber) bool {
        // 直接在 listeners 列表中查找并移除匹配的订阅
        for (self.listeners.items, 0..) |listener_ptr, i| {
            if (listener_ptr.id == self.id) {
                // 找到匹配，从列表中移除
                _ = self.listeners.orderedRemove(i);

                // 释放 ListenerItem
                listener_ptr.deinit();
                self.allocator.destroy(listener_ptr);

                return true; // 成功退订
            }
        }

        // 未找到匹配的订阅
        return false;
    }
};
