const std = @import("std");
const zigimg = @import("zigimg");
const builtin = @import("builtin");
const raddbg = @import("raddbg");

const Allocator = std.mem.Allocator;
const Image = zigimg.Image;
const color = zigimg.color;

const IterationError = error{IterationError}.IterationError;

const World = @import("world.zig").World;

pub const Simulation = struct {
    io: std.Io,

    world_size: usize,
    world: World,
    num_species: u8,
    total_iterations: usize = 0,

    pub fn init(world_size: usize, num_species: u8, allocator: Allocator, io: std.Io) !Simulation {
        var world = try World.init(allocator, world_size);
        errdefer world.deinit(allocator);

        setup(&world, num_species, io);

        return Simulation{ .io = io, .world_size = world_size, .world = world, .num_species = num_species };
    }

    pub fn clone(self: *const Simulation, allocator: Allocator) !Simulation {
        const cells_clone = try self.world.cells.clone(allocator);
        const world = World{ .cells = cells_clone, .world_size = self.world_size };

        return Simulation{
            .io = self.io,
            .world_size = self.world_size,
            .world = world,
            .num_species = self.num_species,
            .total_iterations = self.total_iterations,
        };
    }

    pub fn reset(self: *Simulation) void {
        self.world.cells.clearRetainingCapacity();
        setup(&self.world, self.num_species, self.io);
        self.total_iterations = 0;
    }

    pub fn deinit(self: *Simulation, allocator: Allocator) void {
        self.world.deinit(allocator);
    }

    pub fn run(self: *Simulation, max_iterations: usize, allocator: Allocator) !void {
        try self.runSingle(&self.world, max_iterations, allocator);
    }

    pub fn render(self: *const Simulation, image: *Image, strength: f32, allocator: Allocator) !void {
        var seed: u64 = 0;

        self.io.random(@ptrCast(&seed));

        var prng = std.Random.DefaultPrng.init(seed);
        const rand = prng.random();

        var color_list = try allocator.alloc(color.Rgba32, self.total_iterations);
        defer allocator.free(color_list);

        var iteration_color = color.Hsv{ .hue = @floatFromInt(rand.intRangeAtMost(i32, 0, 360)), .saturation = rand.float(f32), .value = rand.float(f32) };
        for (0..self.total_iterations) |i| {
            color_list[i] = color.Rgba32.from.color(iteration_color.toRgb());

            iteration_color.hue += (2 * rand.float(f32) * strength) - strength;
            iteration_color.saturation += ((2 * rand.float(f32) * strength) - strength) / 360;
            iteration_color.value += ((2 * rand.float(f32) * strength) - strength) / 360;

            iteration_color.hue = @mod(iteration_color.hue + 360.0, 360.0);
            iteration_color.saturation = std.math.clamp(iteration_color.saturation, 0.0, 1.0);
            iteration_color.value = std.math.clamp(iteration_color.value, 0.0, 1.0);
        }

        for (self.world.cells.items(.last_mutation), image.pixels.rgba32) |last_mutation, *pixel| {
            pixel.* = color_list[last_mutation];
        }
    }

    pub fn jsonStringify(self: Simulation, jw: *std.json.Stringify) !void {
        try jw.beginObject();
        try jw.objectField("totalIterations");
        try jw.write(self.total_iterations);
        try jw.objectField("worldX");
        try jw.write(self.world_size);
        try jw.objectField("worldY");
        try jw.write(self.world_size);
        try jw.objectField("pixels");
        try jw.beginArray();
        for (0..self.world.cells.len) |i| {
            const cell = self.world.cells.get(i);

            try jw.beginObject();
            try jw.objectField("lastUpdateFrame");
            try jw.write(cell.last_mutation);
            try jw.objectField("numUpdates");
            try jw.write(cell.times_mutated);
            try jw.endObject();
        }
        try jw.endArray();
        try jw.endObject();
    }

    fn runSingle(
        self: *Simulation,
        current_world: *World,
        max_iterations: usize,
        allocator: Allocator,
    ) !void {
        var to_check = try std.DynamicBitSetUnmanaged.initFull(allocator, self.world_size * self.world_size);
        defer to_check.deinit(allocator);

        var to_sleep = try std.DynamicBitSetUnmanaged.initFull(allocator, to_check.capacity());
        defer to_sleep.deinit(allocator);

        var to_wake = try std.DynamicBitSetUnmanaged.initEmpty(allocator, to_check.capacity());
        defer to_wake.deinit(allocator);

        var seed: u64 = 0;

        self.io.random(@ptrCast(&seed));

        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();

        var mutated = true;
        var iterations: usize = 1;

        var buf: [128]u8 = @splat(0);

        const stdout_file = std.Io.File.stdout();
        var stdout_writer = stdout_file.writer(self.io, &buf);
        const stdout = &stdout_writer.interface;

        const prev_timestamp = std.Io.Timestamp.now(self.io, .awake);
        var ns_prev: f64 = 0;

        while (mutated and iterations <= max_iterations) : (iterations += 1) {
            @branchHint(.likely);

            mutated = try self.runIteration(current_world, &to_check, &to_sleep, &to_wake, iterations, random, allocator);

            to_check.setIntersection(to_sleep);
            to_check.setUnion(to_wake);

            to_sleep.setAll();
            to_wake.unsetAll();

            const now = std.Io.Timestamp.now(self.io, .awake);
            const ns = prev_timestamp.durationTo(now);
            const ns_float: f64 = @floatFromInt(ns.nanoseconds);
            const iter_float: f64 = @floatFromInt(iterations);
            const ns_timestep = ns_float - ns_prev;

            try stdout.print(
                "\u{1b}[2KIteration: {d: >8}, Duration: {d: >8.3}s, IPS: {d: >10.3}, Total IPS: {d: >10.3}\r",
                .{
                    iterations,
                    ns_float / std.time.ns_per_s,
                    std.time.ns_per_s / ns_timestep,
                    iter_float * std.time.ns_per_s / ns_float,
                },
            );
            try stdout.flush();
            ns_prev = ns_float;
        } else if (iterations >= max_iterations) {
            @branchHint(.cold);

            return error.IterationError;
        }

        try stdout.writeByte('\n');
        try stdout.flush();

        self.total_iterations = iterations;
    }

    fn runIteration(
        self: *const Simulation,
        current_world: *World,
        to_check: *std.DynamicBitSetUnmanaged,
        to_sleep: *std.DynamicBitSetUnmanaged,
        to_wake: *std.DynamicBitSetUnmanaged,
        iteration: usize,
        random: std.Random,
        allocator: Allocator,
    ) !bool {
        var sleep = false;
        var mutated = false;

        const species = current_world.cells.items(.species);

        const count = to_check.count();
        std.debug.assert(count <= self.world_size * self.world_size);
        const random_indices = try allocator.alloc(usize, count);
        defer allocator.free(random_indices);

        const species_bucket = try allocator.alloc(u8, self.num_species);
        defer allocator.free(species_bucket);

        var bit_iter = to_check.iterator(.{});

        var idx: usize = 0;
        while (bit_iter.next()) |i| : (idx += 1) {
            random_indices[idx] = i;
        }

        random.shuffle(usize, random_indices);

        for (random_indices) |i| {
            @branchHint(.likely);

            const new_species = self.getNewSpecies(species, i, species_bucket, random, &sleep);

            if (sleep) {
                to_sleep.unset(i);
            }

            if (species[i] != new_species) {
                mutated = true;

                species[i] = new_species;
                current_world.cells.items(.times_mutated)[i] += 1;
                current_world.cells.items(.last_mutation)[i] = iteration;

                inline for (getSurrounding(self.world_size, i)) |n| {
                    to_wake.set(n);
                }
            }
        }

        return mutated;
    }

    fn getNewSpecies(self: *const Simulation, cells: []u8, index: usize, bucket: []u8, random: std.Random, sleep: *bool) u8 {
        @memset(bucket, 0);

        sleep.* = false;

        const surrounding = getSurrounding(self.world_size, index);

        bucket[cells[surrounding[0]]] += 1;
        bucket[cells[surrounding[1]]] += 1;
        bucket[cells[surrounding[2]]] += 1;

        bucket[cells[surrounding[3]]] += 1;
        bucket[cells[surrounding[4]]] += 1;

        bucket[cells[surrounding[5]]] += 1;
        bucket[cells[surrounding[6]]] += 1;
        bucket[cells[surrounding[7]]] += 1;

        var max_idx: usize = 0;
        var max_count: u8 = 0;
        for (0.., bucket) |n, count| {
            if (max_count < count or (max_count == count and random.boolean())) {
                max_idx = n;
                max_count = count;
            }
        }

        if (max_count > 5)
            sleep.* = true;

        return @intCast(max_idx);
    }

    inline fn getSurrounding(world_size: usize, index: usize) [8]usize {
        const x = @mod(index, world_size);
        const y = @divFloor(index, world_size);

        return .{
            @mod(y + world_size - 1, world_size) * world_size + @mod(x + world_size - 1, world_size),
            @mod(y + world_size - 1, world_size) * world_size + x,
            @mod(y + world_size - 1, world_size) * world_size + @mod(x + 1, world_size),

            y * world_size + @mod(x + world_size - 1, world_size),
            y * world_size + @mod(x + 1, world_size),

            @mod(y + 1, world_size) * world_size + @mod(x + world_size - 1, world_size),
            @mod(y + 1, world_size) * world_size + x,
            @mod(y + 1, world_size) * world_size + @mod(x + 1, world_size),
        };
    }

    inline fn setup(world: *World, num_species: u8, io: std.Io) void {
        var seed: u64 = 0;
        io.random(@ptrCast(&seed));

        var prng = std.Random.DefaultPrng.init(seed);
        const rand = prng.random();

        for (0..world.world_size * world.world_size) |_| {
            const species = rand.uintLessThan(u8, num_species);
            world.cells.appendAssumeCapacity(.{ .species = species, .last_mutation = 0, .times_mutated = 0 });
        }
    }
};
