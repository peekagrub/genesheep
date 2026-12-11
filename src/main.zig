const std = @import("std");
const zigimg = @import("zigimg");
const cli = @import("cli");
const zeit = @import("zeit");
const raddbg = @import("raddbg");

const Allocator = std.mem.Allocator;
const Simulation = @import("sim.zig").Simulation;
const World = @import("world.zig").World;

comptime {
    raddbg.std_views.registerDefaults();
}

var config = struct {
    world_size: usize = 500,
    max_iterations: usize = 0,
    num_species: u8 = 4,
    mut_strength: f32 = 1.0,
    batch: @Int(.signed, @typeInfo(usize).int.bits + 1) = 0,

    init: std.process.Init = undefined,
}{};

pub fn main(init: std.process.Init) !void {
    config.init = init;

    var r = cli.AppRunner.init(&init);
    defer r.deinit();

    const app = cli.App{
        .command = cli.Command{
            .name = "",
            .options = try r.allocOptions(&.{
                cli.Option{
                    .long_name = "world_size",
                    .short_alias = 'w',
                    .value_ref = r.mkRef(&config.world_size),
                    .help = "Square world size of the simulation. Default is 500x500.",
                },
                cli.Option{
                    .long_name = "max_iterations",
                    .short_alias = 'i',
                    .value_ref = r.mkRef(&config.max_iterations),
                    .help = "Max number of iterations before the simulation is forcibly stopped, 0 means run indefinitely. Default is 0.",
                },
                cli.Option{
                    .long_name = "num_species",
                    .short_alias = 'n',
                    .value_ref = r.mkRef(&config.num_species),
                    .help = "The number of species in the simulation. Default is 4.",
                },
                cli.Option{
                    .long_name = "mut_str",
                    .short_alias = 'm',
                    .value_ref = r.mkRef(&config.mut_strength),
                    .help = "The mutation strenght of the colors. Default is 1.0",
                },
                cli.Option{
                    .long_name = "batch",
                    .short_alias = 'b',
                    .value_ref = r.mkRef(&config.batch),
                    .help = "Number of batches to run, negative numbers mean maximum number of iterations. Default is 0.",
                },
            }),
            .target = .{
                .action = .{ .exec = runGenesheep },
            },
        },
    };

    return r.run(&app);
}

fn runGenesheep() !void {
    const io = config.init.io;

    const max_iterations: usize = blk: {
        if (config.max_iterations == 0) {
            break :blk std.math.maxInt(usize);
        }
        break :blk config.max_iterations;
    };

    const batch: usize = blk: {
        if (config.batch <= 0) {
            break :blk std.math.maxInt(usize);
        }
        break :blk @intCast(config.batch);
    };

    const sim_run_buffer = sim_run_buf: {
        const bitset_buffer = blk: {
            const num_bits = config.world_size * config.world_size;

            const numerator = num_bits + (@typeInfo(std.DynamicBitSetUnmanaged.MaskInt).int.bits - 1);
            const usize_per_bitset = (numerator / @typeInfo(std.DynamicBitSetUnmanaged.MaskInt).int.bits) + 1;
            break :blk (usize_per_bitset * 8) * 3;
        };

        const indices_buffer = config.world_size * config.world_size * (@typeInfo(usize).int.bits / 8);
        const species_buffer = config.num_species;

        break :sim_run_buf bitset_buffer + indices_buffer + species_buffer;
    };

    const buffer_size = sim_run_buffer;

    const allocator = config.init.gpa;
    const buffer = try allocator.alloc(u8, buffer_size);
    defer allocator.free(buffer);

    var fixed_buffer = std.heap.FixedBufferAllocator.init(buffer);
    const buffer_alloc = fixed_buffer.allocator();

    var sim = try Simulation.init(config.world_size, config.num_species, allocator, io);
    defer sim.deinit(allocator);

    var buf: [64]u8 = undefined;

    const stdout_file = std.Io.File.stdout();
    var stdout_writer = stdout_file.writer(io, &buf);
    const stdout = &stdout_writer.interface;
    _ = try stdout.write("\u{1b}[?25l");
    try stdout.flush();

    var write_future: ?std.Io.Future(@typeInfo(@TypeOf(writeSimulationFiles)).@"fn".return_type.?) = null;

    var batch_num: usize = 0;

    while (true) : (batch_num += 1) {
        if (batch <= batch_num) {
            @branchHint(.unlikely);
            break;
        }

        if (sim.run(max_iterations, buffer_alloc)) {
            @branchHint(.likely);

            if (write_future) |*future| {
                try future.await(io);
            }
            write_future = config.init.io.async(writeSimulationFiles, .{ try sim.clone(allocator), allocator });
        } else |err| {
            try stdout.print("Error: {any}\n", .{err});
        }

        std.debug.assert(fixed_buffer.end_index == 0);

        sim.reset();
    }

    if (write_future) |*future| {
        try future.await(io);
    }
}

fn writeSimulationFiles(sim: Simulation, allocator: Allocator) !void {
    var sim_mut = sim;
    defer sim_mut.deinit(allocator);

    const io = sim.io;

    const local = try zeit.local(allocator, io, .{});
    defer local.deinit();

    const now = zeit.instant(.{ .now = io }, &local);
    const dt = now.time();

    const file_name_base = try format_time(dt, sim.total_iterations, sim.num_species, allocator);
    defer allocator.free(file_name_base);

    var image_future = io.async(saveImage, .{ io, &sim, file_name_base, allocator });
    var json_future = io.async(saveJson, .{ io, &sim, file_name_base, allocator });

    const image_result = image_future.await(io);
    const json_result = json_future.await(io);

    try image_result;
    try json_result;

    var buf: [128]u8 = undefined;

    const stdout_file = std.Io.File.stdout();
    var stdout_writer = stdout_file.writer(io, &buf);
    const stdout = &stdout_writer.interface;

    try stdout.print("\u{1b}[0KSaved simulation data {s}\n", .{file_name_base});

    try stdout.flush();
}

fn saveImage(io: std.Io, sim: *const Simulation, file_name_base: []const u8, allocator: Allocator) !void {
    const image_file_name = try std.fmt.allocPrint(allocator, "{s}.png", .{file_name_base});
    defer allocator.free(image_file_name);

    var image = try zigimg.Image.create(allocator, config.world_size, config.world_size, .rgba32);
    defer image.deinit(allocator);

    try sim.render(&image, config.mut_strength, allocator);

    var image_write_buf: [2048]u8 = undefined;

    try image.writeToFilePath(allocator, io, image_file_name, &image_write_buf, .{ .png = .{} });
}

fn saveJson(io: std.Io, sim: *const Simulation, file_name_base: []const u8, allocator: Allocator) !void {
    const json_file_name = try std.fmt.allocPrint(allocator, "{s}.json", .{file_name_base});
    defer allocator.free(json_file_name);

    const json_file = try std.Io.Dir.createFile(std.Io.Dir.cwd(), io, json_file_name, .{ .truncate = true });
    defer json_file.close(io);

    var json_write_buf: [2048]u8 = undefined;

    var json_writer = json_file.writer(io, &json_write_buf);

    try std.json.Stringify.value(sim, .{ .whitespace = .indent_1 }, &json_writer.interface);
    try json_writer.flush();
}

fn format_time(local_time: zeit.Time, iterations: usize, species: u8, allocator: std.mem.Allocator) ![]u8 {
    const year: u16 = @intCast(local_time.year);
    const month: u8 = @intCast(@backingInt(local_time.month));
    const day: u8 = @intCast(local_time.day);
    const hour: u8 = @intCast(local_time.hour);
    const minute: u8 = @intCast(local_time.minute);
    const second: u8 = @intCast(local_time.second);

    return std.fmt.allocPrint(allocator, "{d}-{d:0>2}-{:0>2} {:0>2}-{:0>2}-{d:0>2}_i{d}_s{d}", .{ year, month, day, hour, minute, second, iterations, species });
}
