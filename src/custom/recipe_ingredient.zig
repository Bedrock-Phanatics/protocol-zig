//! The protocol schema models the descriptor as a string-to-string map followed
//! by an aux value. This codec is byte-identical to it for every kind, and names
//! the kinds by their map key; molang is the "tags" key. See the `custom_types`
//! decision in protocol/schema/reconciliation.json.
const std = @import("std");
const codec = @import("../codec/support.zig");
const Reader = codec.Reader;
const DecodeError = codec.DecodeError;
const EncodeError = codec.EncodeError;

pub const RecipeIngredient = struct {
    descriptor: Descriptor,
    count: i32,

    pub const Descriptor = union(enum) {
        empty: struct { aux: i32 },
        item: struct { name: []const u8, aux: i32 },
        molang: struct { expression: []const u8, aux: i32 },
        item_tag: struct { tag: []const u8, aux: i32 },
    };

    const names = .{ .item = "name", .molang = "tags", .item_tag = "item_tag" };

    pub fn decode(r: *Reader) DecodeError!RecipeIngredient {
        var value: RecipeIngredient = undefined;
        switch (try r.readVarU32()) {
            0 => value.descriptor = .{ .empty = .{ .aux = try r.readVarI32() } },
            1 => {
                const kind = try r.readString();
                if (std.mem.eql(u8, kind, names.item)) {
                    value.descriptor = .{ .item = .{ .name = try r.readString(), .aux = try r.readVarI32() } };
                } else if (std.mem.eql(u8, kind, names.molang)) {
                    value.descriptor = .{ .molang = .{ .expression = try r.readString(), .aux = try r.readVarI32() } };
                } else if (std.mem.eql(u8, kind, names.item_tag)) {
                    value.descriptor = .{ .item_tag = .{ .tag = try r.readString(), .aux = try r.readVarI32() } };
                } else return error.InvalidEnum;
            },
            else => return error.InvalidEnum,
        }
        value.count = try r.readVarI32();
        if (value.count < 0 or value.count > 64) return error.InvalidValue;
        return value;
    }

    pub fn encode(self: RecipeIngredient, w: anytype) EncodeError!void {
        if (self.count < 0 or self.count > 64) return error.InvalidValue;
        switch (self.descriptor) {
            .empty => |d| {
                try w.writeVarU32(0);
                try w.writeVarI32(d.aux);
            },
            .item => |d| {
                try w.writeVarU32(1);
                try w.writeString(names.item);
                try w.writeString(d.name);
                try w.writeVarI32(d.aux);
            },
            .molang => |d| {
                try w.writeVarU32(1);
                try w.writeString(names.molang);
                try w.writeString(d.expression);
                try w.writeVarI32(d.aux);
            },
            .item_tag => |d| {
                try w.writeVarU32(1);
                try w.writeString(names.item_tag);
                try w.writeString(d.tag);
                try w.writeVarI32(d.aux);
            },
        }
        try w.writeVarI32(self.count);
    }
};

test "recipe ingredient descriptors round trip and match the schema map bytes" {
    const Writer = @import("../codec/writer.zig").Writer;
    const cases = [_][]const u8{
        &.{ 0, 0xfe, 0xff, 0x03, 2 }, // empty, aux 32767, count 1
        &.{ 0, 0x80, 0x80, 0x04, 2 }, // empty, aux 32768 (unbounded upstream), count 1
        &([_]u8{ 1, 4 } ++ "name".* ++ [_]u8{3} ++ "abc".* ++ [_]u8{ 0, 4 }), // {"name": "abc"}, aux 0, count 2
        &([_]u8{ 1, 8 } ++ "item_tag".* ++ [_]u8{ 1, 't', 0xfe, 0xff, 0x03, 0 }), // {"item_tag": "t"}, aux 32767, count 0
        &([_]u8{ 1, 4 } ++ "tags".* ++ [_]u8{ 1, 'q', 0xfe, 0xff, 0x03, 2 }), // {"tags": "q"}, aux 32767, count 1, as BedrockProtocol pins it
    };
    for (cases) |bytes| {
        var r: Reader = .{ .input = bytes, .limits = .{} };
        const value = try RecipeIngredient.decode(&r);
        try r.finish();
        var out: [64]u8 = undefined;
        var w = Writer.init(&out);
        try value.encode(&w);
        try std.testing.expectEqualSlices(u8, bytes, w.written());
    }
    var molang: Reader = .{ .input = cases[4], .limits = .{} };
    const m = (try RecipeIngredient.decode(&molang)).descriptor.molang;
    try std.testing.expectEqualStrings("q", m.expression);
    try std.testing.expectEqual(@as(i32, 32767), m.aux);
    var tag: Reader = .{ .input = cases[3], .limits = .{} };
    try std.testing.expectEqual(@as(i32, 32767), (try RecipeIngredient.decode(&tag)).descriptor.item_tag.aux);
    var unknown: Reader = .{ .input = &([_]u8{ 1, 3 } ++ "tag".* ++ [_]u8{ 0, 0 }), .limits = .{} };
    try std.testing.expectError(error.InvalidEnum, RecipeIngredient.decode(&unknown));
    // The molang version item stack requests carry is not part of a recipe ingredient
    var versioned: Reader = .{ .input = &([_]u8{ 1, 6 } ++ "molang".* ++ [_]u8{ 1, 'q', 12, 0, 2 }), .limits = .{} };
    try std.testing.expectError(error.InvalidEnum, RecipeIngredient.decode(&versioned));
    var many: Reader = .{ .input = &.{ 2, 0 }, .limits = .{} };
    try std.testing.expectError(error.InvalidEnum, RecipeIngredient.decode(&many));
}
