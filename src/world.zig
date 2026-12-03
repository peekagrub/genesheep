const std = @import("std");
const Allocator = std.mem.Allocator;
const raddbg = @import("raddbg");

pub const Cell = struct {
    times_mutated: usize,
    last_mutation: usize,
    species: u8,

    pub const Field = std.meta.FieldEnum(@This());
};

const Column = struct { field: usize, offset: usize };

fn columnLayout(comptime T: type) [@typeInfo(T).@"struct".field_names.len]Column {
    const info = @typeInfo(T).@"struct";
    var order: [info.field_names.len]usize = undefined;
    for (&order, 0..) |*slot, i| slot.* = i;
    const Sort = struct {
        fn alignment(field: usize) usize {
            return info.field_attrs[field].@"align" orelse @alignOf(info.field_types[field]);
        }
        fn lessThan(_: void, a: usize, b: usize) bool {
            return alignment(a) > alignment(b);
        }
    };
    std.mem.sort(usize, &order, {}, Sort.lessThan);

    var layout: [order.len]Column = undefined;
    var offset: usize = 0;
    for (order, 0..) |field, i| {
        layout[i] = .{ .field = field, .offset = offset };
        offset += @sizeOf(info.field_types[field]);
    }
    return layout;
}

pub const World = struct {
    cells: std.MultiArrayList(Cell),
    world_size: usize,

    comptime {
        raddbg.std_views.multiArrayListOf(Cell);

        if (false) {
            const info = @typeInfo(Cell).@"struct";
            var rows: []const u8 = "";
            for (columnLayout(Cell)) |column| {
                const size = @sizeOf(info.field_types[column.field]);
                if (size == 0) continue;

                if (column.field == 2) {
                    rows = rows ++ std.fmt.comptimePrint(", {s} = bitmap($.cells.bytes + $.cells.capacity * {d}, $.world_size, $.world_size, r8)", .{ info.field_names[column.field], column.offset });
                } else {
                    rows = rows ++ std.fmt.comptimePrint(", {s} = memory($.cells.bytes + $.cells.capacity * {d}, size = $.cells.len * {d})", .{ info.field_names[column.field], column.offset, size });
                }
            }

            raddbg.typeView(World, "rows($, $.world_size, cells = rows($, $.cells.len, $.cells.capacity," ++ rows ++ "))");
        }
    }

    pub fn init(allocator: Allocator, world_size: usize) Allocator.Error!World {
        var cells = std.MultiArrayList(Cell){};

        try cells.ensureTotalCapacity(allocator, world_size * world_size);

        return World{ .cells = cells, .world_size = world_size };
    }

    pub fn deinit(self: *World, allocator: Allocator) void {
        self.cells.deinit(allocator);
    }

    pub fn format(self: *const World, comptime fmt: []const u8, options: std.fmt.FormatOptions, writer: anytype) !void {
        _ = fmt;
        _ = options;

        try writer.print("World size: {0d}x{0d}\n", .{self.world_size});

        const species = self.cells.items(.species);

        for (0..self.world_size) |n| {
            for (species[(self.world_size * n)..(self.world_size * (n + 1))]) |specie| {
                try writer.print("{d: >5}", .{specie});
            }
            if (n != self.world_size)
                try writer.print("\n", .{});
        }
    }

    pub fn equals(self: *const World, other: *const World) bool {
        const self_ptrs = self.cells.slice().ptrs;
        const other_ptrs = other.cells.slice().ptrs;

        return std.mem.eql([*]u8, &self_ptrs, &other_ptrs);
    }
};
